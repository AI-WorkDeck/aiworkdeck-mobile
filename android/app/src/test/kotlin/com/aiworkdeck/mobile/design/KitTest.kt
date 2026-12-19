// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.design

import com.aiworkdeck.mobile.services.resolveAvatarUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Visual upgrade spec 2.1 and 2.4: avatar initials, the avatar address and the usage-bar fraction. */
class KitTest {
    @Test fun chineseNamesGiveTheLastTwoCharacters() {
        assertEquals("张三", avatarInitials("张三"))
        assertEquals("嘉禾", avatarInitials("林嘉禾"))
        assertEquals("娜娜", avatarInitials(" 欧阳娜娜 "))
        assertEquals("李", avatarInitials("李"))
    }

    @Test fun otherNamesGiveFirstLettersOfFirstAndLastWord() {
        assertEquals("AM", avatarInitials("Alex Morgan"))
        assertEquals("AM", avatarInitials("alex  james   morgan"))
        assertEquals("J", avatarInitials("Jean-Luc"))
        assertEquals("ÉZ", avatarInitials("élodie zhang"))
    }

    @Test fun noUsableNameGivesTheGlyph() {
        assertNull(avatarInitials(null))
        assertNull(avatarInitials(""))
        assertNull(avatarInitials("   "))
        assertNull(avatarInitials("13800007301"))
        assertNull(avatarInitials("138 0000 7301"))
        assertNull(avatarInitials("138****7301"))
        assertNull(avatarInitials("alex.morgan@example.com"))
    }

    @Test fun avatarUrlIsAbsoluteOrAPathOnTheServer() {
        assertEquals("https://cdn.example.com/a.png", resolveAvatarUrl(" https://cdn.example.com/a.png ", "https://addin.aiworkdeck.com"))
        assertEquals("https://addin.aiworkdeck.com/avatars/1.png", resolveAvatarUrl("/avatars/1.png", "https://addin.aiworkdeck.com/"))
        assertNull(resolveAvatarUrl("", "https://addin.aiworkdeck.com"))
        assertNull(resolveAvatarUrl(null, "https://addin.aiworkdeck.com"))
        assertNull(resolveAvatarUrl("//evil.example/a.png", "https://addin.aiworkdeck.com"))
        assertNull(resolveAvatarUrl("javascript:alert(1)", "https://addin.aiworkdeck.com"))
    }

    @Test fun usageFractionNeedsAKnownLimit() {
        assertEquals(0.93f, usageFraction(18_600, 20_000)!!, 0.0001f)
        assertNull(usageFraction(1, 0))
        assertNull(usageFraction(null, 10))
        assertNull(usageFraction(1, null))
    }
}
