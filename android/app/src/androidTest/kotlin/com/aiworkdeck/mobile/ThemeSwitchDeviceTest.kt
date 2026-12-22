// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import android.content.Intent
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/**
 * dev-board#2370: switching the system between light and dark must not reset the app. Before the fix the
 * Activity was recreated, so the open tab went back to Capture and the Assistant draft was lost.
 * Screenshot mode (debug, demo account, no network) opens the signed-in app without a session.
 */
class ThemeSwitchDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    private fun shell(command: String): String =
        android.os.ParcelFileDescriptor.AutoCloseInputStream(instrumentation.uiAutomation.executeShellCommand(command)).use { it.readBytes().decodeToString() }

    /** The device's night mode before the test ("Night mode: yes" / "no"), restored afterwards. */
    private var nightBefore = "no"
    @org.junit.Before fun rememberNight() { nightBefore = if (shell("cmd uimode night").contains("yes")) "yes" else "no" }
    @After fun restoreNight() { shell("cmd uimode night $nightBefore") }

    /** Relative luminance (0 black .. 1 white) of the screen at the start gutter, half way down: the page background there. */
    private fun pageLuminance(): Double {
        val shot = instrumentation.uiAutomation.takeScreenshot() ?: return -1.0
        val c = shot.getPixel(8, shot.height / 2)
        fun lin(v: Int): Double { val x = v / 255.0; return if (x <= 0.04045) x / 12.92 else Math.pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(android.graphics.Color.red(c)) + 0.7152 * lin(android.graphics.Color.green(c)) + 0.0722 * lin(android.graphics.Color.blue(c))
    }

    @Test fun darkModeSwitchKeepsTabAndAssistantDraft() {
        shell("cmd uimode night no")
        // Permission prompts would cover the app: grant what Capture asks for at launch.
        val pkg = instrumentation.targetContext.packageName
        for (p in listOf("CAMERA", "RECORD_AUDIO", "ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "POST_NOTIFICATIONS"))
            runCatching { instrumentation.uiAutomation.grantRuntimePermission(pkg, "android.permission.$p") }
        shell("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
        // Skip the first-run privacy notice (accepted for the current policy version, as after a real first run).
        instrumentation.targetContext.getSharedPreferences("prefs", android.content.Context.MODE_PRIVATE).edit()
            .putString("privacyConsentVersion", com.aiworkdeck.contract.ContractCapabilities.privacyPolicyVersion).commit()
        val intent = Intent(instrumentation.targetContext, MainActivity::class.java)
            .putExtra("awdScreenshot", true).putExtra("awdLocale", "en-US")
        ActivityScenario.launch<MainActivity>(intent).use { scenario -> try {
            compose.waitUntil(60_000) { compose.onAllNodesWithTextCount("Assistants") > 0 }
            compose.onNodeWithText("Assistants", useUnmergedTree = true).performClick()
            compose.waitUntil(60_000) { compose.onAllNodes(hasSetTextAction()).fetchSemanticsNodes().isNotEmpty() }
            compose.onAllNodes(hasSetTextAction())[0].performTextInput("draft line")
            compose.onNodeWithText("draft line").assertExists()
            var before: MainActivity? = null
            scenario.onActivity { before = it }
            val light = pageLuminance()
            assertTrue("The page starts light (luminance $light)", light > 0.8)

            shell("cmd uimode night yes")
            // With uiMode in configChanges the app redraws itself: the page must actually turn dark (#242 review).
            var dark = 1.0
            val deadline = System.currentTimeMillis() + 15_000
            while (System.currentTimeMillis() < deadline) {
                compose.waitForIdle()
                dark = pageLuminance()
                if (dark in 0.0..0.1) break
                Thread.sleep(250)
            }
            assertTrue("The page follows the system to dark (luminance $dark)", dark in 0.0..0.1)

            scenario.onActivity { assertSame("The Activity must not be recreated by a theme switch", before, it) }
            compose.onNodeWithText("draft line").assertExists()
        } catch (failure: Throwable) {
            // Keep the screen of a failure for the log (debug evidence only).
            java.io.File(instrumentation.targetContext.getExternalFilesDir(null), "theme-switch-failure.png").outputStream().use {
                instrumentation.uiAutomation.takeScreenshot()?.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it)
            }
            throw failure
        } }
    }

    private fun androidx.compose.ui.test.junit4.ComposeTestRule.onAllNodesWithTextCount(text: String): Int =
        // Before the Activity sets its content there is no Compose hierarchy yet, which throws; count that as none.
        try { onAllNodes(androidx.compose.ui.test.hasText(text), useUnmergedTree = true).fetchSemanticsNodes().size } catch (_: IllegalStateException) { 0 }
}
