// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.features.personal.AnswerFooter
import com.aiworkdeck.mobile.features.personal.MdRun
import com.aiworkdeck.mobile.features.personal.runsText
import com.aiworkdeck.mobile.features.personal.stripEmoji

/**
 * One answer. [note]: something about the text itself, right under it. [end]: why it broke off (a dictionary key), on a
 * line of its own at the end. Whatever was written keeps the copy icon and the AI notice; with nothing written there is only [end].
 */
@Composable
internal fun AssistantAnswer(text: String, note: String?, end: String?) {
    val blocks = remember(text) { answerBlocks(stripEmoji(text)) }
    // Not natively selectable: a native copy would leave out the AI notice that every copy must carry.
    Column(Modifier.fillMaxWidth()) {
        Blocks(blocks, Tk.L.fg)
        if (note != null) Text(note, style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s1))
        if (end == null || blocks.isNotEmpty()) AnswerFooter(remember(blocks) { plainText(blocks) })
        if (end != null) Text(tr(end), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.testTag("assistants.chat.ended"))
    }
}

@Composable
private fun Blocks(blocks: List<MdBlock>, color: Color) {
    Column(Modifier.fillMaxWidth()) {
        blocks.forEachIndexed { i, block ->
            if (i > 0) Spacer(Modifier.height(when {
                block is MdBlock.Item && blocks[i - 1] is MdBlock.Item -> Tk.Sp.s1
                block is MdBlock.Heading -> Tk.Sp.s5
                else -> Tk.Sp.s3
            }))
            when (block) {
                is MdBlock.Paragraph -> Runs(block.runs, color)
                is MdBlock.Heading -> Runs(block.runs.map { it.copy(bold = true) }, color, Modifier.semantics { heading() })
                is MdBlock.Item -> Row(Modifier.padding(start = 20.dp * block.depth), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    Text(block.marker, style = Fonts.tabular(Fonts.answer()), color = color, modifier = Modifier.widthIn(min = 16.dp).alignByBaseline())
                    Runs(block.runs, color, Modifier.weight(1f).alignByBaseline())
                }
                is MdBlock.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
                    Box(Modifier.width(2.dp).fillMaxHeight().background(Tk.L.ruleStrong))
                    Box(Modifier.padding(start = Tk.Sp.s3)) { Blocks(block.blocks, Tk.L.fgMuted) }
                }
                is MdBlock.Code -> CodeBlock(block.text)
                is MdBlock.Table -> Column(Modifier.testTag("assistants.table"), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s4)) {
                    for (row in block.rows.take(MAX_ROWS)) Column {
                        for (cell in row) Runs(cell.label.map { it.copy(bold = true) } + listOf(MdRun(separator(cell.label), bold = true)).filter { it.text.isNotEmpty() } + cell.value, color)
                    }
                    if (block.rows.size > MAX_ROWS) Text(tr("assistants.table.more", mapOf("count" to block.rows.size - MAX_ROWS)), style = Fonts.body(), color = Tk.L.fgMuted,
                        modifier = Modifier.testTag("assistants.table.more"))
                }
                MdBlock.Rule -> Hairline(color = Tk.L.rule)
            }
        }
    }
}

@Composable
private fun Runs(runs: List<MdRun>, color: Color, modifier: Modifier = Modifier) {
    val rtl = L10n.isRtl
    // Code reads from the left inside a right-to-left sentence too.
    val drawn = remember(runs, rtl) { if (rtl) runs.map { if (it.code) it.copy(text = "\u2066${it.text}\u2069") else it } else runs }
    // Chinese set in a monospaced font falls apart, and there is nothing to line up in it.
    Text(runsText(drawn) { text -> FontFamily.Monospace.takeIf { text.none { it in '\u2e80'..'\uffef' } } }, style = Fonts.answer(), color = color, modifier = modifier)
}

/** Lines are kept whole and the block scrolls sideways. */
@Composable
private fun CodeBlock(text: String) {
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.md)).background(Tk.L.raised).horizontalScroll(rememberScrollState()).padding(Tk.Sp.s3)) {
            Text(text, style = Fonts.mono(Fonts.body().fontSize, FontWeight.Normal), color = Tk.L.fg, softWrap = false)
        }
    }
}
