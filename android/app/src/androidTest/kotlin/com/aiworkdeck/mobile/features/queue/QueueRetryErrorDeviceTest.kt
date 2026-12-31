// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.queue

import android.app.Application
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.platform.app.InstrumentationRegistry
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.Backend
import com.aiworkdeck.mobile.services.MemorySessionStore
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.UploadAccounts
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import java.io.File
import java.time.Instant

/**
 * Review M2 of dev-board#2949, on a phone in portrait: a retry that fails on the detail page says so on that page.
 * The test signs in with a made-up session and no server: the account cannot be verified, so every retry is refused.
 * The capture is that session's own, or the page would only show a number (dev-board#3091).
 */
class QueueRetryErrorDeviceTest {
    @get:Rule val compose = createComposeRule()
    private val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
    private var item: CaptureItem? = null
    private var realBackend: Backend? = null

    @Before fun aHeldCapture() = runBlocking {
        assumeTrue("needs a signed-out app", ServiceLocator.backend.identity() == null)
        L10n.locale = "zh-Hans"
        realBackend = ServiceLocator.backend
        ServiceLocator.backend = Backend("http://127.0.0.1:9", MemorySessionStore().apply { save("device-test") })
        val stamp = UploadAccounts.stamp(ServiceLocator.backend, ServiceLocator.prefs)
        val photo = File(app.cacheDir, "queue-retry-error.jpg").apply { writeText("photo") }
        item = ServiceLocator.store.save(MediaKind.photo, photo, Instant.now(), null, RelayProject("dev-1", key = "p1", name = "Retry error matter"),
            accountScope = stamp.accountScope, captureSession = stamp.captureSession)
    }

    @After fun removeIt() = runBlocking {
        realBackend?.let { ServiceLocator.backend = it }
        item?.let { ServiceLocator.store.delete(setOf(it.id)) }; Unit
    }

    @Test fun theDetailPageShowsTheErrorAndClosingItClearsIt() {
        val model = AppModel(app)
        compose.setContent { QueueScreen(model, onClose = {}) }
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Retry error matter").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Retry error matter").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText(tr("queue.details")).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        // The list stays composed under the page, with a Retry of its own: the page's button is the last one.
        compose.onAllNodesWithText(tr("project.retry")).onLast().performScrollTo().performClick()
        val message = tr("queue.accountUnverified")
        compose.waitUntil(5_000) { compose.onAllNodesWithText(message).fetchSemanticsNodes().isNotEmpty() }
        compose.waitForIdle()
        // A real touch at its button: one painted on the covered list never gets it.
        compose.onNodeWithText(tr("common.ok")).performTouchInput { click() }
        compose.waitUntil(5_000) { compose.onAllNodesWithText(message).fetchSemanticsNodes().isEmpty() }
    }
}
