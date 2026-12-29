package com.aiworkdeck.mobile.features.queue

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.ArchiveMoveStatus
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.UploadHold
import com.aiworkdeck.mobile.services.isHeld

/** The sentences at the top of an item's detail page: what is happening, where the file is, why. */
internal fun queueDetailLines(item: CaptureItem, hold: UploadHold? = null): List<String> {
    val move = item.archiveMove?.takeIf { it.status != ArchiveMoveStatus.done }
    if (move == null && item.restsOnPhone) return listOfNotNull(item.queueCaption, item.unassignedHint)
    if (move == null && isHeld(item, hold)) return listOf(item.state.whereItIs)
    return listOf(if (move != null) item.queueCaption else item.state.detail, item.state.whereItIs)
}

/** The first line of an item's row. */
internal fun queueTitle(item: CaptureItem, hold: UploadHold?): String {
    val moving = item.archiveMove?.let { it.status != ArchiveMoveStatus.done } == true
    return if (!moving && isHeld(item, hold)) item.state.whereItIs else item.queueCaption
}

/** The status line in the viewer's details. */
internal fun viewerStatus(item: CaptureItem, hold: UploadHold?): String = when {
    item.restsOnPhone -> item.queueCaption
    isHeld(item, hold) -> item.state.whereItIs
    else -> item.state.detail + " · " + item.state.whereItIs
}

/** The queue offers "File to project" for this item, in its row and on its detail page. */
internal fun offersFiling(item: CaptureItem): Boolean = item.isUnassignedWaiting && !item.moveBlocksMutation

/** "Copy to project" is not offered for an original that already went to a project as a copy. */
internal fun offersCopy(item: CaptureItem): Boolean = item.filedTo == null

/**
 * The item the queue page has open after [item] was copied or filed; [carrier] is the one that goes to the project.
 * A copy opens itself; filing follows the capture only on its own open page, and never opens a page from the list.
 */
internal fun queueSelection(selected: String?, item: String, carrier: String, copied: Boolean): String? =
    if (copied || selected == item) carrier else selected

/**
 * 队列页的六段。镜像 iOS `QueueView` 的 failed / unassigned / active / staged / landed 过滤：
 * 移动中的件算「上传中」，移动失败算「失败」；没项目的待传件单列「未归类」，
 * 等用户确认账号的单列「在手机上」（[held]，dev-board#2949）。纯函数，JVM 单测直接调。
 */
data class QueueSections(
    val failed: List<CaptureItem>,
    val unassigned: List<CaptureItem>,
    val held: List<CaptureItem>,
    val active: List<CaptureItem>,
    val staged: List<CaptureItem>,
    val landed: List<CaptureItem>,
) {
    companion object {
        fun of(items: List<CaptureItem>, hold: (CaptureItem) -> UploadHold? = { null }): QueueSections {
            fun moveFailed(it: CaptureItem) = it.archiveMove?.status == ArchiveMoveStatus.failed
            val held = items.filter { it.state == TransferState.waiting && isHeld(it, hold(it)) }
            val heldIds = held.mapTo(HashSet()) { it.id }
            return QueueSections(
                failed = items.filter { moveFailed(it) || (!it.moveBlocksMutation && it.state == TransferState.failed) },
                unassigned = items.filter { it.isUnassignedWaiting },
                held = held,
                active = items.filter {
                    it.id !in heldIds && !moveFailed(it) && (it.moveBlocksMutation ||
                        (it.state == TransferState.waiting && !it.restsOnPhone) || it.state == TransferState.uploading)
                },
                staged = items.filter { !it.moveBlocksMutation && !moveFailed(it) && it.state == TransferState.uploaded },
                landed = items.filter { !it.moveBlocksMutation && !moveFailed(it) && it.state == TransferState.arrived },
            )
        }
    }
}
