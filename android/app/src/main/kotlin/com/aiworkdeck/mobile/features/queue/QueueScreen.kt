package com.aiworkdeck.mobile.features.queue

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.heading
import com.aiworkdeck.mobile.design.ConfirmDialog
import com.aiworkdeck.mobile.design.GateState
import com.aiworkdeck.mobile.design.GroupedSection
import com.aiworkdeck.mobile.design.OverlayHost
import com.aiworkdeck.mobile.design.RoundIconButton
import com.aiworkdeck.mobile.design.RowMin
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.ValueRow
import com.aiworkdeck.mobile.design.arrive
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.PickerPurpose
import com.aiworkdeck.mobile.features.settings.CloudOpeningPage
import com.aiworkdeck.mobile.features.settings.rememberCloudOpening
import com.aiworkdeck.mobile.services.CloudOpening
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.LocalOnDark
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.StatusDot
import com.aiworkdeck.mobile.design.LocalWindowLayout
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.maintenanceNow
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.auth.ProjectPickerScreen
import com.aiworkdeck.mobile.features.library.EvidenceThumb
import com.aiworkdeck.mobile.features.library.LibraryTime
import com.aiworkdeck.mobile.model.ArchiveMoveStatus
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.IsoTime
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.CaptureOrganization
import com.aiworkdeck.mobile.services.UploadHold
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * 上传队列。存在的理由只有一个：**出事的时候能看懂、能自救。**
 * 只给一个红点，用户既不知道该重试还是该找人，也不知道是自己网络的问题还是我们的问题。
 *
 * 汇总全部项目和未归类资料；切换采集目标不改变这里的范围。点一行看详情（缩略图、状态、
 * 项目、时刻、进度、整理结果、到期日、文件指纹），长按或在详情里移动 / 复制到别的项目。
 * 镜像 iOS `QueueView`；宽屏横放时列表与详情并排。
 */
