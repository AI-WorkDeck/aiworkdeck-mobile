// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.InboxEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** The reports waiting for a decision. While the computer is away the last ones are greyed out and do not open. */
@Composable
internal fun DecisionsPane(decisions: AssistantDecisions, scope: CoroutineScope) {
    val pane = decisions.pane
    val entries = decisions.entries
    val down = maintenanceNow()
    RefreshableList(loading = pane.loading && pane.data == null, onRefresh = { decisions.refresh() }, modifier = Modifier.testTag("assistants.decisions")) {
        notices(pane.away, pane.failed, down, pane.loading) { scope.launch { decisions.refresh() } }
        if (pane.data != null && entries.isEmpty() && pane.away == null) item(key = "empty") { EmptyLine("assistants.decisions.empty") }
        itemsIndexed(entries, key = { _, e -> e.id }) { i, e ->
            Column(Modifier.animateItem()) {
                if (i > 0) Hairline(color = Tk.L.rule)
                EntryRow(e, pane.dimmed) { scope.launch { decisions.open(e) } }
            }
        }
    }
}

@Composable
private fun EntryRow(e: InboxEntry, dimmed: Boolean, onClick: () -> Unit) {
    val quiet = if (dimmed) Tk.L.fgFaint else Tk.L.fgMuted
    Column(Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = !dimmed, role = Role.Button, onClick = onClick)
        .padding(vertical = Tk.Sp.s3).testTag("assistants.entry.${e.id}"), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(e.title, style = Fonts.lead(), color = if (dimmed || e.decision != "PENDING") quiet else Tk.L.fg, maxLines = 3, overflow = TextOverflow.Ellipsis)
        val project = e.projectName?.takeIf { it.isNotBlank() }; val cost = costLine(e.cost)?.text()
        if (project != null || cost != null) Row(horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            if (project != null) Text(project, style = Fonts.body(), color = quiet, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).alignByBaseline())
            if (cost != null) Text(cost, style = Fonts.tabular(Fonts.body()), color = quiet, maxLines = 1, modifier = Modifier.alignByBaseline())
        }
        statusKey(e)?.let { Text(tr(it), style = Fonts.small(), color = if (dimmed || e.decision != "PENDING") quiet else Tk.L.danger) }
    }
}

/** One report of the assistant called [name]: what was done, what is asked, and the two answers at the bottom. */
@Composable
internal fun EntryDetail(name: String, decisions: AssistantDecisions, entry: InboxEntry, scope: CoroutineScope) {
    var confirming by remember(entry.id) { mutableStateOf(false) }
    val down = maintenanceNow()
    val haptics = LocalHapticFeedback.current
    fun act(action: EntryAction) { haptics.performHapticFeedback(HapticFeedbackType.Confirm); scope.launch { decisions.decide(entry, action) } }
    LightStatusBar()
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding().testTag("assistants.detail")) {
        SheetTopBar(if (entry.decision == "PENDING") tr("assistants.tab.decisions") else name, onClose = null,
            leading = { RoundIconButton(R.drawable.ic_back, tr("common.back"), { decisions.close() }, filled = false) })
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s4),
            verticalArrangement = Arrangement.spacedBy(Tk.Sp.s6)) {
            Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Text(headingOf(entry), style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.semantics { heading() })
                entry.projectName?.takeIf { it.isNotBlank() }?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
            }
            if (entry.status == "FAILED") Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Text(tr("assistants.entry.failed"), style = Fonts.small(), color = Tk.L.danger)
                failureText(entry)?.let { Text(it, style = Fonts.lead(), color = Tk.L.fg) }
            }
            Part("assistants.entry.did", entry.did)
            Part("assistants.entry.needs", entry.needs)
            Part("assistants.entry.remarks", entry.remarks)
            entry.outputFile?.name?.takeIf { it.isNotBlank() }?.let { file ->
                Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    Label("assistants.entry.draft")
                    Text(file, style = Fonts.answer(), color = Tk.L.fg)
                    Text(tr("assistants.entry.draftOnDesktop"), style = Fonts.body(), color = Tk.L.fgMuted)
                }
            }
            Part("assistants.entry.cost", costLine(entry.cost)?.text())
            Part("assistants.entry.finished", finishedText(entry.finishedAt))
        }
        Hairline(color = Tk.L.rule)
        Column(Modifier.fillMaxWidth().readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2)) {
            decisions.pane.away?.let { QuietLine(it, Modifier.padding(horizontal = Tk.Sp.s1)) }
            failureSentence(decisions.errors[entry.id], down)?.let { StatusLine(it, Modifier.padding(horizontal = Tk.Sp.s1).testTag("assistants.detail.error"), error = true) }
            if (opensOnDesktop(entry)) QuietLine("assistants.entry.openOnDesktop", Modifier.padding(horizontal = Tk.Sp.s1).testTag("assistants.openOnDesktop"), color = Tk.L.fg)
            // Offline nothing can be decided; while this one is on its way its outcome already shows.
            val ready = entry.id !in decisions.deciding && decisions.pane.away == null
            Crossfade(entry.decision, animationSpec = tween(Motion.baseMs), label = "decision") { decision ->
                val shown = entry.copy(decision = decision)
                val actions = actionsOf(shown)
                if (decision == "PENDING") Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2), verticalAlignment = Alignment.CenterVertically) {
                    SecondaryButton(tr("assistants.entry.ignore"), { act(EntryAction.ignore) }, enabled = ready, modifier = Modifier.weight(1f).testTag("assistants.ignore"))
                    if (EntryAction.accept in actions || opensOnDesktop(shown))
                        PrimaryButton(tr("assistants.entry.accept"), { confirming = true }, enabled = ready && EntryAction.accept in actions, modifier = Modifier.weight(1f).testTag("assistants.accept"))
                } else Row(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = Tk.Sp.s1), verticalAlignment = Alignment.CenterVertically) {
                    Text(statusKey(shown)?.let { tr(it) }.orEmpty(), style = Fonts.lead(), color = Tk.L.fgMuted, modifier = Modifier.weight(1f))
                    if (EntryAction.undo in actions) TextLinkButton(tr("assistants.entry.undo"), { act(EntryAction.undo) }, enabled = ready, modifier = Modifier.testTag("assistants.undo"))
                }
            }
        }
    }
    val draft = entry.outputFile != null
    if (confirming) ConfirmDialog(tr(if (draft) "assistants.entry.acceptDraft" else "assistants.entry.markDone"),
        tr(if (draft) "assistants.entry.acceptDraftNote" else "assistants.entry.markDoneNote"), confirm = tr("assistants.entry.accept"),
        onConfirm = { confirming = false; act(EntryAction.accept) }, onDismiss = { confirming = false })
}

@Composable
private fun Label(key: String) = Text(tr(key), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.semantics { heading() })

/** A small heading and its text; nothing at all when there is no text. */
@Composable
private fun Part(key: String, text: String?) {
    if (text.isNullOrBlank()) return
    Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) { Label(key); Text(text, style = Fonts.answer(), color = Tk.L.fg) }
}
