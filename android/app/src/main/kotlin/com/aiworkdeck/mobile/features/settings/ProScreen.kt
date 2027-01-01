package com.aiworkdeck.mobile.features.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.aiworkdeck.contract.ContractBrand
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.FullScreenLayer
import com.aiworkdeck.mobile.design.GroupedSection
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.LoadingLine
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.design.withBrand
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.EnvelopeKind
import com.aiworkdeck.mobile.services.ProQuote
import com.aiworkdeck.mobile.services.RechargeResult
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.WxPayOutcome
import com.aiworkdeck.mobile.services.WxPayRecharge
import com.aiworkdeck.mobile.services.WxPayResults
import com.aiworkdeck.mobile.services.awaitWxPayResult
import com.aiworkdeck.mobile.services.proRechargeApi
import com.aiworkdeck.mobile.services.userFacingMessage
import com.aiworkdeck.mobile.services.wxPayLauncher
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch

/** Pro is sold only on the mainland site, always in RMB. */
private const val PRO_CURRENCY = "CNY"

/** Both prices in one line while reduced payments are left; null when there is nothing (or no price) to name. */
internal fun proIntroLine(q: ProQuote): String? {
    if (!q.introEligible || q.introRemainingMonths <= 0 || q.standardAmountCents <= 0) return null
    return tr("subscription.wxpay.intro", mapOf(
        "days" to q.days,
        "months" to q.introRemainingMonths,
        "price" to formatMoney(q.amountCents, PRO_CURRENCY),
        "standard" to formatMoney(q.standardAmountCents, PRO_CURRENCY),
    ))
}

/** Same pause as the top-up sheet before closing on success. */
private const val PRO_CLOSE_DELAY_MS = 900L

/** Why the quote says Pro can't be bought here. Unknown reasons read as "not open". */
internal fun proUnavailableKey(reason: String?): String = when (reason) {
    "appstore_subscription_active" -> "subscription.wxpay.appleActive"
    "not_connected" -> "recharge.openHint"
    else -> "subscription.store.closed"
}

/** The one line shown after a Pro purchase or a resume check. */
internal fun proHint(result: RechargeResult): String = when (result) {
    RechargeResult.Paid -> tr("subscription.wxpay.paid")
    RechargeResult.PreviousPaid -> tr("recharge.wxpay.previousArrived")
    RechargeResult.Pending -> tr("recharge.pendingLong")
    RechargeResult.Cancelled -> tr("recharge.cancelled")
    RechargeResult.NotInstalled -> tr("recharge.wxpay.notInstalled")
    RechargeResult.NothingPending -> tr("recharge.wxpay.resumeNone")
    RechargeResult.ChannelUnavailable -> tr("subscription.store.closed")
    is RechargeResult.Failed -> result.message ?: tr("recharge.failed")
}

/** Name of the plan as a title or on a button. */
internal fun planTitle(): String = if (ContractBrand.ownPlanName) withBrand("[[plan]]", L10n.locale) else tr("subscription.wxpay.title")

/**
 * Personal Pro with WeChat APP pay (POLISH M3), mainland edition only. The server quotes SKU and price; each
 * payment buys 30 days and never renews. Payment, idempotency and confirmation are [WxPayRecharge] as for top-up,
 * with its own pending-order slot (Prefs.pendingPro).
 *
 * [onClose] gets whether a payment was confirmed, so the caller reloads status.
 */
