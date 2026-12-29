package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.CloudWritable

/** What the camera page and the watermark call the chosen project. */
fun captureProjectName(project: RelayProject?): String = project?.name ?: tr("library.unknownProject")

/** What a project picker is for. */
enum class PickerPurpose { capture, assign, relocate }
enum class PickerFirstRow { scratch, unassigned }

/** The row above the projects, or null for none. 临时项目 needs cloud storage, and filing always goes to a real project. */
fun pickerFirstRow(purpose: PickerPurpose, cloud: CloudWritable, current: RelayProject?): PickerFirstRow? = when (purpose) {
    PickerPurpose.assign -> null
    PickerPurpose.relocate -> PickerFirstRow.scratch.takeIf { cloud == CloudWritable.yes }
    PickerPurpose.capture -> if (cloud == CloudWritable.yes || (cloud == CloudWritable.unknown && current?.isScratch == true)) PickerFirstRow.scratch
        else PickerFirstRow.unassigned
}

/** What a project picker shows under its first row. */
enum class PickerContent { empty, noMatch, projects }

/** 临时项目 is never in the list, so an account with nothing else has no project yet: guidance and a reload, not "no match". */
fun pickerContent(projects: List<RelayProject>, matches: List<RelayProject>): PickerContent = when {
    projects.all { it.isScratch } -> PickerContent.empty
    matches.isEmpty() -> PickerContent.noMatch
    else -> PickerContent.projects
}

/** 桌面端在线的判定窗口。项目列表由桌面端每分钟上报一次，三分钟没见着就当它离线了。 */
const val DESKTOP_ONLINE_WINDOW_MS = 3 * 60 * 1000L

/**
 * 别的项目里还没落盘的件数。队列页末尾提一句，免得切了项目之后它们被完全藏起来
 * ——「没显示」和「没有」在现场是两件后果差很远的事。
 *
 * 没记项目的件（旧记录、选项目之前拍的）也算「别处」：它们同样不在当前项目的视图里。
 */
fun otherPendingCount(items: List<CaptureItem>, selected: RelayProject?): Int =
    items.count { it.filedTo == null && (if (selected == null) it.project != null else it.project?.matches(selected) != true) && it.state != TransferState.arrived }

/** The server keeps the newest 1000 directory entries per desktop (MAX_DIR_ENTRIES) and does not say when it cut. */
const val CATALOG_CAP_PER_DESKTOP = 1000

private fun RelayProject.aliasSet(): Set<String> = (locations.orEmpty().map { "${it.deviceId}:${it.key}" } + "$deviceId:$key").toSet()
private fun RelayProject.desktopIds(): Set<String> =
    (locations.orEmpty().filter { it.kind == "desktop" }.map { it.deviceId } + listOfNotNull(deviceId.takeIf { it != "cloud" })).toSet()

/**
 * R1 D1 (main repo #2211): [selected] is a real project that a successfully loaded catalog no longer lists, so
 * it is no longer available from the desktop. Kept (not removed) when:
 * - the cloud scratch project is selected;
 * - any entry shares a deviceId:key location with it, even with another uid (a desktop project linked to a cloud
 *   project, or an upgraded desktop replacing its legacy uid);
 * - one of its desktops is at [CATALOG_CAP_PER_DESKTOP], because the server may have cut it from a full list.
 */
fun selectionRemoved(selected: RelayProject?, catalog: List<RelayProject>): Boolean {
    if (selected == null || selected.isScratch) return false
    val aliases = selected.aliasSet()
    if (catalog.any { it.matches(selected) || it.aliasSet().any(aliases::contains) }) return false
    return selected.desktopIds().none { id -> catalog.count { id in it.desktopIds() } >= CATALOG_CAP_PER_DESKTOP }
}

/** Workspace list: the catalog plus the capture project if the catalog does not list it (kept usable offline). */
fun workspaceProjects(loaded: List<RelayProject>, capture: RelayProject?): List<RelayProject> =
    loaded + listOfNotNull(capture?.takeIf { c -> loaded.none { it.matches(c) } })

/** A saved scratch selection is dropped only when the server says there is no storage; everything stays usable offline. */
suspend fun restoredCaptureProject(saved: RelayProject?, cloudWritable: suspend () -> CloudWritable): RelayProject? =
    if (saved?.isScratch == true && cloudWritable() == CloudWritable.no) null else saved

/** The project the camera starts with, before anything is asked over the network. */
fun startupProject(saved: RelayProject?, signedIn: Boolean): RelayProject? = saved?.takeUnless { it.isScratch && !signedIn }

/**
 * 桌面端是否在线。[lastSeenMs] 是最近一次 `myProjects()` 成功、且返回里含当前项目所在
 * 设备的时刻；从没见过（null）一律离线。
 *
 * **宁可说离线也不要假装在线**——用户看到「在线」会以为照片已经在往电脑走。
 */
fun isDesktopOnline(lastSeenMs: Long?, nowMs: Long): Boolean =
    lastSeenMs != null && nowMs - lastSeenMs in 0 until DESKTOP_ONLINE_WINDOW_MS

/** "waiting 5 min" style label for how long the desktop has been away, as a contract key and number (iOS RelativeTime.short). */
fun relativeShortKey(sinceMs: Long, nowMs: Long): Pair<String, Long> {
    val s = maxOf(0L, (nowMs - sinceMs) / 1000)
    return when {
        s < 60 -> "time.secondsAgo" to s
        s < 3600 -> "time.minutesAgo" to s / 60
        s < 86400 -> "time.hoursAgo" to s / 3600
        else -> "time.daysAgo" to s / 86400
    }
}

/**
 * The account behind [snapshot]'s session (Backend.accountSnapshot), or null when it cannot be read or the session
 * changed while the request was in flight: the caller then keeps what it shows. Never throws except cancellation.
 */
suspend fun restoredAccount(snapshot: com.aiworkdeck.mobile.services.Backend): com.aiworkdeck.mobile.services.AccountUser? = try {
    snapshot.me().takeIf { snapshot.personalAccountScope() != null }
} catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
