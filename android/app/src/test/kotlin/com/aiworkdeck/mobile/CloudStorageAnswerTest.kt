// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.time.Instant

/** dev-board#2949: "no cloud storage" is only what the server said; no answer changes nothing. */
class CloudStorageAnswerTest {
    @Rule @JvmField val tmp = TemporaryFolder()
    private val desk = RelayProject("dev-1", key = "p1", name = "Matter")
    private val scratch = RelayProject("cloud", key = "41", name = "scratch", projectUid = "scratch", isDefault = true, projectType = "SCRATCH")

    private class Cloud(var answer: CloudWritable) : Uploader {
        val sent = mutableListOf<String>()
        override suspend fun upload(item: CaptureItem, project: RelayProject, fileName: String, onProgress: (Double) -> Unit): UploadResult {
            sent += item.id
            return UploadResult(code = 0, id = 1, clientMediaId = item.id, delivered = false)
        }
        override suspend fun mediaStatus(ids: List<String>) = emptyList<MediaStatus>()
        override suspend fun persistentCloudWritable() = answer
    }

    @Test fun unknownKeepsTheChosenScratchProjectAndNoClearsIt() = runTest {
        assertEquals(scratch, restoredCaptureProject(scratch) { CloudWritable.unknown })
        assertNull(restoredCaptureProject(scratch) { CloudWritable.no })
    }

    @Test fun coldStartHasItsProjectBeforeAnyRequest() {
        assertEquals(desk, startupProject(desk, signedIn = true))
        assertEquals(scratch, startupProject(scratch, signedIn = true))
        assertNull(startupProject(scratch, signedIn = false))
    }

    @Test fun unknownLeavesScratchPhotosWaitingAndSendsDesktopOnes() = runTest {
        val store = EvidenceStore(tmp.newFolder(), DeviceFacts(model = "x", osVersion = "14", appVersion = "1.0.0"))
        suspend fun photo(project: RelayProject) = store.save(MediaKind.photo, tmp.newFile().apply { writeText("x") }, Instant.now(), null, project)
        val mine = photo(scratch); val desktop = photo(desk)
        val cloud = Cloud(CloudWritable.unknown); val queue = UploadQueue(store, cloud)
        queue.kick()
        assertEquals(listOf(desktop.id), cloud.sent)
        val kept = store.loadAllAccounts().single { it.id == mine.id }
        assertEquals(scratch, kept.project)
        assertFalse(kept.scratchReleased)
        assertNull(kept.unassignedHint)
        assertEquals(TransferState.waiting, kept.state)
        cloud.answer = CloudWritable.yes
        queue.kick()
        assertEquals(listOf(desktop.id, mine.id), cloud.sent)
    }

    @Test fun aRefusalIsReportedOnceSoTheCameraStopsUsingScratch() = runTest {
        val store = EvidenceStore(tmp.newFolder(), DeviceFacts(model = "x", osVersion = "14", appVersion = "1.0.0"))
        store.save(MediaKind.photo, tmp.newFile().apply { writeText("x") }, Instant.now(), null, scratch)
        val cloud = Cloud(CloudWritable.unknown); val queue = UploadQueue(store, cloud)
        queue.kick(); assertFalse(queue.consumeScratchRefused())
        cloud.answer = CloudWritable.no
        queue.kick(); assertTrue(queue.consumeScratchRefused()); assertFalse(queue.consumeScratchRefused())
    }

    @Test fun cameraAndWatermarkSayUnassignedWithoutAProject() {
        assertEquals(tr("library.unknownProject"), captureProjectName(null))
        assertEquals("Matter", captureProjectName(desk))
    }