@Composable
fun QueueScreen(model: AppModel, onClose: () -> Unit) {
    val all by model.items.collectAsStateWithLifecycle()
    val hidden by model.hiddenCaptures.collectAsStateWithLifecycle()
    val expiry by model.cloudExpiry.collectAsStateWithLifecycle()
    val progress by model.uploadProgress.collectAsStateWithLifecycle()
    val organizations by model.organizations.collectAsStateWithLifecycle()

    var selectedId by rememberSaveable { mutableStateOf<String?>(null) }
    // 正在为哪件选目标项目：id 与要做的事
    var actionId by rememberSaveable { mutableStateOf<String?>(null) }
    var action by rememberSaveable { mutableStateOf(ProjectAction.move) }
    var error by remember { mutableStateOf<String?>(null) }
    val down = maintenanceNow()
    val shownError = maintained(error).takeIf { it != down }
    val prompt by model.retryPrompt.collectAsStateWithLifecycle()
    DisposableEffect(Unit) { onDispose { model.dismissRetryPrompt() } }
    val scope = rememberCoroutineScope()

    // 开着队列页时每 20 秒问一次投递回执——「已暂存」翻成「已落盘」的那一下应该发生在
    // 用户眼前，而不是下次冷启动。
    LaunchedEffect(Unit) {
        while (isActive) {
            model.checkDelivered()
            delay(20_000)
        }
    }

    val hold by model.uploadHolds.collectAsStateWithLifecycle()
    val sections = QueueSections.of(all, hold)
    val selected = all.firstOrNull { it.id == selectedId }
    val actionItem = all.firstOrNull { it.id == actionId }
    fun startAction(item: CaptureItem, what: ProjectAction) { actionId = item.id; action = what }
    val retry: (CaptureItem) -> Unit = { item -> model.retry(item.id, onError = { error = it }) }

    LightStatusBar()
    WorkdeckTheme(dark = false) {
        val wide = LocalWindowLayout.current.splitPanes
        // The detail is a grouped page; on a phone it fills the screen, so the status-bar strip takes its colour too.
        Box(Modifier.fillMaxSize().background(if (!wide && selected != null) Tk.L.groupedPage else Tk.L.page).safeDrawingPadding()) {
            val list: @Composable (Modifier) -> Unit = { modifier ->
                Column(modifier) {
                    TopBar(
                        canRetryAll = sections.failed.any { it.archiveMove == null } || all.any { hold(it).let { h -> h == UploadHold.confirmAccount || h == UploadHold.verifyingAccount || h == UploadHold.organizing } },
                        onRetryAll = { model.retryFailedUploads(onError = { error = it }) },
                        onClose = onClose,
                    )
                    // LazyColumn's content isn't composable: read the theme-aware colours here
                    val onDark = LocalOnDark.current
                    val unassignedTint = Tk.L.fgMuted
                    if (wide || selected == null) { MaintenanceLine(down, model); shownError?.let { ErrorLine(it) { error = null } } }
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, bottom = Tk.Sp.s4),
                    ) {
                        val rows = RowCallbacks(
                            selectedId = selectedId, expiry = expiry, progress = progress,
                            onSelect = { selectedId = it.id; error = null }, onRetry = retry, onAction = ::startAction, hold = hold,
                        )
                        if (hidden.verifying > 0) item(key = "verifying") {
                            StatusLine(tr("library.hiddenVerifying", mapOf("n" to hidden.verifying)),
                                actions = listOf(tr("project.retry") to { model.verifyAccount(onError = { error = it }) }), actionTags = listOf("verify-account"))
                        }
                        section(tr("queue.section.failed"), sections.failed, if (onDark) Tk.S.failedOnDark else Tk.S.failed, rows)
                        section(tr("library.unknownProject"), sections.unassigned, unassignedTint, rows)
                        section(tr("where.waiting"), sections.held, unassignedTint, rows)
                        section(tr("queue.section.uploading"), sections.active, if (onDark) Tk.S.waitingOnDark else Tk.S.waiting, rows)
                        section(tr("queue.section.staged"), sections.staged, if (onDark) Tk.S.movingOnDark else Tk.S.moving, rows)
                        section(tr("queue.section.landed"), sections.landed, if (onDark) Tk.S.arrivedOnDark else Tk.S.arrived, rows)
                        if (all.isEmpty() && hidden.verifying == 0) item(key = "empty") { Empty() }
                    }
                }
            }
            val detail: @Composable (Modifier, Boolean) -> Unit = { modifier, showBack ->
                val detailScroll = rememberScrollState()
                Column(modifier.background(Tk.L.groupedPage)) {
                    DetailBar(showBack = showBack, onBack = { selectedId = null })
                    if (selected != null && detailScroll.value > 0) Hairline(color = Tk.L.rule)
                    if (selected != null) {
                        Details(
                            item = selected,
                            scroll = detailScroll,
                            progress = progress[selected.id] ?: selected.progress,
                            organization = organizations[selected.id],
                            expiresAt = expiry[selected.effectiveClientMediaId.lowercase()],
                            currentBinding = model.archiveMoveBinding(),
                            hold = hold(selected),
                            onRetry = { retry(selected) },
                            onAction = { startAction(selected, it) },
                        )
                    } else {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text(tr("queue.chooseItem"), style = Fonts.body(), color = Tk.L.fgMuted)
                        }
                    }
                }
            }

            if (wide) {
                Row(Modifier.fillMaxSize()) {
                    list(Modifier.width(340.dp).fillMaxHeight())
                    Box(Modifier.width(1.dp).fillMaxHeight().background(Tk.L.rule))
                    detail(Modifier.weight(1f).fillMaxHeight(), false)
                }
            } else {
                var shownDetail by remember { mutableStateOf(selected) }
                if (selected != null) shownDetail = selected
                list(Modifier.fillMaxSize())
                com.aiworkdeck.mobile.design.OverlayHost(selected != null, push = true) {
                    val item = shownDetail
                    if (item != null) {
                        val detailScroll = rememberScrollState()
                        Column(Modifier.fillMaxSize().background(Tk.L.groupedPage)) {
                            DetailBar(showBack = true, onBack = { selectedId = null })
                            // On a phone this page covers the list, so it has to say it itself (dev-board#2949).
                            MaintenanceLine(down, model)
                            shownError?.let { ErrorLine(it) { error = null } }
                            if (detailScroll.value > 0) Hairline(color = Tk.L.rule)
                            Details(
                                item = item,
                                scroll = detailScroll,
                                progress = progress[item.id] ?: item.progress,
                                organization = organizations[item.id],
                                expiresAt = expiry[item.effectiveClientMediaId.lowercase()],
                                currentBinding = model.archiveMoveBinding(),
                                hold = hold(item),
                                onRetry = { retry(item) },
                                onAction = { startAction(item, it) },
                            )
                        }
                    }
                }
            }

            // 竖屏下详情是一层：返回键先回列表，不直接关掉队列
            BackHandler(enabled = !wide && selected != null && actionItem == null) { selectedId = null }
        }

        prompt?.let { p ->
            ConfirmDialog(p.title, p.text, confirm = tr("queue.confirmUpload"),
                onConfirm = { model.confirmRetry(p, onError = { error = it }) },
                onDismiss = { model.dismissRetryPrompt() })
        }

        var shownAction by remember { mutableStateOf(actionItem) }
        if (actionItem != null) shownAction = actionItem
        OverlayHost(actionItem != null) { shownAction?.let { item ->
            BackHandler { actionId = null }
            ProjectPickerScreen(
                model, onClose = { actionId = null }, purpose = if (action == ProjectAction.file) PickerPurpose.assign else PickerPurpose.relocate,
                titleKey = when (action) { ProjectAction.copy -> "queue.copy"; ProjectAction.file -> "library.assign"; ProjectAction.move -> "library.move" },
                hintKey = when {
                    action == ProjectAction.copy || (action == ProjectAction.file && item.uploadAttempted) -> "queue.copyHint"
                    action == ProjectAction.file || item.canMoveToProject -> "library.moveHint"
                    else -> "queue.moveHint"
                },
                onSelect = { target ->
                    val what = action
                    scope.launch {
                        try {
                            when (what) {
                                ProjectAction.copy -> selectedId = queueSelection(selectedId, item.id, model.copy(item, target).id, copied = true)
                                ProjectAction.move -> model.move(item, target)
                                ProjectAction.file -> model.assignCaptures(setOf(item.id), target).firstOrNull()?.let {
                                    selectedId = queueSelection(selectedId, item.id, it.id, copied = false)
                                }
                            }
                            actionId = null
                        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                        catch (e: Exception) { actionId = null; error = userFacingMessage(e) }
                    }
                },
            )
        } }
    }
}

