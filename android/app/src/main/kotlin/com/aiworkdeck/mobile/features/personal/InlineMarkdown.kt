// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

/**
 * One styled run of an Assistant answer. Inline Markdown only (spec 3): bold, italic, code and links; headings read as
 * a bold line, "- " and "* " list markers as bullets; every line break is kept. Anything unclosed stays literal.
 */
data class MdRun(val text: String, val bold: Boolean = false, val italic: Boolean = false, val code: Boolean = false, val link: String? = null)

/** Pure, no Android or Compose: the view maps the runs to an AnnotatedString. */
fun inlineMarkdown(source: String): List<MdRun> {
    val out = mutableListOf<MdRun>()
    val lines = source.replace("\r\n", "\n").split('\n')
    lines.forEachIndexed { i, raw ->
        val heading = Regex("^\\s{0,3}#{1,6}\\s+").find(raw)
        val bullet = Regex("^(\\s*)[-*+]\\s+").find(raw)
        when {
            heading != null -> parseInline(raw.substring(heading.range.last + 1).trimEnd().trimEnd('#').trimEnd(), bold = true, italic = false, out = out)
            bullet != null -> { out += MdRun(bullet.groupValues[1] + "• "); parseInline(raw.substring(bullet.range.last + 1), false, false, out) }
            else -> parseInline(raw, false, false, out)
        }
        if (i < lines.lastIndex) out += MdRun("\n")
    }
    return mergeRuns(out)
}

/** The styled runs of one line, without looking for headings or list markers. */
internal fun inlineRuns(line: String): List<MdRun> = mergeRuns(mutableListOf<MdRun>().also { parseInline(line, false, false, it) })

/** Styles inside styles go this deep; what is inside the last one is drawn as it is written. */
private const val MAX_DEPTH = 8

private fun parseInline(s: String, bold: Boolean, italic: Boolean, out: MutableList<MdRun>, link: String? = null, depth: Int = 0) {
    if (depth >= MAX_DEPTH) { out += MdRun(s, bold, italic, link = link); return }
    val plain = StringBuilder()
    fun flush() { if (plain.isNotEmpty()) { out += MdRun(plain.toString(), bold, italic, link = link); plain.clear() } }
    /** The next `](`, looked for again only once it is behind; the length when there is none. */
    var close = 0
    var i = 0
    while (i < s.length) {
        val c = s[i]
        // Escaped punctuation: \*
        if (c == '\\' && i + 1 < s.length && s[i + 1] in ESCAPABLE) { plain.append(s[i + 1]); i += 2; continue }
        // Code span: `code`
        if (c == '`') {
            val end = s.indexOf('`', i + 1)
            if (end > i + 1) { flush(); out += MdRun(s.substring(i + 1, end), bold, italic, code = true, link = link); i = end + 1; continue }
        }
        // Link: [label](address "title"). Only web addresses open; of anything else the label is what there is to read.
        // A picture is not fetched: its description is a link to it.
        val open = if (c == '!' && s.startsWith("![", i)) i + 1 else i
        if (s[open] == '[' && link == null) {
            if (close in 0..open) close = s.indexOf("](", open + 1).let { if (it < 0) s.length else it }
            val end = if (close > open + 1 && close < s.length) closing(s, close + 2) else -1
            if (end > 0) {
                val url = s.substring(close + 2, end).trim().substringBefore(' ')
                flush(); parseInline(s.substring(open + 1, close), bold, italic, out, url.takeIf { it.startsWith("https://") || it.startsWith("http://") }, depth + 1)
                i = end + 1; continue
            }
        }
        // Bold: **text** or __text__
        if ((c == '*' || c == '_') && s.startsWith("$c$c", i)) {
            var end = s.indexOf("$c$c", i + 2)
            // ***both***: the last two of the closing three are the bold ones.
            while (end > 0 && end + 2 < s.length && s[end + 2] == c) end++
            if (end > i + 2 && delimiterOk(s, i, end + 2, c)) { flush(); parseInline(s.substring(i + 2, end), true, italic, out, link, depth + 1); i = end + 2; continue }
        }
        // Italic: *text* or _text_ (an underscore inside a word, as in snake_case, is literal)
        if ((c == '*' || c == '_') && i + 1 < s.length && !s[i + 1].isWhitespace() && s[i + 1] != c) {
            var end = s.indexOf(c, i + 1)
            while (end > 0 && end + 1 < s.length && s[end + 1] == c) end = s.indexOf(c, end + 2)
            if (end > i + 1 && !s[end - 1].isWhitespace() && delimiterOk(s, i, end + 1, c)) {
                flush(); parseInline(s.substring(i + 1, end), bold, true, out, link, depth + 1); i = end + 1; continue
            }
        }
        plain.append(c); i++
    }
    flush()
}

private const val ESCAPABLE = "\\`*_{}[]()#+-.!|>~"

/** The bracket that ends an address starting at [from]; an address may have brackets of its own. */
private fun closing(s: String, from: Int): Int {
    var depth = 0
    for (i in from until s.length) when (s[i]) { '(' -> depth++; ')' -> if (depth-- == 0) return i }
    return -1
}

/** Underscore emphasis needs a non-word character (or the edge) outside both delimiters; asterisks do not. */
private fun delimiterOk(s: String, start: Int, after: Int, c: Char): Boolean {
    if (c != '_') return true
    val before = if (start > 0) s[start - 1] else ' '
    val next = if (after < s.length) s[after] else ' '
    return !before.isLetterOrDigit() && !next.isLetterOrDigit()
}

/** Neighbours drawn one way become one run. */
internal fun mergeRuns(runs: List<MdRun>): List<MdRun> {
    val out = mutableListOf<MdRun>()
    val text = StringBuilder()
    var style: MdRun? = null
    fun flush() { style?.let { out += it.copy(text = text.toString()) }; text.clear() }
    for (r in runs) {
        if (r.text.isEmpty()) continue
        val own = r.copy(text = "")
        if (own != style) { flush(); style = own }
        text.append(r.text)
    }
    flush()
    return out
}
