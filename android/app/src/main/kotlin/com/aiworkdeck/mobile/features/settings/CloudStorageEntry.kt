// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.settings

import androidx.compose.runtime.*
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CancellationException

/** The page where this account can turn on cloud storage now; null while asking, when it cannot, or when the answer is not known. */
@Composable
fun rememberCloudOpening(active: Boolean, reload: Int = 0): CloudOpening? {
    var opening by remember { mutableStateOf<CloudOpening?>(null) }
    LaunchedEffect(active, reload) {
        opening = null
        if (!active || ScreenshotMode.enabled || ScreenshotMode.demo) return@LaunchedEffect
        val region = ServiceLocator.prefs.accountRegion
        if (!region.showsPostpaid(BuildConfig.FLAVOR) && !showsWxpayPro(BuildConfig.FLAVOR, region)) return@LaunchedEffect
        opening = try {
            val backend = ServiceLocator.backend.accountSnapshot()
            val consent = backend.backupConsent()
            if (consent.canWriteCloud) null
            else cloudOpening(consent, backend.billingEntry(), BuildConfig.FLAVOR, region,
                proSold = showsWxpayPro(BuildConfig.FLAVOR, region) && backend.billingProQuote().available)
        } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    }
    return opening
}

/** The existing page for [opening]. */
@Composable
fun CloudOpeningPage(opening: CloudOpening, onClose: () -> Unit) = when (opening) {
    CloudOpening.postpaid -> PostpaidPage(canRepay = true, repay = onClose, onClose = onClose)
    CloudOpening.pro -> ProScreen(onClose = { onClose() })
}
