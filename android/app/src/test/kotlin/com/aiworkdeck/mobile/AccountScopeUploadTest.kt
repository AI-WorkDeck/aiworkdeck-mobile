// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.CloudEpoch
import com.aiworkdeck.mobile.services.CloudWritable
import com.aiworkdeck.mobile.services.CloudWriteGeneration
import com.aiworkdeck.mobile.services.DeviceFacts
import com.aiworkdeck.mobile.services.EvidenceStore
import com.aiworkdeck.mobile.services.MediaStatus
import com.aiworkdeck.mobile.services.UploadAccount
import com.aiworkdeck.mobile.services.UploadAccounts
import com.aiworkdeck.mobile.services.UploadHold
import com.aiworkdeck.mobile.services.UploadQueue
import com.aiworkdeck.mobile.services.UploadResult
import com.aiworkdeck.mobile.services.Uploader
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant

/**
 * dev-board#2949: every capture remembers the account it was taken under; the queue only sends the
 * current account's captures, and a capture with no recorded account is sent only after the user confirms.
 */
class AccountScopeUploadTest {
    @Rule @JvmField val tmp = TemporaryFolder()

    private val accountA = UploadAccount(binding = "binding-a", session = "session-a")
    private val accountB = UploadAccount(binding = "binding-b", session = "session-b")
    private val beforeLaunch = Instant.parse("2026-01-01T00:00:00Z")
    private fun project(name: String = "现场勘验") = RelayProject(deviceId = "dev-1", deviceName = null, key = "key-$name", name = name)
    private fun photo(name: String = "p.jpg"): File = tmp.newFile(name).apply { writeText(name) }
    private fun facts() = DeviceFacts("test", "test", "test")

    /** The server side: /api/auth/me and /cloud-state, as the cloud epoch gate sees them. */
    private inner class Server(var userId: Long = 41, var epoch: Int? = 3) {
        val client: OkHttpClient = OkHttpClient.Builder().addInterceptor { chain ->
            val path = chain.request().url.encodedPath
            val (code, body) = when {
                path == "/api/auth/me" -> 200 to "{\"code\":0,\"data\":{\"id\":$userId}}"
                epoch == null -> 404 to "{}" // server without postpaid billing
                else -> 200 to "{\"cloudAccess\":{\"epoch\":$epoch}}"
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("OK").body(body.toResponseBody()).build()
        }.build()
    }

    /** Sends each upload through the real cloud epoch gate, like BackendUploader does. */
    private class EpochUploader(val server: () -> OkHttpClient) : Uploader {
        val sent = mutableListOf<String>()
        val epochHeaders = mutableListOf<String?>()
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            val request = Request.Builder().url("https://addin.aiworkdeck.com/api/mobile/media").header("X-Session-Id", "s")
                .post("".toRequestBody()).build()
            val authorized = CloudEpoch.authorize(request, server(), expectedGeneration = currentCoroutineContext()[CloudWriteGeneration]?.value)
            epochHeaders += authorized.header("X-Cloud-Epoch")
            sent += item.id
            return UploadResult(code = 0, id = 1, clientMediaId = item.manifest.clientMediaId, delivered = false)
        }
        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
    }

    private fun epochDir() = tmp.newFolder()

    // a. Same account, a capture from before the update/launch: after a cold start it is sent.
    @Test fun sameAccountOldCaptureUploadsAfterColdStart() = runBlocking {
        val root = tmp.newFolder()
        val server = Server()
        val first = EvidenceStore(root, facts())
        CloudEpoch.configure(epochDir(), first)
        val item = first.save(MediaKind.photo, photo(), beforeLaunch, null, project(), accountScope = accountA.binding)

        val restarted = EvidenceStore(root, facts())
        CloudEpoch.configure(epochDir(), restarted, launch = Instant.now())
        val uploader = EpochUploader { server.client }
        UploadQueue(restarted, uploader, account = { accountA }).kick()

        assertEquals(listOf(item.id), uploader.sent)
        assertEquals(listOf<String?>("3"), uploader.epochHeaders)
        assertEquals(TransferState.uploaded, restarted.loadAllAccounts().single().state)
    }

    // b. A takes a photo, B signs in: B's account receives nothing; back on A it goes out.
    @Test fun otherAccountsCaptureWaitsUntilItsAccountIsBack() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        val server = Server()
        CloudEpoch.configure(epochDir(), store)
        val item = store.save(MediaKind.photo, photo(), Instant.now(), null, project(), accountScope = accountA.binding)
        var current = accountB
        val uploader = EpochUploader { server.client }
        val queue = UploadQueue(store, uploader, account = { current })

