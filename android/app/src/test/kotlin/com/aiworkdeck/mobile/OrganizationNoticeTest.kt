// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.CaptureOrganization
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** dev-board#2377: a refusal under the zero-retention default model carries organization.notice; the phone shows it as is. */
class OrganizationNoticeTest {
    private val json = Json { ignoreUnknownKeys = true }
    private val sentence = "Photo sorting is off because the Default Model keeps no data. Choose another model in Settings."

    @Test fun failedWithNoticeShowsTheNotice() {
        val result = json.decodeFromString<CaptureOrganization>("""{"state":"failed","originalName":"a.jpg","tags":[],"notice":"$sentence"}""")
        assertEquals(sentence, result.notice)
        assertEquals(sentence, result.caption)
    }

    @Test fun failedWithoutNoticeKeepsTheGenericText() {
        val result = json.decodeFromString<CaptureOrganization>("""{"state":"failed","originalName":"a.jpg","tags":[]}""")
        assertNull(result.notice)
        assertEquals(tr("organize.notApplied"), result.caption)
        assertEquals(tr("organize.notApplied"), CaptureOrganization("failed", notice = "  ").caption)
    }

    @Test fun noticeNeverReplacesAnotherState() {
        assertEquals(tr("organize.ready"), CaptureOrganization("ready", notice = sentence).caption)
        assertEquals(tr("organize.review"), CaptureOrganization("needs_review", notice = sentence).caption)
        assertEquals(tr("organize.unknown"), CaptureOrganization("unknown", notice = sentence).caption)
    }

    @Test fun storedResultRoundTripKeepsTheNotice() {
        val stored = json.encodeToString(CaptureOrganization.serializer(), CaptureOrganization("failed", notice = sentence))
        assertEquals(sentence, json.decodeFromString<CaptureOrganization>(stored).caption)
    }
}
