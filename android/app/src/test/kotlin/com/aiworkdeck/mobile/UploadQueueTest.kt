package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.CloudWritable
import com.aiworkdeck.mobile.services.DeviceFacts
import com.aiworkdeck.mobile.services.EnvelopeKind
import com.aiworkdeck.mobile.services.EvidenceStore
import com.aiworkdeck.mobile.services.KickResult
import com.aiworkdeck.mobile.services.MediaStatus
import com.aiworkdeck.mobile.services.UploadQueue
import com.aiworkdeck.mobile.services.UploadResult
import com.aiworkdeck.mobile.services.Uploader
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.time.Instant

class UploadQueueTest {
    @Rule @JvmField val tmp = TemporaryFolder()

    private fun facts() = DeviceFacts(model = "Pixel 8", osVersion = "14", appVersion = "1.0.0")
    private fun newStore(): EvidenceStore = EvidenceStore(tmp.newFolder(), facts())
    private fun project() = RelayProject(deviceId = "dev-1", deviceName = null, key = "proj-1", name = "现场勘验")
    private fun tempFile(name: String): File = tmp.newFile(name).apply { writeBytes("x".toByteArray()) }

    private data class UploadCall(val itemId: String, val fileName: String, val projectKey: String)

    private class FakeUploader : Uploader {
        var shouldThrow: (() -> Exception)? = null
        var refusal: (RelayProject) -> Exception? = { null }
        var asked = 0
        var statusResponses: List<MediaStatus> = emptyList()
        var onUpload: suspend () -> Unit = {}
        val calls = mutableListOf<UploadCall>()

        override suspend fun upload(
            item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit,
        ): UploadResult {
            onUpload()
            asked++
            refusal(project)?.let { throw it }
            shouldThrow?.let { throw it() }
            calls += UploadCall(item.id, fileName, project.key)
            onProgress(1.0)
            return UploadResult(code = 0, id = calls.size.toLong(), clientMediaId = item.manifest.clientMediaId, delivered = false)
        }

        override suspend fun mediaStatus(ids: List<String>): List<MediaStatus> = statusResponses
        var cloudWritable = CloudWritable.yes
        var writableChecks = 0
        override suspend fun persistentCloudWritable(): CloudWritable { writableChecks++; return cloudWritable }
    }

    private fun scratch() = RelayProject(deviceId = "cloud", key = "41", name = "临时项目", projectUid = "scratch", isDefault = true, projectType = "SCRATCH")

    @Test fun attemptedScratchCaptureFilesACopyWithoutReusingTheReceipt() = runTest {
        val store = newStore()
        val original = store.save(MediaKind.photo, tempFile("attempted.jpg"), Instant.now(), null, scratch())
        store.updateState(original.id, TransferState.uploading)
        store.updateState(original.id, TransferState.failed, error = "synthetic refusal")
        val uploader = FakeUploader().apply { cloudWritable = CloudWritable.no }
        val queue = UploadQueue(store, uploader)
        queue.kick()
        store.assignToProject(original.id, project())
        queue.kick()
        val sent = store.loadAll().single { it.state == TransferState.uploaded }
        assertNotEquals(original.id, sent.id)
        assertEquals(original.manifest.sha256, sent.manifest.sha256)
        val kept = store.loadAll().single { it.id == original.id }
        assertFalse(kept.isUnassignedWaiting)
        assertEquals(sent.id, kept.filedTo?.copyId)
        assertNull(sent.unassignedHint)
        assertEquals(listOf(sent.id), uploader.calls.map { it.itemId })
    }

    @Test fun releasedPhotoCanBeFiledToDesktopAndUploaded() = runTest {
        val store = newStore()
        val original = store.save(MediaKind.photo, tempFile("file-later.jpg"), Instant.now(), null, scratch())
        val uploader = FakeUploader().apply { cloudWritable = CloudWritable.no }
        val queue = UploadQueue(store, uploader)
        queue.kick()
        val local = store.loadAll().single()
        assertEquals(com.aiworkdeck.mobile.design.tr("queue.unassigned"), local.queueCaption)
        assertTrue(uploader.calls.isEmpty())
        assertEquals(com.aiworkdeck.mobile.design.tr("queue.scratchUnavailable"), local.unassignedHint)
        store.assignToProject(original.id, project())
        queue.kick()
        assertEquals(listOf(original.id), uploader.calls.map { it.itemId })
        assertEquals(TransferState.uploaded, store.loadAll().single().state)
        assertEquals(original.manifest.sha256, store.loadAll().single().manifest.sha256)
    }