/** What went wrong with the last action on this page, until the user closes it. */
@Composable
private fun MaintenanceLine(text: String?, model: AppModel) {
    if (text != null) StatusLine(text, actions = listOf(tr("project.retry") to { model.probeMaintenance() }), actionTags = listOf("maintenance-retry"), modifier = Modifier.padding(horizontal = Tk.Sp.s5))
}

@Composable
private fun ErrorLine(message: String, onDismiss: () -> Unit) {
    StatusLine(message, error = true, actions = listOf(tr("common.ok") to onDismiss), modifier = Modifier.padding(horizontal = Tk.Sp.s5))
}

/** What choosing a project does with the item. */
internal enum class ProjectAction { move, copy, file }

private class RowCallbacks(
    val selectedId: String?,
    val expiry: Map<String, String>,
    val progress: Map<String, Double>,
    val onSelect: (CaptureItem) -> Unit,
    val onRetry: (CaptureItem) -> Unit,
    val onAction: (CaptureItem, ProjectAction) -> Unit,
    val hold: (CaptureItem) -> UploadHold?,
)

/** 一段。空段不占位——五段全画会让「失败」段在最需要被看见的时候排在一堆空标题里。 */
private fun LazyListScope.section(title: String, items: List<CaptureItem>, tint: Color, rows: RowCallbacks) {
    if (items.isEmpty()) return
    item(key = "h-$title") {
        Row(
            Modifier.fillMaxWidth().padding(top = Tk.Sp.s6, bottom = Tk.Sp.s2),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(title, style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.weight(1f).semantics { heading() })
            Text(items.size.toString(), style = Fonts.tabular(Fonts.small()), color = tint)
        }
    }
    items(items, key = { it.id }) { item ->
        QueueRow(
            item = item,
            selected = rows.selectedId == item.id,
            progress = rows.progress[item.id] ?: item.progress,
            expiresAt = rows.expiry[item.effectiveClientMediaId.lowercase()],
            hold = rows.hold(item),
            onSelect = { rows.onSelect(item) },
            onRetry = { rows.onRetry(item) },
            onAction = { rows.onAction(item, it) },
        )
        Hairline(color = Tk.L.rule)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun QueueRow(
    item: CaptureItem, selected: Boolean, progress: Double, expiresAt: String?, hold: UploadHold?,
    onSelect: () -> Unit, onRetry: () -> Unit, onAction: (ProjectAction) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.sm)).background(if (selected) Tk.L.accentWash else Color.Transparent),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
    ) {
        Box(Modifier.weight(1f)) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = RowMin)
                    .combinedClickable(onClick = onSelect, onLongClick = { menuOpen = true })
                    .semantics { this.selected = selected }
                    .padding(vertical = Tk.Sp.s3),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
            ) {
                EvidenceThumb(item, onDark = false, modifier = Modifier.size(48.dp).clip(RoundedCornerShape(Tk.R.sm)))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                        StatusDot(item, item.queueState, size = 6.dp)
                        Text(queueTitle(item, hold), style = Fonts.lead(), color = Tk.L.fg, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        Text(LibraryTime.clock(item.capturedAt), style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted, maxLines = 1)
                    }
                    Text(item.shownProject?.name ?: tr("library.unknownProject"), style = Fonts.body(), color = Tk.L.fgMuted,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    item.unassignedHint?.let { Text(it, style = Fonts.small(), color = Tk.L.fgMuted) }
                    if (item.state == TransferState.uploading && progress > 0.0) ProgressLine(progress)
                    else if (item.state == TransferState.uploading || (item.state == TransferState.waiting && !item.restsOnPhone && hold == null)) {
                        IndeterminateProgressLine()
                    }
                    // dev-board#2949: say why the queue is not sending it
                    hold?.let { Text(tr(it.messageKey), style = Fonts.small(), color = Tk.L.fgMuted) }
                    // 失败原因照实显示。区分「你的网络」与「我们这边」，用户才知道是该换个地方重试还是该找人。
                    item.queueError?.takeIf { it.isNotEmpty() }?.let { Text(it, style = Fonts.small(), color = Tk.L.danger) }
                    // 中转区不是网盘：到期未被桌面端取走就会被清理。只在还剩不到 3 天时说话。
                    if (item.state == TransferState.uploaded && expiresSoon(expiresAt, Instant.now())) {
                        expiryDate(expiresAt)?.let { Text(tr("queue.expiresOn", mapOf("date" to it)), style = Fonts.small(), color = Tk.L.warning) }
                    }
                }
                Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = Tk.L.fgFaint, modifier = Modifier.size(20.dp))
            }
            DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }, shape = RoundedCornerShape(Tk.R.md), containerColor = Tk.L.card,
                border = androidx.compose.foundation.BorderStroke(1.dp, Tk.L.rule),
                tonalElevation = 0.dp, shadowElevation = 8.dp, modifier = Modifier.widthIn(min = 180.dp)) {
                ProjectMenuItems(item) { menuOpen = false; onAction(it) }
            }
        }
        if (offersFiling(item)) TextLinkButton(tr("library.assign"), { onAction(ProjectAction.file) })
        else if (canRetry(item, hold)) TextLinkButton(tr("project.retry"), onRetry)
    }
}

