// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import com.aiworkdeck.mobile.features.personal.MdRun
import com.aiworkdeck.mobile.features.personal.inlineRuns
import com.aiworkdeck.mobile.features.personal.mergeRuns

// An answer's Markdown as blocks (spec docs/specs/2026-12-22-assistants-area.md, section 7), checked against
// contract/fixtures/markdown.json. The same rules as ios/Sources/Features/Assistants/AnswerMarkdown.swift. No Compose here.

sealed interface MdBlock {
    data class Paragraph(val runs: List<MdRun>) : MdBlock
    data class Heading(val runs: List<MdRun>) : MdBlock
    data class Item(val depth: Int, val marker: String, val runs: List<MdRun>) : MdBlock
    data class Quote(val blocks: List<MdBlock>) : MdBlock
    data class Code(val text: String) : MdBlock
    /** A phone is too narrow for columns: each row is a few lines of "column: value". */
    data class Table(val rows: List<List<MdCell>>) : MdBlock
    data object Rule : MdBlock
}
data class MdCell(val label: List<MdRun>, val value: List<MdRun>)

/** Longer texts end in one plain paragraph: nothing an assistant writes comes near this, and drawing it would freeze the page. */
private const val MAX_CHARS = 40_000
private const val MAX_BLOCKS = 400
/** A longer line is drawn as it is written. */
private const val MAX_LINE = 5_000
private const val MAX_QUOTES = 3
/** The rows of a table a phone draws; the copy has them all. */
const val MAX_ROWS = 60

private val FENCE = Regex("^(\\s*)(`{3,}|~{3,})[^`]*$")
private val HEADING = Regex("^\\s{0,3}#{1,6}\\s+(.*)$")
private val QUOTE = Regex("^\\s{0,3}>\\s?(.*)$")
private val ITEM = Regex("^(\\s*)([-*+]|\\d{1,9}[.)])\\s+(.*)$")
private val DASHES = Regex("^:?-+:?$")
private val BREAK = Regex("(?i)<br\\s*/?>")

fun answerBlocks(source: String): List<MdBlock> {
    val text = source.replace("\r\n", "\n")
    if (text.length <= MAX_CHARS) return blocks(text.split('\n'), 0)
    val cut = text.lastIndexOf('\n', MAX_CHARS)
    return (if (cut > 0) blocks(text.substring(0, cut).split('\n'), 0) else emptyList()) + plainParagraph(text.substring(cut + 1))
}

private fun blocks(lines: List<String>, quotes: Int): List<MdBlock> {
    val out = mutableListOf<MdBlock>()
    /** The lines of the paragraph being read, or of the list item when there is one. */
    val open = mutableListOf<String>()
    var item: MdBlock.Item? = null
    /** Where the list items around this line start, outermost first. */
    val indents = ArrayDeque<Int>()
    fun flush() {
        val runs = if (open.isEmpty()) null else runs(open)
        if (runs != null) out += item?.copy(runs = runs) ?: MdBlock.Paragraph(runs)
        open.clear(); item = null
    }
    var i = 0
    while (i < lines.size) {
        if (out.size >= MAX_BLOCKS - 1) { flush(); return out + plainParagraph(lines.drop(i).joinToString("\n")) }
        val line = lines[i]
        val indent = indentOf(line)
        // What follows an item after an empty line may still belong to it.
        if (line.isBlank()) { if (item == null) flush(); i++; continue }
        val fence = FENCE.find(line)
        if (fence != null) {
            flush()
            val mark = fence.groupValues[2]
            val body = mutableListOf<String>()
            i++
            while (i < lines.size && !(lines[i].trim().startsWith(mark) && lines[i].trim().all { it == mark[0] })) { body += unindented(lines[i], indent); i++ }
            out += MdBlock.Code(body.joinToString("\n")); i++; continue
        }
        if (isRule(line)) { flush(); out += MdBlock.Rule; i++; continue }
        val heading = HEADING.find(line)
        if (heading != null) {
            flush(); indents.clear()
            out += MdBlock.Heading(shortRuns(heading.groupValues[1].trimEnd().trimEnd('#').trimEnd())); i++; continue
        }
        if (quotes < MAX_QUOTES && QUOTE.matches(line)) {
            flush()
            val body = mutableListOf<String>()
            while (i < lines.size) { body += QUOTE.find(lines[i])?.groupValues?.get(1) ?: break; i++ }
            out += MdBlock.Quote(blocks(body, quotes + 1)); continue
        }
        if ('|' in line && i + 1 < lines.size && isDivider(lines[i + 1])) {
            flush()
            val names = cells(line)
            i += 2
            val rows = mutableListOf<List<MdCell>>()
            while (i < lines.size && '|' in lines[i]) { rows += row(names, cells(lines[i])); i++ }
            out += if (rows.isEmpty()) MdBlock.Paragraph(listOf(MdRun(names.filter { it.isNotEmpty() }.joinToString(" · "), bold = true))) else MdBlock.Table(rows)
            continue
        }
        val start = ITEM.find(line)
        if (start != null) {
            flush()
            // Two more spaces than the item above belong to it.
            while (indents.isNotEmpty() && indents.last() > indent - 2) indents.removeLast()
            indents.addLast(indent)
            val marker = start.groupValues[2]
            item = MdBlock.Item(minOf(indents.size - 1, 2), if (marker[0].isDigit()) marker else "•", emptyList())
            open += start.groupValues[3].trimEnd(); i++; continue
        }
        if (item != null && indent >= 2) open += line.trim()
        else {
            if (item != null) flush()
            if (open.isEmpty()) indents.clear()
            open += line.trimEnd()
        }
        i++
    }
    flush()
    return out
}

