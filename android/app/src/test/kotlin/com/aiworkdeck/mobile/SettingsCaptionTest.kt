// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.features.settings.hasWeeklyLimit
import com.aiworkdeck.mobile.features.settings.subscriptionUsage
import org.junit.Assert.assertEquals
import org.junit.Test

/** Subscription use is money in the balance's own currency on every phone app (dev-board#2911). */
class SettingsCaptionTest {
    @Test fun usageIsMoney() {
        assertEquals("¥186.00 / ¥200.00", subscriptionUsage(18_600, 20_000, "CNY"))
        assertEquals("\$0.22 / \$745.00", subscriptionUsage(22, 74_500, "USD"))
    }

    /** dev-board#2991: international Pro has no weekly limit; the server then sends the same number for both. */
    @Test fun weeklyRowOnlyWhereThereIsAWeeklyLimit() {
        assertEquals(true, hasWeeklyLimit(74_500, 20_000))
        assertEquals(true, hasWeeklyLimit(10_000, 2_700))
        assertEquals(false, hasWeeklyLimit(2_000, 2_000))
        assertEquals(true, hasWeeklyLimit(0, 2_700))
        assertEquals(false, hasWeeklyLimit(2_000, 0))
    }
}