/** Retry: failed captures of this account, and captures waiting for the user to confirm their account (dev-board#2949). */
private fun canRetry(item: CaptureItem, hold: UploadHold?): Boolean =
    hold == UploadHold.confirmAccount || hold == UploadHold.verifyingAccount || hold == UploadHold.organizing || (item.state == TransferState.failed && item.archiveMove == null && hold != UploadHold.otherAccount)

private val UploadHold.messageKey: String get() = when (this) {
    UploadHold.otherAccount -> "queue.otherAccount"
    UploadHold.confirmAccount -> "queue.confirmAccount"
    UploadHold.verifyingAccount -> "queue.accountVerifying"
    UploadHold.organizing -> "queue.stillOrganizing"
}

/** 长按菜单：只在真能移动时给「移动」（规则同 iOS projectActions）；移动进行中不能复制。 */
@Composable
private fun ProjectMenuItems(item: CaptureItem, onAction: (ProjectAction) -> Unit) {
    if (offersFiling(item)) {
        DropdownMenuItem(
            text = { Text(tr("library.assign"), style = Fonts.lead(), color = Tk.L.fg) },
            leadingIcon = { Icon(painterResource(R.drawable.ic_folder), contentDescription = null) },
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            onClick = { onAction(ProjectAction.file) },
        )
        return
    }
    if (item.canMoveToProject || item.canRequestArchiveMove) {
        DropdownMenuItem(
            text = { Text(tr("library.move"), style = Fonts.lead(), color = Tk.L.fg) },
            leadingIcon = { Icon(painterResource(R.drawable.ic_folder), contentDescription = null) },
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            onClick = { onAction(ProjectAction.move) },
        )
    }
    DropdownMenuItem(
        text = { Text(tr("queue.copy"), style = Fonts.lead(), color = Tk.L.fg) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_content_copy), contentDescription = null) },
        contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
        enabled = !item.moveBlocksMutation,
        onClick = { onAction(ProjectAction.copy) },
    )
}

