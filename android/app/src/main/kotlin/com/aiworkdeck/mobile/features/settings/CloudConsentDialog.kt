// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.BasicAlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.maintenanceOr
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.Maintenance
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

enum class CloudConsentQuestion { First, AfterNo, Agreed }

/**
 * The separate consent for AI in the cloud (dev-board#2650). Both answers look the same: the choice must be free.
 * [onAnswered] runs after the answer was saved; closing the dialog is no answer.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CloudConsentDialog(question: CloudConsentQuestion, onAnswered: (Boolean) -> Unit, onDismiss: () -> Unit) {
    val backend = ServiceLocator.backend
    val account = remember { backend.personalAccountScope() }
    val uriHandler = LocalUriHandler.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf<String?>(null) }
    fun save(agree: Boolean) {
        if (busy) return
        busy = true; failed = null
        scope.launch {
            try {
                backend.setCloudConsent(agree)
                if (account != backend.personalAccountScope()) { onDismiss(); return@launch }
                // A no switches the sorting off: Settings shows it, and switching it on again offers the consent again.
                if (!agree) ServiceLocator.prefs.setOrganizeCaptures(account, false)
                onAnswered(agree)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { failed = maintenanceOr(e, "cloudConsent.failed") } finally { busy = false }
        }
    }
    // As in ConfirmDialog: the dialog's window follows the phone's direction, its content the app's.
    val direction = LocalLayoutDirection.current
    WorkdeckTheme(dark = false) {
        BasicAlertDialog(onDismissRequest = { if (!busy) onDismiss() }) {
            CompositionLocalProvider(LocalLayoutDirection provides direction) {
                Surface(shape = RoundedCornerShape(Tk.R.lg), color = Tk.L.card, tonalElevation = 0.dp) {
                    Column(Modifier.padding(24.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text(tr(if (question == CloudConsentQuestion.Agreed) "cloudConsent.yes" else "cloudConsent.title"), style = Fonts.title(), color = Tk.L.fg)
                        if (question == CloudConsentQuestion.AfterNo) Text(tr("cloudConsent.needed"), style = Fonts.body(), color = Tk.L.fgMuted)
                        Text(tr("cloudConsent.message"), style = Fonts.body(), color = Tk.L.fgMuted)
                        TextLinkButton(tr("cloudConsent.view"), { uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR)) }, color = Tk.L.fgMuted,
                            modifier = Modifier.offset(x = -Tk.Sp.s2))   // in line with the text: the button has its own padding
                        if (question == CloudConsentQuestion.First) Text(tr("cloudConsent.once"), style = Fonts.small(), color = Tk.L.fgMuted)
                        maintained(failed)?.let { Text(it, style = Fonts.small(), color = if (Maintenance.shared.isLine(it)) Tk.L.fgMuted else Tk.L.danger) }
                        FlowRow(Modifier.align(Alignment.End), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (question == CloudConsentQuestion.Agreed) TextLinkButton(tr("common.close"), onDismiss, enabled = !busy, color = Tk.L.accentText)
                            TextLinkButton(tr(if (question == CloudConsentQuestion.Agreed) "cloudConsent.withdraw" else "cloudConsent.decline"),
                                { save(false) }, enabled = !busy, color = Tk.L.accentText, modifier = Modifier.testTag("cloudConsent.decline"))
                            if (question != CloudConsentQuestion.Agreed) TextLinkButton(tr("cloudConsent.agree"), { save(true) }, enabled = !busy,
                                color = Tk.L.accentText, modifier = Modifier.testTag("cloudConsent.agree"))
                        }
                    }
                }
            }
        }
    }
}

/** The account that was asked in this run of the app, or needs no question. */
private var settledFor: String? = null

/**
 * With sorting switched on, asks right after a capture is finished and before it is sorted: not when the app starts (it opens
 * on Capture) and not during a recording. [finished] grows with every finished capture; [free]: nothing is being recorded.
 */
@Composable
fun CloudConsentAfterCapture(finished: Int, active: Boolean, free: Boolean) {
    var ask by rememberSaveable { mutableStateOf(false) }
    val freeNow by rememberUpdatedState(active && free)
    LaunchedEffect(finished) {
        val account = ServiceLocator.backend.personalAccountScope()
        if (finished == 0 || account == null || settledFor == account || !ServiceLocator.prefs.organizeCaptures(account)) return@LaunchedEffect
        try {
            val state = ServiceLocator.backend.cloudConsent().state
            // The next recording may have started, or another screen may cover Capture: then after the next capture.
            if (account != ServiceLocator.backend.personalAccountScope() || state == "ask" && !freeNow) return@LaunchedEffect
            settledFor = account
            ask = state == "ask"
        } catch (e: CancellationException) { throw e } catch (_: Exception) { /* asked after the next capture */ }
    }
    if (ask && active && free) CloudConsentDialog(CloudConsentQuestion.First, onAnswered = { ask = false }, onDismiss = { ask = false })
}
