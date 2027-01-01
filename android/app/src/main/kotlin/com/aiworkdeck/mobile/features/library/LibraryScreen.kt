package com.aiworkdeck.mobile.features.library

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import com.aiworkdeck.mobile.features.auth.ProjectPickerScreen
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.services.userFacingMessage
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import com.aiworkdeck.mobile.design.LocalWindowLayout
import com.aiworkdeck.mobile.design.LibraryProjectPaneWidth
import com.aiworkdeck.mobile.design.libraryColumns
import com.aiworkdeck.mobile.design.libraryProjectPane
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.PickerPurpose
import com.aiworkdeck.mobile.features.settings.CloudOpeningPage
import com.aiworkdeck.mobile.features.settings.rememberCloudOpening
import com.aiworkdeck.mobile.services.CloudOpening
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.GlassBar
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.RowItem
import com.aiworkdeck.mobile.design.StatusDot
import com.aiworkdeck.mobile.design.TallyRow
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.queue.queueTitle
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.DaySection
import com.aiworkdeck.mobile.model.LibraryGrouping
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.ProjectChoice
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.model.TransferTally
import com.aiworkdeck.mobile.services.HiddenCaptures
import com.aiworkdeck.mobile.services.ServiceLocator

/**
 * 图集 —— 方向 B「影像优先」：深色、影像铺满、玻璃条压在影像上。镜像 iOS `LibraryView`。
 *
 * 只看一个项目：默认当前项目，顶栏可切换**看**的对象（不改拍摄目标——已拍的件各自记着自己的
 * 项目，切这里不会把它们搬走）。项目内按自然日分段。列数、网格/列表、多选删除都在这一页。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun LibraryScreen(
    model: AppModel,
    onOpenViewer: (List<CaptureItem>, Int) -> Unit,
    onClose: () -> Unit,
    /** 项目工作区「现场记录」页：只看这个项目，不能切换。 */
    fixedProject: RelayProject? = null,
) {
    val all by model.items.collectAsStateWithLifecycle()
    val current by model.selectedProject.collectAsStateWithLifecycle()
    val otherPending by model.otherPendingCount.collectAsStateWithLifecycle()
    val hidden by model.hiddenCaptures.collectAsStateWithLifecycle()
    val hasNotes = otherPending > 0 || hidden.otherAccount + hidden.verifying + hidden.unrecorded.size > 0

    // 「怎么看」落在 Prefs 里而不是只 rememberSaveable：后者跨不过进程被杀（见 Prefs.libraryColumns）
    val prefs = ServiceLocator.prefs
    var viewingId by rememberSaveable { mutableStateOf(prefs.libraryViewingProject) }
    var columns by rememberSaveable { mutableIntStateOf(prefs.libraryColumns) }
    var viewMode by rememberSaveable { mutableStateOf(prefs.libraryViewMode) }
    var audioOnly by rememberSaveable { mutableStateOf(false) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selected by remember { mutableStateOf(emptySet<String>()) }
    var confirming by remember { mutableStateOf(false) }
    var assigning by remember { mutableStateOf<Set<String>?>(null) }
    var assignError by remember { mutableStateOf(false) }
    var movingId by rememberSaveable { mutableStateOf<String?>(null) }
    var moveError by remember { mutableStateOf<String?>(null) }
    var deleteError by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    var barHeight by remember { mutableStateOf(0.dp) }

    val projects = fixedProject?.let { listOf(ProjectChoice(it.id, it.name)) } ?: LibraryGrouping.projectsIn(all, current)
    // 正在看的项目：优先用手动切过的那个；它若已经没有记录了（比如刚被删空）就退回第一项
    val viewing = projects.firstOrNull { it.id == viewingId } ?: projects.firstOrNull()
    val items = LibraryGrouping.itemsIn(all, viewing?.id, fixedProject ?: current).filter { !audioOnly || it.kind == MediaKind.audio }
    val days = LibraryGrouping.groupByDay(items)
    // Goes to a project the old captures are in: otherwise the line goes away and nothing appears.
    val viewOld: (HiddenCaptures) -> Unit = { batch ->
        model.viewUnrecorded(batch) {
            LibraryGrouping.projectShowing(batch.unrecorded, model.items.value, viewing?.id, current)?.let { id ->
                viewingId = id; prefs.libraryViewingProject = id
                audioOnly = false; selecting = false; selected = emptySet()
            }
        }
    }
    val notes: @Composable () -> Unit = {
        Column {
            if (otherPending > 0) OtherPending(otherPending)
            HiddenCaptureLines(hidden, onView = if (fixedProject == null) viewOld else null)
        }
    }
    val selectedItems = items.filter { selected.contains(it.id) }
    val isGrid = viewMode == VIEW_GRID
    val density = LocalDensity.current
    // Why captures are unassigned is said once, above the list, with the way to turn on cloud storage where this account can.
    val unassigned = items.filter { it.isUnassignedWaiting }
    var openingReload by remember { mutableIntStateOf(0) }
    val opening = rememberCloudOpening(unassigned.isNotEmpty(), openingReload)
    var openingPage by remember { mutableStateOf<CloudOpening?>(null) }

    // Tablet / unfolded / landscape split: the project list sits beside the grid, as on iPad (M17 step 5).
    val pane = libraryProjectPane(LocalWindowLayout.current, androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.toFloat()) &&
        fixedProject == null && projects.size > 1
    WorkdeckTheme(dark = false) {
        val onDark = com.aiworkdeck.mobile.design.LocalOnDark.current
        Box(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
          Row(Modifier.fillMaxSize()) {
            if (pane) ProjectPane(
                projects = projects.map { p -> Triple(p.id, p.name, LibraryGrouping.itemsIn(all, p.id, current).size) },
                viewingId = viewing?.id,
                modifier = Modifier.width(LibraryProjectPaneWidth).fillMaxHeight().padding(top = barHeight),
                onPick = { id -> viewingId = id; prefs.libraryViewingProject = id; selected = emptySet() },
            )
            BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
            val gridColumns = libraryColumns(columns, maxWidth.value)
            if (items.isEmpty()) {
                Column(
                    Modifier.fillMaxSize().padding(horizontal = Tk.Sp.gutter)
                        .padding(top = barHeight + 160.dp),
                    verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
                ) {
                    Text(tr("library.empty"), style = Fonts.title(), color = Tk.L.fg)
                    Text(tr("library.emptyHint"), style = Fonts.body(), color = Tk.L.fgMuted)
                    notes()
                }
            } else if (isGrid) {
                // 顶栏的高度用 padding 让开而不是 contentPadding：粘性段头钉的是**视口**上沿，
                // 用 contentPadding 的话段头会钉到顶栏底下去，看不见。
                LazyVerticalGrid(
                    columns = GridCells.Fixed(gridColumns),
                    modifier = Modifier.fillMaxSize().padding(top = barHeight),
                    contentPadding = PaddingValues(
                        bottom = if (selecting) Tk.Sp.s16 + Tk.touchMin else Tk.Sp.s8,
                    ),
                    verticalArrangement = Arrangement.spacedBy(1.5.dp),
                    horizontalArrangement = Arrangement.spacedBy(1.5.dp),
                ) {
                    for (day in days) {
                        stickyHeader(key = "h-${day.day}") { DayHeader(day) }
                        items(day.items, key = { it.id }) { item ->
                            Cell(
                                item = item,
                                onDark = onDark,
                                selecting = selecting,
                                checked = selected.contains(item.id),
                                onMove = { if (item.isUnassignedWaiting) assigning = setOf(item.id) else movingId = item.id },
                                onTap = {
                                    if (selecting) {
                                        selected = if (selected.contains(item.id)) selected - item.id else selected + item.id
                                    } else {
                                        onOpenViewer(day.items, day.items.indexOfFirst { it.id == item.id })
                                    }
                                },
                            )
                        }
                    }
                    if (hasNotes) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Box(Modifier.padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s4)) {
                                notes()
                            }
                        }
                    }
                }
            } else {
                // 列表：同样的分段与段头，一行一件——格子看画面，列表看核对信息
                LazyColumn(
                    modifier = Modifier.fillMaxSize().padding(top = barHeight),
                    contentPadding = PaddingValues(
                        bottom = if (selecting) Tk.Sp.s16 + Tk.touchMin else Tk.Sp.s8,
                    ),
                ) {
                    for (day in days) {
                        stickyHeader(key = "h-${day.day}") { DayHeader(day) }
                        items(day.items, key = { it.id }) { item ->
                            ListRow(
                                item = item,
                                onDark = onDark,
                                selecting = selecting,
                                checked = selected.contains(item.id),
                                onMove = { if (item.isUnassignedWaiting) assigning = setOf(item.id) else movingId = item.id },
                                onAssign = { assigning = setOf(item.id) },
                                onTap = {
                                    if (selecting) {
                                        selected = if (selected.contains(item.id)) selected - item.id else selected + item.id
                                    } else {
                                        onOpenViewer(day.items, day.items.indexOfFirst { it.id == item.id })
                                    }
                                },
                            )
                            Hairline(color = Tk.L.rule)
                        }
                    }
                    if (hasNotes) {
                        item {
                            Box(Modifier.padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s4)) {
                                notes()
                            }
                        }
                    }
                }
            }

            }
          }

            Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().background(Tk.L.page).onSizeChanged {
                barHeight = with(density) { it.height.toDp() }
            }) {
                Column {
                    TopBar(
                        viewingName = viewing?.name ?: tr("library.unknownProject"),
                        projects = projects.map { it.id to it.name },
                        tally = TransferTally.of(items, com.aiworkdeck.mobile.design.LocalUploadHolds.current),
                        columns = columns,
                        isGrid = isGrid,
                        selecting = selecting,
                        canSelect = items.isNotEmpty(),
                        onPick = { id -> if (fixedProject != null) return@TopBar; viewingId = id; prefs.libraryViewingProject = id; selected = emptySet() },
                        onColumns = {
                            columns = if (columns >= 4) 2 else columns + 1
                            prefs.libraryColumns = columns
                        },
                        onToggleView = {
                            viewMode = if (isGrid) VIEW_LIST else VIEW_GRID
                            prefs.libraryViewMode = viewMode
                        },
                        onToggleSelect = { selecting = !selecting; selected = emptySet() },
                        onClose = onClose,
                        embedded = fixedProject != null,
                    )
                    FilterSegments(
                        audioOnly, onChange = { audioOnly = it; selected = emptySet() },
                        modifier = Modifier.padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s2),
                    )
                    val hint = unassigned.firstNotNullOfOrNull { it.unassignedHint }
                    if (hint != null || opening != null) com.aiworkdeck.mobile.design.StatusLine(hint ?: tr("queue.unassigned"),
                        actions = listOfNotNull(opening?.let { tr("queue.openCloudStorage") to { openingPage = it } }),
                        modifier = Modifier.padding(horizontal = Tk.Sp.gutter))
                    Hairline(color = Tk.L.rule)
                }
            }

            if (selecting) {
                DeleteDock(
                    count = selected.size,
                    modifier = Modifier.align(Alignment.BottomCenter),
                    // 移动中的件不能删：先说清楚，不弹一个注定失败的确认框
                    onDelete = { if (selectedItems.any { it.moveBlocksMutation }) deleteError = tr("queue.moveInProgress") else confirming = true },
                )
            }
        }

        assigning?.let { ids ->
            // The picker is a normal page over the dark library: it follows the phone's appearance like everywhere else.
            WorkdeckTheme(dark = false) {
                ProjectPickerScreen(model, onClose = { assigning = null }, purpose = PickerPurpose.assign,
                    titleKey = "library.assign", hintKey = if (all.any { it.id in ids && it.uploadAttempted }) "queue.copyHint" else "library.moveHint", onSelect = { target ->
                    scope.launch {
                        try {
                            model.assignCaptures(ids, target)
                            assigning = null
                            selected = emptySet(); selecting = false
                            if (fixedProject == null) { viewingId = target.id; prefs.libraryViewingProject = target.id }
                        }
                        catch (e: kotlinx.coroutines.CancellationException) { throw e }
                        catch (_: Exception) { assignError = true }
                    }
                })
            }
        }
        all.firstOrNull { it.id == movingId }?.let { item ->
            BackHandler { movingId = null }
            WorkdeckTheme(dark = false) { ProjectPickerScreen(
                model, onClose = { movingId = null }, purpose = PickerPurpose.relocate,
                titleKey = "library.move", hintKey = if (item.canMoveToProject) "library.moveHint" else "queue.moveHint",
                onSelect = { target ->
                    scope.launch {
                        try {
                            model.move(item, target)
                            movingId = null
                            selected = emptySet(); selecting = false
                            if (fixedProject == null) { viewingId = target.id; prefs.libraryViewingProject = target.id }
                        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                        catch (e: Exception) { movingId = null; moveError = userFacingMessage(e) }
                    }
                },
            ) }
        }
        openingPage?.let { CloudOpeningPage(it) { openingPage = null; openingReload++ } }
        (maintained(moveError) ?: deleteError)?.let { message ->
            com.aiworkdeck.mobile.design.ConfirmDialog(tr(if (deleteError != null) "library.delete" else "library.move"), message, confirm = tr("common.ok"),
                onConfirm = { moveError = null; deleteError = null }, onDismiss = { moveError = null; deleteError = null }, dismiss = null)
        }
        if (assignError) com.aiworkdeck.mobile.design.ConfirmDialog(tr("library.assign"), tr("library.assignFailed"), confirm = tr("common.close"),
            onConfirm = { assignError = false }, onDismiss = { assignError = false }, dismiss = null)
        if (confirming) {
            com.aiworkdeck.mobile.design.ConfirmDialog(tr("delete.title", mapOf("n" to selected.size)), LibraryGrouping.deleteWarning(selectedItems),
                confirm = tr("library.delete"), destructive = true, onDismiss = { confirming = false }, onConfirm = {
                    model.delete(selected) { deleteError = tr("queue.moveInProgress") }
                    selected = emptySet()
                    selecting = false
                    confirming = false
                })
        }
    }
}