        CloudEpoch.accountChanged()   // what signing in as B does
        queue.kick()
        assertTrue(uploader.sent.isEmpty())
        val held = store.loadAllAccounts().single()
        assertEquals(TransferState.waiting, held.state)
        assertFalse(held.cloudResumeRequired)
        assertFalse(queue.hasWaiting())
        assertFalse(queue.hasRetryableFailed())
        val plan = queue.retryPlan(null)
        assertEquals(1, plan.skippedOtherAccount)
        assertTrue(plan.ready.isEmpty() && plan.needsConfirmation.isEmpty())

        current = accountA
        CloudEpoch.accountChanged()   // back to A
        queue.kick()
        assertEquals(listOf(item.id), uploader.sent)
        assertEquals(TransferState.uploaded, store.loadAllAccounts().single().state)
    }

    // c. The server's epoch really changed: the upload is still paused and nothing is sent.
    @Test fun changedServerEpochStillPauses() = runBlocking {
        val root = tmp.newFolder()
        val bindings = epochDir()
        val server = Server(epoch = 3)
        val store = EvidenceStore(root, facts())
        CloudEpoch.configure(bindings, store)
        val first = store.save(MediaKind.photo, photo("1.jpg"), Instant.now(), null, project(), accountScope = accountA.binding)
        val uploader = EpochUploader { server.client }
        UploadQueue(store, uploader, account = { accountA }).kick()
        assertEquals(listOf(first.id), uploader.sent)

        server.epoch = 7
        val second = store.save(MediaKind.photo, photo("2.jpg"), Instant.now(), null, project(), accountScope = accountA.binding)
        val restarted = EvidenceStore(root, facts())
        CloudEpoch.configure(bindings, restarted)
        UploadQueue(restarted, uploader, account = { accountA }).kick()

        assertEquals(listOf(first.id), uploader.sent)
        val paused = restarted.loadAllAccounts().single { it.id == second.id }
        assertEquals(TransferState.failed, paused.state)
        assertTrue(paused.cloudResumeRequired)
        assertEquals("3", bindings.listFiles()!!.single { !it.name.endsWith(".tmp") }.readText())
    }

    // d. Account without postpaid billing (cloud-state 404): captures still go out, without an epoch header.
    @Test fun accountWithoutBillingStillUploads() = runBlocking {
        val root = tmp.newFolder()
        val server = Server(epoch = null)
        val store = EvidenceStore(root, facts())
        CloudEpoch.configure(epochDir(), store)
        val item = store.save(MediaKind.photo, photo(), beforeLaunch, null, project(), accountScope = accountA.binding)
        val restarted = EvidenceStore(root, facts())
        CloudEpoch.configure(epochDir(), restarted, launch = Instant.now())
        val uploader = EpochUploader { server.client }

        UploadQueue(restarted, uploader, account = { accountA }).kick()

        assertEquals(listOf(item.id), uploader.sent)
        assertEquals(listOf<String?>(null), uploader.epochHeaders)
    }

    /** The #2949 photo: written by the released version (no account), paused by the old gate. */
    private suspend fun stuckLegacyCapture(store: EvidenceStore, name: String = "old.jpg", target: RelayProject? = project()): CaptureItem {
        val item = store.save(MediaKind.photo, photo(name), beforeLaunch, null, target)
        store.updateState(item.id, TransferState.failed, cloudResumeRequired = true)
        return store.loadAllAccounts().single { it.id == item.id }
    }

    // e. A capture stuck before the update is sent only after the user confirms the account and project.
    @Test fun stuckCaptureFromBeforeTheUpdateUploadsAfterConfirmedRetry() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        val server = Server()
        CloudEpoch.configure(epochDir(), store, launch = Instant.now())
        val stuck = stuckLegacyCapture(store)
        assertNull(stuck.accountScope)
        val uploader = EpochUploader { server.client }
        val queue = UploadQueue(store, uploader, account = { accountA })

        queue.kick()
        queue.autoKick()
        assertTrue(uploader.sent.isEmpty())

        // Retrying without confirming changes nothing.
        val single = queue.retryPlan(setOf(stuck.id))
        assertEquals(listOf(stuck.id), single.needsConfirmation)
        assertEquals(listOf("现场勘验" to 1), single.projects)
        queue.retry(single, confirmed = false)
        assertTrue(uploader.sent.isEmpty())
        assertTrue(store.loadAllAccounts().single().cloudResumeRequired)

        queue.retry(single, confirmed = true)
        assertEquals(listOf(stuck.id), uploader.sent)
        val sent = store.loadAllAccounts().single()
        assertEquals(TransferState.uploaded, sent.state)
        assertEquals(accountA.binding, sent.accountScope)
    }

    // e (all). Retry all: one confirmation for every unconfirmed capture, grouped by project; unfiled ones skipped.
    @Test fun retryAllAsksOnceAndSkipsUnfiledAndOtherAccounts() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store, launch = Instant.now())
        val a = stuckLegacyCapture(store, "a.jpg", project("甲项目"))
        val b = stuckLegacyCapture(store, "b.jpg", project("甲项目"))
        val c = stuckLegacyCapture(store, "c.jpg", project("乙项目"))
        stuckLegacyCapture(store, "unfiled.jpg", null)
        val mine = store.save(MediaKind.photo, photo("mine.jpg"), Instant.now(), null, project("乙项目"), accountScope = accountA.binding)
        store.updateState(mine.id, TransferState.failed, error = "network")
        val theirs = store.save(MediaKind.photo, photo("theirs.jpg"), Instant.now(), null, project("乙项目"), accountScope = accountB.binding)
        store.updateState(theirs.id, TransferState.failed, error = "network")
        val uploader = EpochUploader { Server().client }
        val queue = UploadQueue(store, uploader, account = { accountA })

        val plan = queue.retryPlan(null)
        assertEquals(setOf(a.id, b.id, c.id), plan.needsConfirmation.toSet())
        assertEquals(listOf(mine.id), plan.ready)
        assertEquals(mapOf("甲项目" to 2, "乙项目" to 2), plan.projects.toMap())
        assertEquals(1, plan.skippedUnassigned)
        assertEquals(1, plan.skippedOtherAccount)

        queue.retry(plan, confirmed = true)
        assertEquals(setOf(a.id, b.id, c.id, mine.id), uploader.sent.toSet())
        assertEquals(TransferState.failed, store.loadAllAccounts().single { it.id == theirs.id }.state)
    }

    // A retry confirmed under A is refused once B has signed in meanwhile.
    @Test fun confirmationIsForTheAccountItWasShownFor() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store, launch = Instant.now())
        val stuck = stuckLegacyCapture(store)
        var current = accountA
        val uploader = EpochUploader { Server().client }
        val queue = UploadQueue(store, uploader, account = { current })
        val plan = queue.retryPlan(setOf(stuck.id))
        current = accountB
        assertThrows(ApiError::class.java) { runBlocking { queue.retry(plan, confirmed = true) } }
        assertTrue(uploader.sent.isEmpty())
        assertNull(store.loadAllAccounts().single().accountScope)
    }

    // Rule 3: an old unconfirmed capture does not hold back a new one.
    @Test fun newCaptureIsNotHeldBackByAnOldUnconfirmedOne() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store, launch = Instant.now())
        val old = stuckLegacyCapture(store)
        val oldWaiting = store.save(MediaKind.photo, photo("old-waiting.jpg"), beforeLaunch, null, project())
        val fresh = store.save(MediaKind.photo, photo("new.jpg"), Instant.now(), null, project(), accountScope = accountA.binding)
        val uploader = EpochUploader { Server().client }

        UploadQueue(store, uploader, account = { accountA }).kick()

        assertEquals(listOf(fresh.id), uploader.sent)
        val rows = store.loadAllAccounts().associateBy { it.id }
        assertTrue(rows.getValue(old.id).cloudResumeRequired)
        assertEquals(TransferState.waiting, rows.getValue(oldWaiting.id).state)
        assertFalse(rows.getValue(oldWaiting.id).cloudResumeRequired)
    }

    // Taken before this session's account was verified: the same session later proves whose it is.
    @Test fun captureFromTheSameSessionIsClaimedOnceTheAccountIsVerified() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store, launch = Instant.now())
        val same = store.save(MediaKind.photo, photo("same.jpg"), Instant.now(), null, project(), captureSession = accountA.session)
        val other = store.save(MediaKind.photo, photo("other.jpg"), Instant.now(), null, project(), captureSession = accountB.session)
        val uploader = EpochUploader { Server().client }

        UploadQueue(store, uploader, account = { accountA }).kick()

        assertEquals(listOf(same.id), uploader.sent)
        val rows = store.loadAllAccounts().associateBy { it.id }
        assertEquals(accountA.binding, rows.getValue(same.id).accountScope)
        assertNull(rows.getValue(other.id).accountScope)
        assertEquals(TransferState.waiting, rows.getValue(other.id).state)
    }

    // Signing in again (same account or not) no longer pauses the whole queue.
    @Test fun signingInAgainDoesNotPauseTheQueue() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        val waiting = store.save(MediaKind.photo, photo("w.jpg"), Instant.now(), null, project(), accountScope = accountA.binding)
        val failed = store.save(MediaKind.photo, photo("f.jpg"), Instant.now(), null, project(), accountScope = accountA.binding)
        store.updateState(failed.id, TransferState.failed, error = "network")

        CloudEpoch.accountChanged()

        val rows = store.loadAllAccounts().associateBy { it.id }
        assertEquals(TransferState.waiting, rows.getValue(waiting.id).state)
        assertFalse(rows.getValue(waiting.id).cloudResumeRequired)
        assertFalse(rows.getValue(failed.id).cloudResumeRequired)
        assertEquals("network", rows.getValue(failed.id).lastError)
    }

    // A single retry clears the pause and sends the capture.
    @Test fun singleRetryClearsThePause() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        val item = store.save(MediaKind.photo, photo(), Instant.now(), null, project(), accountScope = accountA.binding)
        store.updateState(item.id, TransferState.failed, cloudResumeRequired = true)
        val uploader = EpochUploader { Server().client }
        val queue = UploadQueue(store, uploader, account = { accountA })

        val plan = queue.retryPlan(setOf(item.id))
        assertEquals(listOf(item.id), plan.ready)
        assertTrue(plan.needsConfirmation.isEmpty())
        queue.retry(plan, confirmed = false)

        assertEquals(listOf(item.id), uploader.sent)
        val sent = store.loadAllAccounts().single()
        assertEquals(TransferState.uploaded, sent.state)
        assertFalse(sent.cloudResumeRequired)
    }

    // ---- Round two (Codex review F1, F3, F4 and the session-replacement race) ----

    /** A fake uploader for the scratch probe: [onProbe] runs while the cloud is being asked. */
    private class ScratchUploader(val writable: Boolean, val onProbe: () -> Unit = {}) : Uploader {
        val sent = mutableListOf<String>()
        var probes = 0
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            sent += item.id
            return UploadResult(code = 0, id = 1, clientMediaId = item.manifest.clientMediaId, delivered = false)
        }
        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
        override suspend fun persistentCloudWritable(): CloudWritable { probes++; onProbe(); return if (writable) CloudWritable.yes else CloudWritable.no }
    }

    private fun scratch() = RelayProject(deviceId = "cloud", key = "scratch", name = "临时项目", isDefault = true, projectType = "SCRATCH")

    // F3: without cloud storage only the verified account's own 临时项目 captures go back to the phone.
    @Test fun scratchCleanupLeavesAnotherAccountsCaptures() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        val mine = store.save(MediaKind.photo, photo("a.jpg"), Instant.now(), null, scratch(), accountScope = accountA.binding)
        val theirs = store.save(MediaKind.photo, photo("b.jpg"), Instant.now(), null, scratch(), accountScope = accountB.binding)
        val unknown = store.save(MediaKind.photo, photo("c.jpg"), Instant.now(), null, scratch())

        UploadQueue(store, ScratchUploader(writable = false), account = { accountA }).kick()

        val rows = store.loadAllAccounts().associateBy { it.id }
        assertNull(rows.getValue(mine.id).project)
        assertEquals("scratch", rows.getValue(theirs.id).project?.key)
        assertEquals("scratch", rows.getValue(unknown.id).project?.key)
    }

    // F3: B's captures alone do not make the queue ask the cloud for A.
    @Test fun scratchProbeIsOnlyForTheVerifiedAccountsOwnCaptures() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        store.save(MediaKind.photo, photo("b.jpg"), Instant.now(), null, scratch(), accountScope = accountB.binding)
        val uploader = ScratchUploader(writable = false)

        UploadQueue(store, uploader, account = { accountA }).kick()

        assertEquals(0, uploader.probes)
        assertEquals("scratch", store.loadAllAccounts().single().project?.key)
    }

    // F3: the answer is about the account that was asked; a switch while asking drops it.
    @Test fun scratchAnswerIsDroppedWhenTheAccountChangesWhileAsking() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        store.save(MediaKind.photo, photo("a.jpg"), Instant.now(), null, scratch(), accountScope = accountA.binding)
        var current = accountA
        val uploader = ScratchUploader(writable = false) { current = accountB }

        UploadQueue(store, uploader, account = { current }).kick()

        assertEquals(1, uploader.probes)
        assertEquals("scratch", store.loadAllAccounts().single().project?.key)
    }

    // F4: while the signed-in account is not verified yet, the capture says so instead of looking like it uploads.
    @Test fun unverifiedAccountIsItsOwnHold() {
        val item = TestItems.make(TransferState.waiting, project()).copy(accountScope = accountA.binding)
        val sameSession = TestItems.make(TransferState.waiting, project()).copy(captureSession = accountA.session)
        val unverified = com.aiworkdeck.mobile.services.CaptureStamp(accountScope = null, captureSession = accountA.session)
        val verifiedA = com.aiworkdeck.mobile.services.CaptureStamp(accountA.binding, accountA.session)
        val verifiedB = com.aiworkdeck.mobile.services.CaptureStamp(accountB.binding, accountB.session)

        assertEquals(UploadHold.verifyingAccount, UploadAccounts.hold(item, unverified))
        assertEquals(UploadHold.verifyingAccount, UploadAccounts.hold(sameSession, unverified))
        assertNull(UploadAccounts.hold(item, verifiedA))
        assertEquals(UploadHold.otherAccount, UploadAccounts.hold(item, verifiedB))
    }

    // Race: the request's own session decides; a capture chosen for A is not sent with B's replacement session.
    @Test fun captureIsOnlySentWithItsOwnAccountsSession() {
        val a = TestItems.make(TransferState.waiting, project()).copy(accountScope = accountA.binding)
        val claimedInSession = TestItems.make(TransferState.waiting, project()).copy(captureSession = accountA.session)
        val stampA = com.aiworkdeck.mobile.services.CaptureStamp(accountA.binding, accountA.session)
        val stampB = com.aiworkdeck.mobile.services.CaptureStamp(accountB.binding, accountB.session)
        val bUnverified = com.aiworkdeck.mobile.services.CaptureStamp(null, accountB.session)

        assertTrue(UploadAccounts.owns(a, stampA))
        assertFalse(UploadAccounts.owns(a, stampB))
        assertFalse(UploadAccounts.owns(a, bUnverified))
        assertTrue(UploadAccounts.owns(claimedInSession, stampA))
        assertFalse(UploadAccounts.owns(claimedInSession, bUnverified))
        val uploader = File("src/main/kotlin/com/aiworkdeck/mobile/services/Uploader.kt").readText()
        assertTrue("BackendUploader must check the capture against its frozen session",
            Regex("""UploadAccounts\.owns\(item, UploadAccounts\.stamp\(active,""").containsMatchIn(uploader))
    }

    // Race: a capture refused for a replaced session stays waiting for its account; it is not marked failed.
    @Test fun replacedSessionLeavesTheCaptureWaiting() = runBlocking {
        val store = EvidenceStore(tmp.newFolder(), facts())
        CloudEpoch.configure(epochDir(), store)
        val item = store.save(MediaKind.photo, photo(), Instant.now(), null, project(), accountScope = accountA.binding)
        val uploader = object : Uploader {
            override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult =
                throw com.aiworkdeck.mobile.services.UploadAccountChanged()
            override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = emptyList()
        }

        UploadQueue(store, uploader, account = { accountA }).kick()

        val row = store.loadAllAccounts().single { it.id == item.id }
        assertEquals(TransferState.waiting, row.state)
        assertNull(row.lastError)
    }

    // F1: the recording keeps the account it was started under; a sign-out or switch before stopping changes nothing.
    @Test fun recordingKeepsTheAccountItWasStartedUnder() {
        val source = File("src/main/kotlin/com/aiworkdeck/mobile/services/RecordingService.kt").readText()
        val start = source.substringBefore("private fun stopAndStore(")
        val stop = source.substringAfter("private fun stopAndStore(").substringBefore("private fun finishService(")
        assertTrue("the stamp must be taken when recording starts", start.contains("UploadAccounts.stamp("))
        assertFalse("stopping must not re-stamp with whoever is signed in then", stop.contains("UploadAccounts.stamp("))
        assertTrue(stop.contains("accountScope = stamp.accountScope"))
    }

    // The app must wire the real account into the queue; a queue without it sends everyone's captures.
    @Test fun appWiresTheAccountGateIntoTheQueue() {
        val source = File("src/main/kotlin/com/aiworkdeck/mobile/App.kt").readText()
        val construction = source.substringAfter("ServiceLocator.queue = UploadQueue(").substringBefore("\n        )")
        assertTrue("UploadQueue in App.kt must get account = …", Regex("""\baccount\s*=""").containsMatchIn(construction))
    }
}
