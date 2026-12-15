// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

import android.content.res.Configuration
import android.graphics.Bitmap
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.platform.app.InstrumentationRegistry
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.services.PersonalSource
import org.junit.Rule
import org.junit.Test
import java.io.File

/**
 * Pictures of the Assistant tab with one made-up question and answer (R2, dev-board#2342). No account and no model request:
 * the state is seeded, and the "not signed in" line from the failed load is cleared before the picture.
 * Light or dark comes from the device (`cmd uimode night yes|no`); the file name says which.
 */
class AssistantShotDeviceTest {
    @get:Rule val compose = createComposeRule()

    @Test fun english() = shot("en-US", "What needs attention today?",
        "Review the evidence checklist today. The source is Alpha project.", "Alpha project")

    @Test fun chinese() = shot("zh-Hans", "今天有什么要处理的？",
        "今天先核对证据清单。依据来自华创科技 A 轮尽调。", "华创科技 A 轮尽调")

    private fun shot(locale: String, question: String, answer: String, project: String) {
        L10n.locale = locale
        val state = PersonalWorkspaceState()
        compose.setContent { WorkdeckTheme(dark = false) { PersonalWorkspaceScreen(state, "assistant", null, {}, {}) } }
        compose.waitUntil(15_000) { !state.loading && state.error != null }
        compose.runOnIdle {
            state.error = null; state.calendarError = null
            state.messages.clear(); state.messages.add("user" to question); state.messages.add("assistant" to answer)
            state.sources = listOf(PersonalSource("mac-1", "hc-a", project, "2026-10-27T08:00:00Z"))
        }
        compose.onNodeWithText(answer).assertExists()
        compose.waitForIdle()
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
        File(context.getExternalFilesDir(null), "assistant-$locale-${if (night) "dark" else "light"}.png").outputStream().use {
            instrumentation.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }
}
