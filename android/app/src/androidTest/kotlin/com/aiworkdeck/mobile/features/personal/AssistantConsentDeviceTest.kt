// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

import android.graphics.Bitmap
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.LayoutDirection
import androidx.test.platform.app.InstrumentationRegistry
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.Backend
import com.aiworkdeck.mobile.services.MemorySessionStore
import com.aiworkdeck.mobile.services.ServiceLocator
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

/**
 * The page the user reads before the Assistant is turned on (dev-board#3076), against a server inside the test: nothing is
 * sent before the user agrees. Each run also leaves pictures (`consent-<name>.png`); set the text size on the device
 * (`settings put system font_scale 2.0`) and pass `-e shot large` to name the second set.
 */
class AssistantConsentDeviceTest {
    @get:Rule val compose = createComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val region = ServiceLocator.prefs.accountRegion
    private val writes = CopyOnWriteArrayList<String>()
    private var oldConsent = false
    private var confirmed = false
    private var turnedOff = false
    private val server = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path.orEmpty()
                if (request.method != "GET") writes.add("${request.method} $path")
                if (path.endsWith("/assistant/settings")) {
                    val enabled = request.body.readUtf8().contains("\"enabled\":true")
                    turnedOff = !enabled
                    if (enabled) confirmed = true
                    val on = if (oldConsent) !turnedOff else enabled
                    val reconfirm = oldConsent && !confirmed && !turnedOff
                    return MockResponse().setBody("""{"code":0,"data":{"enabled":$on,"consentEnabled":$on,"reconfirmRequired":$reconfirm,"subscriptionActive":true,"backupEnabled":true,"summaryCount":2}}""")
                }
                return MockResponse().setBody(when {
                    path.endsWith("/settings") -> """{"code":0,"data":{"enabled":true,"subscriptionActive":true}}"""
                    path.endsWith("/status") -> {
                        val on = oldConsent && !turnedOff
                        val reconfirm = oldConsent && !confirmed && !turnedOff
                        """{"code":0,"data":{"enabled":$on,"consentEnabled":$on,"reconfirmRequired":$reconfirm,"subscriptionActive":true,"backupEnabled":true,"summaryCount":0}}"""
                    }
                    else -> """{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"""
                })
            }
        }
    }

    @After fun restore() { ServiceLocator.prefs.accountRegion = region; server.shutdown() }

    @Test fun mainlandChinese() = walk("zh-Hans", AccountRegion.cn)
    @Test fun internationalEnglish() = walk("en", AccountRegion.intl)
    @Test fun internationalGerman() = walk("de", AccountRegion.intl)
    @Test fun internationalArabic() = walk("ar", AccountRegion.intl)

    private fun walk(locale: String, site: AccountRegion) {
        ServiceLocator.prefs.accountRegion = site
        L10n.locale = locale
        server.start()
        val state = PersonalWorkspaceState(Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot())
        // MainActivity sets the direction for the whole app; the page must follow it.
        val direction = if (L10n.isRtl) LayoutDirection.Rtl else LayoutDirection.Ltr
        compose.setContent {
            CompositionLocalProvider(LocalLayoutDirection provides direction) {
                WorkdeckTheme(dark = false) { PersonalWorkspaceScreen(state, "assistant", null, {}, {}) }
            }
        }
        compose.waitUntil(15_000) { !state.loading && state.status != null }
        open()
        val close = compose.onNodeWithTag("assistantConsent.close").fetchSemanticsNode().boundsInWindow
        val width = instrumentation.targetContext.resources.displayMetrics.widthPixels
        assertEquals("The page follows the direction of the app's language", L10n.isRtl, close.left > width / 2)
        for ((title, text) in assistantConsentSections(site)) {
            compose.onNodeWithText(tr(title)).performScrollTo().assertIsDisplayed()
            compose.onNodeWithText(tr(text)).performScrollTo().assertIsDisplayed()
        }
        compose.onNodeWithTag("assistantConsent.privacy").performScrollTo().assertIsDisplayed()
        // The buttons are outside the scrolling text: in reach at any text size.
        compose.onNodeWithTag("assistantConsent.agree").assertIsDisplayed()
        shot("$locale-2")
        compose.onNodeWithTag("assistantConsent.decline").assertIsDisplayed().performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("assistantConsent.agree").assertDoesNotExist()
        assertEquals("Reading or declining sends nothing", emptyList<String>(), writes)
        open()
        shot("$locale-1")
        compose.onNodeWithTag("assistantConsent.agree").performClick()
        compose.waitUntil(15_000) { writes.isNotEmpty() && !state.loading }
        assertEquals(listOf("PUT /api/mobile/assistant/settings"), writes)
        compose.onNodeWithTag("assistantConsent.agree").assertDoesNotExist()
    }

    @Test fun reconfirmation() {
        oldConsent = true
        server.start()
        val state = PersonalWorkspaceState(Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot())
        val tab = mutableStateOf("assistant")
        compose.setContent { WorkdeckTheme(dark = false) { PersonalWorkspaceScreen(state, tab.value, null, {}, {}) } }
        compose.waitUntil(15_000) { !state.loading && state.status != null }
        compose.waitForIdle()
        compose.onNodeWithTag("assistantConsent.agree").assertIsDisplayed()
        shot("reconfirm")
        compose.onNodeWithTag("assistantConsent.decline").performClick()
        compose.waitForIdle()
        assertEquals("Declining sends nothing", emptyList<String>(), writes)
        compose.runOnUiThread { tab.value = "calendar" }; compose.waitForIdle()
        compose.runOnUiThread { tab.value = "assistant" }; compose.waitForIdle()
        compose.onNodeWithTag("assistantConsent.agree").assertIsDisplayed()
        compose.onNodeWithTag("assistantConsent.agree").performClick()
        compose.waitUntil(15_000) { writes.isNotEmpty() && !state.loading }
        assertEquals(listOf("PUT /api/mobile/assistant/settings"), writes)
        compose.onNodeWithTag("assistantConsent.agree").assertDoesNotExist()
        compose.runOnUiThread { tab.value = "calendar" }; compose.waitForIdle()
        compose.runOnUiThread { tab.value = "assistant" }; compose.waitForIdle()
        compose.onNodeWithTag("assistantConsent.agree").assertDoesNotExist()
    }

    private fun open() {
        compose.onNodeWithText(tr("personal.turnOn")).performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("assistantConsent.agree").assertIsDisplayed()
    }

    private fun shot(name: String) {
        compose.waitForIdle()
        Thread.sleep(700) // the opening animation, on a slow emulator
        val size = InstrumentationRegistry.getArguments().getString("shot") ?: "normal"
        File(instrumentation.targetContext.getExternalFilesDir(null), "consent-$name-$size.png").outputStream().use {
            instrumentation.uiAutomation.takeScreenshot().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }
}