// MARK: - 顶栏

/** Project list beside the grid on split layouts: name and capture count, the one being viewed highlighted. */
@Composable
private fun ProjectPane(projects: List<Triple<String, String, Int>>, viewingId: String?, modifier: Modifier, onPick: (String) -> Unit) {
    Row(modifier) {
        LazyColumn(Modifier.weight(1f).fillMaxHeight(), contentPadding = PaddingValues(vertical = Tk.Sp.s2)) {
            items(projects, key = { it.first }) { (id, name, count) ->
                val on = id == viewingId
                Row(
                    Modifier.fillMaxWidth().heightIn(min = Tk.touchMin)
                        .background(if (on) Tk.L.accentWash else Color.Transparent)
                        .clickable(role = androidx.compose.ui.semantics.Role.Tab) { onPick(id) }
                        .padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s2),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(name, style = Fonts.body(), color = if (on) Tk.L.fg else Tk.L.fgMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Text(count.toString(), style = Fonts.small(), color = Tk.L.fgMuted)
                }
            }
        }
        Box(Modifier.width(1.dp).fillMaxHeight().background(Tk.L.rule))
    }
}

@Composable
private fun TopBar(
    viewingName: String,
    projects: List<Pair<String, String>>,
    tally: TransferTally,
    columns: Int,
    isGrid: Boolean,
    selecting: Boolean,
    canSelect: Boolean,
    onPick: (String) -> Unit,
    onColumns: () -> Unit,
    onToggleView: () -> Unit,
    onToggleSelect: () -> Unit,
    onClose: () -> Unit,
    // 嵌在项目工作区「现场记录」里：项目已定，不给关闭和切项目
    embedded: Boolean = false,
) {
    var menuOpen by remember { mutableStateOf(false) }
    Column {
        Row(
            Modifier.fillMaxWidth().padding(start = Tk.Sp.s2, end = Tk.Sp.s3, bottom = Tk.Sp.s2),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
        ) {
            // The sheet bar's round X at the leading edge (spec 2.6).
            if (!embedded) ToolIcon(R.drawable.ic_close, tr("common.close"), onClose, round = true)

            // 项目名就是切换入口。只切看的对象，不动拍摄目标。
            Box(Modifier.weight(1f)) {
                Row(
                    Modifier.heightIn(min = Tk.touchMin).clickable(enabled = !embedded) { menuOpen = true }
                        .semantics(mergeDescendants = true) {
                            contentDescription = if (embedded) viewingName else tr("library.viewing.a11y", mapOf("name" to viewingName))
                            if (!embedded) role = Role.Button
                        },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        viewingName, style = Fonts.lead(androidx.compose.ui.text.font.FontWeight.SemiBold), color = Tk.L.fg,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false).clearAndSetSemantics {},
                    )
                    if (!embedded) Icon(painterResource(R.drawable.ic_expand), contentDescription = null, tint = Tk.L.fgMuted, modifier = Modifier.size(16.dp))
                }
                DropdownMenu(
                    expanded = menuOpen,
                    onDismissRequest = { menuOpen = false },
                    shape = RoundedCornerShape(Tk.R.md),
                    containerColor = Tk.L.card,
                    border = androidx.compose.foundation.BorderStroke(1.dp, Tk.L.ruleStrong),
                    tonalElevation = 0.dp,
                    shadowElevation = 8.dp,
                ) {
                    for ((id, name) in projects) {
                        val current = name == viewingName
                        DropdownMenuItem(
                            text = { Text(name, style = Fonts.lead(), color = Tk.L.fg) },
                            trailingIcon = if (current) {
                                { Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = Tk.L.accentText, modifier = Modifier.size(18.dp)) }
                            } else null,
                            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
                            modifier = Modifier.semantics { selected = current },
                            onClick = { onPick(id); menuOpen = false },
                        )
                    }
                }
            }

            // 视图切换（单按钮直接表明可切换的另一视图，避免顶栏挤满两个同色线框图标产生选中态歧义）
            if (!selecting) {
                ToolIcon(
                    if (isGrid) R.drawable.ic_list else R.drawable.ic_grid_view,
                    if (isGrid) tr("library.toList.a11y") else tr("library.toGrid.a11y"),
                    onToggleView,
                )
            }
            Box(
                Modifier.heightIn(min = Tk.touchMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = canSelect, role = Role.Button, onClick = onToggleSelect)
                    .padding(horizontal = Tk.Sp.s2).wrapContentHeight(),
            ) {
                Text(
                    if (selecting) tr("common.cancel") else tr("library.select"),
                    style = Fonts.lead(),
                    color = if (canSelect) Tk.L.fg else Tk.L.fgMuted,
                )
            }
        }
        // 计数单独一行：它会因为「含 N 失败」后缀变长，和右侧工具挤在一行会把顶栏撑成三行
        TallyRow(tally, onDark = com.aiworkdeck.mobile.design.LocalOnDark.current, modifier = Modifier.padding(start = Tk.Sp.gutter, bottom = Tk.Sp.s2), hideZero = true)
        Hairline(color = Tk.L.rule)
    }
}

