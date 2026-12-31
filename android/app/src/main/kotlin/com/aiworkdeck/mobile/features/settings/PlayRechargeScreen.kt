// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.settings

import com.aiworkdeck.mobile.design.readableWidth
import android.app.Activity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import com.aiworkdeck.mobile.design.Fonts
import androidx.activity.compose.BackHandler
import com.aiworkdeck.mobile.design.CheckRow
import com.aiworkdeck.mobile.design.GroupedSection
import com.aiworkdeck.mobile.design.LoadingLine
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.maintenanceOr
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.PlayPurchaseOutcome
import com.aiworkdeck.mobile.services.PlayTier
import com.aiworkdeck.mobile.services.ServiceLocator
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** Google Play 消耗型内购充值页（intl flavor，dev-board#665）。 */
@Composable
fun PlayRechargeScreen(onClose: () -> Unit) {
    val activity = LocalContext.current as? Activity
    val scope = rememberCoroutineScope()
    val coordinator = remember { ServiceLocator.playRecharge }
    val accountScope = remember { ServiceLocator.backend.personalAccountScope() }

    var tiers by remember { mutableStateOf<List<PlayTier>>(emptyList()) }
    var selected by remember { mutableStateOf<PlayTier?>(null) }
    var loading by remember { mutableStateOf(true) }
    var storeUnavailable by remember { mutableStateOf(false) }
    var buying by remember { mutableStateOf(false) }
    var restoring by remember { mutableStateOf(false) }
    val busy = buying || restoring
    var hint by remember { mutableStateOf("") }

    LaunchedEffect(Unit) {
        try {
            val loaded = if (com.aiworkdeck.mobile.ScreenshotMode.demo) com.aiworkdeck.mobile.ScreenshotMode.demoPlayTiers else coordinator.loadTiers()
            tiers = loaded
            selected = loaded.getOrNull(1) ?: loaded.firstOrNull()
            storeUnavailable = loaded.isEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            storeUnavailable = true
        } finally {
            loading = false
        }
    }

    fun purchase(tier: PlayTier) {
        if (busy || activity == null) return
        buying = true
        hint = tr("recharge.paying")
        scope.launch {
            try {
                hint = when (coordinator.purchase(activity, tier, accountScope)) {
                    is PlayPurchaseOutcome.Paid -> tr("recharge.success")
                    PlayPurchaseOutcome.Cancelled -> tr("recharge.cancelled")
                    PlayPurchaseOutcome.PendingLong -> tr("recharge.pendingLong")
                    PlayPurchaseOutcome.Failed -> tr("recharge.failed")
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: ApiError) {
                hint = maintenanceOr(e, playRechargeErrorKey(e.kind))
            } catch (e: Exception) {
                hint = maintenanceOr(e, "recharge.failed")
            } finally {
                buying = false
            }
        }
    }

    fun restore() {
        if (busy) return
        restoring = true
        hint = ""
        scope.launch {
            try {
                val landed = coordinator.replayUnconsumed(accountScope)
                hint = if (landed > 0) tr("recharge.success") else tr("recharge.ios.restoreNone")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                hint = maintenanceOr(e, "recharge.failed")
            } finally {
                restoring = false
            }
        }
    }

    // Spec 5: a grouped page; the store's prices as rows in one card with a check on the chosen one; the one primary
    // button pinned at the bottom with the result line above it; restore as a text button.
    LightStatusBar()
    BackHandler(enabled = busy) {}
    WorkdeckTheme(dark = false) {
        Column(Modifier.fillMaxSize().background(Tk.L.groupedPage).safeDrawingPadding()) {
            SheetTopBar(tr("recharge.title"), onClose = { if (!busy) onClose() }, modifier = Modifier.readableWidth())
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s4)) {
                when {
                    loading -> Column(Modifier.padding(top = Tk.Sp.s6)) {
                        Text(tr("recharge.pick"), style = Fonts.small(), color = Tk.L.fgFaint, modifier = Modifier.padding(start = Tk.Sp.s4, bottom = Tk.Sp.s2))
                        LoadingLine()
                    }
                    storeUnavailable || tiers.isEmpty() -> StatusLine(tr("recharge.play.storeUnavailable"), modifier = Modifier.padding(top = Tk.Sp.s4, start = Tk.Sp.s4))
                    else -> GroupedSection(label = tr("recharge.pick"), footnote = tr("recharge.desc")) {
                        for (tier in tiers) row {
                            CheckRow(tr("recharge.tier", mapOf("amount" to tier.formattedPrice)), selected = tier == selected, enabled = !busy,
                                onClick = { selected = tier })
                        }
                    }
                }
                TextLinkButton(tr("recharge.ios.restore"), onClick = ::restore, enabled = !busy, modifier = Modifier.padding(top = Tk.Sp.s3, start = Tk.Sp.s2))
                if (restoring) LoadingLine(Modifier.padding(top = Tk.Sp.s2, start = Tk.Sp.s4, end = Tk.Sp.s4))
            }
            Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                maintained(hint)?.takeIf { it.isNotEmpty() }?.let { StatusLine(it, modifier = Modifier.padding(horizontal = Tk.Sp.s2)) }
                selected?.takeIf { !storeUnavailable }?.let { tier ->
                    PrimaryButton(tr("recharge.entry"), onClick = { purchase(tier) }, enabled = activity != null && !restoring, busy = buying)
                }
            }
        }
    }
}