@Composable
fun ProScreen(onClose: (paid: Boolean) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var quote by remember { mutableStateOf<ProQuote?>(null) }
    var quoteError by remember { mutableStateOf<String?>(null) }
    var buying by remember { mutableStateOf(false) }
    var restoring by remember { mutableStateOf(false) }
    val busy = buying || restoring
    var hint by remember { mutableStateOf("") }
    var paid by remember { mutableStateOf(false) }

    // Fired on return from WeChat, so a missing SDK callback doesn't spin forever (see awaitWxPayResult)
    val resumed = remember { MutableSharedFlow<Unit>(extraBufferCapacity = 1) }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) resumed.tryEmit(Unit) }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    val backend = remember { ServiceLocator.backend }
    val accountScope = remember { backend.personalAccountScope().orEmpty() }
    // Status checks don't depend on the SKU, so resume works before (or without) a quote.
    fun flow(skuId: String) = WxPayRecharge(
        api = proRechargeApi(backend, skuId),
        store = ServiceLocator.prefs.pendingPro,
        scope = accountScope,
        pay = pay@{ params ->
            val launcher = wxPayLauncher(context) ?: return@pay WxPayOutcome.FAILED
            if (!launcher.installed()) return@pay WxPayOutcome.NOT_INSTALLED
            WxPayResults.reset()
            if (!launcher.send(params)) return@pay WxPayOutcome.FAILED
            awaitWxPayResult(WxPayResults.results, resumed)
        },
    )

    suspend fun loadQuote() {
        if (com.aiworkdeck.mobile.ScreenshotMode.demo) { quote = com.aiworkdeck.mobile.ScreenshotMode.demoProQuote; return }
        try { quote = backend.billingProQuote(); quoteError = null }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { quoteError = userFacingMessage(e, tr("recharge.failed")) }
    }

    fun settle(result: RechargeResult) {
        hint = proHint(result)
        if (result == RechargeResult.ChannelUnavailable) quote = ProQuote(available = false, reason = "disabled")
        if (result == RechargeResult.Paid || result == RechargeResult.PreviousPaid) {
            paid = true
            scope.launch { delay(PRO_CLOSE_DELAY_MS); onClose(true) }
        }
    }

    fun run(isRestore: Boolean = false, block: suspend () -> RechargeResult) {
        if (busy) return
        if (isRestore) restoring = true else buying = true
        hint = tr("recharge.paying")
        scope.launch {
            try { settle(block()) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                // Server messages are already user-facing (LangText); branch on kind only.
                hint = userFacingMessage(e, tr("recharge.failed"))
                // Price changed or Apple Pro became active: re-quote so the sheet shows what is true now
                if (e is ApiError && e.kind == EnvelopeKind.REJECTED) loadQuote()
            }
            finally { buying = false; restoring = false }
        }
    }

    LaunchedEffect(Unit) {
        loadQuote()
        // Quietly check a payment that was never confirmed (killed / offline); only speak if it arrived
        try {
            if (flow("").resume(quick = true) == RechargeResult.Paid) settle(RechargeResult.PreviousPaid)
        } catch (e: CancellationException) { throw e } catch (_: Exception) { }
    }

    // Spec 5: a grouped page; the plan as one card (price, then the store-required terms unchanged), the one primary
    // button pinned at the bottom with the result line above it; resuming a payment is a text button under the card.
    FullScreenLayer(onDismiss = { onClose(paid) }, dismissible = !busy) { close ->
        Column(Modifier.fillMaxSize().background(Tk.L.groupedPage).safeDrawingPadding()) {
            SheetTopBar(planTitle(), onClose = { if (!busy) close() }, modifier = Modifier.readableWidth())
            val q = quote
            val shownQuoteError = maintained(quoteError) { loadQuote() }
            val skuId = q?.skuId
            val buyable = q != null && q.available && !skuId.isNullOrBlank() && q.amountCents > 0
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s4)) {
                when {
                    q == null && shownQuoteError != null -> StatusLine(shownQuoteError, error = true, actions = listOf(tr("project.retry") to { scope.launch { loadQuote() } }),
                        modifier = Modifier.padding(top = Tk.Sp.s4, start = Tk.Sp.s4))
                    q == null -> LoadingLine(Modifier.padding(top = Tk.Sp.s6))
                    !buyable -> GroupedSection { row {
                        Text(tr(proUnavailableKey(q.reason)), style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.padding(Tk.Sp.s4))
                    } }
                    else -> GroupedSection { row {
                        Column(Modifier.fillMaxWidth().padding(Tk.Sp.s4), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                            Text(
                                // One payment, one period (no monthly plan here); the days come from the quote.
                                tr("subscription.wxpay.priceDays", mapOf("price" to formatMoney(q.amountCents, PRO_CURRENCY), "days" to q.days)),
                                style = Fonts.tabular(Fonts.title()), color = Tk.L.fg,
                            )
                            proIntroLine(q)?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
                            Text(tr("subscription.wxpay.term", mapOf("days" to q.days)), style = Fonts.body(), color = Tk.L.fgMuted)
                        }
                    } }
                }
                TextLinkButton(tr("recharge.wxpay.resume"), onClick = { run(isRestore = true) { flow("").resume(quick = false) } }, enabled = !busy,
                    modifier = Modifier.padding(top = Tk.Sp.s3, start = Tk.Sp.s2))
                if (restoring) LoadingLine(Modifier.padding(top = Tk.Sp.s2, start = Tk.Sp.s4, end = Tk.Sp.s4))
            }
            Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                maintained(hint)?.takeIf { it.isNotEmpty() }?.let { StatusLine(it, modifier = Modifier.padding(horizontal = Tk.Sp.s2)) }
                if (buyable) PrimaryButton(
                    tr("subscription.wxpay.pay", mapOf("price" to formatMoney(q!!.amountCents, PRO_CURRENCY))),
                    onClick = { run { flow(skuId!!).purchase(q.amountCents) } }, enabled = !paid && !restoring, busy = buying,
                )
            }
        }
    }
}
