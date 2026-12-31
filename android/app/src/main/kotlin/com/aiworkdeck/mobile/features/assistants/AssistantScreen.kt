// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.AssignmentItem
import com.aiworkdeck.mobile.services.AssignmentsData
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/**
 * One assistant, pushed over the list: its name, three tabs, and the report opened from the last one. [scope] outlives
 * the page, so a message or a decision already on its way is finished after leaving. [active]: nothing is on top.
 */
@Composable
fun AssistantScreen(area: AssistantArea, scope: CoroutineScope, active: Boolean, onClose: () -> Unit) {
    var first by remember(area) { mutableStateOf(true) }
    WhileVisible(area, active) {
        coroutineScope {
            launch { area.decisions.refresh() }
            if (first || area.tab == AssistantTab.tasks) launch { area.tasks.refresh() }
            first = false
        }
    }
    val decisions = area.decisions
    BackHandler(enabled = active) { if (decisions.opened != null) decisions.close() else onClose() }
    LightStatusBar()
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().then(if (decisions.opened != null) Modifier.clearAndSetSemantics {} else Modifier).background(Tk.L.page).safeDrawingPadding()) {
            SheetTopBar(area.name, onClose = null,
                leading = { RoundIconButton(R.drawable.ic_back, tr("common.back"), onClose, filled = false) },
                trailing = {
                    if (area.tab == AssistantTab.chat && area.chat.canStartNew)
                        RoundIconButton(R.drawable.ic_add, tr("personal.newChat"), { area.chat.startNew() }, filled = false, modifier = Modifier.testTag("assistants.newChat"))
                })
            // A phone on its side with the keyboard up has room for the field and a line of text, not for the tabs as well.
            val typingLow = LocalConfiguration.current.screenHeightDp < 480 && WindowInsets.ime.getBottom(LocalDensity.current) > 0
            if (!typingLow) Tabs(area.tab, decisions.pending) { area.tab = it }
            Crossfade(area.tab, Modifier.weight(1f), animationSpec = tween(Motion.fastMs), label = "tab") { tab ->
                when (tab) {
                    AssistantTab.chat -> AssistantChatPane(area, scope, active)
                    AssistantTab.tasks -> TasksPane(area.tasks, scope)
                    AssistantTab.decisions -> DecisionsPane(decisions, scope)
                }
            }
        }
        var shown by remember(area) { mutableStateOf(decisions.opened) }
        decisions.opened?.let { shown = it }
        OverlayHost(decisions.opened != null, push = true) { shown?.let { EntryDetail(area.name, decisions, it, scope) } }
    }
}

/** Three words with a line under the chosen one; the row scrolls when a language needs more room. */
@Composable
private fun Tabs(selected: AssistantTab, pending: Int?, onSelect: (AssistantTab) -> Unit) {
    Column {
        Row(Modifier.fillMaxWidth().readableWidth().horizontalScroll(rememberScrollState()).selectableGroup().padding(horizontal = Tk.Sp.s2)) {
            for (tab in AssistantTab.entries) {
                val on = tab == selected
                val count = pending.takeIf { tab == AssistantTab.decisions }
                val label = if (count == null) tr(tab.key) else tr("assistants.pendingCount", mapOf("count" to count))
                Column(Modifier.width(IntrinsicSize.Max).selectable(selected = on, role = Role.Tab, onClick = { onSelect(tab) }).padding(horizontal = Tk.Sp.s3)
                    .testTag(tab.key)) {
                    Row(Modifier.height(46.dp).clearAndSetSemantics { contentDescription = label }, verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1 + 2.dp)) {
                        Text(tr(tab.key), style = Fonts.body().copy(fontWeight = FontWeight.Medium), color = if (on) Tk.L.fg else Tk.L.fgMuted, maxLines = 1, softWrap = false)
                        if (count != null) Text(count.toString(), style = Fonts.tabular(Fonts.body()).copy(fontWeight = FontWeight.SemiBold), color = Tk.L.accentText, maxLines = 1)
                    }
                    Box(Modifier.fillMaxWidth().height(2.dp).background(if (on) Tk.L.accentText else androidx.compose.ui.graphics.Color.Transparent))
                }
            }
        }
        Hairline(color = Tk.L.rule)
    }
}

/** Standing instructions, read only: in progress, waiting, completed. */
@Composable
private fun TasksPane(tasks: Pane<AssignmentsData>, scope: CoroutineScope) {
    val down = maintenanceNow()
    LaunchedEffect(tasks, down == null) { if (down == null) tasks.refresh() }
    val items = tasks.data?.assignments
    RefreshableList(loading = tasks.loading && items == null, onRefresh = { tasks.refresh() }, modifier = Modifier.testTag("assistants.tasks")) {
        notices(tasks.away, tasks.failed, down, tasks.loading) { scope.launch { tasks.refresh() } }
        if (items != null && items.isEmpty() && tasks.away == null) item(key = "empty") { EmptyLine("assistants.tasks.empty") }
        for (group in TaskGroup.entries) {
            val rows = items.orEmpty().filter { groupOf(it) == group }
            if (rows.isEmpty()) continue
            item(key = group.name) {
                Text(tr(group.key), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s5, bottom = Tk.Sp.s1).semantics { heading() })
            }
            itemsIndexed(rows, key = { _, a -> a.id }) { i, a ->
                if (i > 0) Hairline(color = Tk.L.rule)
                TaskRow(a, tasks.dimmed)
            }
        }
    }
}

@Composable
private fun TaskRow(a: AssignmentItem, dimmed: Boolean) {
    val quiet = if (dimmed) Tk.L.fgFaint else Tk.L.fgMuted
    Column(Modifier.fillMaxWidth().heightIn(min = RowMin).semantics(mergeDescendants = true) {}.padding(vertical = Tk.Sp.s3).testTag("assistants.task.${a.id}"),
        verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(a.title, style = Fonts.lead(), color = if (dimmed) Tk.L.fgFaint else Tk.L.fg)
        listOfNotNull(a.projectName?.takeIf { it.isNotBlank() }, triggerText(a)).takeIf { it.isNotEmpty() }
            ?.joinToString(" · ")?.let { Text(it, style = Fonts.body(), color = quiet,
                modifier = Modifier.clearAndSetSemantics { text = AnnotatedString(it.replace("\u2060", "")) }) }
        thirdLine(a)?.let { Text(it.text(), style = Fonts.tabular(Fonts.small()), color = if (problemKey(a) == null || dimmed) quiet else Tk.L.warning) }
    }
}
