package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.library.cellLabel
import com.aiworkdeck.mobile.features.queue.QueueSections
import com.aiworkdeck.mobile.features.queue.expiresSoon
import com.aiworkdeck.mobile.features.queue.viewerStatus
import com.aiworkdeck.mobile.model.ArchiveMove
import com.aiworkdeck.mobile.model.ArchiveMoveStatus
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.model.TransferTally
import com.aiworkdeck.mobile.services.UploadHold
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class QueueSectionsTest {
    private val a = RelayProject(deviceId = "d", key = "a", name = "甲")
    private val b = RelayProject(deviceId = "d", key = "b", name = "乙")

    private fun moving(item: CaptureItem, status: ArchiveMoveStatus, rejected: Boolean = false) = item.copy(
        uploadAttempted = true,
        archiveMove = ArchiveMove("r", item.manifest.clientMediaId, "t", a, b, "s", 1, "acct", status = status, registrationRejected = rejected),
    )

    @Test fun sectionsCoverAllProjectsAndUnassigned() {
        val failed = TestItems.make(TransferState.failed, a)
        val unassigned = TestItems.make(TransferState.waiting, null)
        val waiting = TestItems.make(TransferState.waiting, b)
        val uploading = TestItems.make(TransferState.uploading, a)
        val staged = TestItems.make(TransferState.uploaded, b)
        val landed = TestItems.make(TransferState.arrived, a)
        val s = QueueSections.of(listOf(failed, unassigned, waiting, uploading, staged, landed))
        assertEquals(listOf(failed), s.failed)
        assertEquals(listOf(unassigned), s.unassigned)
        assertEquals(listOf(waiting, uploading), s.active)
        assertEquals(listOf(staged), s.staged)
        assertEquals(listOf(landed), s.landed)
    }

    /** Review S2 (dev-board#2949): a capture held for the account is not being sent, so nothing counts or calls it "uploading". */
    @Test fun aHeldCaptureIsOnThePhoneAndNotUploading() {
        val held = TestItems.make(TransferState.waiting, a)
        val waiting = TestItems.make(TransferState.waiting, a)
        val failed = TestItems.make(TransferState.failed, a)
        val scratch = TestItems.make(TransferState.waiting, null)
        val all = listOf(held, waiting, failed, scratch)
        for (reason in UploadHold.entries) {
            val hold = { item: CaptureItem -> reason.takeIf { item.id == held.id || item.id == failed.id } }
            val s = QueueSections.of(all, hold)
            assertEquals(listOf(held), s.held)
            assertEquals(listOf(waiting), s.active)
            assertEquals(listOf(failed), s.failed)
            assertEquals(listOf(scratch), s.unassigned)
            val tally = TransferTally.of(all, hold)
            assertEquals(1, tally.held)
            assertEquals(TransferTally.of(listOf(waiting, failed)).uploading, tally.uploading)
            assertEquals(4, tally.total)
            val label = cellLabel(held, reason)
            assertTrue(label, label.contains(tr("where.waiting")) && !label.contains(TransferState.waiting.caption))
            assertEquals(tr("where.waiting"), viewerStatus(held, reason))
        }
        assertEquals(listOf(held, waiting), QueueSections.of(all).active)
        assertEquals(TransferState.waiting.detail + " · " + tr("where.waiting"), viewerStatus(waiting, null))
    }

    @Test fun pendingMoveCountsAsActiveAndFailedMoveAsFailed() {
        val pending = moving(TestItems.make(TransferState.uploaded, a), ArchiveMoveStatus.waitingTarget)
        val failedMove = moving(TestItems.make(TransferState.arrived, a), ArchiveMoveStatus.failed, rejected = true)
        val done = moving(TestItems.make(TransferState.arrived, b), ArchiveMoveStatus.done)
        val s = QueueSections.of(listOf(pending, failedMove, done))
        assertEquals(listOf(pending), s.active)
        assertEquals(listOf(failedMove), s.failed)
        assertEquals(listOf(done), s.landed)
        assertTrue(s.staged.isEmpty())
        assertEquals(ArchiveMoveStatus.waitingTarget.caption, pending.queueCaption)
        assertEquals(TransferState.uploading, pending.queueState)
        assertEquals(TransferState.failed, failedMove.queueState)
        assertEquals(TransferState.arrived.caption, done.queueCaption)
    }

    @Test fun expiresSoonUsesExactThreeDayWindow() {
        val now = Instant.parse("2026-09-02T00:00:00Z")
        assertTrue(expiresSoon("2026-09-04T23:59:00Z", now))
        assertFalse(expiresSoon("2026-09-05T00:00:00Z", now))
        assertTrue(expiresSoon("2026-09-01T00:00:00Z", now))
        assertFalse(expiresSoon(null, now))
        assertFalse(expiresSoon("不是时间", now))
    }
}