@Composable
private fun ProgressLine(progress: Double) {
    // 进度条永远给一点起始宽度：0% 的条看起来像卡死了，实际是刚开始
    Box(Modifier.fillMaxWidth().padding(top = 4.dp).height(4.dp).clip(RoundedCornerShape(2.dp)).background(Tk.L.track)) {
        Box(Modifier.fillMaxWidth(progress.toFloat().coerceIn(0.05f, 1f)).height(4.dp).clip(RoundedCornerShape(2.dp)).background(if (LocalOnDark.current) Tk.L.accentText else Tk.L.accent))
    }
}

@Composable
private fun IndeterminateProgressLine() {
    androidx.compose.material3.LinearProgressIndicator(
        modifier = Modifier.fillMaxWidth().padding(top = 4.dp).height(4.dp).clip(RoundedCornerShape(2.dp)),
        color = if (LocalOnDark.current) Tk.L.accentText else Tk.L.accent,
        trackColor = Tk.L.track,
        gapSize = 0.dp,
    )
}

@Composable
private fun Empty() {
    // Spec 2.7: the empty block in the lower part of the page, title and one sentence; no icon.
    GateState(tr("library.empty"), tr("queue.emptyHint"), primary = null, modifier = Modifier.padding(top = 160.dp).arrive())
}

