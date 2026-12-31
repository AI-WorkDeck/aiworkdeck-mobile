// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.library.cellLabel
import com.aiworkdeck.mobile.features.queue.QueueSections
import com.aiworkdeck.mobile.features.queue.offersCopy
import com.aiworkdeck.mobile.features.queue.offersFiling
import com.aiworkdeck.mobile.features.queue.queueDetailLines
import com.aiworkdeck.mobile.features.queue.queueSelection
import com.aiworkdeck.mobile.model.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant

/** dev-board#2949: an already-attempted original that was filed as a copy remembers it, and the copy is made once. */
class FiledCaptureTest {
    @Rule @JvmField val tmp = TemporaryFolder()
    private val matter = RelayProject("dev-1", key = "p1", name = "Matter")
    private val other = RelayProject("dev-1", key = "p2", name = "Other")
    private val scratch = RelayProject("cloud", key = "41", name = "scratch", projectUid = "scratch", isDefault = true, projectType = "SCRATCH")
    private lateinit var root: File
    private fun open() = EvidenceStore(root, DeviceFacts(model = "x", osVersion = "14", appVersion = "1.0.0"))
    private suspend fun EvidenceStore.item(id: String) = loadAllAccounts().single { it.id == id }

    /** A scratch photo that was attempted, refused and handed back to the phone. */
    private suspend fun attempted(store: EvidenceStore): CaptureItem {
        val item = store.save(MediaKind.photo, tmp.newFile().apply { writeText("photo") }, Instant.now(), null, scratch)
        store.updateState(item.id, TransferState.uploading)
        store.updateState(item.id, TransferState.failed, error = "refused")
        store.unassignScratch(setOf(item.id))
        return store.item(item.id)
    }
    private fun newStore(): EvidenceStore { root = tmp.newFolder(); return open() }

    @Test fun filedOriginalLeavesUnassignedAndFilingAgainMakesNoSecondCopy() = runTest {
        val store = newStore(); val original = attempted(store)
        store.assignToProject(original.id, matter)
        store.assignToProject(original.id, matter)
        val copy = store.loadAllAccounts().single { it.id != original.id }
        val kept = open().item(original.id)
        assertEquals(FiledCopy(matter, copy.id), kept.filedTo)
        assertTrue(kept.localFile.exists())
        assertFalse(kept.isUnassignedWaiting)
        assertFalse(offersFiling(kept))
        assertTrue(kept.restsOnPhone)
        assertEquals(tr("queue.filedTo", mapOf("project" to "Matter")), kept.queueCaption)
        assertNull(kept.unassignedHint)
        assertTrue(cellLabel(kept).contains(kept.queueCaption))
    }

    @Test fun filingReturnsTheCaptureThatGoesToTheProject() = runTest {
        val store = newStore(); val original = attempted(store)
        val carrier = store.assignToProject(original.id, matter)!!
        assertNotEquals(original.id, carrier.id)
        assertEquals(matter, carrier.project)
        assertEquals("filed twice", carrier.id, store.assignToProject(original.id, matter)?.id)
        val fresh = store.save(MediaKind.photo, tmp.newFile().apply { writeText("new") }, Instant.now(), null, null)
        val moved = store.assignToProject(fresh.id, matter)!!
        assertEquals(fresh.id, moved.id)
        assertEquals(matter, moved.project)
        assertNull(store.assignToProject("missing", matter))
    }

    @Test fun filedOriginalOffersNoSecondCopy() = runTest {
        val store = newStore(); val original = attempted(store)
        assertTrue(offersCopy(original))
        val carrier = store.assignToProject(original.id, matter)!!
        assertFalse(offersCopy(store.item(original.id)))
        assertTrue(offersCopy(carrier))
    }

    @Test fun theOpenPageFollowsTheFiledCaptureAndTheListStaysTheList() {
        assertEquals("copy", queueSelection("original", "original", "copy", copied = false))
        assertNull(queueSelection(null, "original", "copy", copied = false))
        assertEquals("another", queueSelection("another", "original", "copy", copied = false))
        assertEquals("copy", queueSelection(null, "original", "copy", copied = true))
    }

