// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import android.app.Application
import android.content.SharedPreferences
import androidx.lifecycle.viewModelScope
import com.aiworkdeck.mobile.model.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.*
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.lang.reflect.Proxy
import java.time.Instant

/**
 * dev-board#3091: after another account signs in on the same phone, the previous account's captures and project names
 * are not shown anywhere, and nothing is lost: back on the first account they are there and still upload.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class AccountLibraryTest {
    @Rule @JvmField val tmp = TemporaryFolder()

    private val server = MockWebServer()
    @Volatile private var online = true
    /** session -> user id, as the server knows them. */
    private val users = mapOf("s-jia" to 41L, "s-jia-2" to 41L, "s-yi" to 42L)
    /** user id -> receipts the server has for that user. */
    private val receipts = mutableMapOf<Long, MutableSet<String>>()
    private val asked = java.util.concurrent.CopyOnWriteArrayList<Pair<String, List<String>>>()
    private val sent = mutableListOf<Pair<String, String>>()
    /** Runs while a status request is on its way. */
    private var duringStatus: () -> Unit = {}

    private lateinit var root: File
    private val host get() = server.url("/").toString().trimEnd('/')
    private lateinit var store: EvidenceStore
    private lateinit var session: MemorySessionStore
    private lateinit var backend: Backend
    private lateinit var queue: UploadQueue
    private lateinit var prefs: Prefs
    private lateinit var model: AppModel

    @Before fun start() {
        Dispatchers.setMain(Dispatchers.Unconfined)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val user = users[request.getHeader("X-Session-Id")]
                if (!online || user == null) return MockResponse().setResponseCode(503)
                if (request.path == "/api/auth/me") return MockResponse().setBody("""{"code":0,"data":{"id":$user,"username":"u$user","displayName":"用户$user"}}""")
                return MockResponse().setResponseCode(404)
            }
        }
        server.start()
        root = tmp.newFolder()
        session = MemorySessionStore()
        prefs = memoryPrefs()
        launch()
    }

    @After fun stop() {
        runBlocking { model.viewModelScope.coroutineContext.job.cancelAndJoin() } // nothing may still run once Main is gone
        server.shutdown()
        Dispatchers.resetMain()
    }

    /** A cold start of the app over the same folder, preferences and session. */
    private fun launch() {
        if (::model.isInitialized) model.viewModelScope.cancel()
        store = EvidenceStore(root, DeviceFacts("test", "test", "test"))
        backend = Backend(host, session)
        val me = backend
        queue = UploadQueue(store, object : Uploader {
            override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
                sent += session.current()!! to item.id
                return UploadResult(code = 0, id = 1, clientMediaId = item.manifest.clientMediaId, delivered = false)
            }
            // Like the server: only the signed-in user's own receipts come back, others are simply left out.
            override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> {
                val who = session.current()!!
                if (!online) throw java.io.IOException("offline")
                asked += who to ids
                val mine = receipts[users[who]].orEmpty()
                duringStatus()
                return ids.filter { it in mine }.map { MediaStatus(clientMediaId = it, delivered = true, waitingSeconds = 0) }
            }
        }, account = { UploadAccounts.current(me, prefs) })
        ServiceLocator.store = store; ServiceLocator.backend = backend; ServiceLocator.prefs = prefs; ServiceLocator.queue = queue
        ServiceLocator.archiveMoves = ArchiveMoveQueue(store, backend) { null }
        model = AppModel(bare(TestApp::class.java).also { it.files = tmp.root })
        setSignedIn()
    }

    private fun setSignedIn() {
        @Suppress("UNCHECKED_CAST")
        (AppModel::class.java.getDeclaredField("_isSignedIn").apply { isAccessible = true }.get(model) as kotlinx.coroutines.flow.MutableStateFlow<Boolean>).value = session.current() != null
    }

    private fun signIn(id: String) {
        session.save(id)
        model.didLogin(LoginResult(sessionId = id, user = AccountUser(users.getValue(id), id, id)))
    }

    /** The rest of signing out clears Android services that a JVM test does not have. */
    private fun signOut() { runCatching { model.signOut() }; assertNull(session.current()) }

    private fun project(name: String) = RelayProject(deviceId = "dev-1", key = "key-$name", name = name)
    /** What AppModel.store writes down; the upload job it also schedules needs a real phone. */
    private suspend fun shoot(project: String?): CaptureItem {
        val stamp = UploadAccounts.stamp(backend, prefs)
        return store.save(MediaKind.photo, tmp.newFile().apply { writeText("photo $project") }, Instant.now(), null, project?.let(::project),
            accountScope = stamp.accountScope, captureSession = stamp.captureSession).also { model.refresh() }
    }
    private suspend fun old(project: String?, state: TransferState = TransferState.waiting, at: Instant = Instant.now()): CaptureItem {
        val item = store.save(MediaKind.photo, tmp.newFile().apply { writeText("old $project") }, at, null, project?.let(::project))
        if (state != TransferState.waiting) store.updateState(item.id, state, 1.0)
        return item
    }
    private fun shown() = model.items.value.map { it.id }.toSet()
    private fun originals() = File(root, "media").listFiles().orEmpty().associate { it.name to it.readText() }

    @Test fun jiaYiJia() = runBlocking {
        signIn("s-jia")
        online = false // the photo is still waiting when the account changes
        val photo = shoot("甲的案件")
        withContext(Dispatchers.IO) { store.updateState(photo.id, TransferState.waiting) }
        val before = originals()
        assertEquals(setOf(photo.id), shown())

        signOut()
        assertTrue("nothing of 甲 is in memory once signed out", model.items.value.isEmpty() && model.currentItems.value.isEmpty() && model.cloudExpiry.value.isEmpty())

        online = true
        signIn("s-yi"); model.refresh()
        val mine = shoot("乙的案件")
        assertEquals(setOf(mine.id), shown())
        assertEquals(1, model.hiddenCaptures.value.otherAccount)
        assertEquals("the count of other projects is 乙's own", 1, model.otherPendingCount.value)
        model.delete(setOf(photo.id)); model.refresh() // an id from a stale page does nothing
        queue.kick()
        assertTrue(sent.none { it.second == photo.id })

        signOut(); signIn("s-jia-2"); model.refresh()
        assertEquals(setOf(photo.id), shown())
        assertEquals("甲的案件", model.items.value.single().project?.name)
        queue.kick()
        assertTrue("and it still uploads", "s-jia-2" to photo.id in sent)
        assertEquals("the originals are the same", before, originals().filterKeys { it in before })
    }

    /** The photo just taken stays in the list when an earlier read of the phone comes back after a later one. */
    @Test fun aSlowerEarlierReadDoesNotHideTheNewPhoto() = runBlocking {
        signIn("s-jia"); val first = shoot("甲的案件")
        val held = java.util.concurrent.LinkedBlockingQueue<Runnable>()
        val slow = object : CoroutineDispatcher() {
            override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) { held.put(block) }
        }
        var earlier: Job
        do { // a read that is done before it is waited for never comes back through [held]
            earlier = launch(slow) { model.refresh() }
            held.take().run()
        } while (earlier.isCompleted)
        val late = held.take() // the phone has been read, the list is not shown yet
        val stamp = UploadAccounts.stamp(backend, prefs)
        val second = store.save(MediaKind.photo, tmp.newFile().apply { writeText("second") }, Instant.now(), null, project("甲的案件"),
            accountScope = stamp.accountScope, captureSession = stamp.captureSession)
        val later = launch(Dispatchers.IO) { model.refresh() }
        withTimeoutOrNull(500) { later.join() }
        late.run()
        while (!earlier.isCompleted) held.poll(100, java.util.concurrent.TimeUnit.MILLISECONDS)?.run()
        later.join()
        assertEquals(setOf(first.id, second.id), shown())
    }

    /** Saving a copy before the account is deleted: what failed is counted and only that is tried again. */
    @Test fun aCopyBeforeDeletingLeavesTheOriginalsAndCountsWhatFailed() = runBlocking {
        signIn("s-yi"); val theirs = shoot("乙的案件")
        signOut(); signIn("s-jia"); model.refresh()
        val a = shoot("甲的案件"); val b = shoot("甲的案件")
        val stamp = UploadAccounts.stamp(backend, prefs)
        val audio = store.save(MediaKind.audio, tmp.newFile().apply { writeText("audio") }, Instant.now(), null, null,
            accountScope = stamp.accountScope, captureSession = stamp.captureSession)
        model.refresh()
        val before = originals()
        val asked = mutableListOf<String>()
        model.copySaver = { asked += it.id; if (it.id == b.id) error("no room") else it.id != audio.id }
        model.saveCopies()
        assertEquals("a recording is saved too, another account's photo is not", setOf(a.id, b.id, audio.id), asked.toSet())
        assertEquals(setOf(b.id, audio.id), model.uncopied().map { it.id }.toSet())

        asked.clear()
        model.copySaver = { asked += it.id; true }
        model.saveCopies()
        assertEquals("only what is missing", setOf(b.id, audio.id), asked.toSet())
        assertTrue(model.uncopied().isEmpty())
        assertEquals("saving never deletes the account or signs out", "s-jia", session.current())
        assertEquals(before, originals())
        assertFalse(store.loadAllAccounts().single { it.id == theirs.id }.savedToAlbum)
    }

    @Test fun copyingStopsWhenTheAccountChanges() = runBlocking {
        signIn("s-jia"); shoot("甲的案件"); shoot("甲的案件")
        var asked = 0
        model.copySaver = { asked++; session.save("s-yi"); true }
        model.saveCopies()
        assertEquals(1, asked)
        assertEquals(1, store.loadAllAccounts().count { it.savedToAlbum })
    }

    @Test fun retryAllNamesOnlyProjectsInSight() = runBlocking {
        val secret = old("别人的案件")
        signIn("s-yi"); model.refresh()
        assertEquals(setOf(secret.id), model.hiddenCaptures.value.unrecorded)
        model.retryFailedUploads()
        delay(300)
        assertNull("no question, so no project name", model.retryPrompt.value)

        model.viewUnrecorded(model.hiddenCaptures.value); delay(100)
        assertEquals(setOf(secret.id), shown())
        model.retryFailedUploads()
        withTimeout(3_000) { while (model.retryPrompt.value == null) delay(10) }
        assertTrue(model.retryPrompt.value!!.text.contains("别人的案件"))
    }

    /** The library shows one project: after "view" it goes to one the old captures are in, not to a page without them. */
    @Test fun afterViewingTheLibraryGoesToAProjectTheOldCapturesAreIn() = runBlocking {
        val current = project("乙的案件")
        val named = old("旧案", at = Instant.ofEpochSecond(1_000)) // times are kept to the second
        val unfiled = old(null, at = Instant.ofEpochSecond(2_000))
        signIn("s-yi"); shoot("乙的案件"); model.refresh()
        fun showing(ids: Set<String>) = LibraryGrouping.projectShowing(ids, model.items.value, current.id, current)
        assertNull("nothing to go to before the user agreed", showing(setOf(named.id, unfiled.id)))
        var after: String? = null
        model.viewUnrecorded(model.hiddenCaptures.value) { after = showing(setOf(named.id)) }; delay(100)
        assertEquals("the page is told once they can be seen", project("旧案").id, after)
        assertEquals("the newest", LibraryGrouping.UNKNOWN_PROJECT, showing(setOf(named.id, unfiled.id)))
        assertEquals(listOf(named.id), LibraryGrouping.itemsIn(model.items.value, after, current).map { it.id })
        val here = old("乙的案件"); model.refresh()
        model.viewUnrecorded(model.hiddenCaptures.value); delay(100)
        assertEquals("stays where some are already on the page", current.id, showing(setOf(named.id, here.id)))
    }

    @Test fun viewingShowsOnlyTheBatchThatWasAskedAboutAndOnlyToThatAccount() = runBlocking {
        val first = old("旧案一")
        signIn("s-yi"); model.refresh()
        val question = model.hiddenCaptures.value
        val second = old("旧案二"); model.refresh()
        model.viewUnrecorded(question); delay(100)
        assertEquals(setOf(first.id), shown())
        assertEquals(setOf(second.id), model.hiddenCaptures.value.unrecorded)

        // Copying one keeps the copy in sight.
        runCatching { model.copy(model.items.value.single(), project("乙的案件")) } // ends at the upload job, which needs a real phone
        assertEquals(setOf("旧案一", "乙的案件"), model.items.value.map { it.project?.name }.toSet())

        signOut(); signIn("s-jia"); model.refresh()
        assertTrue("another account is asked again", shown().isEmpty())
        val before = model.hiddenCaptures.value
        model.viewUnrecorded(question); delay(100) // an answer that arrives after the account changed
        assertEquals(before, model.hiddenCaptures.value)
    }

    @Test fun aReceiptOfThisAccountBringsAnOldCaptureBackAndNothingElse() = runBlocking {
        val mine = old("甲的旧案", TransferState.uploaded); val theirs = old("乙的旧案", TransferState.uploaded)
        receipts[41] = mutableSetOf(mine.effectiveClientMediaId); receipts[42] = mutableSetOf(theirs.effectiveClientMediaId)
        signIn("s-jia"); model.refresh()
        assertTrue(shown().isEmpty())
        queue.checkDelivered(); model.refresh()
        assertEquals(setOf(mine.id), shown())
        assertEquals(setOf(theirs.id), model.hiddenCaptures.value.unrecorded)
        assertNull(store.loadAllAccounts().single { it.id == theirs.id }.accountScope)

        val n = asked.size
        queue.checkDelivered()
        assertEquals("an answered capture is not asked about again", n, asked.size)

        signOut(); signIn("s-yi"); queue.checkDelivered(); model.refresh()
        assertEquals(setOf(theirs.id), shown())
        assertTrue("甲's captures are never asked about for 乙", asked.filter { it.first == "s-yi" }.none { mine.effectiveClientMediaId in it.second })
    }

    @Test fun aReceiptThatArrivesAfterTheAccountChangedIsDropped() = runBlocking {
        val item = old("甲的旧案", TransferState.uploaded)
        receipts[41] = mutableSetOf(item.effectiveClientMediaId)
        signIn("s-jia")
        duringStatus = { duringStatus = {}; session.save("s-yi"); prefs.rememberVerifiedUser(42, "s-yi", host) }
        assertTrue(queue.checkDelivered().isEmpty())
        assertNull(store.loadAllAccounts().single().accountScope)
        assertEquals(TransferState.uploaded, store.loadAllAccounts().single().state)
    }

    @Test fun offlineBeforeTheAccountIsKnownSaysSoAndRetryBringsThemBack() = runBlocking {
        prefs.rememberVerifiedUser(41, "s-jia", host)
        val scope = ArchiveMoveAccount.binding(host, 41)
        val item = store.save(MediaKind.photo, tmp.newFile(), Instant.now(), null, project("甲的案件"), accountScope = scope)
        prefs = memoryPrefs() // the account of this session was never written down
        session.save("s-jia"); online = false
        launch(); model.refresh()
        assertTrue(shown().isEmpty())
        assertEquals(1, model.hiddenCaptures.value.verifying)
        val taken = shoot("刚拍的") // what is taken now is this session's own and is in sight
        assertEquals(setOf(taken.id), shown())

        var said = ""
        model.verifyAccount { said = it }
        withTimeout(3_000) { while (said.isEmpty()) delay(10) }
        online = true
        model.verifyAccount { fail(it) }
        withTimeout(3_000) { while (shown() != setOf(item.id, taken.id)) delay(10) }
        assertEquals(0, model.hiddenCaptures.value.verifying)
    }

    @Test fun aSingleAccountUserWhoUpdatesOfflineSeesALineInsteadOfAnEmptyLibrary() = runBlocking {
        old("从前的案件"); old(null)
        session.save("s-jia"); online = false
        launch(); model.refresh()
        assertEquals("never verified: waiting for the account", 2, model.hiddenCaptures.value.verifying)
        prefs.rememberVerifiedUser(41, "s-jia", host)
        launch(); model.refresh()
        assertEquals("verified before: older photos", 2, model.hiddenCaptures.value.unrecorded.size)
    }

    @Test fun capturesOfADeletedAccountStayOnThePhone() = runBlocking {
        signIn("s-jia"); online = false
        shoot("甲的案件")
        val before = originals()
        signOut(); online = true // the account is gone on the server; the phone only knows somebody else signs in
        signIn("s-yi"); model.refresh()
        assertEquals(1, model.hiddenCaptures.value.otherAccount)
        assertTrue(shown().isEmpty())
        assertEquals(before, originals())
    }

    // MARK: - Android stand-ins

    class TestApp : Application() {
        lateinit var files: File
        override fun getFilesDir(): File = files
        override fun getApplicationContext(): android.content.Context = this
        override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences = memoryShared()
    }

    companion object {
        /** Android's stub classes cannot be constructed in a JVM test. */
        private fun <T> bare(type: Class<T>): T {
            val unsafe = Class.forName("sun.misc.Unsafe")
            val instance = unsafe.getDeclaredField("theUnsafe").apply { isAccessible = true }.get(null)
            return type.cast(unsafe.getMethod("allocateInstance", Class::class.java).invoke(instance, type))!!
        }

        private fun memoryShared(): SharedPreferences {
            val values = java.util.concurrent.ConcurrentHashMap<String, Any>()
            lateinit var editor: SharedPreferences.Editor
            editor = Proxy.newProxyInstance(SharedPreferences.Editor::class.java.classLoader, arrayOf(SharedPreferences.Editor::class.java)) { _, method, args ->
                when (method.name) {
                    "remove" -> values.remove(args[0] as String)
                    "clear" -> values.clear()
                    "commit" -> return@newProxyInstance true
                    "apply" -> return@newProxyInstance null
                    else -> if (args[1] == null) values.remove(args[0] as String) else values[args[0] as String] = args[1]
                }
                editor
            } as SharedPreferences.Editor
            return Proxy.newProxyInstance(SharedPreferences::class.java.classLoader, arrayOf(SharedPreferences::class.java)) { _, method, args ->
                when (method.name) {
                    "edit" -> editor
                    "contains" -> values.containsKey(args[0] as String)
                    "getAll" -> values.toMap()
                    else -> if (args != null && args.size == 2) values[args[0] as String] ?: args[1] else null
                }
            } as SharedPreferences
        }

        internal fun memoryPrefs(): Prefs = bare(Prefs::class.java).also { p ->
            Prefs::class.java.getDeclaredField("prefs").apply { isAccessible = true }.set(p, memoryShared())
            Prefs::class.java.getDeclaredField("defaultRegion").apply { isAccessible = true }.set(p, AccountRegion.cn)
        }
    }
}
