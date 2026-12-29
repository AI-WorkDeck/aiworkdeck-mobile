package com.aiworkdeck.mobile.features.queue

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.ArchiveMoveStatus
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.UploadHold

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

/** Waiting for the account, not for its turn: "uploading" would be untrue. The reason is shown next to it. */
private fun isHeld(item: CaptureItem, hold: UploadHold?): Boolean = hold != null && item.state == TransferState.waiting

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
 * 队列页的五段。镜像 iOS `QueueView` 的 failed / unassigned / active / staged / landed 过滤：
 * 移动中的件算「上传中」，移动失败算「失败」；没项目的待传件单列「未归类」。纯函数，JVM 单测直接调。
 */
data class QueueSections(
    val failed: List<CaptureItem>,
    val unassigned: List<CaptureItem>,
    val active: List<CaptureItem>,
    val staged: List<CaptureItem>,
    val landed: List<CaptureItem>,
) {
    companion object {
        fun of(items: List<CaptureItem>): QueueSections {
            fun moveFailed(it: CaptureItem) = it.archiveMove?.status == ArchiveMoveStatus.failed
            return QueueSections(
                failed = items.filter { moveFailed(it) || (!it.moveBlocksMutation && it.state == TransferState.failed) },
                unassigned = items.filter { it.isUnassignedWaiting },
                active = items.filter {
                    !moveFailed(it) && (it.moveBlocksMutation ||
                        (it.state == TransferState.waiting && !it.restsOnPhone) || it.state == TransferState.uploading)
                },
                staged = items.filter { !it.moveBlocksMutation && !moveFailed(it) && it.state == TransferState.uploaded },
                landed = items.filter { !it.moveBlocksMutation && !moveFailed(it) && it.state == TransferState.arrived },
            )
        }
    }
}