@Composable
private fun ToolIcon(icon: Int, label: String, onClick: () -> Unit, round: Boolean = false, active: Boolean = false) {
    val bg = when {
        active -> Tk.L.accentWash
        round -> Tk.L.raised
        else -> Color.Transparent
    }
    Box(
        Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(36.dp).clip(CircleShape).background(bg), contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), contentDescription = null, tint = if (active) Tk.L.accentText else Tk.L.fg, modifier = Modifier.size(20.dp))
        }
    }
}

/** 全部 / 录音 两档（iOS 的分段选择器）。 */
@Composable
private fun FilterSegments(audioOnly: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier) {
    com.aiworkdeck.mobile.design.Segmented(
        options = listOf(false to tr("library.all"), true to tr("library.audio")),
        selected = audioOnly,
        modifier = modifier.fillMaxWidth(),
        onSelect = { onChange(it) },
    )
}

// MARK: - 段头与格子

@Composable
private fun DayHeader(day: DaySection) {
    Box(
        Modifier.fillMaxWidth().background(Tk.L.page)
            .padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s2),
    ) {
        Text(day.title, style = Fonts.small(), color = Tk.L.fgMuted)
    }
}

/**
 * 一格。缩略图 + 状态点 + 时刻；上传中的把进度直接画在图底边——单开一栏进度条会把注意力
 * 从影像上拉走。录音没有画面，用声波占位。
 */
