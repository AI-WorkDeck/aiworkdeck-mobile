// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.ProjectLocation
import com.aiworkdeck.mobile.model.RelayProject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** R1 D1 (aiworkdeck #2211): when a successfully loaded catalog means the capture project is no longer available from the desktop. */
class ProjectRemovedTest {
    private val deleted = RelayProject(deviceId = "mac", key = "7", name = "Matter A", projectUid = "uid-a")
    private val other = RelayProject(deviceId = "mac", key = "8", name = "Matter B", projectUid = "uid-b")
    private val scratch = RelayProject(deviceId = "cloud", key = "41", name = "临时项目", projectUid = "scratch", isDefault = true, projectType = "SCRATCH")

    @Test fun missingFromAGoodCatalogIsRemoved() {
        assertTrue(selectionRemoved(deleted, listOf(other)))
        assertTrue("a good empty catalog means the last project was deleted", selectionRemoved(deleted, emptyList()))
    }

    @Test fun listedProjectScratchAndNoSelectionAreKept() {
        assertFalse(selectionRemoved(deleted, listOf(other, deleted)))
        assertFalse(selectionRemoved(deleted.copy(projectUid = null), listOf(deleted.copy(projectUid = null))))
        assertFalse("the scratch project is never removed", selectionRemoved(scratch, listOf(other)))
        assertFalse(selectionRemoved(null, listOf(other)))
    }

    /** A changed uid (desktop project linked to a cloud project, or an upgraded desktop) with the same deviceId:key is kept. */
    @Test fun changedUidWithTheSameLocationIsKept() {
        assertFalse(selectionRemoved(deleted, listOf(other, deleted.copy(projectUid = "cloud-uid"))))
        val viaLocation = RelayProject("cloud", null, "99", "Matter A", "cloud-uid", listOf(
            ProjectLocation("cloud", "cloud", "99"), ProjectLocation("desktop", "mac", "7", online = true)))
        assertFalse(selectionRemoved(deleted, listOf(viaLocation)))
    }

    /** The server keeps only the newest 1000 entries per desktop and sends no truncated flag: never clear at the cap. */
    @Test fun fullDesktopCatalogNeverClears() {
        fun desktop(device: String, n: Int) = (0 until n).map { RelayProject(device, null, "k$it", "P$it", "$device-$it") }
        assertFalse(selectionRemoved(deleted, desktop("mac", CATALOG_CAP_PER_DESKTOP)))
        assertTrue(selectionRemoved(deleted, desktop("mac", CATALOG_CAP_PER_DESKTOP - 1)))
        assertTrue("another full desktop says nothing about this one", selectionRemoved(deleted, desktop("pc", CATALOG_CAP_PER_DESKTOP)))
    }

    /**
     * WorkspaceScreen builds its list from the model's selection read after reconcileSelection (not the stale Compose
     * state): once cleared, the removed project is not appended back; a listed or kept-offline capture project is.
     */
    @Test fun workspaceListDoesNotReAddAClearedProject() {
        assertEquals(listOf(other), workspaceProjects(listOf(other), null))
        assertEquals(listOf(other, deleted), workspaceProjects(listOf(other), deleted))
        assertEquals(listOf(other, deleted), workspaceProjects(listOf(other, deleted), deleted))
    }

    @Test fun removedTextNamesTheProject() {
        assertTrue(com.aiworkdeck.mobile.design.tr("project.removedOnDesktop", mapOf("name" to "Matter A")).contains("Matter A"))
    }
}
