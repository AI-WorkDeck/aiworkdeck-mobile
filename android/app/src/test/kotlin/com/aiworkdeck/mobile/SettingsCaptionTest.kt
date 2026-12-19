// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.features.settings.creditsUsage
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test

/** Usage captions write the unit once, on the limit (same as iOS). */
class SettingsCaptionTest {
    @After fun reset() { L10n.locale = "zh-Hans" }

    @Test fun unitOnlyOnTheLimit() {
        L10n.locale = "en"
        assertEquals("186.00 / 200.00 credits", creditsUsage(18_600, 20_000))
        L10n.locale = "de"
        assertEquals("0.22 / 745.00 Credits", creditsUsage(22, 74_500))
    }
}