@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun Cell(item: CaptureItem, onDark: Boolean, selecting: Boolean, checked: Boolean, onMove: () -> Unit, onTap: () -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    val isAudio = item.kind == MediaKind.audio
    val hold = com.aiworkdeck.mobile.design.LocalUploadHolds.current(item)
    val onPhone = item.restsOnPhone || com.aiworkdeck.mobile.services.isHeld(item, hold)
    Box(
        Modifier.aspectRatio(1f).background(Tk.L.raised)
            .then(if (isAudio) Modifier.border(1.dp, Tk.L.rule) else Modifier)
            .combinedClickable(onClick = onTap, onLongClick = { if (!selecting && canMove(item)) menuOpen = true })
            .clearAndSetSemantics {
                contentDescription = cellLabel(item, hold); role = Role.Button
                if (selecting) selected = checked
            },
    ) {
        MoveMenu(menuOpen, labelKey = if (item.isUnassignedWaiting) "library.assign" else "library.move", onDismiss = { menuOpen = false }, onMove = { menuOpen = false; onMove() })
        EvidenceThumb(item, onDark = onDark, modifier = Modifier.fillMaxSize(), iconSize = 28.dp)
        Box(
            Modifier.align(Alignment.TopEnd).padding(6.dp)
                .clip(CircleShape)
                .background(if (!onDark) Color.White.copy(alpha = 0.94f) else Color.Black.copy(alpha = 0.78f))
                .border(1.dp, if (!onDark) Color.Black.copy(alpha = 0.14f) else Color.White.copy(alpha = 0.35f), CircleShape)
                .padding(3.dp),
        ) {
            StatusDot(item, onDark = onDark, size = 7.dp)
        }
        if (!isAudio) {
            Box(
                Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(34.dp)
                    .background(androidx.compose.ui.graphics.Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.65f)))),
            )
        }
        Column(Modifier.align(Alignment.BottomStart).fillMaxWidth()
            .background(if (onPhone && !isAudio) Color.Black.copy(alpha = 0.65f) else Color.Transparent)
            .padding(horizontal = 6.dp, vertical = 5.dp)) {
            if (onPhone) Text(queueTitle(item, hold), style = Fonts.small(), color = if (isAudio) Tk.L.fg else Color.White)
            Text(LibraryTime.clock(item.capturedAt), style = Fonts.mono(Tk.Ty.nano),
                color = if (isAudio) Tk.L.fgMuted else Color.White.copy(alpha = 0.92f))
        }
        if (item.state == TransferState.uploading) {
            Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(3.dp).background(if (isAudio && !onDark) Tk.L.track else Color.Black.copy(alpha = 0.45f))) {
                Box(
                    Modifier.fillMaxWidth(item.progress.toFloat().coerceIn(0.05f, 1f))
                        .height(3.dp).background(if (isAudio && !onDark) Tk.L.accent else Tk.S.arrivedOnDark),
                )
            }
        }
        if (selecting) {
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = if (checked) 0.35f else 0f))) {
                SelectionTick(checked, Modifier.align(Alignment.TopStart).padding(6.dp))
            }
        }
    }
}

