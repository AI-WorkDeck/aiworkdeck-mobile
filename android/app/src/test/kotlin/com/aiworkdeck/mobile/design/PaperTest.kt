package com.aiworkdeck.mobile.design

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import com.aiworkdeck.contract.T
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Normal screens follow system dark mode via [Tk.Paper]: the roles of the visual upgrade (spec 1.1), built only from
 * contract tokens, the same pairs as iOS `T.LD`.
 */
class PaperTest {
    @Test fun dayRolesAreTheLightTokens() {
        val d = Tk.Paper.Day
        assertEquals(Color(T.L.bg), d.page)
        assertEquals(Color(T.L.grouped), d.groupedPage)
        assertEquals(Color(T.L.bg), d.card)
        assertEquals(Color(T.L.sunken), d.raised)
        assertEquals(Color(T.L.track), d.track)
        assertEquals(Color(T.L.fg), d.fg)
        assertEquals(Color(T.L.fgMuted), d.fgMuted)
        assertEquals(Color(T.L.fgFaint), d.fgFaint)
        assertEquals(Color(T.L.rule), d.rule)
        assertEquals(Color(T.L.ruleStrong), d.ruleStrong)
        assertEquals(Color(T.L.accent), d.accent)
        assertEquals(Color(T.L.accent), d.accentText)
        assertEquals(Color.White, d.onAccent)
        assertEquals(Color(T.S.failed), d.danger)
        assertEquals(Color(T.S.waiting), d.warning)
        // Older names keep today's light values
        assertEquals(Color(T.L.bg), d.bg)
        assertEquals(Color(T.L.sunken), d.sunken)
        assertEquals(Color(T.L.accentWash), d.accentWash)
        assertEquals(d, Tk.Paper.of(night = false))
    }

    @Test fun nightRolesAreTheDarkTokens() {
        val n = Tk.Paper.Night
        assertEquals(Color(T.D.bg), n.page)
        assertEquals(Color(T.D.groupedBg), n.groupedPage)
        assertEquals(Color(T.D.surface), n.card)
        assertEquals(Color(T.D.surface2), n.raised)
        assertEquals(Color(T.D.surface3), n.track)
        assertEquals(Color(T.D.fg), n.fg)
        assertEquals(Color(T.D.fgMuted), n.fgMuted)
        assertEquals(Color(T.D.fgFaint), n.fgFaint)
        assertEquals(Color(T.D.rule), n.rule)
        assertEquals(Color(T.D.ruleStrong), n.ruleStrong)
        // accent is the fill (white on it); the pale Sage is the text accent
        assertEquals(Color(T.D.accent), n.accent)
        assertEquals(Color(T.S.arrivedOnDark), n.accentText)
        assertEquals(Color.White, n.onAccent)
        assertEquals(Color(T.S.failedOnDark), n.danger)
        assertEquals(Color(T.S.waitingOnDark), n.warning)
        assertEquals(Color(T.D.bg), n.bg)
        assertEquals(Color(T.D.surface), n.sunken)
        assertEquals(Color(T.D.rule), n.accentWash)
        assertEquals(n, Tk.Paper.of(night = true))
    }

    @Test fun nightTextPairsMeetAa() {
        val n = Tk.Paper.Night
        // accentWash is 10% white; it is drawn over the page, so judge it composited on bg
        val wash = n.accentWash.compositeOver(n.bg)
        val pairs = listOf(
            "fg/page" to (n.fg to n.page),
            "fgMuted/page" to (n.fgMuted to n.page),
            "fgFaint/page" to (n.fgFaint to n.page),
            "fg/groupedPage" to (n.fg to n.groupedPage),
            "fgMuted/groupedPage" to (n.fgMuted to n.groupedPage),
            "fgFaint/groupedPage" to (n.fgFaint to n.groupedPage),
            "fg/card" to (n.fg to n.card),
            "fgMuted/card" to (n.fgMuted to n.card),
            "fgFaint/card" to (n.fgFaint to n.card),
            "fg/raised" to (n.fg to n.raised),
            "fgMuted/raised" to (n.fgMuted to n.raised),
            "fgFaint/raised" to (n.fgFaint to n.raised),
            "fgFaint/track" to (n.fgFaint to n.track),
            "fg/sunken" to (n.fg to n.sunken),
            "fgMuted/sunken" to (n.fgMuted to n.sunken),
            "accentText/page" to (n.accentText to n.page),
            "accentText/card" to (n.accentText to n.card),
            "accentText/raised" to (n.accentText to n.raised),
            "accentText/accentWash" to (n.accentText to wash),
            "fg/accentWash" to (n.fg to wash),
            "onAccent/accent" to (n.onAccent to n.accent),
            "danger/groupedPage" to (n.danger to n.groupedPage),
            "danger/card" to (n.danger to n.card),
            "warning/card" to (n.warning to n.card),
            "waitingOnDark/bg" to (Tk.S.waitingOnDark to n.bg),
            "movingOnDark/bg" to (Tk.S.movingOnDark to n.bg),
            "arrivedOnDark/bg" to (Tk.S.arrivedOnDark to n.bg),
            "failedOnDark/bg" to (Tk.S.failedOnDark to n.bg),
            "failedOnDark/sunken" to (Tk.S.failedOnDark to n.sunken),
            // Snackbar at night: inverseSurface = fg, action = inversePrimary = Day.accentText.
            "snackbarAction/inverse" to (Tk.Paper.Day.accentText to n.fg),
        )
        for ((name, pair) in pairs) {
            val ratio = contrast(pair.first, pair.second)
            assertTrue("$name is ${"%.2f".format(ratio)}:1", ratio >= 4.5)
        }
    }

    @Test fun dayTextPairsMeetAa() {
        val d = Tk.Paper.Day
        val pairs = listOf(
            "fg/page" to (d.fg to d.page),
            "fgMuted/page" to (d.fgMuted to d.page),
            "fgFaint/groupedPage" to (d.fgFaint to d.groupedPage),
            "fgFaint/raised" to (d.fgFaint to d.raised),
            "fgFaint/track" to (d.fgFaint to d.track),
            "accentText/page" to (d.accentText to d.page),
            "accentText/raised" to (d.accentText to d.raised),
            "onAccent/accent" to (d.onAccent to d.accent),
            "danger/groupedPage" to (d.danger to d.groupedPage),
            "warning/groupedPage" to (d.warning to d.groupedPage),
            // Snackbar by day: inverseSurface = fg, action = inversePrimary = arrivedOnDark.
            "snackbarAction/inverse" to (Tk.S.arrivedOnDark to d.fg),
        )
        for ((name, pair) in pairs) {
            val ratio = contrast(pair.first, pair.second)
            assertTrue("$name is ${"%.2f".format(ratio)}:1", ratio >= 4.5)
        }
    }

    private fun contrast(a: Color, b: Color): Double {
        val la = a.luminance().toDouble()
        val lb = b.luminance().toDouble()
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
    }
}
