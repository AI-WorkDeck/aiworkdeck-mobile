// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.library

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.aiworkdeck.mobile.design.ConfirmDialog
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.HiddenCaptures

/** Says how many captures on this phone the signed-in account does not see, and why (dev-board#3091). */
@Composable
internal fun HiddenCaptureLines(
    hidden: HiddenCaptures,
    /** Null on a page of one project: the old captures may be in others, so they are shown from the library. */
    onView: ((HiddenCaptures) -> Unit)?,
) {
    // The batch the question was asked about: a capture found later is not shown by an answer given earlier.
    var asked by remember { mutableStateOf<HiddenCaptures?>(null) }
    Column {
        if (hidden.verifying > 0) StatusLine(tr("library.hiddenVerifying", mapOf("n" to hidden.verifying)))
        if (hidden.unrecorded.isNotEmpty()) StatusLine(tr("library.hiddenUnrecorded", mapOf("n" to hidden.unrecorded.size)),
            actions = if (onView == null) emptyList() else listOf(tr("library.unrecordedView") to { asked = hidden }), actionTags = listOf("view-unrecorded"))
        if (hidden.otherAccount > 0) StatusLine(tr("library.hiddenOther", mapOf("n" to hidden.otherAccount)))
    }
    asked?.let { batch ->
        ConfirmDialog(tr("library.unrecordedConfirm.title", mapOf("n" to batch.unrecorded.size)), tr("library.unrecordedConfirm.text"),
            confirm = tr("library.unrecordedView"), onConfirm = { asked = null; onView?.invoke(batch) }, onDismiss = { asked = null })
    }
}
