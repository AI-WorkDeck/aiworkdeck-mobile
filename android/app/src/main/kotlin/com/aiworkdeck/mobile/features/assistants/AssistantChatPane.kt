// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.features.personal.PersonalMessage
import com.aiworkdeck.mobile.services.ChatOption
import com.aiworkdeck.mobile.services.ChatQuestion
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** The conversation, its one status line and the composer. Read at once when it comes on screen, and followed only while it is there. */
@Composable
internal fun AssistantChatPane(area: AssistantArea, scope: CoroutineScope, active: Boolean) {
    val chat = area.chat
    val haptics = LocalHapticFeedback.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val down = maintenanceNow()
    val follows = active && down == null
    LaunchedEffect(chat, follows, lifecycle) {
        if (follows) lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { chat.refresh() }
    }
    LaunchedEffect(chat, chat.polling, follows, lifecycle) {
        if (follows) lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { chat.watch() }
    }
    fun send(text: String) { haptics.performHapticFeedback(HapticFeedbackType.ContextClick); scope.launch { chat.send(text) } }
    Column(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) {
            val label = tr("common.loading")
            if (!chat.loaded && chat.away == null && chat.failed == null && down == null) LoadingLine(Modifier.semantics { contentDescription = label })
        }
        Messages(area, Modifier.weight(1f), onRetry = { scope.launch { chat.retry() } }, onAnswer = { haptics.performHapticFeedback(HapticFeedbackType.ContextClick); scope.launch { chat.answer(it) } },
            onOpener = ::send)
        Column(Modifier.fillMaxWidth().readableWidth().padding(horizontal = Tk.Sp.s5)) {
            chat.away?.let { QuietLine(it, Modifier.testTag("assistants.chat.away")) }
            (down ?: failureSentence(chat.failed, down))?.let { StatusLine(it, error = down == null, actions = listOf(tr("project.retry") to { scope.launch { chat.refresh() } })) }
            chat.stopFailed?.takeIf { it != "maintenance.later" }?.let { StatusLine(tr(it), error = true) }
        }
        Composer(chat, onSend = { send(chat.draft) }, onStop = { scope.launch { chat.stop() } })
    }
}

@Composable
private fun Messages(area: AssistantArea, modifier: Modifier, onRetry: () -> Unit, onAnswer: (String) -> Unit, onOpener: (String) -> Unit) {
    val chat = area.chat
    val down = maintenanceNow()
    val list = rememberLazyListState()
    val openers = chat.showOpeners
    val rows = chat.rows
    // The first time a conversation is drawn it is already at its end; after that new lines arrive with motion.
    var placed by remember(chat) { mutableStateOf(false) }
    LaunchedEffect(rows.size, chat.outgoing?.requestId, chat.working, chat.lastFailure) {
        val last = (if (chat.earlier) 1 else 0) + rows.size + (if (chat.outgoing != null) 1 else 0) + (if (chat.working || chat.lastFailure != null) 1 else 0) - 1
        if (last < 0) return@LaunchedEffect
        if (placed) list.animateScrollToItem(last) else { list.scrollToItem(last); placed = true }
    }
    LazyColumn(modifier.fillMaxWidth().readableWidth().testTag("assistants.chat"), state = list,
        verticalArrangement = if (openers) Arrangement.Bottom else Arrangement.spacedBy(Tk.Sp.s5),
        contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, top = Tk.Sp.s4, bottom = if (openers) Tk.Sp.s3 else Tk.Sp.s4)) {
        if (openers) item(key = "openers") {
            Column(Modifier.fillMaxWidth().arrive()) {
                val second = area.matterName?.let { tr("assistants.chat.opener.newFiles", mapOf("name" to it)) } ?: tr("assistants.chat.opener.standing")
                for ((i, text) in listOf(tr("assistants.chat.opener.dates"), second).withIndex()) {
                    if (i > 0) Hairline(color = Tk.L.rule)
                    Text(text, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.sm))
                        .clickable(role = Role.Button) { onOpener(text) }.heightIn(min = RowMin).wrapContentHeight().padding(vertical = Tk.Sp.s3).testTag("assistants.opener.$i"))
                }
            }
        }
        if (chat.earlier) item(key = "earlier") {
            Text(tr("assistants.chat.earlier"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.fillMaxWidth().testTag("assistants.chat.earlier"))
        }
        items(rows, key = { it.id }) { row ->
            when (row) {
                is ChatRow.Message -> Box(Modifier.arrive(enabled = placed)) {
                    val m = row.message
                    if (m.role == "assistant") AssistantAnswer(m.text, note = if (m.truncated) tr("assistants.chat.truncated") else null, end = m.end)
                    else PersonalMessage(m.role, m.text)
                }
                is ChatRow.Question -> QuestionCard(row.question, row.chosen, chat.answering, failureSentence(chat.answerFailed, down), enabled = chat.away == null, onAnswer)
            }
        }
        chat.outgoing?.let { o ->
            item(key = o.requestId) {
                Box(Modifier.arrive()) {
                    PersonalMessage("user", o.text, failed = o.failed != null, failedReason = o.failed?.takeIf { it != AssistantChat.NOT_SENT }?.let { failureSentence(it, down) },
                        retryEnabled = chat.composer == AssistantChat.Composer.enabled, onRetry = onRetry)
                }
            }
        }
        failureLine(chat.lastFailure)?.let { f ->
            item(key = "failure") { Text(f.text ?: tr(f.key.orEmpty()), style = Fonts.body(), color = Tk.L.danger, modifier = Modifier.fillMaxWidth().arrive().testTag("assistants.chat.failure")) }
        }
        if (chat.working) item(key = "working") { WorkingLine(chat.activity ?: tr("assistants.chat.working")) }
    }
}