@Composable
private fun SelectionTick(checked: Boolean, modifier: Modifier = Modifier) {
    Box(
        modifier.size(18.dp).clip(CircleShape)
            .background(if (checked) Tk.L.accent else Color.Transparent)
            .border(1.5.dp, if (checked) Tk.L.accent else Color.White.copy(alpha = 0.85f), CircleShape),
    )
}

/**
 * 列表一行。格子上时刻只到分，这里到秒：切到列表就是为了核对，取证核对的是那一下。
 */
@Composable
private fun ListRow(item: CaptureItem, onDark: Boolean, selecting: Boolean, checked: Boolean, onMove: () -> Unit, onAssign: () -> Unit, onTap: () -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    MoveMenu(menuOpen, labelKey = if (item.isUnassignedWaiting) "library.assign" else "library.move", onDismiss = { menuOpen = false }, onMove = { menuOpen = false; onMove() })
    RowItem(
        modifier = Modifier.combinedClickable(onClick = onTap, onLongClick = { if (!selecting && canMove(item)) menuOpen = true })
            .semantics { if (selecting) selected = checked },
        leading = {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2),
            ) {
                if (selecting) SelectionTick(checked)
                EvidenceThumb(item, onDark = onDark, modifier = Modifier.size(72.dp).clip(RoundedCornerShape(Tk.R.sm)))
            }
        },
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1),
            ) {
                StatusDot(item, onDark = onDark)
                Text(queueTitle(item, com.aiworkdeck.mobile.design.LocalUploadHolds.current(item)), style = Fonts.small(), color = Tk.L.fg)
                Text(
                    LibraryTime.precise(item.capturedAt), style = Fonts.mono(Tk.Ty.small),
                    color = Tk.L.fgMuted,
                )
            }
            Text(kindLabel(item.kind), style = Fonts.small(), color = Tk.L.fgMuted)
            if (item.state == TransferState.failed) item.lastError?.takeIf { it.isNotEmpty() }?.let {
                Text(it, style = Fonts.small(), color = Tk.L.danger)
            }
            if (canAssign(item) && !selecting) com.aiworkdeck.mobile.design.TextLinkButton(tr("library.assign"), onAssign, color = Tk.L.accentText, small = true)
        }
    }
}

