// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.library.cellLabel
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.model.TransferTally
import com.aiworkdeck.mobile.services.CloudWritable
import org.junit.Assert.*
import org.junit.Test

class UnassignedPresentationTest {
    private val unassigned = TestItems.make(TransferState.waiting, null)

    @Test fun scratchSelectionRequiresStorageAndDesktopSelectionDoesNot() = kotlinx.coroutines.test.runTest {
        val scratch = com.aiworkdeck.mobile.model.RelayProject("cloud", key = "1", name = "scratch", isDefault = true)
        val desktop = com.aiworkdeck.mobile.model.RelayProject("desktop", key = "2", name = "desktop")
        assertNull(restoredCaptureProject(scratch) { CloudWritable.no })
        assertEquals(scratch, restoredCaptureProject(scratch) { CloudWritable.yes })
        assertEquals(desktop, restoredCaptureProject(desktop) { error("desktop must not query storage") })
    }

    @Test fun listExplainsThatAProjectIsNeeded() {
        assertEquals(tr("queue.unassigned"), unassigned.queueCaption)
    }

    @Test fun headerDoesNotCountUnassignedAsUploading() {
        val tally = TransferTally.of(listOf(unassigned))
        assertEquals(0, tally.uploading)
        assertEquals(1, tally.total)
        assertEquals(1, tally.unassigned)
    }

    @Test fun gridAccessibilityDoesNotSayUploading() {
        assertTrue(cellLabel(unassigned).contains(tr("queue.unassigned")))
        assertFalse(cellLabel(unassigned).contains(TransferState.waiting.caption))
    }
}