/**
 * The computer needs an answer before it goes on. Every option looks the same: which one is safe is the user's call.
 * Once answered the card stays, with one line for the options.
 */
@Composable
private fun QuestionCard(q: ChatQuestion, chosen: ChatOption?, answering: String?, failed: String?, enabled: Boolean, onAnswer: (String) -> Unit) {
    Column(Modifier.fillMaxWidth().arrive().border(1.dp, Tk.L.rule, RoundedCornerShape(Tk.R.lg))
        .animateContentSize(tween(if (reduceMotion()) 0 else Motion.baseMs, easing = Motion.easeOut)).padding(Tk.Sp.s4).testTag("assistants.question"),
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        Text(q.text, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.padding(bottom = Tk.Sp.s2).semantics { liveRegion = LiveRegionMode.Polite })
        if (chosen != null) Text(chosenText(chosen), style = Fonts.body(), color = Tk.L.fgMuted,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }.testTag("assistants.answered"))
        else for (o in q.options) SecondaryButton(o.label, { onAnswer(o.id) }, enabled = enabled && (answering == null || answering == o.id), busy = answering == o.id,
            modifier = Modifier.testTag("assistants.option.${o.id}"))
        if (chosen == null && failed != null) Text(failed, style = Fonts.small(), color = Tk.L.danger)
    }
}

/** What it is doing right now, where the answer will appear; the same pulsing dot as the cloud assistant's. */
@Composable
private fun WorkingLine(text: String) {
    val pulse = if (reduceMotion()) 1f else rememberInfiniteTransition(label = "working").animateFloat(1f, 0.35f,
        infiniteRepeatable(tween(900, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "dot").value
    Row(Modifier.fillMaxWidth().heightIn(min = Tk.touchMin).arrive().testTag("assistants.working"), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        Box(Modifier.size(8.dp).graphicsLayer { alpha = pulse }.clip(CircleShape).background(Tk.L.accentText))
        Text(text, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    }
}

/**
 * One field on `raised`, as the cloud assistant's. While it is answering the field is off and Stop takes the send
 * button's place; with the computer away it is off altogether.
 */
@Composable
private fun Composer(chat: AssistantChat, onSend: () -> Unit, onStop: () -> Unit) {
    val state = chat.composer
    val canSend = state == AssistantChat.Composer.enabled && chat.draft.isNotBlank()
    val hint = tr("assistants.chat.placeholder")
    Row(Modifier.fillMaxWidth().readableWidth().padding(Tk.Sp.s3).heightIn(min = 48.dp).clip(RoundedCornerShape(Tk.R.field)).background(Tk.L.raised),
        verticalAlignment = Alignment.Bottom) {
        BasicTextField(value = chat.draft, onValueChange = { chat.draft = it }, enabled = state == AssistantChat.Composer.enabled,
            textStyle = Fonts.lead().copy(color = if (state == AssistantChat.Composer.enabled) Tk.L.fg else Tk.L.fgFaint), cursorBrush = SolidColor(Tk.L.accentText), maxLines = 5,
            modifier = Modifier.weight(1f).padding(start = Tk.Sp.s4, top = 12.dp, bottom = 12.dp).semantics { contentDescription = hint }.testTag("assistants.input"),
            decorationBox = { inner ->
                Box { if (chat.draft.isEmpty()) Text(hint, style = Fonts.lead(), color = Tk.L.fgFaint, maxLines = 1, overflow = TextOverflow.Ellipsis); inner() }
            })
        if (state == AssistantChat.Composer.busy) TextLinkButton(tr("assistants.chat.stop"), onStop, enabled = chat.running && !chat.stopping,
            modifier = Modifier.padding(horizontal = Tk.Sp.s2).testTag("assistants.stop"))
        else {
            val label = tr("personal.send")
            Box(Modifier.size(48.dp).clip(CircleShape).clickable(enabled = canSend, role = Role.Button, onClickLabel = label, onClick = onSend)
                .semantics { contentDescription = label }.testTag("assistants.send"), contentAlignment = Alignment.Center) {
                val fill by animateColorAsState(if (canSend) Tk.L.accent else Tk.L.track, tween(Motion.fastMs), label = "send")
                Box(Modifier.size(32.dp).clip(CircleShape).background(fill), contentAlignment = Alignment.Center) {
                    Icon(painterResource(R.drawable.ic_arrow_upward), contentDescription = null, tint = if (canSend) Tk.L.onAccent else Tk.L.fgFaint, modifier = Modifier.size(20.dp))
                }
            }
        }
    }
}
