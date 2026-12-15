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

    private fun shell(command: String) { instrumentation.uiAutomation.executeShellCommand(command).close() }

    @After fun lightAgain() { shell("cmd uimode night no") }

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
            compose.waitUntil(60_000) { compose.onAllNodesWithTextCount("Assistant") > 0 }
            compose.onNodeWithText("Assistant", useUnmergedTree = true).performClick()
            compose.waitUntil(60_000) { compose.onAllNodes(hasSetTextAction()).fetchSemanticsNodes().isNotEmpty() }
            compose.onAllNodes(hasSetTextAction())[0].performTextInput("draft line")
            compose.onNodeWithText("draft line").assertExists()
            var before: MainActivity? = null
            scenario.onActivity { before = it }

            shell("cmd uimode night yes")
            Thread.sleep(4_000)
            compose.waitForIdle()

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