private fun plainParagraph(text: String): List<MdBlock> = text.trim().let { if (it.isEmpty()) emptyList() else listOf(MdBlock.Paragraph(listOf(MdRun(it)))) }

/** Three or more of the same mark, and nothing else. */
private fun isRule(line: String): Boolean {
    val marks = line.filterNot { it.isWhitespace() }
    return marks.length >= 3 && marks[0] in "-*_" && marks.all { it == marks[0] } && line.takeWhile { it.isWhitespace() }.length <= 3
}

/** `|---|:-:|`: the line under a table's column names. */
private fun isDivider(line: String): Boolean =
    '|' in line && line.trim().removePrefix("|").removeSuffix("|").split('|').all { DASHES.matches(it.trim()) }

/** What is copied: the words without the marks. */
fun plainText(blocks: List<MdBlock>): String = buildString {
    blocks.forEachIndexed { i, block ->
        if (i > 0) append(if (block is MdBlock.Item && blocks[i - 1] is MdBlock.Item) "\n" else "\n\n")
        append(when (block) {
            is MdBlock.Paragraph -> plain(block.runs)
            is MdBlock.Heading -> plain(block.runs)
            is MdBlock.Item -> "  ".repeat(block.depth) + block.marker + " " + plain(block.runs)
            is MdBlock.Quote -> plainText(block.blocks)
            is MdBlock.Code -> block.text
            is MdBlock.Table -> block.rows.joinToString("\n\n") { row -> row.joinToString("\n") { plain(it.label) + separator(it.label) + plain(it.value) } }
            MdBlock.Rule -> "---"
        })
    }
}

/** Between a column's name and the value: as the name's own script writes it. */
fun separator(label: List<MdRun>): String {
    val last = plain(label).lastOrNull() ?: return ""
    return when {
        last == '：' -> ""
        last == ':' -> " "
        last in '\u3000'..'\u9fff' || last in '\uf900'..'\ufaff' || last in '\uff00'..'\uffef' -> "："
        else -> ": "
    }
}

private fun plain(runs: List<MdRun>) = runs.joinToString("") { it.text }
private fun indentOf(line: String) = line.takeWhile { it.isWhitespace() }.fold(0) { n, c -> n + if (c == '\t') 4 else 1 }
private fun unindented(line: String, by: Int): String = line.drop(line.take(by).takeWhile { it.isWhitespace() }.length)
private fun shortRuns(line: String): List<MdRun> = if (line.length > MAX_LINE) listOf(MdRun(line)) else inlineRuns(line)
private fun runs(lines: List<String>): List<MdRun> = mergeRuns(lines.flatMapIndexed { i, line -> if (i == 0) shortRuns(line) else listOf(MdRun("\n")) + shortRuns(line) })

/** `\|` is a bar inside a cell, not the end of it. */
private fun cells(line: String): List<String> {
    val out = mutableListOf(StringBuilder())
    val s = line.trim().removePrefix("|")
    var i = 0
    while (i < s.length) {
        when {
            s[i] == '\\' && i + 1 < s.length && s[i + 1] == '|' -> { out.last().append('|'); i++ }
            s[i] == '|' -> out += StringBuilder()
            else -> out.last().append(s[i])
        }
        i++
    }
    if (out.size > 1 && out.last().isBlank()) out.removeAt(out.lastIndex) // MutableList.removeLast() is Java's own, and only there from Android 15 on
    return out.map { it.toString().trim() }
}

/** Empty cells are left out; one without a column keeps its value. */
private fun row(names: List<String>, values: List<String>): List<MdCell> = values.mapIndexedNotNull { i, value ->
    if (value.isEmpty()) null
    else MdCell(names.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let(::shortRuns).orEmpty(), runs(value.split(BREAK).map { it.trim() }))
}
