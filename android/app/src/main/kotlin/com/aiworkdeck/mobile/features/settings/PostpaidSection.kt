// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.settings

import com.aiworkdeck.mobile.design.readableWidth
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.math.BigDecimal
import java.text.NumberFormat
import java.util.Currency
import androidx.compose.foundation.layout.size

private fun amount(cents: Long, currency: String): String = NumberFormat.getCurrencyInstance().apply { this.currency = Currency.getInstance(currency) }.format(BigDecimal.valueOf(cents, 2))

/** What the row in Settings and the page opened from elsewhere both show. */
private class PostpaidLoad {
    private val backend = ServiceLocator.backend.accountSnapshot()
    var state by mutableStateOf<PostpaidState?>(null); private set
    var busy by mutableStateOf(false); private set
    /** The sentence for a request that failed. */
    var failed by mutableStateOf<String?>(null); private set
    suspend fun load(accept: Boolean = false, resume: Boolean = false) {
        if (busy) return
        busy = true; failed = null
        try {
            // Asked first: uploads are only paused once the server is known to be there.
            if (resume) { backend.cloudBillingState(); com.aiworkdeck.mobile.services.CloudEpoch.invalidate(); ServiceLocator.queue.pauseCloudUploads() }
            state = if (com.aiworkdeck.mobile.ScreenshotMode.demo) com.aiworkdeck.mobile.ScreenshotMode.demoPostpaid
            else if (accept || (resume && state?.cloudAccess?.frozen == true)) backend.acceptPostpaid(requireNotNull(state).billing.policyVersion, resume) else backend.cloudBillingState()
            if (accept || resume) { backend.reconnectCloud() }
        }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { failed = maintenanceOr(e, "balance.unavailable") }
        finally { busy = false }
    }
}

/** 后付费详情单独打开（资料库与队列的「开通云存储」）。 */
@Composable
fun PostpaidPage(canRepay: Boolean, repay: () -> Unit, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val model = remember { PostpaidLoad() }
    LaunchedEffect(Unit) { model.load() }
    PostpaidDetail(state = model.state, busy = model.busy, failed = maintained(model.failed) { model.load() }, canRepay = canRepay, repay = repay, onClose = onClose,
        reload = { accept, resume -> scope.launch { model.load(accept, resume) } })
}

/**
 * 设置页里的一行：名称 + 一个词的状态，点进去才是授信、费率与条款。
 * 大多数人从没开通过后付费，不该在设置首屏读一整段扣费条款。镜像 iOS `PostpaidSection`。
 */
@Composable
fun PostpaidSection(canRepay: Boolean, repay: () -> Unit) {
    val scope = rememberCoroutineScope()
    val model = remember { PostpaidLoad() }
    val state = model.state
    var open by remember { mutableStateOf(com.aiworkdeck.mobile.ScreenshotMode.sheet == "postpaid") }
    LaunchedEffect(Unit) { model.load() }

    val failed = maintained(model.failed) { model.load() }
    val b = state?.billing
    val status: String? = when {
        failed != null -> "—"
        b == null -> null
        b.debtCents > 0 -> amount(b.debtCents, b.cashCurrency)
        !b.accepted -> tr("postpaid.status.off")
        state?.cloudAccess?.canUse == true -> tr("postpaid.status.on")
        else -> tr("postpaid.status.restricted")
    }
    val statusColor = if (b != null && (b.debtCents > 0 || (b.accepted && state?.cloudAccess?.canUse == false))) Tk.S.failedText else Tk.L.fgMuted
    ValueRow(tr("postpaid.title"), status, onClick = { open = true }, valueColor = statusColor)

    if (open) {
        val close = { open = false; scope.launch { model.load() }; Unit }
        PostpaidDetail(
            state = state, busy = model.busy, failed = failed, canRepay = canRepay,
            repay = { close(); repay() }, onClose = close,
            reload = { accept, resume -> scope.launch { model.load(accept, resume) } },
        )
    }
}

/**
 * 后付费详情 (spec 5): a grouped page. The figures as rows in one card (name left, value right), the rates under it,
 * the terms as the footnote; the one action (repay or accept) pinned at the bottom, resume as a secondary button.
 */
