// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.design.tr
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** The server is still organizing an earlier upload of the same capture (dev-board#3198): not a failure, and never a new id. */
class CaptureOrganizing(code: Int) : ApiError(code, tr("queue.stillOrganizing"))

object Organizing {
    /** Sending again by itself. Off: the capture stays on the phone and says so until the user retries it. */
    @Volatile var autoResend = false

    private const val FIRST_DELAY = 30_000L
    private const val MAX_DELAY = 120_000L
    private const val LIMIT = 600_000L

    /** Known by its reason, never by its message. */
    fun isAnswer(body: JsonObject): Boolean = (body["reason"] as? JsonPrimitive)?.takeIf { it.isString }?.content == "CAPTURE_ORGANIZING"

    /** Not sent by itself any more: the switch is off, or it is 10 minutes since the first such answer. */
    fun isHeld(since: Long?, now: Long): Boolean = since != null && (!autoResend || now - since >= LIMIT)

    /** As long again as it has waited, between 30 seconds and 2 minutes, and not past the 10 minutes. */
    fun delay(since: Long, now: Long): Long {
        val waited = (now - since).coerceAtLeast(0)
        return waited.coerceIn(FIRST_DELAY, MAX_DELAY).coerceAtMost((LIMIT - waited).coerceAtLeast(0))
    }
}
