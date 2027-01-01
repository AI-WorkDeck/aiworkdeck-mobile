// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.AssistantSummary
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Name of the cloud assistant's row, the last one of the list. */
internal const val CLOUD_ASSISTANT_KEY = "assistants.personal"
private const val REFRESH_MS = 30_000L

/** Runs [work] now and every 30 seconds while the screen is visible and [on]; not in maintenance, and at once after it. */
@Composable
internal fun WhileVisible(key: Any, on: Boolean, work: suspend () -> Unit) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val latest by rememberUpdatedState(work)
    val up = maintenanceNow() == null
    LaunchedEffect(key, on && up, lifecycle) {
        if (on && up) lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { while (true) { latest(); delay(REFRESH_MS) } }
    }
}

/**
 * The Assistants tab: the assistants on the user's computer, then the cloud assistant, which never depends on the
 * computer. [covered]: something is on top, so the list does not refresh.
 */
@Composable
fun AssistantsScreen(home: AssistantsHome, covered: Boolean, account: AccountUser?, onSettings: () -> Unit, onCloud: () -> Unit) {
    WhileVisible(home, !covered) { home.refresh() }
    val down = maintenanceNow()
    LightStatusBar()
    // Under a pushed page a screen reader must not find the list.
    Column(Modifier.fillMaxSize().then(if (covered) Modifier.clearAndSetSemantics {} else Modifier).background(Tk.L.page).safeDrawingPadding()) {
        SheetTopBar(tr("assistants.title"), onClose = null, trailing = { AccountAvatarButton(account, onSettings) })
        RefreshableList(loading = !home.loaded && down == null, onRefresh = { home.refresh() }, modifier = Modifier.weight(1f).testTag("assistants.list")) {
            if (home.gone) item(key = "gone") { QuietLine("assistants.gone", Modifier.testTag("assistants.gone")) }
            notices(home.away, home.failed, down, home.loading) { home.scope.launch { home.refresh() } }
            itemsIndexed(home.assistants, key = { _, a -> a.id }) { i, a ->
                if (i > 0) Hairline(color = Tk.L.rule)
                AssistantRow(a, home.pendingOf(a), dimmed = home.dimmed) { home.show(a) }
            }
            item(key = "cloud") {
                if (home.assistants.isNotEmpty()) Hairline(color = Tk.L.rule)
                Row(rowModifier(onCloud).testTag("assistants.cloud"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                    Box(Modifier.size(AvatarSize).clip(CircleShape).background(Tk.L.raised), contentAlignment = Alignment.Center) {
                        Icon(painterResource(R.drawable.ic_tab_assistant), contentDescription = null, tint = Tk.L.fgMuted, modifier = Modifier.size(20.dp))
                    }
                    Text(tr(CLOUD_ASSISTANT_KEY), style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.weight(1f))
                }
            }
        }
    }
}

private val AvatarSize: Dp = 40.dp

@Composable
private fun rowModifier(onClick: () -> Unit) = Modifier.fillMaxWidth().heightIn(min = 64.dp).clip(RoundedCornerShape(Tk.R.sm))
    .clickable(role = Role.Button, onClick = onClick).padding(vertical = Tk.Sp.s3)

@Composable
private fun AssistantRow(a: AssistantSummary, pending: Int?, dimmed: Boolean, onClick: () -> Unit) {
    Row(rowModifier(onClick).testTag("assistants.row.${a.id}"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
        val (tone, glyph) = avatarOf(a)
        AssistantAvatar(tone, glyph, Modifier.alpha(if (dimmed) 0.5f else 1f))
        Text(a.name, style = Fonts.lead(), color = if (dimmed) Tk.L.fgFaint else Tk.L.fg, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (pending != null) PendingCount(pending)
    }
}

/** How many entries need the user: a number on screen, the whole sentence to a screen reader. */
@Composable
internal fun PendingCount(count: Int) {
    val label = tr("assistants.pendingCount", mapOf("count" to count))
    Text(count.toString(), style = Fonts.tabular(Fonts.lead(FontWeight.SemiBold)), color = Tk.L.accentText, maxLines = 1,
        modifier = Modifier.semantics { contentDescription = label })
}

@Composable
private fun AssistantAvatar(tone: String, glyph: String, modifier: Modifier = Modifier) {
    val (bg, fg) = Tk.avatarTone(tone)
    Box(modifier.size(AvatarSize).clip(CircleShape).background(bg), contentAlignment = Alignment.Center) {
        // A fraction of the circle, not of the reader's font scale. The name is right beside it, so it is not read out.
        val size = with(LocalDensity.current) { (AvatarSize * 0.42f).toSp() }
        Text(glyph, style = Fonts.lead(FontWeight.SemiBold).copy(fontSize = size, lineHeight = size), color = fg, maxLines = 1,
            modifier = Modifier.clearAndSetSemantics {})
    }
}

// MARK: - Shared by the area's lists

/** Pull to refresh over a flat list on the page; [loading] draws the thin line before the first answer. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RefreshableList(loading: Boolean, onRefresh: suspend () -> Unit, modifier: Modifier = Modifier, content: LazyListScope.() -> Unit) {
    val scope = rememberCoroutineScope()
    var pulling by remember { mutableStateOf(false) }
    fun refresh() { scope.launch { pulling = true; try { onRefresh() } finally { pulling = false } } }
    val refreshLabel = tr("common.refresh")
    val loadingLabel = tr("common.loading")
    Column(modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) {
            if (loading) LoadingLine(Modifier.semantics { contentDescription = loadingLabel })
        }
        PullToRefreshBox(isRefreshing = pulling, onRefresh = ::refresh, modifier = Modifier.weight(1f).fillMaxWidth()
            .semantics { customActions = listOf(CustomAccessibilityAction(refreshLabel) { refresh(); true }) }) {
            LazyColumn(Modifier.fillMaxSize().readableWidth(), contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, bottom = Tk.Sp.s6), content = content)
        }
    }
}

/** One quiet line above the list: the computer is away, or the list did not load (with Retry), or the server is in maintenance ([down]). */
internal fun LazyListScope.notices(away: String?, failed: String?, down: String?, loading: Boolean, onRetry: () -> Unit) {
    if (away != null) item(key = "away") { QuietLine(away, Modifier.testTag("assistants.away")) }
    (down ?: failureSentence(failed, down))?.let { text -> item(key = "failed") {
        StatusLine(text, Modifier.testTag("assistants.failed"), error = down == null, actionsEnabled = !loading, actions = listOf(tr("project.retry") to onRetry))
    } }
}

/** Why there is nothing newer, at reading size: it is all there is to say on the page. */
@Composable
internal fun QuietLine(key: String, modifier: Modifier = Modifier, color: Color = Tk.L.fgMuted) =
    Text(tr(key), style = Fonts.body(), color = color, modifier = modifier.fillMaxWidth().padding(vertical = Tk.Sp.s3))

@Composable
internal fun EmptyLine(key: String) = Text(tr(key), style = Fonts.lead(), color = Tk.L.fgMuted,
    modifier = Modifier.fillMaxWidth().padding(vertical = Tk.Sp.s10).arrive().testTag(key))
