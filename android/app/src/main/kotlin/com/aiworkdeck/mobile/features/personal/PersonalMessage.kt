// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Motion
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.tr
import kotlinx.coroutines.delay

/**
 * One turn of the conversation (spec 3, C1-C4). The user's turn is a bubble on `raised` that hugs its text at the
 * trailing edge (at most 80% wide, long-press copies). The answer is plain text on the page with inline Markdown,
 * selectable, and one footer row: a copy icon and the AI notice (kept on every answer, test tag personal.aiGenerated).
 * [note] says something about the answer's text itself, right under it.
 * [failed] puts "Not sent" and Retry under the user's bubble, and [failedReason] (the server's reason) under those.
 */
@Composable
internal fun PersonalMessage(role: String, content: String, failed: Boolean = false, failedReason: String? = null, retryEnabled: Boolean = true,
                             onRefresh: (() -> Unit)? = null, onRetry: () -> Unit = {}) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    if (role == "assistant") {
        val shown = stripEmoji(content)
        val text = markdownText(shown)
        val plain = remember(shown) { inlineMarkdown(shown).joinToString("") { it.text } }
        Column(Modifier.fillMaxWidth()) {
            // Not natively selectable (matches iOS): native copy would strip the required AI-generated notice.
            // Users copy via the one-tap copy icon below, which always includes the AI notice.
            Text(text, style = Fonts.answer(), color = Tk.L.fg)
            AnswerFooter(plain)
        }
    } else {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
            Box(Modifier.fillMaxWidth(0.8f), contentAlignment = Alignment.CenterEnd) {
                Text(content, style = Fonts.lead(), color = Tk.L.fg,
                    modifier = Modifier.clip(RoundedCornerShape(Tk.R.lg)).background(Tk.L.raised)
                        .pointerInput(content) {
                            detectTapGestures(onLongPress = { context.copy(content, content); haptics.performHapticFeedback(HapticFeedbackType.LongPress) })
                        }
                        .semantics { onLongClick(label = tr("personal.copyMessage")) { context.copy(content, content); true } }
                        .padding(horizontal = 14.dp, vertical = 10.dp))
            }
            // It may have been sent: the reason stands alone, in full.
            val maybeProcessed = failedReason == tr("error.maybeProcessed")
            if (failed) Row(verticalAlignment = Alignment.CenterVertically) {
                if (!maybeProcessed) Text(tr("personal.notSent"), style = Fonts.small(), color = Tk.L.danger)
                else if (onRefresh != null) TextLinkButton(tr("common.refresh"), onRefresh, enabled = retryEnabled, small = true)
                TextLinkButton(tr("project.retry"), onRetry, enabled = retryEnabled, small = true)
            }
            if (failed && failedReason != null) Text(failedReason, style = Fonts.small(), color = Tk.L.fgMuted, maxLines = if (maybeProcessed) Int.MAX_VALUE else 2,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.End,
                modifier = Modifier.fillMaxWidth(0.8f).padding(end = Tk.Sp.s2))
        }
    }
}

private fun Context.copy(label: String, text: String) =
    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(label, text))

/** Under an answer: the copy icon and the AI notice, which every copy carries too. */
@Composable
internal fun AnswerFooter(plain: String) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val label = tr("personal.aiGenerated")
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) { if (copied) { delay(1_500); copied = false } }
    // The copy glyph's own edge lines up with the text above; its 48dp touch area reaches past it.
    Row(Modifier.padding(top = Tk.Sp.s1).offset(x = (-14).dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(48.dp).clip(CircleShape)
            .clickable(role = Role.Button) {
                context.copy(label, "$label\n$plain"); copied = true; haptics.performHapticFeedback(HapticFeedbackType.Confirm)
            }
            .semantics { contentDescription = tr(if (copied) "personal.copied" else "personal.copyMessage") }
            .testTag("personal.copyMessage"), contentAlignment = Alignment.Center) {
            Crossfade(copied, animationSpec = tween(Motion.fastMs), label = "copy") { done ->
                Icon(painterResource(if (done) R.drawable.ic_check else R.drawable.ic_content_copy), contentDescription = null,
                    tint = if (done) Tk.L.accentText else Tk.L.fgFaint, modifier = Modifier.size(20.dp))
            }
        }
        Text(label, style = Fonts.small(), color = Tk.L.fgFaint, modifier = Modifier.testTag("personal.aiGenerated"))
    }
}

/** Inline Markdown runs ([inlineMarkdown]) drawn with the page's colours: links in accentText, code on `raised` (same font: monospace
 * breaks the spacing of Chinese text). */
@Composable
private fun markdownText(source: String): AnnotatedString {
    val runs = remember(source) { inlineMarkdown(source) }
    return runsText(runs)
}

/** [codeFont]: the font of a code run, when it is not the text's own. */
@Composable
internal fun runsText(runs: List<MdRun>, codeFont: (String) -> FontFamily? = { null }): AnnotatedString {
    val link = Tk.L.accentText
    val codeBg = Tk.L.raised
    return remember(runs, link, codeBg) {
        buildAnnotatedString {
            for (run in runs) {
                val style = SpanStyle(
                    fontWeight = if (run.bold) FontWeight.SemiBold else null,
                    fontStyle = if (run.italic) FontStyle.Italic else null,
                    background = if (run.code) codeBg else androidx.compose.ui.graphics.Color.Unspecified,
                    fontFamily = if (run.code) codeFont(run.text) else null,
                )
                if (run.link != null) {
                    withLink(LinkAnnotation.Url(run.link, TextLinkStyles(SpanStyle(color = link, textDecoration = TextDecoration.Underline)))) {
                        withStyle(style) { append(run.text) }
                    }
                } else withStyle(style) { append(run.text) }
            }
        }
    }
}