    @Test fun scratchIsOfferedOnlyWithCloudStorageAndNeverForFiling() {
        for (cloud in CloudWritable.entries) for (current in listOf(null, desk, scratch))
            assertNull(pickerFirstRow(PickerPurpose.assign, cloud, current))
        assertEquals(PickerFirstRow.scratch, pickerFirstRow(PickerPurpose.capture, CloudWritable.yes, null))
        assertEquals(PickerFirstRow.unassigned, pickerFirstRow(PickerPurpose.capture, CloudWritable.no, scratch))
        assertEquals(PickerFirstRow.unassigned, pickerFirstRow(PickerPurpose.capture, CloudWritable.unknown, null))
        assertEquals(PickerFirstRow.scratch, pickerFirstRow(PickerPurpose.capture, CloudWritable.unknown, scratch))
        assertEquals(PickerFirstRow.scratch, pickerFirstRow(PickerPurpose.relocate, CloudWritable.yes, null))
        assertNull(pickerFirstRow(PickerPurpose.relocate, CloudWritable.no, scratch))
        assertNull(pickerFirstRow(PickerPurpose.relocate, CloudWritable.unknown, null))
    }

    @Test fun anAccountWithOnlyTheScratchProjectHasNoProjectYet() {
        assertEquals(PickerContent.empty, pickerContent(listOf(scratch), emptyList()))
        assertEquals(PickerContent.empty, pickerContent(emptyList(), emptyList()))
        assertEquals(PickerContent.noMatch, pickerContent(listOf(scratch, desk), emptyList()))
        assertEquals(PickerContent.projects, pickerContent(listOf(scratch, desk), listOf(desk)))
    }

    @Test fun aFailedPriceQuestionDoesNotHideAnOpeningThatNeedsNoPrice() = runTest {
        fun consent(open: Boolean) = BackupConsent(false, false, false, cloudAccess = CloudAccess(false, false, false, "policy_required"),
            billing = Json.parseToJsonElement("""{"accepted":false,"acceptEnabled":$open,"egressPrice":{"cashCentsPerGiB":60}}"""))
        suspend fun opening(open: Boolean, region: AccountRegion = AccountRegion.cn, pro: suspend () -> Boolean) =
            cloudOpeningNow(consent(open), PostpaidEntry.available, "cn", region, "external", pro)
        val fails: suspend () -> Boolean = { throw java.io.IOException("offline") }
        assertEquals(CloudOpening.postpaid, opening(true, pro = fails))
        assertNull("Pro cannot be confirmed", opening(false, pro = fails))
        assertEquals(CloudOpening.pro, opening(false) { true })
        assertNull(opening(false) { false })
        assertNull(opening(false, AccountRegion.intl) { true })
    }

    @Test fun opensCloudStorageOnlyWhereThisAccountCanTurnItOnNow() {
        val offer = Json.parseToJsonElement("""{"accepted":false,"acceptEnabled":true,"egressPrice":{"cashCentsPerGiB":60}}""")
        val closed = Json.parseToJsonElement("""{"accepted":false,"acceptEnabled":false,"egressPrice":{"cashCentsPerGiB":60}}""")
        val accepted = Json.parseToJsonElement("""{"accepted":true,"acceptEnabled":true,"egressPrice":{"cashCentsPerGiB":60}}""")
        fun consent(billing: kotlinx.serialization.json.JsonElement?, write: Boolean = false, frozen: Boolean = false) = BackupConsent(false, false, false,
            cloudAccess = CloudAccess(write, write, write, "policy_required", frozen = frozen), billing = billing)
        fun opening(c: BackupConsent?, entry: PostpaidEntry = PostpaidEntry.available, flavor: String = "cn", region: AccountRegion = AccountRegion.cn, pro: Boolean = false) =
            cloudOpening(c, entry, flavor, region, pro, "external")
        assertEquals(CloudOpening.postpaid, opening(consent(offer)))
        assertEquals(CloudOpening.pro, opening(consent(closed), pro = true))
        assertNull(opening(consent(closed)))
        assertNull("already open", opening(consent(offer, write = true), pro = true))
        assertNull("frozen", opening(consent(offer, frozen = true), pro = true))
        assertNull("restricted", opening(consent(accepted), pro = false))
        assertNull("not read yet", opening(null, pro = true))
        assertNull("BQT", opening(consent(offer), PostpaidEntry.bqt, pro = true))
        assertNull("account kind unknown", opening(consent(offer), PostpaidEntry.unknown, pro = true))
        assertNull(opening(consent(offer), flavor = "intl"))
        assertNull(opening(consent(offer), region = AccountRegion.intl))
    }
}
