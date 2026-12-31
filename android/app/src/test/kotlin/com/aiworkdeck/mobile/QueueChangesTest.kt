// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import android.app.Application
import android.content.SharedPreferences
import com.aiworkdeck.mobile.model.*
import com.aiworkdeck.mobile.services.*
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.lang.reflect.Proxy
import java.time.Instant

/** dev-board#2949: what the upload queue changes on its own is on the screen at once, not at the next heartbeat. */
@OptIn(ExperimentalCoroutinesApi::class)
class QueueChangesTest {
    @Rule @JvmField val tmp = TemporaryFolder()
    private val scratch = RelayProject("cloud", key = "41", name = "scratch", projectUid = "scratch", isDefault = true, projectType = "SCRATCH")

    @Before fun main() = Dispatchers.setMain(Dispatchers.Unconfined)
    @After fun reset() = Dispatchers.resetMain()

    /** Android's stub classes cannot be constructed in a JVM test. */
    private fun <T> bare(type: Class<T>): T {
        val unsafe = Class.forName("sun.misc.Unsafe")
        val instance = unsafe.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
        return type.cast(unsafe.getMethod("allocateInstance", Class::class.java).invoke(instance, type))!!
    }
    private fun <T> emptyProxy(type: Class<T>, answer: (Class<*>) -> Any?): T =
        type.cast(Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { self, method, _ ->
            if (method.returnType.isInstance(self)) self else answer(method.returnType) })!!
    private fun prefs(): Prefs {
        val editor = emptyProxy(SharedPreferences.Editor::class.java) { if (it == Boolean::class.java) true else null }
        val shared = emptyProxy(SharedPreferences::class.java) { when (it) { SharedPreferences.Editor::class.java -> editor; Boolean::class.java -> false; else -> null } }
        return bare(Prefs::class.java).also { p -> Prefs::class.java.getDeclaredField("prefs").apply { isAccessible = true }.set(p, shared) }
    }

    @Test fun aRefusedScratchProjectLeavesTheCameraAtOnce() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), DeviceFacts(model = "x", osVersion = "14", appVersion = "1.0.0"))
        val backend = Backend("http://127.0.0.1:9", MemorySessionStore().also { it.save("synthetic") })
        val photo = store.save(MediaKind.photo, tmp.newFile().apply { writeText("x") }, Instant.now(), null, scratch,
            captureSession = ArchiveMoveAccount.sessionFingerprint("http://127.0.0.1:9", "synthetic"))
        val queue = UploadQueue(store, object : Uploader {
            override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit) = error("not sent")
            override suspend fun mediaStatus(ids: List<String>) = emptyList<MediaStatus>()
            override suspend fun persistentCloudWritable() = CloudWritable.no
        })
        ServiceLocator.store = store; ServiceLocator.backend = backend; ServiceLocator.queue = queue
        ServiceLocator.prefs = prefs(); ServiceLocator.archiveMoves = ArchiveMoveQueue(store, backend) { null }
        val model = AppModel(bare(Application::class.java))
        try {
            @Suppress("UNCHECKED_CAST")
            (AppModel::class.java.getDeclaredField("_selectedProject").apply { isAccessible = true }.get(model) as MutableStateFlow<RelayProject?>).value = scratch
            model.refresh()
            assertEquals(scratch, model.items.value.single().project)

            queue.kick()

            val shown = withTimeoutOrNull(3_000) { model.items.first { it.singleOrNull()?.isUnassignedWaiting == true } }
            assertEquals("the photo is shown as unassigned", photo.id, shown?.single()?.id)
            assertNull("the camera page stops using it", model.selectedProject.value)
        } finally { model.viewModelScope.coroutineContext.job.cancelAndJoin() }
    }

    /** A cold start without network leaves the account empty; the heartbeat fetches it once the network is back. */
    @Test fun theHeartbeatFetchesAMissingAccountOnce() = runBlocking {
        val server = MockWebServer(); server.start()
        val store = EvidenceStore(tmp.newFolder(), DeviceFacts(model = "x", osVersion = "14", appVersion = "1.0.0"))
        val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") })
        ServiceLocator.store = store; ServiceLocator.backend = backend; ServiceLocator.prefs = prefs()
        ServiceLocator.queue = UploadQueue(store, object : Uploader {
            override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit) = error("not sent")
            override suspend fun mediaStatus(ids: List<String>) = emptyList<MediaStatus>()
        })
        ServiceLocator.archiveMoves = ArchiveMoveQueue(store, backend) { null }
        val model = AppModel(bare(Application::class.java))
        try {
            @Suppress("UNCHECKED_CAST")
            (AppModel::class.java.getDeclaredField("_isSignedIn").apply { isAccessible = true }.get(model) as MutableStateFlow<Boolean>).value = true
            server.enqueue(MockResponse().setResponseCode(503))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"id":7,"username":"13800007301","displayName":"林嘉禾"}}"""))
            model.refreshMissingAccount()
            assertEquals("/api/auth/me", server.takeRequest(3, java.util.concurrent.TimeUnit.SECONDS)?.path)
            assertNull(model.account.value)
            model.refreshMissingAccount()
            assertEquals("林嘉禾", withTimeoutOrNull(3_000) { model.account.first { it != null } }?.displayName)
            model.refreshMissingAccount()
            assertEquals("a known account is not asked for every minute", 2, server.requestCount)
        } finally { model.viewModelScope.coroutineContext.job.cancelAndJoin(); server.shutdown() }
    }
}
