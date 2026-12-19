// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.firm

import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.repeatOnLifecycle
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.firm.FirmInbox
import com.aiworkdeck.mobile.services.firm.FirmMatterSummary
import com.aiworkdeck.mobile.services.firm.FirmPortal
import com.aiworkdeck.mobile.services.firm.FirmTabs
import com.aiworkdeck.mobile.services.firm.FirmText
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Reviews tab: what needs the lawyer first, then waiting, in progress, and done (iOS FirmInboxView). Spec 5: the
 * quiet top bar of the other tabs (inline title, avatar), a flat list on `page` with small section labels, rows from
 * the kit's measures; loading is a line under the bar, errors an inline line with Retry.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FirmInboxScreen(portal: FirmPortal, onOpenSettings: () -> Unit, onOpenMatter: (FirmMatterSummary) -> Unit,
                    account: com.aiworkdeck.mobile.services.AccountUser? = null) {
    val scope = rememberCoroutineScope()
    val overview by portal.overview.collectAsState(initial = emptyList())
    var refreshing by remember { mutableStateOf(false) }
    // Polls while the tab is on screen; instant delivery needs a server push (see the spec).
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { while (true) { portal.refresh(); delay(30_000) } }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { portal.retry(); portal.refresh() } }
    val approved = overview.filter { it.second.access == com.aiworkdeck.mobile.services.firm.FirmAccess.approved }
    val matters = approved.flatMap { it.second.matters }
    val error = approved.firstNotNullOfOrNull { it.second.loadErrorKey }
    val headings = approved.associate { (l, s) -> l.portalID to s.headings }
    val names = approved.associate { (l, s) -> l.portalID to (s.me?.firm?.text?.takeIf { it.isNotEmpty() } ?: l.portalID) }
    LightStatusBar()
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        SheetTopBar(tr("firm.tab"), onClose = null, trailing = { AccountAvatarButton(account, onOpenSettings) })
        val placeholder = FirmInbox.placeholder(matters.isNotEmpty(), listed = approved.all { it.second.listed }, failed = error != null)
        Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) {
            if (placeholder == FirmInbox.Placeholder.loading) LoadingLine(Modifier.testTag("firm.inbox.loading"))
        }
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { refreshing = true; portal.refresh(); refreshing = false } }, modifier = Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize().testTag("firm.inbox"), contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, bottom = Tk.Sp.s4)) {
                // Errors say what happened, when the list was last good, and offer Retry (desktop AwdInlineError pattern).
                error?.let { key -> item(key = "error") {
                    Column(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2).testTag("firm.inbox.error")) {
                        StatusLine(tr(key), error = true, actionsEnabled = !refreshing, actions = listOf(tr("project.retry") to {
                            scope.launch { refreshing = true; portal.retry(); portal.refresh(); refreshing = false }
                        }), modifier = Modifier.testTag("firm.inbox.retry"))
                        approved.mapNotNull { it.second.refreshedAt }.minOrNull()?.let { at ->
                            val (k, n) = FirmTabs.agoKey(java.time.Instant.ofEpochMilli(at))
                            Text(tr("firm.inbox.updated", mapOf("t" to tr(k, mapOf("n" to n)))), style = Fonts.small(), color = Tk.L.fgMuted)
                        }
                    }
                } }
                if (placeholder == FirmInbox.Placeholder.empty) item(key = "empty") {
                    Text(tr("firm.inbox.empty"), style = Fonts.lead(), color = Tk.L.fgMuted,
                        modifier = Modifier.fillMaxWidth().padding(vertical = Tk.Sp.s10).arrive().testTag("firm.inbox.empty"))
                }
                for ((group, items) in FirmInbox.grouped(matters)) {
                    item(key = "h-" + group.name) {
                        Text(tr(FirmInbox.titleKey(group)), style = Fonts.small(), color = Tk.L.fgMuted,
                            modifier = Modifier.padding(top = Tk.Sp.s6, bottom = Tk.Sp.s1).semantics { heading() })
                    }
                    itemsIndexed(items, key = { _, m -> m.uid }) { i, m ->
                        if (i > 0) Hairline(color = Tk.L.rule)
                        MatterRow(m, if (approved.size > 1) names[m.linkID] else null, headings[m.linkID]?.get(m.id)) { onOpenMatter(m) }
                    }
                }
            }
        }
    }
}

@Composable
private fun MatterRow(matter: FirmMatterSummary, firm: String?, heading: String?, onClick: () -> Unit) {
    Column(
        // Flat row on the page, divided by a hairline: no card. The ripple runs to the screen edges' margin.
        Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = Tk.Sp.s3).testTag("firm.row." + matter.id),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        firm?.let { Text(it, style = Fonts.small(), color = Tk.L.fgMuted, maxLines = 1) }
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            Text(FirmText.title(matter.client, matter.company, matter.template?.text ?: heading), style = Fonts.lead(), color = Tk.L.fg,
                maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            FirmText.instant(matter.updatedAt)?.let { FirmTabs.agoKey(it) }?.let { (key, n) ->
                Text(tr(key, mapOf("n" to n)), style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted, maxLines = 1, modifier = Modifier.padding(top = 1.dp))
            }
        }
        matter.template?.text?.takeIf { it.isNotEmpty() }?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        val reason = FirmInbox.reason(matter)
        val count = matter.forLawyerCount?.takeIf { it > 0 }
        if (reason != null || count != null) Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s4), verticalAlignment = Alignment.CenterVertically) {
            // Status is a dot plus words; the colour is never the only signal. On dark the on-dark inks (as the iPhone does).
            val night = LocalOnDark.current
            reason?.let { Tag(tr(FirmInbox.reasonKey(it)), if (it == "call_requested") Tk.L.danger else if (night) Tk.S.waitingOnDark else Tk.S.waiting) }
            count?.let { Tag(tr("firm.forLawyerCount", mapOf("count" to it)), Tk.L.accentText) }
        }
    }
}

@Composable
private fun Tag(text: String, color: Color) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1 + 2.dp)) {
        Box(Modifier.size(6.dp).clip(CircleShape).background(color))
        Text(text, style = Fonts.small(), color = color, maxLines = 1)
    }
}
