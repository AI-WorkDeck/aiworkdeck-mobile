// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.design

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import com.aiworkdeck.mobile.services.Maintenance
import com.aiworkdeck.mobile.services.MaintenanceException
import com.aiworkdeck.mobile.services.MaybeProcessed
import com.aiworkdeck.mobile.services.ServiceLocator
import kotlinx.coroutines.launch

/** The maintenance sentence of the signed-in server while it lasts (dev-board#3198), otherwise null. */
@Composable
fun maintenanceNow(): String? {
    val lines by Maintenance.shared.lines.collectAsState()
    return ServiceLocator.backendOrNull()?.let { lines[it.origin] }
}

/**
 * [error] as it reads now: a maintenance sentence follows the current one and goes away with it, everything else stays
 * as it is. Once maintenance is over [reload] fetches what was refused; leave it out for anything the user has to
 * decide on again (a question, a payment, a deletion).
 */
@Composable
fun maintained(error: String?, reload: (suspend () -> Unit)? = null): String? {
    val down = maintenanceNow()
    val refused = Maintenance.shared.isLine(error)
    val scope = rememberCoroutineScope()
    // Not in the effect itself: the reload clears the error, which would cancel it.
    LaunchedEffect(refused, down == null) { if (refused && down == null && reload != null) scope.launch { reload() } }
    return if (refused) down else error
}

/** The text of a failure kept as a key; "in maintenance" is only said while it is so. */
fun failureSentence(key: String?, down: String?): String? = when (key) {
    null -> null
    "maintenance.later" -> down
    else -> tr(key)
}

/** A page's own sentence for a request that failed, unless maintenance or "may already be done" was the reason. */
fun maintenanceOr(e: Throwable, key: String): String = if (e is MaintenanceException || e is MaybeProcessed) e.message!! else tr(key)
