package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.assistants.failureKey
import com.aiworkdeck.mobile.model.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.util.Locale

/** dev-board#3198: the maintenance answer, its sentence, the one probe and what keeps waiting meanwhile. */
@OptIn(ExperimentalCoroutinesApi::class)
class MaintenanceTest {
    @Rule @JvmField val tmp = TemporaryFolder()
    private lateinit var server: MockWebServer
    private val session = MemorySessionStore()
    private val origin get() = Maintenance.originOf(server.url("/"))
    private val china = ZoneId.of("Asia/Shanghai")
    private val now = Instant.parse("2027-01-02T15:00:00Z").toEpochMilli()   // 23:00 on 2 January in China

    @Before fun setUp() { server = MockWebServer().apply { start() }; session.save("account-a"); L10n.locale = "zh-Hans" }
    @After fun tearDown() { server.shutdown(); L10n.locale = "zh-Hans" }

    private fun body(until: String?) = """{"code":503,"maintenance":{"until":${until?.let { "\"$it\"" }}},"message":"synthetic"}"""
    private fun down(until: String? = null) = MockResponse().setResponseCode(503).setHeader("Retry-After", "60").setBody(body(until))
    private fun later() = tr("maintenance.later")

    // MARK: the answer

    @Test fun onlyA503WithAMaintenanceObjectCounts() {
        assertEquals(MaintenanceAnswer("2027-01-03T01:40:00+08:00"), maintenanceOf(503, body("2027-01-03T01:40:00+08:00")))
        assertEquals(MaintenanceAnswer(null), maintenanceOf(503, body(null)))
        assertEquals(MaintenanceAnswer(null), maintenanceOf(503, """{"maintenance":{}}"""))
        for (other in listOf("", "<html>", "[]", """{"code":503,"message":"正在维护"}""", """{"maintenance":true}""", """{"maintenance":null}""", """{"maintenance":[]}"""))
            assertNull(other, maintenanceOf(503, other))
        assertNull(maintenanceOf(200, body(null)))
        assertNull(maintenanceOf(502, body(null)))
    }

    // MARK: the sentence

    private fun line(until: String?, at: Long = now, language: String = "zh-Hans", zone: ZoneId = china): String {
        L10n.locale = language
        // The phone's pattern for the language; there is no phone here.
        return maintenanceLine(until, at, zone, Locale.forLanguageTag(language)) { if (language.startsWith("zh")) "M月d日" else "MMM d" }
    }

    @Test fun sentenceNamesTheTimeOnlyWhenItIsAhead() {
        assertEquals("正在维护，预计 23:40 恢复", line("2027-01-02T23:40:00+08:00"))
        assertEquals("Under maintenance. Expected back at 23:40.", line("2027-01-02T23:40:00+08:00", language = "en"))
        assertEquals("正在维护，预计 1月3日 01:40 恢复", line("2027-01-03T01:40:00+08:00"))
        assertEquals("Under maintenance. Expected back Jan 3, 01:40.", line("2027-01-03T01:40:00+08:00", language = "en"))
        // The phone's own zone, not the server's
        assertEquals("正在维护，预计 17:40 恢复", line("2027-01-03T01:40:00+08:00", zone = ZoneId.of("UTC")))
        for (none in listOf(null, "", "soon", "2027-01-03T01:40:00", "2027-01-03", "2027-01-02T22:59:00+08:00", "2027-01-02T23:00:00+08:00"))
            assertEquals("$none", "正在维护，稍后恢复", line(none))
        assertEquals("Under maintenance. Please try again later.", line(null, language = "en"))
    }

    // MARK: the state and its one probe

    private class Probe(var answer: Maintenance.Answer? = null) { var asked = 0 }
    private fun TestScope.maintenance(probe: Probe = Probe(), start: Long = now): Maintenance {
        val test = this
        return Maintenance(CoroutineScope(backgroundScope.coroutineContext), { start + test.currentTime }, { 0.5 }) { _, _ -> probe.asked++; probe.answer }
    }
    private fun Maintenance.hit(vararg answers: MockResponse): List<Result<Int>> {
        val client = wrap(OkHttpClient())
        return answers.map { server.enqueue(it); runCatching { client.newCall(Request.Builder().url(server.url("/x")).build()).execute().use { it.code } } }
    }

    @Test fun oneProbeHoweverManyRequestsAreRefused() = runTest {
        val probe = Probe(Maintenance.Answer(503, body(null), "90"))
        val m = maintenance(probe)
        assertTrue(m.hit(down(), down(), down()).all { it.exceptionOrNull() is MaintenanceException })
        assertEquals(later(), m.line(origin))
        advanceTimeBy(59_000); m.hit(down())   // must not put the probe off
        assertEquals(0, probe.asked)
        advanceTimeBy(1_001); assertEquals(1, probe.asked)
        advanceTimeBy(89_000); assertEquals(1, probe.asked)
        advanceTimeBy(1_001); assertEquals(2, probe.asked)   // Retry-After of the probe's own answer
    }

