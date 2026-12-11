// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.maskedPhone
import org.junit.Assert.assertEquals
import org.junit.Test

/** The username line under the account name in Settings: same cases as the mini program's maskPhone. */
class MaskedPhoneTest {
    @Test fun elevenDigitsAreMasked() {
        assertEquals("138****1234", maskedPhone("13800001234"))
    }

    @Test fun everythingElseIsUnchanged() {
        for (v in listOf("", "alice", "1380000123", "138000012345", "138 0000 1234", "+8613800001234",
                "１３８００００１２３４", "zhang@example.com", "张三13800001234")) {
            assertEquals(v, v, maskedPhone(v))
        }
    }
}
