// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import android.graphics.Bitmap
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.platform.app.InstrumentationRegistry
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import org.junit.Rule
import org.junit.Test
import java.io.File

/** One answer on a device: run it on Android 10 to 14 too, where a table used to crash (dev-board#2588). */
class AssistantAnswerDeviceTest {
    @get:Rule val compose = createComposeRule()

    private fun show(name: String, text: String, end: String? = null) {
        L10n.locale = "zh-Hans"
        compose.setContent { WorkdeckTheme(dark = false) {
            Box(Modifier.fillMaxSize().background(Tk.L.page).verticalScroll(rememberScrollState()).safeDrawingPadding().padding(Tk.Sp.s5)) { AssistantAnswer(text, null, end) }
        } }
        compose.waitForIdle()
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        File(instrumentation.targetContext.getExternalFilesDir(null), "answer-$name-api${Build.VERSION.SDK_INT}.png").outputStream().use {
            instrumentation.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }
    private fun shown(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().size

    @Test fun aTable() {
        show("table", "两个期限：\n\n| 事项 | 日期 | 谁来做 |\n|---|---|---|\n| 举证期限 | 12 月 24 日 | 我方 |\n| **租约回函** | 12 月 25 日 |  |\n\n> 以法院通知为准")
        compose.onNodeWithText("举证期限", substring = true).assertExists()
        compose.onNodeWithText("|", substring = true).assertDoesNotExist()
    }

    @Test fun aLongTable() {
        show("long-table", "|甲|乙|\n|-|-|\n" + "|1|2|\n".repeat(800))
        compose.onNodeWithTag("assistants.table.more").assertTextEquals("还有 740 行，请在电脑上看。")
    }

    @Test fun stoppedHalfwayKeepsTheNotice() {
        show("stopped-halfway", "先看付款期限。", "assistants.chat.stopped")
        compose.onNodeWithText("已停止").assertExists()
        assert(shown("personal.aiGenerated") == 1 && shown("personal.copyMessage") == 1)
    }

    @Test fun stoppedBeforeAnyTextHasNone() {
        show("stopped", "", "assistants.chat.stopped")
        compose.onNodeWithText("已停止").assertExists()
        assert(shown("personal.aiGenerated") == 0 && shown("personal.copyMessage") == 0)
    }
}