/** 只在真能移动时给（规则同队列页：未上传的直接改目标，已发出的走远端移动）。 */
private fun canMove(item: CaptureItem) = item.canMoveToProject || item.canRequestArchiveMove || canAssign(item)

private fun canAssign(item: CaptureItem) = item.isUnassignedWaiting && !item.moveBlocksMutation

/** 读屏标签：类型、时刻、状态（同 iOS 的 accessibilityLabel 顺序）。 */
internal fun cellLabel(item: CaptureItem, hold: com.aiworkdeck.mobile.services.UploadHold? = null) = listOfNotNull(kindLabel(item.kind), LibraryTime.clock(item.capturedAt), queueTitle(item, hold), item.unassignedHint).joinToString(", ")

@Composable
private fun MoveMenu(expanded: Boolean, labelKey: String, onDismiss: () -> Unit, onMove: () -> Unit) {
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(Tk.R.md),
        containerColor = Tk.L.card,
        border = androidx.compose.foundation.BorderStroke(1.dp, Tk.L.ruleStrong),
        tonalElevation = 0.dp,
        shadowElevation = 8.dp,
    ) {
        DropdownMenuItem(
            text = { Text(tr(labelKey), style = Fonts.body(), color = Tk.L.fg) },
            leadingIcon = { Icon(painterResource(R.drawable.ic_folder), contentDescription = null, tint = Tk.L.fg) },
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            onClick = onMove,
        )
    }
}