    @Test fun concurrentFilingMakesOneCopy() = runTest {
        val store = newStore(); val original = attempted(store)
        coroutineScope { repeat(4) { async(Dispatchers.IO) { store.assignToProject(original.id, matter) } } }
        assertEquals(2, store.loadAllAccounts().size)
    }

    @Test fun copyMadeByAnOlderVersionIsRecognised() = runTest {
        val store = newStore(); val original = attempted(store)
        val old = store.copyToProject(original.id, matter)
        store.assignToProject(original.id, matter)
        assertEquals(2, store.loadAllAccounts().size)
        assertEquals(old.id, store.item(original.id).filedTo?.copyId)
    }

    @Test fun rowWrittenByAnOlderVersionWithoutTheAttemptedFieldStaysAttempted() = runTest {
        val store = newStore()
        val item = store.save(MediaKind.photo, tmp.newFile().apply { writeText("old") }, Instant.now(), null, scratch)
        val file = File(root, "manifest/${item.id}.json")
        file.writeText(file.readText().replace(Regex("\\s*\"uploadAttempted\": false,?"), "").replace(Regex(",\\s*}\\s*$"), "\n}"))
        assertTrue(open().item(item.id).uploadAttempted)
        store.unassignScratch(setOf(item.id))
        assertTrue(store.item(item.id).uploadAttempted)
        store.assignToProject(item.id, matter)
        assertEquals(2, store.loadAllAccounts().size)
    }

    @Test fun deletingAnUnsentCopyMakesTheOriginalUnassignedAgain() = runTest {
        val store = newStore(); val original = attempted(store)
        store.assignToProject(original.id, matter)
        val copy = store.loadAllAccounts().single { it.id != original.id }
        store.delete(setOf(copy.id))
        assertTrue(store.item(original.id).isUnassignedWaiting)
        store.assignToProject(original.id, matter)
        val second = store.loadAllAccounts().single { it.id != original.id }
        store.updateState(second.id, TransferState.uploading); store.updateState(second.id, TransferState.uploaded, 1.0)
        store.delete(setOf(second.id))
        assertNotNull("the cloud already has it", store.item(original.id).filedTo)
    }

    @Test fun movingTheCopyRenamesWhereTheOriginalWasFiled() = runTest {
        val store = newStore(); val original = attempted(store)
        store.assignToProject(original.id, matter)
        val copy = store.loadAllAccounts().single { it.id != original.id }
        store.moveToProject(copy.id, other)
        assertEquals(other, store.item(original.id).filedTo?.project)
    }

    @Test fun filedOriginalIsOutsideTheQueueAndShownUnderItsProject() = runTest {
        val store = newStore(); val original = attempted(store)
        store.assignToProject(original.id, matter)
        UploadQueue(store, object : Uploader {
            override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit) = error("not sent")
            override suspend fun mediaStatus(ids: List<String>) = emptyList<MediaStatus>()
        }).pauseCloudUploads()
        val kept = store.item(original.id)
        assertEquals(TransferState.waiting, kept.state)
        val s = QueueSections.of(listOf(kept))
        assertTrue((s.failed + s.unassigned + s.active + s.staged + s.landed).isEmpty())
        val tally = TransferTally.of(listOf(kept))
        assertEquals(0, tally.total)
        assertEquals(0, otherPendingCount(listOf(kept), other))
        assertEquals(matter.id, kept.shownProject?.id)
        assertEquals(listOf(kept), LibraryGrouping.itemsIn(listOf(kept), matter.id))
        assertEquals(listOf(matter.id), LibraryGrouping.projectsIn(listOf(kept), null).map { it.id })
    }

    @Test fun unassignedDetailSaysItOnceAndOffersFiling() = runTest {
        val item = attempted(newStore())
        assertEquals(listOf(tr("queue.unassigned"), tr("queue.scratchUnavailable")), queueDetailLines(item))
        assertTrue(offersFiling(item))
        assertFalse(offersFiling(TestItems.make(TransferState.waiting, matter)))
    }
}
