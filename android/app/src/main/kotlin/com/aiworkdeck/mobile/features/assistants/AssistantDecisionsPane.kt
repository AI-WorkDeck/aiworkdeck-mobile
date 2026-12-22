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
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.features.settings.formatDateTime
import com.aiworkdeck.mobile.services.InboxEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import java.util.Locale

/** The reports waiting for a decision. While the computer is away the last ones are greyed out and do not open. */
@Composable
internal fun DecisionsPane(decisions: AssistantDecisions, scope: CoroutineScope) {
    val pane = decisions.pane
    val entries = decisions.entries
    RefreshableList(loading = pane.loading && pane.data == null, onRefresh = { decisions.refresh() }, modifier = Modifier.testTag("assistants.decisions")) {
        notices(pane.away, pane.failed, pane.loading) { scope.launch { decisions.refresh() } }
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
        Row(horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            Text(e.projectName.orEmpty(), style = Fonts.body(), color = quiet, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            costLine(e.cost)?.let { Text(it.text(), style = Fonts.tabular(Fonts.body()), color = quiet, maxLines = 1) }
        }
        statusKey(e)?.let { Text(tr(it), style = Fonts.small(), color = if (dimmed || e.decision != "PENDING") quiet else Tk.L.danger) }
    }
}

/** One report: what was done, what is asked, and the two answers at the bottom. */
@Composable
internal fun EntryDetail(decisions: AssistantDecisions, entry: InboxEntry, scope: CoroutineScope) {
    var confirming by remember(entry.id) { mutableStateOf(false) }
    val haptics = LocalHapticFeedback.current
    fun act(action: EntryAction) { haptics.performHapticFeedback(HapticFeedbackType.Confirm); scope.launch { decisions.decide(entry, action) } }
    LightStatusBar()
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding().testTag("assistants.detail")) {
        SheetTopBar(tr("assistants.tab.decisions"), onClose = null,
            leading = { RoundIconButton(R.drawable.ic_back, tr("common.back"), { decisions.close() }, filled = false) })
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s4),
            verticalArrangement = Arrangement.spacedBy(Tk.Sp.s6)) {
            Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Text(entry.title, style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.semantics { heading() })
                entry.projectName?.takeIf { it.isNotBlank() }?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
            }
            if (entry.status == "FAILED") Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                Text(tr("assistants.entry.failed"), style = Fonts.small(), color = Tk.L.danger)
                entry.failure?.message?.takeIf { it.isNotBlank() }?.let { Text(it, style = Fonts.lead(), color = Tk.L.fg) }
            }
            Part("assistants.entry.did", entry.did)
            Part("assistants.entry.needs", entry.needs)
            Part("assistants.entry.remarks", entry.remarks)
            entry.outputFile?.name?.takeIf { it.isNotBlank() }?.let { name ->
                Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    Label("assistants.entry.draft")
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                        Icon(painterResource(R.drawable.ic_file_outline), contentDescription = null, tint = Tk.L.fgMuted, modifier = Modifier.size(20.dp))
                        Text(name, style = Fonts.lead(), color = Tk.L.fg)
                    }
                }
            }
            val cost = costLine(entry.cost)?.text()
            val finished = entry.finishedAt?.let { formatDateTime(it, Locale.forLanguageTag(L10n.locale)) }
            if (cost != null || finished != null) Row(horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s5)) {
                if (cost != null) Box(Modifier.weight(1f)) { Part("assistants.entry.cost", cost) }
                if (finished != null) Box(Modifier.weight(1f)) { Part("assistants.entry.finished", finished) }
            }
        }
        Hairline(color = Tk.L.rule)
        Column(Modifier.fillMaxWidth().readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2)) {
            decisions.pane.away?.let { StatusLine(tr(it), Modifier.padding(horizontal = Tk.Sp.s1)) }
            decisions.error?.let { StatusLine(tr(it), Modifier.padding(horizontal = Tk.Sp.s1).testTag("assistants.detail.error"), error = true) }
            if (opensOnDesktop(entry)) StatusLine(tr("assistants.entry.openOnDesktop"), Modifier.padding(horizontal = Tk.Sp.s1).testTag("assistants.openOnDesktop"))
            // Offline nothing can be decided; while one is on its way its outcome already shows.
            val ready = decisions.deciding == null && decisions.pane.away == null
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
    if (confirming) ConfirmDialog(tr("assistants.entry.accept"), tr("assistants.entry.acceptConfirm"), confirm = tr("assistants.entry.accept"),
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
