// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import com.aiworkdeck.mobile.features.personal.MdRun
import com.aiworkdeck.mobile.features.personal.inlineRuns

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

private val FENCE = Regex("^(\\s*)(`{3,}|~{3,})[^`]*$")
private val HEADING = Regex("^\\s{0,3}#{1,6}\\s+(.*)$")
private val RULE = Regex("^\\s{0,3}([-*_])(\\s*\\1){2,}\\s*$")
private val QUOTE = Regex("^\\s{0,3}>\\s?(.*)$")
private val ITEM = Regex("^(\\s*)([-*+]|\\d{1,9}[.)])\\s+(.*)$")
private val DIVIDER = Regex("^\\s*\\|?\\s*:?-+:?\\s*(\\|\\s*:?-+:?\\s*)*\\|?\\s*$")
private val BREAK = Regex("(?i)\\s*<br\\s*/?>\\s*")

fun answerBlocks(source: String): List<MdBlock> {
    val lines = source.replace("\r\n", "\n").split('\n')
    val out = mutableListOf<MdBlock>()
    val paragraph = mutableListOf<String>()
    /** Where the list items around this line start, outermost first. */
    val indents = ArrayDeque<Int>()
    fun flush() { if (paragraph.isNotEmpty()) { out += MdBlock.Paragraph(runs(paragraph)); paragraph.clear() } }
    var i = 0
    while (i < lines.size) {
        val line = lines[i]
        val indent = indentOf(line)
        if (line.isBlank()) { flush(); i++; continue }
        val fence = FENCE.find(line)
        if (fence != null) {
            flush()
            val mark = fence.groupValues[2]
            val body = mutableListOf<String>()
            i++
            while (i < lines.size && !(lines[i].trim().startsWith(mark) && lines[i].trim().all { it == mark[0] })) { body += unindented(lines[i], indent); i++ }
            out += MdBlock.Code(body.joinToString("\n")); i++; continue
        }
        if (RULE.matches(line)) { flush(); out += MdBlock.Rule; i++; continue }
        val heading = HEADING.find(line)
        if (heading != null) {
            flush(); indents.clear()
            out += MdBlock.Heading(inlineRuns(heading.groupValues[1].trimEnd().trimEnd('#').trimEnd())); i++; continue
        }
        if (QUOTE.matches(line)) {
            flush()
            val body = mutableListOf<String>()
            while (i < lines.size) { body += QUOTE.find(lines[i])?.groupValues?.get(1) ?: break; i++ }
            out += MdBlock.Quote(answerBlocks(body.joinToString("\n"))); continue
        }
        if ('|' in line && i + 1 < lines.size && '|' in lines[i + 1] && DIVIDER.matches(lines[i + 1])) {
            flush()
            val names = cells(line)
            i += 2
            val rows = mutableListOf<List<MdCell>>()
            while (i < lines.size && '|' in lines[i]) { rows += row(names, cells(lines[i])); i++ }
            out += if (rows.isEmpty()) MdBlock.Paragraph(listOf(MdRun(names.filter { it.isNotEmpty() }.joinToString(" · "), bold = true))) else MdBlock.Table(rows)
            continue
        }
        val item = ITEM.find(line)
        if (item != null) {
            flush()
            // Two more spaces than the item above belong to it.
            while (indents.isNotEmpty() && indents.last() > indent - 2) indents.removeLast()
            indents.addLast(indent)
            val marker = item.groupValues[2]
            out += MdBlock.Item(minOf(indents.size - 1, 2), if (marker[0].isDigit()) marker else "•", inlineRuns(item.groupValues[3].trimEnd())); i++; continue
        }
        val above = out.lastOrNull() as? MdBlock.Item
        if (above != null && paragraph.isEmpty() && indent >= 2) {
            // More of the item above.
            out[out.lastIndex] = above.copy(runs = joined(above.runs, inlineRuns(line.trim())))
        } else {
            if (paragraph.isEmpty()) indents.clear()
            paragraph += line.trimEnd()
        }
        i++
    }
    flush()
    return out
}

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
private fun runs(lines: List<String>): List<MdRun> = lines.map(::inlineRuns).reduce(::joined)
private fun joined(a: List<MdRun>, b: List<MdRun>): List<MdRun> {
    val out = a.toMutableList()
    for (run in listOf(MdRun("\n")) + b) {
        val last = out.lastOrNull()
        if (last != null && last.copy(text = "") == run.copy(text = "")) out[out.lastIndex] = last.copy(text = last.text + run.text) else out += run
    }
    return out
}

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
    if (out.size > 1 && out.last().isBlank()) out.removeLast()
    return out.map { it.toString().trim() }
}

/** Empty cells are left out; one without a column keeps its value. */
private fun row(names: List<String>, values: List<String>): List<MdCell> = values.mapIndexedNotNull { i, value ->
    if (value.isEmpty()) null
    else MdCell(names.getOrNull(i)?.takeIf { it.isNotEmpty() }?.let(::inlineRuns).orEmpty(), value.split(BREAK).map(::inlineRuns).reduce(::joined))
}