@Composable
private fun PostpaidDetail(
    state: PostpaidState?, busy: Boolean, failed: String?, canRepay: Boolean,
    repay: () -> Unit, onClose: () -> Unit, reload: (accept: Boolean, resume: Boolean) -> Unit,
) {
    var confirm by remember { mutableStateOf(false) }
    var confirmResume by remember { mutableStateOf(false) }
    FullScreenLayer(onDismiss = onClose) { close ->
        Column(Modifier.fillMaxSize().background(Tk.L.groupedPage).safeDrawingPadding()) {
            SheetTopBar(tr("postpaid.title"), onClose = close, modifier = Modifier.readableWidth())
            if (busy) LoadingLine(Modifier.readableWidth().padding(horizontal = Tk.Sp.s4))
            Column(
                Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth()
                    .padding(horizontal = Tk.Sp.s4).padding(bottom = Tk.Sp.s6),
            ) {
                if (failed != null) StatusLine(failed, error = true, actions = listOf(tr("project.retry") to { reload(false, false) }),
                    actionsEnabled = !busy, modifier = Modifier.padding(top = Tk.Sp.s4, start = Tk.Sp.s4))
                if (state != null) {
                    val b = state.billing
                    if (state.cloudAccess.cleanupState == "complete") StatusLine(tr("postpaid.cleared"), error = true, modifier = Modifier.padding(top = Tk.Sp.s4, start = Tk.Sp.s4))
                    else if (b.accepted && !state.cloudAccess.canUse) StatusLine(tr("postpaid.restricted"), error = true, modifier = Modifier.padding(top = Tk.Sp.s4, start = Tk.Sp.s4))
                    val locale = java.util.Locale.forLanguageTag(L10n.locale)
                    GroupedSection {
                        row { ValueRow(tr("postpaid.limit"), amount(b.creditLimitCents, b.cashCurrency)) }
                        row { ValueRow(tr("postpaid.available"), amount(b.availableCreditCents, b.cashCurrency)) }
                        row { ValueRow(tr("postpaid.debt"), amount(b.debtCents, b.cashCurrency), valueColor = if (b.debtCents > 0) Tk.L.danger else Tk.L.fgMuted) }
                        b.remindAt?.let { row { ValueRow(tr("postpaid.remind"), formatDateTime(it, locale)) } }
                        b.cleanupAt?.let { row { ValueRow(tr("postpaid.cleanup"), formatDateTime(it, locale)) } }
                    }
                    // Rates and the terms stay word for word: they are what the user agrees to.
                    Column(Modifier.padding(start = Tk.Sp.s4, end = Tk.Sp.s4, top = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                        Text(tr("postpaid.storageRate", mapOf("amount" to amount(b.storagePrice.cashCentsPerGiBMonth, b.storagePrice.cashCurrency))), style = Fonts.body(), color = Tk.L.fgMuted)
                        b.egressPrice?.let { Text(tr("postpaid.egressRate", mapOf("amount" to amount(it.cashCentsPerGiB, it.cashCurrency))), style = Fonts.body(), color = Tk.L.fgMuted) }
                        Text(tr("postpaid.notice"), style = Fonts.small(), color = Tk.L.fgFaint, modifier = Modifier.padding(top = Tk.Sp.s3))
                        if (!canRepay) Text(tr("postpaid.channelUnavailable"), style = Fonts.small(), color = Tk.L.fgFaint)
                    }
                }
            }
            if (state != null) {
                val b = state.billing
                val canResume = b.accepted && (state.cloudAccess.frozen != true || b.debtCents == 0L)
                val primary: Pair<String, () -> Unit>? = when {
                    canRepay && b.debtCents > 0 -> tr("postpaid.repay") to repay
                    canRepay && !b.accepted && b.acceptEnabled && b.egressPrice != null -> tr("postpaid.accept") to { confirm = true }
                    else -> null
                }
                if (primary != null || canResume) Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3),
                    verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                    primary?.let { (label, action) -> PrimaryButton(label, onClick = action, enabled = !busy) }
                    if (canResume) SecondaryButton(tr("postpaid.resume"), onClick = { confirmResume = true }, enabled = !busy)
                }
            }
        }
        if (confirm) ConfirmDialog(tr("postpaid.accept"), tr("postpaid.notice"), confirm = tr("postpaid.accept"),
            onConfirm = { confirm = false; reload(true, false) }, onDismiss = { confirm = false })
        if (confirmResume) ConfirmDialog(tr("postpaid.resume"), tr("postpaid.resumeNotice"), confirm = tr("postpaid.resume"),
            onConfirm = { confirmResume = false; reload(false, true) }, onDismiss = { confirmResume = false })
    }
}