/** 一件的详情。镜像 iOS `QueueView.details`。 */
@Composable
private fun Details(
    item: CaptureItem,
    scroll: androidx.compose.foundation.ScrollState,
    progress: Double,
    organization: CaptureOrganization?,
    expiresAt: String?,
    currentBinding: String?,
    hold: UploadHold?,
    onRetry: () -> Unit,
    onAction: (ProjectAction) -> Unit,
) {
    val move = item.archiveMove?.takeIf { it.status != ArchiveMoveStatus.done }
    var openingReload by remember { mutableStateOf(0) }
    val opening = rememberCloudOpening(offersFiling(item), openingReload)
    var openingPage by remember { mutableStateOf<CloudOpening?>(null) }
    openingPage?.let { CloudOpeningPage(it) { openingPage = null; openingReload++ } }
    // Spec 5 (P5): a detail page on `groupedPage`: the picture, what is happening and where the file is, then the facts
    // as rows in cards, the actions as rows, the one primary action (Retry) when it applies, the fingerprint last.
    Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(horizontal = Tk.Sp.s4).padding(bottom = Tk.Sp.s8)) {
        Column(Modifier.widthIn(max = 640.dp)) {
            EvidenceThumb(item, onDark = false, modifier = Modifier.padding(top = Tk.Sp.s2).fillMaxWidth().height(200.dp).clip(RoundedCornerShape(Tk.R.lg)), iconSize = 40.dp)
            queueDetailLines(item, hold).forEachIndexed { i, line ->
                Text(line, style = if (i == 0) Fonts.title() else Fonts.body(), color = if (i == 0) Tk.L.fg else Tk.L.fgMuted,
                    modifier = Modifier.padding(start = Tk.Sp.s4, end = Tk.Sp.s4, top = if (i == 0) Tk.Sp.s4 else Tk.Sp.s1))
            }
            hold?.let { StatusLine(tr(it.messageKey), error = it == UploadHold.otherAccount, modifier = Modifier.padding(horizontal = Tk.Sp.s4)) }
            if (item.state == TransferState.uploading || (item.state == TransferState.waiting && !item.restsOnPhone && hold == null)) Column(Modifier.padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2)) {
                if (item.state == TransferState.uploading && progress > 0.0) ProgressLine(progress) else IndeterminateProgressLine()
                Text(tr("organize.uploading"), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s1))
            }
            GroupedSection {
                row { ValueRow(tr("project.eyebrow"), item.shownProject?.name ?: tr("library.unknownProject")) }
                row { ValueRow(tr(if (item.kind == com.aiworkdeck.mobile.model.MediaKind.audio) "details.recordedAt" else "details.capturedAt"), LibraryTime.full(item.capturedAt)) }
                if (item.state == TransferState.uploaded) expiryDate(expiresAt)?.let { d -> row { ValueRow(tr("queue.expiresOn", mapOf("date" to d)), null) } }
                move?.let { m -> row {
                    Row(Modifier.fillMaxWidth().heightIn(min = RowMin).padding(horizontal = Tk.Sp.s4), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                        Icon(painterResource(R.drawable.ic_arrow_forward), contentDescription = null, tint = Tk.L.fgMuted, modifier = Modifier.size(18.dp))
                        Text(m.target.name, style = Fonts.lead(), color = Tk.L.fg)
                    }
                } }
            }
            move?.let { m ->
                val accountChanged = m.accountBinding != currentBinding
                if (accountChanged) StatusLine(tr("queue.moveAccountChanged"), error = true, modifier = Modifier.padding(horizontal = Tk.Sp.s4))
                m.lastError?.let { StatusLine(it, error = true, modifier = Modifier.padding(horizontal = Tk.Sp.s4)) }
                // 等目标的事务可能熬过中转有效期：显式重试同一个请求
                GroupedSection { row { ValueRow(tr("queue.moveRetry"), onClick = if (accountChanged) null else onRetry, titleColor = if (accountChanged) Tk.L.fgFaint else Tk.L.accentText, chevron = false) } }
            }
            organization?.let { result ->
                GroupedSection { row {
                    Column(Modifier.fillMaxWidth().padding(Tk.Sp.s4), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                        Text(result.caption, style = Fonts.lead(), color = Tk.L.fg)
                        if (result.state == "ready") (result.archiveName ?: result.fileName)?.let {
                            SelectionContainer { Text(it, style = Fonts.body(), color = Tk.L.fg) }
                        }
                        if (result.tags.isNotEmpty()) Text(result.tags.joinToString(" · "), style = Fonts.body(), color = Tk.L.fgMuted)
                    }
                } }
            }
            if (offersFiling(item) || offersCopy(item)) GroupedSection(footnote = if (item.moveBlocksMutation) tr("queue.moveHint") else null) {
                if (offersFiling(item)) {
                    row { ValueRow(tr("library.assign"), onClick = { onAction(ProjectAction.file) }) }
                    opening?.let { row { ValueRow(tr("queue.openCloudStorage"), onClick = { openingPage = it }) } }
                    return@GroupedSection
                }
                if (item.canMoveToProject || item.canRequestArchiveMove) row { ValueRow(tr("library.move"), onClick = { onAction(ProjectAction.move) }) }
                row { ValueRow(tr("queue.copy"), onClick = if (item.moveBlocksMutation) null else ({ onAction(ProjectAction.copy) }),
                    titleColor = if (item.moveBlocksMutation) Tk.L.fgFaint else Tk.L.fg, chevron = !item.moveBlocksMutation) }
            }
            if (canRetry(item, hold)) {
                if (item.state == TransferState.failed) item.lastError?.takeIf { it.isNotEmpty() }?.let { StatusLine(it, error = true, modifier = Modifier.padding(start = Tk.Sp.s4, end = Tk.Sp.s4, top = Tk.Sp.s4)) }
                PrimaryButton(tr("project.retry"), onClick = onRetry, modifier = Modifier.padding(top = Tk.Sp.s3))
            }
            // 文件指纹只在详情里出现；等宽、可选中、RTL 下也不翻转
            Text(tr("details.fingerprint"), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(start = Tk.Sp.s4, top = Tk.Sp.s6, bottom = Tk.Sp.s2))
            Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.lg)).background(Tk.L.card).padding(Tk.Sp.s4)) {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    SelectionContainer { Text(item.manifest.sha256, style = Fonts.mono(Tk.Ty.small), color = Tk.L.fg) }
                }
            }
        }
    }
}