    // 临时项目 without persistent cloud storage: captures return to the phone, desktop uploads untouched.
    @Test fun scratchCapturesStayLocalWithoutCloudStorage() = runTest {
        val store = newStore()
        val local = store.save(MediaKind.photo, tempFile("s.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, scratch())
        val desk = store.save(MediaKind.audio, tempFile("d.m4a"), Instant.parse("2026-01-02T00:00:00Z"), null, project())
        val uploader = FakeUploader().apply { cloudWritable = CloudWritable.no }

        UploadQueue(store, uploader).kick()

        assertEquals(listOf(desk.id), uploader.calls.map { it.itemId })
        val kept = store.loadAll().first { it.id == local.id }
        assertNull(kept.project)
        assertEquals(TransferState.waiting, kept.state)
        assertNull(kept.lastError)
    }

    // The 1.12.0 failure: a failed scratch upload becomes a normal unassigned capture on the next round.
    @Test fun failedScratchUploadIsReleasedOnRetry() = runTest {
        val store = newStore()
        val item = store.save(MediaKind.photo, tempFile("f.jpg"), Instant.now(), null, scratch())
        store.updateState(item.id, TransferState.failed, error = "云端写入暂不可用或已达到空间安全上限")
        val uploader = FakeUploader().apply { cloudWritable = CloudWritable.no }

        UploadQueue(store, uploader).retryFailed()

        val kept = store.loadAll().single()
        assertNull(kept.project)
        assertEquals(TransferState.waiting, kept.state)
        assertNull(kept.lastError)
        assertTrue(uploader.calls.isEmpty())
    }

    @Test fun subscribersStillUploadToScratchAndDesktopOnlyQueuesSkipTheCheck() = runTest {
        val store = newStore()
        store.save(MediaKind.photo, tempFile("p.jpg"), Instant.now(), null, project())
        val uploader = FakeUploader()
        UploadQueue(store, uploader).kick()
        assertEquals(0, uploader.writableChecks)

        val item = store.save(MediaKind.photo, tempFile("q.jpg"), Instant.now(), null, scratch())
        UploadQueue(store, uploader).kick()
        assertEquals(TransferState.uploaded, store.loadAll().first { it.id == item.id }.state)
    }

    // R1 D1: a capture taken before its project was deleted on the desktop (and the selection cleared)
    // still uploads to the project stored on the item; it is neither dropped nor re-assigned.
    @Test fun captureTakenBeforeProjectRemovalStillUploadsToItsProject() = runTest {
        val store = newStore()
        val item = store.save(MediaKind.photo, tempFile("r.jpg"), Instant.now(), null, project())
        assertTrue(selectionRemoved(project(), emptyList()))
        val uploader = FakeUploader()

        UploadQueue(store, uploader).kick()

        assertEquals(listOf(UploadCall(item.id, uploader.calls.single().fileName, "proj-1")), uploader.calls)
        assertEquals(TransferState.uploaded, store.loadAll().single().state)
    }

    @Test fun persistentWritableNeedsKnownFreeQuota() {
        fun u(used: Long?, quota: Long?, available: Boolean? = null) =
            com.aiworkdeck.mobile.services.MediaUsage(0, 200, used, quota, available).persistentCloud
        assertEquals(CloudWritable.no, u(9_000, 0))
        assertEquals(CloudWritable.no, u(9_000, 0, true))
        assertEquals(CloudWritable.yes, u(9_000, 3_221_225_472))
        // The server could not read the account's plan (CloudStorageQuotaService): that is no answer.
        assertEquals(CloudWritable.unknown, u(0, null))
        assertEquals(CloudWritable.unknown, u(0, null, false))
        assertEquals(CloudWritable.unknown, u(0, 3_000, false))
    }

    // ① 两个 waiting 件按拍摄时间顺序上传、都变 uploaded、fileName 前缀/扩展名正确
    @Test fun kickUploadsAllWaitingItemsInCapturedOrder() = runTest {
        val store = newStore()
        val proj = project()
        val older = store.save(MediaKind.photo, tempFile("a.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, proj)
        val newer = store.save(MediaKind.photo, tempFile("b.jpg"), Instant.parse("2026-01-02T00:00:00Z"), null, proj)
        val uploader = FakeUploader()
        val queue = UploadQueue(store, uploader)

        val result = queue.kick()

        assertEquals(KickResult.done, result)
        val all = store.loadAll().associateBy { it.id }
        assertEquals(TransferState.uploaded, all.getValue(older.id).state)
        assertEquals(TransferState.uploaded, all.getValue(newer.id).state)
        assertEquals(listOf(older.id, newer.id), uploader.calls.map { it.itemId })
        assertTrue(uploader.calls[0].fileName.startsWith("现场影像-"))
        assertTrue(uploader.calls[0].fileName.endsWith(".jpg"))
    }

    // ② 失败→failed 且 lastError 有值；nextAutoKickAt 首败 +60s，再败 +120s；成功后复位到 +60s
    @Test fun failureRecordsErrorAndBacksOffThenResetsOnSuccess() = runTest {
        val store = newStore()
        val proj = project()
        val item = store.save(MediaKind.photo, tempFile("f.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, proj)
        val now = 1_000_000L
        val uploader = FakeUploader()
        uploader.shouldThrow = { IOException("network down") }
        val queue = UploadQueue(store, uploader, clock = { now })

        queue.kick()
        var reloaded = store.loadAll().first()
        assertEquals(TransferState.failed, reloaded.state)
        assertEquals(com.aiworkdeck.mobile.design.tr("error.network"), reloaded.lastError)
        assertEquals(now + 60_000, queue.nextAutoKickAt)

        queue.retryFailed()
        assertEquals(now + 120_000, queue.nextAutoKickAt)

        uploader.shouldThrow = null
        queue.retryFailed()
        reloaded = store.loadAll().first()
        assertEquals(TransferState.uploaded, reloaded.state)

        // 复位校验用一件全新的 waiting 件（前一件已经 uploaded，retryFailed 对它无事可做）
        val second = store.save(MediaKind.photo, tempFile("f2.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, proj)
        uploader.shouldThrow = { IOException("down again") }
        queue.kick()
        assertEquals(TransferState.failed, store.loadAll().first { it.id == second.id }.state)
        assertEquals(now + 60_000, queue.nextAutoKickAt)
    }

    // dev-board#484: a project that takes no phone uploads. The captures behind it still go, nothing is retried by
    // itself, also after a restart, and the user's own retry sends it.
    @Test fun aRefusedCaptureWaitsForTheUserAndHoldsUpNothing() = runTest {
        for (kind in listOf(EnvelopeKind.UPLOAD_RESTRICTED, EnvelopeKind.UPLOAD_POLICY_UNKNOWN)) {
            val store = newStore()
            val closed = store.save(MediaKind.audio, tempFile("closed-$kind.m4a"), Instant.parse("2026-01-01T00:00:00Z"), null,
                RelayProject(deviceId = "dev-1", deviceName = null, key = "closed", name = "受限案卷"))
            val open = store.save(MediaKind.photo, tempFile("open-$kind.jpg"), Instant.parse("2026-01-02T00:00:00Z"), null, project())
            var now = 1_000_000L
            val uploader = FakeUploader()
            uploader.refusal = { if (it.key == "closed") ApiError(1, "synthetic reason", kind) else null }

            UploadQueue(store, uploader, clock = { now }).kick()
            assertEquals(listOf(open.id), uploader.calls.map { it.itemId })
            val kept = store.loadAll().single { it.id == closed.id }
            assertEquals(TransferState.failed, kept.state)
            assertEquals("synthetic reason", kept.lastError)
            assertTrue(kept.retryByHand)
            assertTrue(kept.localFile.exists())

            val restarted = UploadQueue(store, uploader, clock = { now })
            val asked = uploader.asked
            now += 24 * 3_600_000L
            restarted.autoKick()
            assertFalse(restarted.hasRetryableFailed())
            assertEquals(asked, uploader.asked)

            uploader.refusal = { null }
            restarted.retryFailed()
            val sent = store.loadAll().single { it.id == closed.id }
            assertEquals(TransferState.uploaded, sent.state)
            assertFalse(sent.retryByHand)
        }
    }

    // An ordinary refusal, a missing permit included, is still retried by itself.
    @Test fun anyOtherRefusalIsRetriedAutomatically() = runTest {
        val store = newStore()
        store.save(MediaKind.photo, tempFile("again.jpg"), Instant.now(), null, project())
        var now = 1_000_000L
        val uploader = FakeUploader()
        uploader.refusal = { ApiError(1, "synthetic", EnvelopeKind.UPLOAD_PERMIT_REQUIRED) }
        val queue = UploadQueue(store, uploader, clock = { now })
        queue.kick()
        assertFalse(store.loadAll().single().retryByHand)
        assertTrue(queue.hasRetryableFailed())
        uploader.refusal = { null }
        now += 60_000
        queue.autoKick()
        assertEquals(TransferState.uploaded, store.loadAll().single().state)
    }

    // ③ kick 开头把滞留的 uploading 件回拨 waiting，再在同一次 kick 里传完
    @Test fun kickRecoversStaleUploadingBeforeUploading() = runTest {
        val store = newStore()
        val proj = project()
        val item = store.save(MediaKind.photo, tempFile("s.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, proj)
        store.updateState(item.id, TransferState.uploading, progress = 0.5)
        val uploader = FakeUploader()
        val queue = UploadQueue(store, uploader)

        val result = queue.kick()

        assertEquals(KickResult.done, result)
        assertEquals(TransferState.uploaded, store.loadAll().first().state)
        assertEquals(listOf(item.id), uploader.calls.map { it.itemId })
    }

    // ④ checkDelivered：delivered→arrived；pending 保持 uploaded 并返回 clientMediaId(小写)→expiresAt
    @Test fun checkDeliveredMergesStatusAndReturnsExpiryForPending() = runTest {
        val store = newStore()
        val proj = project()
        val delivered = store.save(MediaKind.photo, tempFile("d.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, proj)
        store.updateState(delivered.id, TransferState.uploaded, progress = 1.0)
        val pending = store.save(MediaKind.photo, tempFile("p.jpg"), Instant.parse("2026-01-01T00:00:01Z"), null, proj)
        store.updateState(pending.id, TransferState.uploaded, progress = 1.0)

        val uploader = FakeUploader()
        uploader.statusResponses = listOf(
            MediaStatus(clientMediaId = delivered.manifest.clientMediaId.uppercase(), delivered = true, waitingSeconds = 0, expiresAt = null),
            MediaStatus(clientMediaId = pending.manifest.clientMediaId, delivered = false, waitingSeconds = 120, expiresAt = "2026-01-08T00:00:00"),
        )
        val queue = UploadQueue(store, uploader)

        val expiry = queue.checkDelivered()

        val all = store.loadAll().associateBy { it.id }
        assertEquals(TransferState.arrived, all.getValue(delivered.id).state)
        assertEquals(TransferState.uploaded, all.getValue(pending.id).state)
        assertEquals(mapOf(pending.manifest.clientMediaId.lowercase() to "2026-01-08T00:00:00"), expiry)
    }

    // ⑤ 没有 project 的件跳过不上传，保持 waiting
    @Test fun kickSkipsItemsWithoutProject() = runTest {
        val store = newStore()
        val orphan = store.save(MediaKind.photo, tempFile("o.jpg"), Instant.parse("2026-01-01T00:00:00Z"), null, null)
        val uploader = FakeUploader()
        val queue = UploadQueue(store, uploader)

        val result = queue.kick()

        assertEquals(KickResult.done, result)
        assertEquals(TransferState.waiting, store.loadAll().first().state)
        assertTrue(uploader.calls.isEmpty())
    }

    @Test fun workerWaitsForConcurrentUploadBeforeReportingCompletion() = runTest {
        val store = newStore()
        store.save(MediaKind.photo, tempFile("concurrent.jpg"), Instant.now(), null, project())
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val uploader = FakeUploader().apply { onUpload = { started.complete(Unit); release.await() } }
        val queue = UploadQueue(store, uploader)
        val foregroundUpload = async { queue.kick() }
        started.await()
        assertEquals(KickResult.alreadyRunning, queue.kick())
        val worker = async(Dispatchers.IO, start = CoroutineStart.UNDISPATCHED) { queue.kick(waitForCurrent = true) }
        assertFalse(worker.isCompleted)
        release.complete(Unit)
        assertEquals(KickResult.done, foregroundUpload.await())
        assertEquals(KickResult.done, worker.await())
        assertEquals(1, uploader.calls.size)
        assertEquals(TransferState.uploaded, store.loadAll().single().state)
    }

    @Test fun cancellingWaitingWorkerDoesNotCancelTheOtherUploadOrKeepTheLock() = runTest {
        val store = newStore()
        store.save(MediaKind.photo, tempFile("cancel-wait.jpg"), Instant.now(), null, project())
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val uploader = FakeUploader().apply { onUpload = { started.complete(Unit); release.await() } }
        val queue = UploadQueue(store, uploader)
        val foregroundUpload = async { queue.kick() }
        started.await()
        val worker = async(Dispatchers.IO, start = CoroutineStart.UNDISPATCHED) { queue.kick(waitForCurrent = true) }
        worker.cancelAndJoin()
        assertTrue(worker.isCancelled)
        assertTrue(foregroundUpload.isActive)
        release.complete(Unit)
        assertEquals(KickResult.done, foregroundUpload.await())
        assertEquals(KickResult.done, queue.kick(waitForCurrent = true))
        assertEquals(1, uploader.calls.size)
    }
}