    @Test fun retryAndForegroundAskAtOnceAndNeverTwice() = runTest {
        val probe = Probe(Maintenance.Answer(503, body(null), "60"))
        val m = maintenance(probe)
        assertNull(m.probeNow(origin))   // not in maintenance: nothing to ask
        m.hit(down())
        m.probeNow(origin); m.probeNow(origin); runCurrent()
        assertEquals(1, probe.asked)
        advanceTimeBy(59_000); assertEquals(1, probe.asked)
        advanceTimeBy(1_001); assertEquals(2, probe.asked)
    }

    @Test fun gatewayErrorsAndNoNetworkAreNotTheEnd() = runTest {
        val probe = Probe()
        val m = maintenance(probe)
        m.hit(down())
        m.probeNow(origin); runCurrent(); assertNotNull(m.line(origin))   // no answer
        for (status in listOf(502, 504)) {
            probe.answer = Maintenance.Answer(status, "", null)
            m.probeNow(origin); runCurrent(); assertNotNull("$status", m.line(origin))
            m.hit(MockResponse().setResponseCode(status)); assertNotNull("$status", m.line(origin))
        }
        probe.answer = Maintenance.Answer(200, "{}", null)
        m.probeNow(origin); runCurrent()
        assertNull(m.line(origin))
        val asked = probe.asked
        advanceTimeBy(600_000); assertEquals(asked, probe.asked)   // over: nobody keeps asking
    }

    @Test fun anyOrdinaryAnswerEndsIt() = runTest {
        for (status in listOf(200, 401, 404, 500, 503)) {
            val m = maintenance()
            m.hit(down()); assertNotNull(m.line(origin))
            assertEquals(status, m.hit(MockResponse().setResponseCode(status).setBody("{}")).single().getOrNull())
            assertNull("$status", m.line(origin))
        }
    }

    @Test fun addressesAreKeptApart() = runTest {
        val m = maintenance()
        m.hit(down())
        assertNull(m.line("https://other.example:443"))
    }

    @Test fun sentenceChangesByItselfOnceTheTimeHasPassed() = runTest {
        val m = maintenance()
        val until = Instant.ofEpochMilli(now + 20_000).toString()
        val e = m.hit(down(until)).single().exceptionOrNull()!!
        assertNotEquals(later(), m.line(origin))
        assertEquals(m.line(origin), userFacingMessage(e, "fallback"))
        advanceTimeBy(20_001)
        assertEquals(later(), m.line(origin))
        assertTrue(m.isLine(e.message)); assertTrue(m.isLine(later())); assertFalse(m.isLine(tr("error.network"))); assertFalse(m.isLine(null))
    }

    @Test fun theProbeCarriesNoSession() = runTest {
        val m = Maintenance()
        m.hit(down()); server.takeRequest()
        server.enqueue(MockResponse().setBody("{}"))
        m.probeNow(origin)!!.join()
        val asked = server.takeRequest()
        assertEquals("GET /api/health/ready", asked.method + " " + asked.path)
        assertNull(asked.getHeader("X-Session-Id"))
        assertNull(m.line(origin))
    }

    // MARK: every request of the account's server

    private fun backend(m: Maintenance) = Backend({ origin }, session, maintenance = m)

    @Test fun everyRequestSaysMaintenanceAndKeepsTheSession() = runTest {
        val m = maintenance()
        val b = backend(m)
        val file = tmp.newFile().apply { writeText("x") }
        val move = ArchiveMoveAccount("acct", origin, "s-1")
        val calls = listOf<Pair<String, suspend () -> Unit>>(
            "list" to { b.myProjects() }, "post" to { b.deleteAccount() }, "me" to { b.me() }, "calendar" to { b.personalCalendar() },
            "report" to { b.assistantReport(1) }, "assistants" to { b.assistantsCall("assistants", null) },
            "photo" to { b.avatarBytes("/photo.png") }, "snapshot" to { b.accountSnapshot().personalStatus() },
            "upload" to { b.upload(file, "d", "p", "c", "f", "photo", "2026-01-01T00:00:00Z") {} },
            "files" to { b.projectFiles(tmp.newFolder()).files(RelayProject("cloud", key = "1", name = "n", projectUid = "u")) },
        )
        for ((name, call) in calls) {
            server.enqueue(down())
            val e = runCatching { call() }.exceptionOrNull()
            assertTrue("$name: $e", e is MaintenanceException)
            assertEquals(later(), userFacingMessage(e!!))
        }
        assertEquals("account-a", session.current())
        assertEquals(later(), b.maintenanceLine())
    }