/** 到期日写成「月 日」：中文出「9月12日」，英文出「Sep 12」，跟着界面语言走（同 iOS 的 MMMd 模板）。 */
private fun expiryDate(expiresAt: String?): String? {
    val at = expiresAt?.let { IsoTime.parse(it) } ?: return null
    val locale = Locale.forLanguageTag(L10n.locale)
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMd")
    return DateTimeFormatter.ofPattern(pattern, locale).format(at.atZone(ZoneId.systemDefault()))
}

@Composable
private fun TopBar(canRetryAll: Boolean, onRetryAll: () -> Unit, onClose: () -> Unit) {
    SheetTopBar(tr("queue.title"), onClose = onClose, trailing = if (canRetryAll) ({ TextLinkButton(tr("queue.retryAll"), onRetryAll) }) else null)
}

@Composable
private fun DetailBar(showBack: Boolean, onBack: () -> Unit) {
    SheetTopBar(tr("queue.details"), onClose = null,
        leading = if (showBack) ({ RoundIconButton(R.drawable.ic_back, tr("common.back"), onBack, filled = false) }) else null)
}

@Composable
private fun BarIcon(icon: Int, label: String, onClick: () -> Unit) {
    Box(
        Modifier.size(Tk.touchMin).noRipple(onClick).semantics { contentDescription = label; role = Role.Button },
        contentAlignment = Alignment.Center,
    ) { Icon(painterResource(icon), contentDescription = null, tint = Tk.L.fg, modifier = Modifier.size(20.dp)) }
}

/** 文字动作。次级动作不做按钮，只做一段可点的强调色文字——且不带默认的方框水波纹。 */
@Composable
internal fun TextAction(text: String, color: Color, modifier: Modifier = Modifier, onClick: () -> Unit) {
    Text(
        text = text, style = Fonts.small(), color = color,
        modifier = modifier.heightIn(min = Tk.touchMin).noRipple(onClick).wrapContentHeight(),
    )
}

/**
 * 无涟漪、无焦点框的点击。默认 `clickable` 会在文字动作上留一块灰底方框（选项目页上
 * 「退出登录」那一块），在这套「文字即动作」的视觉里是脏的。
 */
@Composable
internal fun Modifier.noRipple(onClick: () -> Unit): Modifier {
    val interaction = remember { MutableInteractionSource() }
    return clickable(interactionSource = interaction, indication = null, onClick = onClick)
}
