// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.model.CaptureItem

/**
 * What the signed-in account does not see of the captures on this phone (dev-board#3091). Screens show only how many,
 * never a picture or a project name. Nothing here is deleted: a capture shows again once its account is back.
 */
data class HiddenCaptures(
    /** Taken with another account. */
    val otherAccount: Int = 0,
    /** The signed-in account is not verified yet, so nobody knows whose these are. */
    val verifying: Int = 0,
    /** No recorded account (taken before captures recorded one). The user may ask to see exactly these. */
    val unrecorded: Set<String> = emptySet(),
    /** The account these were hidden from. */
    val accountScope: String? = null,
)

object CaptureVisibility {
    /**
     * Splits every capture on the phone into what the session [now] may see and what it may not. [viewed] are the
     * captures without a recorded account that this account asked to see. The only place that decides this.
     */
    fun split(all: List<CaptureItem>, now: CaptureStamp, viewed: Set<String>): Pair<List<CaptureItem>, HiddenCaptures> {
        var other = 0; var verifying = 0
        val unrecorded = mutableSetOf<String>()
        val visible = all.filter { item ->
            when {
                UploadAccounts.owns(item, now) -> return@filter true
                now.accountScope == null -> verifying++
                item.accountScope != null -> other++
                item.id in viewed -> return@filter true
                else -> unrecorded += item.id
            }
            false
        }
        return visible to HiddenCaptures(other, verifying, unrecorded, now.accountScope)
    }
}