    @Test fun ordinary503And401StayAsTheyWere() = runTest {
        val b = backend(maintenance())
        server.enqueue(MockResponse().setResponseCode(503).setBody("""{"code":503,"message":"正在维护"}"""))
        val busy = runCatching { b.myProjects() }.exceptionOrNull()
        assertEquals(503, (busy as ApiError).code)
        assertEquals(tr("error.server", mapOf("code" to 503)), userFacingMessage(busy))
        assertNull(b.maintenanceLine())
        server.enqueue(MockResponse().setBody("""{"code":4010,"message":"x"}"""))
        val out = runCatching { b.myProjects() }.exceptionOrNull()
        assertTrue(out is Unauthorized)
        assertEquals(tr("error.unauthorized"), userFacingMessage(out!!))
        assertNull(session.current())
    }

    @Test fun assistantsSayMaintenanceNotAFailure() = runTest {
        val b = backend(maintenance())
        server.enqueue(down())
        val reply = AssistantsService(b::assistantsCall).list(null)
        assertEquals(AssistantsFailure.maintenance, (reply as AssistantsReply.Failed).reason)
        assertEquals("maintenance.later", failureKey(reply.reason, "x"))
    }

    // MARK: uploads

    private fun store() = EvidenceStore(tmp.newFolder(), DeviceFacts("Pixel 8", "14", "1.0.0"))
    private val project = RelayProject(deviceId = "dev-1", key = "proj-1", name = "现场勘验")
    private suspend fun EvidenceStore.photo(name: String): CaptureItem =
        save(MediaKind.photo, tmp.newFile(name).apply { writeText(name) }, Instant.parse("2026-01-01T00:00:00Z"), null, project)