// MARK: - 底座与末尾提示

/** 别的项目里还没落盘的件不能完全藏起来——「没显示」和「没有」是两回事。 */
@Composable
private fun OtherPending(n: Int) {
    Text(tr("library.otherPending", mapOf("n" to n)), style = Fonts.small(), color = Tk.L.fgMuted)
}

@Composable
private fun DeleteDock(count: Int, modifier: Modifier = Modifier, onDelete: () -> Unit) {
    Column(modifier.fillMaxWidth().background(Tk.L.page)) {
        Hairline(color = Tk.L.rule)
        Row(
            Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.gutter, vertical = Tk.Sp.s2),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            // 一件都没选时按钮是灰的：这行字说清楚为什么灰，别让人以为坏了
            Text(
                if (count == 0) tr("library.selectHint") else tr("library.selectedCount", mapOf("n" to count)),
                style = Fonts.small(), color = Tk.L.fgMuted,
            )
            Box(
                Modifier.heightIn(min = Tk.touchMin)
                    .clip(RoundedCornerShape(Tk.R.sm))
                    .background(if (count > 0) Tk.S.failed else Tk.S.failed.copy(alpha = 0.4f))
                    .clickable(enabled = count > 0, onClick = onDelete)
                    .padding(horizontal = Tk.Sp.s4),
                contentAlignment = Alignment.Center,
            ) {
                Text(tr("delete.title", mapOf("n" to count)), style = Fonts.small(), color = Color.White)
            }
        }
    }
}

private const val VIEW_GRID = "grid"
private const val VIEW_LIST = "list"