    private class Uploads(val m: Maintenance, val b: Backend) : Uploader {
        var sent = 0
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            sent++
            return b.upload(item.localFile, project.deviceId, project.key, item.manifest.clientMediaId, fileName, "photo", item.manifest.capturedAt, onProgress = onProgress)
        }
        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
        override suspend fun persistentCloudWritable() = CloudWritable.yes
    }

    @Test fun uploadWaitsWithoutCountingAndGoesOutAfterwards() = runTest {
        val store = store(); val m = maintenance(); val b = backend(m); val uploads = Uploads(m, b)
        val queue = UploadQueue(store, uploads, maintenance = b::maintenanceLine)
        repeat(2) { store.photo("p$it.jpg") }
        server.enqueue(down())
        assertEquals(KickResult.hasMoreWaiting, queue.kick())
        val held = store.loadAllAccounts()
        assertTrue(held.all { it.state == TransferState.waiting && it.lastError == null })
        assertEquals(0L, queue.nextAutoKickAt)
        repeat(5) { queue.autoKick(); queue.kick() }
        assertEquals("nothing is sent meanwhile", 1, uploads.sent)
        // Over. An ordinary failure now is the first one: 60 seconds, not later.
        m.hit(MockResponse().setBody("{}"))
        repeat(2) { server.enqueue(MockResponse().setBody("""{"code":0,"id":1,"clientMediaId":"c","delivered":false}""")) }
        assertEquals(KickResult.done, queue.kick())
        assertTrue(store.loadAllAccounts().all { it.state == TransferState.uploaded })
    }

    @Test fun ordinary503StillCountsAsAFailedUpload() = runTest {
        val store = store(); val m = maintenance(); val b = backend(m)
        val queue = UploadQueue(store, Uploads(m, b), maintenance = b::maintenanceLine)
        store.photo("p.jpg")
        server.enqueue(MockResponse().setResponseCode(503))
        queue.kick()
        assertEquals(TransferState.failed, store.loadAllAccounts().single().state)
        assertTrue(queue.nextAutoKickAt > 0)
    }

    // 502: the server may have taken the request already.

    @Test fun a502IsNotMaintenanceAndAskingPayingAndDeletingAreSentOnce() = runTest {
        val b = backend(maintenance())
        val calls = listOf<Triple<String, String, suspend () -> Unit>>(
            Triple("delete", "/api/auth/account/delete") { b.deleteAccount() },
            Triple("pay", "/api/mobile/billing/recharge") { b.billingRecharge(100, "k") },
            Triple("ask", "/assistant/chat") { b.personalChat(PersonalQuestion(message = "synthetic")) },
            Triple("ask an assistant", "/assistants/1/chat") {
                val reply = AssistantsService(b::assistantsCall).send(null, 1, "r-1", null, "synthetic")
                assertNotEquals(AssistantsFailure.maintenance, (reply as AssistantsReply.Failed).reason)
                throw ApiError(502, tr("error.server", mapOf("code" to 502)))
            },
        )
        // Every answer is a 502, so a second attempt would show up in the count.
        val asked = java.util.concurrent.CopyOnWriteArrayList<String>()
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                asked += request.path!!
                return if (request.path!!.endsWith("/cloud-state")) MockResponse().setResponseCode(404) else MockResponse().setResponseCode(502).setBody("<html>")
            }
        }
        for ((name, path, call) in calls) {
            asked.clear()
            val e = runCatching { call() }.exceptionOrNull()
            assertTrue("$name: $e", e != null && e !is MaintenanceException)
            assertNotEquals(name, later(), userFacingMessage(e!!))
            advanceTimeBy(600_000); runCurrent()
            assertEquals("$name: $asked", 1, asked.count { it.contains(path) })
            assertNull(name, b.maintenanceLine())
        }
        assertEquals("account-a", session.current())
    }

    @Test fun a502OnAnUploadIsAnOrdinaryFailureSentAgainUnderTheSameId() = runTest {
        val store = store(); val m = maintenance(); val b = backend(m); var clock = now
        val queue = UploadQueue(store, Uploads(m, b), clock = { clock }, maintenance = b::maintenanceLine)
        val id = store.photo("p.jpg").manifest.clientMediaId
        server.enqueue(MockResponse().setResponseCode(502).setBody("<html>"))
        queue.kick()
        assertEquals(TransferState.failed, store.loadAllAccounts().single().state)
        assertNull(b.maintenanceLine())
        clock = queue.nextAutoKickAt + 1
        server.enqueue(MockResponse().setBody("""{"code":0,"id":1,"clientMediaId":"c","delivered":false}"""))
        queue.autoKick()
        assertEquals(TransferState.uploaded, store.loadAllAccounts().single().state)
        assertEquals(2, server.requestCount)
        repeat(2) { assertTrue(server.takeRequest().body.readUtf8().contains(id)) }
    }

    // Three bodies of a 502: only the one with the reason says "may already be done"; an upload treats them alike.

    @Test fun a502WithTheReasonSaysItMayAlreadyBeDone() = the502("""{"code":502,"message":"server text","reason":"maybe_processed"}""", says = true)
    @Test fun a502WithoutAReasonIsAnOrdinaryError() = the502("""{"code":502,"message":"server text"}""", says = false)
    @Test fun a502ThatIsNotJsonIsAnOrdinaryError() = the502("<html>maybe_processed</html>", says = false)

    private fun the502(body: String, says: Boolean) = runTest {
        val store = store(); val m = maintenance(); val b = backend(m)
        val asked = java.util.concurrent.CopyOnWriteArrayList<String>()
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                if (request.method != "GET") asked += request.path!!
                return if (request.path!!.endsWith("/cloud-state")) MockResponse().setResponseCode(404) else MockResponse().setResponseCode(502).setBody(body)
            }
        }
        val sentence = "请求可能已经处理，请先刷新确认，再决定要不要重试。"
        for ((name, call) in listOf<Pair<String, suspend () -> Unit>>(
            "ask" to { b.personalChat(PersonalQuestion(message = "synthetic")) },
            "pay" to { b.billingRecharge(100, "k") },
            "delete" to { b.deleteAccount() },
        )) {
            val e = runCatching { call() }.exceptionOrNull()
            assertTrue("$name: $e", e is ApiError && e.code == 502)
            if (says) assertEquals(name, sentence, userFacingMessage(e!!)) else assertNotEquals(name, sentence, userFacingMessage(e!!))
            assertEquals(name, if (says) sentence else tr("backup.error"), com.aiworkdeck.mobile.design.maintenanceOr(e, "backup.error"))
        }
        val reply = AssistantsService(b::assistantsCall).send(null, 1, "r-1", null, "synthetic") as AssistantsReply.Failed
        assertEquals(if (says) AssistantsFailure.maybeProcessed else AssistantsFailure.other, reply.reason)
        // Nothing was asked to be done by a request that only reads.
        assertNotEquals(sentence, userFacingMessage(runCatching { b.personalStatus() }.exceptionOrNull()!!))
        // A move keeps its own sentence and its status, so it is counted like an upload.
        val move = runCatching { Backend.decodeMoveResponse(body, 502, registration = true) }.exceptionOrNull() as ApiError
        assertEquals(502, move.code); assertNotEquals(sentence, move.message)
        if (says) assertEquals(tr("queue.moveUnavailable"), move.message)
        assertEquals("$asked", 4, asked.size)   // each of them once

        store.photo("p.jpg")
        UploadQueue(store, Uploads(m, b), clock = { now }, maintenance = b::maintenanceLine).kick()
        val row = store.loadAllAccounts().single()
        assertEquals(TransferState.failed, row.state); assertEquals(1, row.gatewayFailures); assertNotEquals(sentence, row.lastError)
        assertNull(b.maintenanceLine()); assertEquals("account-a", session.current())
    }

    /** Asking for the cloud AI consent comes before the upload; a 502 there is not one of the upload's own. */
    @Test fun a502BeforeTheUploadIsNotCountedAsOneOfTheUpload() = runTest {
        val store = store(); val b = backend(maintenance()); val prefs = AccountLibraryTest.memoryPrefs()
        prefs.setOrganizeCaptures(b.personalAccountScope(), true)
        val item = store.save(MediaKind.photo, tmp.newFile("p.jpg").apply { writeText("p") }, Instant.parse("2026-01-01T00:00:00Z"), null, project,
            captureSession = UploadAccounts.stamp(b, prefs).captureSession)
        val asked = java.util.concurrent.CopyOnWriteArrayList<String>()
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                asked += request.path!!
                return MockResponse().setResponseCode(if (request.path!!.endsWith("/cloud-state")) 404 else 502).setBody("<html>")
            }
        }
        val e = runCatching { BackendUploader(b, prefs).upload(item, project, "p.jpg") {} }.exceptionOrNull()
        assertTrue("$asked", asked.any { it.endsWith("/ai-consent") })
        assertTrue("$asked", asked.none { it.endsWith("/api/mobile/media") })
        assertTrue("$e", e is ApiError && e.code != 502)
    }

    private class Failing(var error: Exception?) : Uploader {
        val sent = mutableListOf<String>()
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            sent += item.effectiveClientMediaId
            throw error ?: return UploadResult(0, 1, item.effectiveClientMediaId, false)
        }
        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
        override suspend fun persistentCloudWritable() = CloudWritable.yes
    }

    @Test fun a502IsSentAgainThreeTimesThenStopsAndTheCountOutlivesTheApp() = runTest {
        val root = tmp.newFolder()
        fun reopened() = EvidenceStore(root, DeviceFacts("Pixel 8", "14", "1.0.0"))
        val gateway = ApiError(502, "synthetic 502")
        val uploads = Failing(gateway)
        val id = reopened().photo("p.jpg").manifest.clientMediaId
        // The app is opened again before every round, so nothing held in memory can be what stops it.
        suspend fun round(error: Exception): CaptureItem {
            uploads.error = error
            val store = reopened()
            UploadQueue(store, uploads).autoKick()
            return store.loadAllAccounts().single()
        }
        repeat(3) { n ->
            val row = round(gateway)
            assertEquals(n + 1, row.gatewayFailures); assertEquals("synthetic 502", row.lastError)
            // No network and maintenance take none of the three.
            assertEquals(n + 1, round(IOException("offline")).gatewayFailures)
            assertEquals(n + 1, round(MaintenanceException("synthetic")).gatewayFailures)
        }
        val stopped = round(gateway)
        assertEquals(TransferState.failed, stopped.state)
        assertEquals("没有传上，可以手动重试。", stopped.lastError)
        val sent = uploads.sent.size
        repeat(3) { round(gateway) }
        assertEquals("nothing goes out by itself any more", sent, uploads.sent.size)
        val store = reopened(); val queue = UploadQueue(store, uploads)
        assertFalse(queue.hasRetryableFailed())
        // By hand: the same capture, and three more of its own.
        queue.retryFailed()
        assertEquals(sent + 1, uploads.sent.size)
        assertEquals(1, store.loadAllAccounts().single().gatewayFailures)
        uploads.error = null
        queue.retryFailed()
        assertEquals(TransferState.uploaded, store.loadAllAccounts().single().state)
        assertEquals(setOf(id), uploads.sent.toSet())
    }

    // MARK: still being organized

    private val organizing = """{"code":1,"reason":"CAPTURE_ORGANIZING","message":"server text"}"""
    private fun answer(body: String) { server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
        override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest) =
            if (request.path!!.endsWith("/cloud-state")) MockResponse().setResponseCode(404) else MockResponse().setBody(body)
    } }
    private val done = """{"code":0,"id":1,"clientMediaId":"c","delivered":false}"""
    /** Uploads through the real [Backend], noting which capture went out. */
    private class Sent(val b: Backend) : Uploader {
        val ids = mutableListOf<String>()
        var last: UploadResult? = null
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            ids += item.effectiveClientMediaId
            return b.upload(item.localFile, project.deviceId, project.key, item.effectiveClientMediaId, fileName, "photo", item.manifest.capturedAt, onProgress = onProgress).also { last = it }
        }
        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
        override suspend fun persistentCloudWritable() = CloudWritable.yes
    }
    private val mine = UploadAccount("acct-1", "s-1")
    private fun hold(item: CaptureItem, at: Long) = UploadAccounts.hold(item, CaptureStamp(mine.binding, mine.session), at)
    private suspend fun EvidenceStore.mine(name: String) =
        save(MediaKind.photo, tmp.newFile(name).apply { writeText(name) }, Instant.parse("2026-01-01T00:00:00Z"), null, project, accountScope = mine.binding)

    @Test fun anUploadStillBeingOrganizedIsNotAFailureAndGoesAgainOnlyByHand() = runTest {
        assertFalse("off by default", Organizing.autoResend)
        val root = tmp.newFolder(); var clock = now
        fun reopened() = EvidenceStore(root, DeviceFacts("Pixel 8", "14", "1.0.0"))
        val sent = Sent(backend(maintenance()))
        fun queue() = UploadQueue(reopened(), sent, clock = { clock }, account = { mine })
        val ids = listOf(reopened().mine("a.jpg"), reopened().mine("b.jpg")).map { it.manifest.clientMediaId }.toSet()
        answer(organizing)
        assertEquals(KickResult.done, queue().kick())
        assertEquals("one does not hold up the other", ids, sent.ids.toSet()); assertEquals(2, sent.ids.size)
        for (item in reopened().loadAllAccounts()) {
            assertEquals(TransferState.waiting, item.state); assertEquals(0, item.gatewayFailures); assertNull(item.lastError)
            assertEquals(UploadHold.organizing, hold(item, clock)); assertTrue(item.localFile.exists())
        }
        assertEquals("还在整理，稍后再看。", tr("queue.stillOrganizing"))
        repeat(4) { clock += 3_600_000; queue().autoKick(); queue().kick(); assertFalse(queue().hasWaiting()) }
        assertEquals("nothing goes out by itself, not even after reopening", 2, sent.ids.size)
        // By hand, and again while it is still being organized: the same id every time.
        queue().retryFailed()
        assertEquals(4, sent.ids.size)
        assertTrue(reopened().loadAllAccounts().all { hold(it, clock) == UploadHold.organizing })
        answer(done); queue().retryFailed()
        assertTrue(reopened().loadAllAccounts().all { it.state == TransferState.uploaded && it.organizingSince == null })
        assertEquals(6, sent.ids.size); assertEquals(ids, sent.ids.toSet())
    }

    @Test fun sentAgainAndNotOrganizedItSaysTheOriginalIsSavedAndNeverGoesOutAgain() = runTest {
        val root = tmp.newFolder(); var clock = now
        fun reopened() = EvidenceStore(root, DeviceFacts("Pixel 8", "14", "1.0.0"))
        val sent = Sent(backend(maintenance()))
        fun queue() = UploadQueue(reopened(), sent, clock = { clock }, account = { mine })
        val id = reopened().mine("a.jpg").effectiveClientMediaId
        answer(organizing); queue().kick()
        // What the server answers once an organizing that ran out of time is sent again.
        answer("""{"code":0,"id":1,"clientMediaId":"c","delivered":false,"organization":{"state":"failed","originalName":"a.jpg","fileName":"a.jpg","tags":[]}}""")
        queue().retryFailed()
        val item = reopened().loadAllAccounts().single()
        assertEquals(TransferState.uploaded, item.state); assertNull(item.lastError); assertNull(item.organizingSince); assertNull(hold(item, clock))
        assertEquals("原件已按原名保存，未自动整理", sent.last!!.organization!!.caption)
        repeat(3) { clock += 3_600_000; queue().autoKick(); queue().kick(); queue().retryFailed() }
        assertEquals(listOf(id, id), sent.ids)
    }

    @Test fun withTheSwitchOnItGoesAgainFurtherAndFurtherApartAndStopsAfterTenMinutes() = runTest {
        Organizing.autoResend = true
        try {
            val store = store(); var clock = now
            val sent = Sent(backend(maintenance()))
            val queue = UploadQueue(store, sent, clock = { clock }, account = { mine })
            store.mine("a.jpg"); answer(organizing); queue.autoKick()
            val sentAt = mutableListOf(0)
            for (s in 5..1800 step 5) {
                clock = now + s * 1000L
                val before = sent.ids.size
                queue.autoKick()
                if (sent.ids.size > before) sentAt += s
                assertEquals("$s", if (s >= 600) UploadHold.organizing else null, hold(store.loadAllAccounts().single(), clock))
            }
            assertEquals(listOf(0, 30, 60, 120, 240, 360, 480), sentAt)
            assertEquals(0, store.loadAllAccounts().single().gatewayFailures)
            // By hand it starts over; then it is found finished.
            queue.retryFailed()
            answer(done); clock += 30_000; queue.autoKick()
            assertEquals(TransferState.uploaded, store.loadAllAccounts().single().state)
            assertEquals(1, sent.ids.toSet().size)
        } finally { Organizing.autoResend = false }
    }

    @Test fun theSameWordsWithoutTheReasonStayAnOrdinaryFailure() = runTest {
        val store = store(); store.mine("a.jpg")
        answer("""{"code":1,"message":"这份采集正在整理，请稍后使用同一采集重试"}""")
        UploadQueue(store, Sent(backend(maintenance())), clock = { now }, account = { mine }).kick()
        val item = store.loadAllAccounts().single()
        assertEquals(TransferState.failed, item.state); assertNull(item.organizingSince)
    }

    /** Answers a move as the server would, one step 502 at a time. */
    private class Moves : ArchiveMoveService {
        var register: Exception? = null; var retry: Exception? = null; var upload: Exception? = null; var status: Exception? = null
        val asked = mutableListOf<String>()
        private fun answer(step: String, move: ArchiveMove, error: Exception?): ArchiveMoveReply {
            asked += "$step ${move.requestId} ${move.targetClientMediaId}"
            error?.let { throw it }
            return ArchiveMoveReply(move.requestId, ArchiveMoveStatus.waitingTarget, move.targetClientMediaId)
        }
        override suspend fun registerMove(move: ArchiveMove, account: ArchiveMoveAccount) = answer("register", move, register)
        override suspend fun moveStatus(move: ArchiveMove, account: ArchiveMoveAccount) = answer("status", move, status)
        override suspend fun retryMove(move: ArchiveMove, account: ArchiveMoveAccount) = answer("retry", move, retry)
        override suspend fun uploadMoveTarget(item: CaptureItem, move: ArchiveMove, account: ArchiveMoveAccount) { answer("upload", move, upload) }
    }

    /** The switch is off: a registration or a retry answered 502 is never sent again by itself. */
    @Test fun a502OnAMoveRequestStopsAtOnceAndGoesAgainOnlyByHand() = runTest {
        assertFalse("off by default", ArchiveMoveQueue.autoResend)
        val root = tmp.newFolder()
        fun reopened() = EvidenceStore(root, DeviceFacts("Pixel 8", "14", "1.0.0"))
        val item = reopened().let { store ->
            store.save(MediaKind.photo, tmp.newFile("m.jpg").apply { writeText("m") }, Instant.parse("2026-01-01T00:00:00Z"), null, project.copy(projectUid = "uid-a"))
                .also { store.updateState(it.id, TransferState.uploading); store.updateState(it.id, TransferState.uploaded, progress = 1.0) }
        }
        val moves = Moves(); val gateway = ApiError(502, "synthetic 502")
        fun queue() = ArchiveMoveQueue(reopened(), moves) { ArchiveMoveAccount("acct-1", "https://example.test", "s-1") }
        suspend fun round(): ArchiveMove { queue().kick(); return reopened().archiveMoveItem(item.id)!!.archiveMove!! }
        suspend fun stopsAt(asked: Int) = repeat(3) {
            val move = round()
            assertEquals(ArchiveMoveStatus.failed, move.status); assertFalse(move.retryRequested); assertEquals("synthetic 502", move.lastError)
            assertEquals(asked, moves.asked.size)
        }
        moves.register = gateway; moves.retry = gateway
        queue().begin(item.id, RelayProject(deviceId = "dev-2", key = "p-2", name = "乙案", projectUid = "uid-b"))
        stopsAt(1)
        queue().retry(item.id); stopsAt(2)
        // Registered now, and the capture itself is sent again as often as any upload.
        moves.register = null; moves.upload = gateway
        queue().retry(item.id)
        repeat(3) { assertEquals(ArchiveMoveStatus.waitingTarget, round().status) }
        assertEquals(ArchiveMoveStatus.failed, round().status)
        val sent = moves.asked.size
        queue().retry(item.id); stopsAt(sent + 1)
        moves.retry = null; moves.upload = null
        queue().retry(item.id); assertTrue(round().targetUploaded)
        assertEquals("one request number and one capture number throughout", 1, moves.asked.map { it.substringAfter(' ') }.toSet().size)
    }

    @Test fun withTheSwitchOnA502OnAMoveIsSentAgainThreeTimesInAllThenWaitsForTheUser() = runTest {
        ArchiveMoveQueue.autoResend = true
        try { threeTimesInAll() } finally { ArchiveMoveQueue.autoResend = false }
    }

    private suspend fun threeTimesInAll() {
        val root = tmp.newFolder()
        fun reopened() = EvidenceStore(root, DeviceFacts("Pixel 8", "14", "1.0.0"))
        val item = reopened().let { store ->
            store.save(MediaKind.photo, tmp.newFile("m.jpg").apply { writeText("m") }, Instant.parse("2026-01-01T00:00:00Z"), null, project.copy(projectUid = "uid-a"))
                .also { store.updateState(it.id, TransferState.uploading); store.updateState(it.id, TransferState.uploaded, progress = 1.0) }
        }
        val moves = Moves(); val gateway = ApiError(502, "synthetic 502")
        fun queue() = ArchiveMoveQueue(reopened(), moves) { ArchiveMoveAccount("acct-1", "https://example.test", "s-1") }
        suspend fun round(): ArchiveMove { queue().kick(); return reopened().archiveMoveItem(item.id)!!.archiveMove!! }
        queue().begin(item.id, RelayProject(deviceId = "dev-2", key = "p-2", name = "乙案", projectUid = "uid-b"))
        // One count for the whole move: two at the registration, two at the capture.
        moves.register = gateway
        assertEquals(1, round().gatewayFailures)
        moves.register = IOException("offline"); assertEquals(1, round().gatewayFailures)
        moves.register = MaintenanceException("synthetic"); assertEquals(1, round().gatewayFailures)
        moves.register = gateway; assertEquals(2, round().gatewayFailures)
        moves.register = null; moves.upload = gateway
        assertEquals(3, round().gatewayFailures)
        moves.status = gateway; assertEquals("only asking is not counted", 3, round().gatewayFailures)
        moves.status = null
        val stopped = round()
        assertEquals(ArchiveMoveStatus.failed, stopped.status); assertEquals("synthetic 502", stopped.lastError); assertTrue(stopped.registered)
        val sent = moves.asked.size
        repeat(3) { round() }
        assertEquals("nothing goes out by itself any more", sent, moves.asked.size)
        // By hand, four times 502 again.
        moves.retry = gateway
        queue().retry(item.id)
        repeat(3) { assertEquals(it + 1, round().gatewayFailures) }
        assertEquals(ArchiveMoveStatus.failed, round().status)
        assertEquals(sent + 4, moves.asked.size)
        round(); assertEquals(sent + 4, moves.asked.size)
        moves.retry = null; moves.upload = null
        queue().retry(item.id)
        assertTrue(round().targetUploaded)
        assertEquals("one request number and one capture number throughout", 1, moves.asked.map { it.substringAfter(' ') }.toSet().size)
    }

    @Test fun aMoveAnswerSaysItWasA502() {
        for (registration in listOf(true, false)) for (body in listOf("<html>", """{"code":502,"message":"x"}""")) {
            assertEquals(502, (runCatching { Backend.decodeMoveResponse(body, 502, registration) }.exceptionOrNull() as ApiError).code)
            assertEquals(1, (runCatching { Backend.decodeMoveResponse(body, 504, registration) }.exceptionOrNull() as ApiError).code)
        }
    }

    @Test fun retryDuringMaintenanceNamesItInsteadOfTheAccount() = runTest {
        val store = store()
        val queue = UploadQueue(store, Uploads(maintenance(), backend(maintenance())), account = { null }, maintenance = { "synthetic" })
        assertTrue(runCatching { queue.retryPlan(null) }.exceptionOrNull() is MaintenanceException)
    }

    @Test fun moveWaitsWithoutAnError() = runTest {
        val store = store()
        val service = object : ArchiveMoveService {
            var asked = 0
            override suspend fun registerMove(move: ArchiveMove, account: ArchiveMoveAccount): ArchiveMoveReply { asked++; throw MaintenanceException("synthetic") }
            override suspend fun moveStatus(move: ArchiveMove, account: ArchiveMoveAccount) = error("not registered")
            override suspend fun retryMove(move: ArchiveMove, account: ArchiveMoveAccount) = error("not registered")
            override suspend fun uploadMoveTarget(item: CaptureItem, move: ArchiveMove, account: ArchiveMoveAccount) = error("not registered")
        }
        val queue = ArchiveMoveQueue(store, service) { ArchiveMoveAccount("acct-1", "https://example.test", "s-1") }
        val target = RelayProject(deviceId = "dev-2", key = "p-2", name = "乙案", projectUid = "uid-b")
        for (name in listOf("a.jpg", "b.jpg")) {
            val item = store.save(MediaKind.photo, tmp.newFile(name).apply { writeText(name) }, Instant.parse("2026-01-01T00:00:00Z"), null, project.copy(projectUid = "uid-a"))
            store.updateState(item.id, TransferState.uploading); store.updateState(item.id, TransferState.uploaded, progress = 1.0)
            queue.begin(item.id, target)
        }
        queue.kick()
        assertEquals("the round stops at the first", 1, service.asked)
        assertTrue(store.loadAllAccounts().all { it.archiveMove?.lastError == null && it.archiveMove?.registered == false })
    }
}
