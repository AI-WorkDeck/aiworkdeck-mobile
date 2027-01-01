package com.aiworkdeck.mobile.features.auth

import com.aiworkdeck.mobile.design.readableWidth
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import com.aiworkdeck.mobile.design.ConfirmDialog
import com.aiworkdeck.mobile.design.FormField
import com.aiworkdeck.mobile.services.RecordingState
import com.aiworkdeck.mobile.design.GateState
import com.aiworkdeck.mobile.design.LoadingLine
import com.aiworkdeck.mobile.design.RowMin
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.PickerContent
import com.aiworkdeck.mobile.PickerFirstRow
import com.aiworkdeck.mobile.PickerPurpose
import com.aiworkdeck.mobile.pickerContent
import com.aiworkdeck.mobile.pickerFirstRow
import com.aiworkdeck.mobile.services.CloudWritable
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.queue.noRipple
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.userFacingMessage
import com.aiworkdeck.mobile.services.Unauthorized
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * 选择后续采集或未归类记录的归档目标；关闭仍可继续采集。
 *
 * 给出 [titleKey] 时是「为某件资料选目标」（移动/复制）：标题与说明换成 [titleKey]/[hintKey]，
 * 关闭写「取消」，不显示退出登录（镜像 iOS ProjectPickerView 的 titleKey/hintKey）。
 */
@Composable
fun ProjectPickerScreen(model: AppModel, onClose: () -> Unit = {}, purpose: PickerPurpose = PickerPurpose.capture, onSelect: (RelayProject) -> Unit = { model.selectProject(it) },
                        onNone: () -> Unit = { model.captureWithoutProject(); onClose() },
                        /** 进项目工作区浏览文件（iOS `onBrowse`）；选了云端临时项目后也直接进去看。 */
                        onBrowse: (() -> Unit)? = null,
                        titleKey: String? = null, hintKey: String? = null) {
    val backend = ServiceLocator.backend
    val markCurrent = purpose == PickerPurpose.capture
    val current by model.selectedProject.collectAsStateWithLifecycle()
    val removedProject by model.removedProjectName.collectAsStateWithLifecycle()
    var query by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    var projects by remember { mutableStateOf<List<RelayProject>>(emptyList()) }
    var cloud by remember { mutableStateOf(CloudWritable.unknown) }
    var recordingFirst by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        loading = true; error = null
        // 截图机器上没有桌面端，项目列表本来是空态；截图模式给三条演示项目
        if (ScreenshotMode.enabled) {
            projects = ScreenshotMode.projects
            loading = false
            return
        }
        try {
            coroutineScope {
                // Asked together, shown together: a row that appears later would move the list under the finger.
                val storage = async { if (purpose == PickerPurpose.assign) CloudWritable.unknown else withTimeoutOrNull(5_000) { backend.persistentCloudWritable() } ?: CloudWritable.unknown }
                val catalog = runCatching { backend.myProjects() }
                cloud = storage.await()
                projects = catalog.getOrThrow()
            }
            // Capture picker only (R1 D1): a move/assign sheet neither clears the capture project nor explains it.
            if (markCurrent) model.reconcileSelection(projects)
        } catch (_: Unauthorized) {
            // 会话在别处失效了：回登录页比留在这儿干瞪眼有用
            model.signOut()
            return
        } catch (e: kotlinx.coroutines.CancellationException) { throw e }
        catch (e: Exception) {
            error = userFacingMessage(e)
        }
        loading = false
    }

    LaunchedEffect(Unit) { load() }
    val shownError = maintained(error) { load() }
    // Projects already on the phone stay to choose from in maintenance; any other failure stands alone, as before.
    val listStays = projects.isNotEmpty() && com.aiworkdeck.mobile.services.Maintenance.shared.isLine(error)

    // 选择页只做一件事：尽快点到要的项目。顺序：临时项目 → 最近用过 → 全部；有搜索词时只显示匹配。
    val candidates = projects.filter { !it.isScratch }
    val q = query.trim()
    val matches = if (q.isEmpty()) candidates else candidates.filter { it.name.contains(q, ignoreCase = true) }
    val recent = if (q.isNotEmpty() || candidates.size <= 6) emptyList()
        else ServiceLocator.prefs.recentProjectIds.mapNotNull { id -> candidates.firstOrNull { it.id == id } }
    val content = pickerContent(projects, matches)
    // 只有项目分布在多台电脑上时，电脑名才帮得上忙。
    val showsDevice = candidates.mapNotNull { it.deviceName?.takeIf { n -> n.isNotEmpty() } }.toSet().size > 1
    val firstRow = pickerFirstRow(purpose, cloud, current)
    // The row does what it says: 临时项目 needs cloud storage, 未归类 keeps captures on the phone.
    fun pickFirst() { when {
        loading -> {}
        firstRow == PickerFirstRow.unassigned -> onNone()
        cloud != CloudWritable.yes -> onClose()   // storage not known: 临时项目 is already the choice and stays
        else -> scope.launch {
            loading = true
            try { onSelect(backend.defaultProject()); onBrowse?.invoke() ?: onClose() }
            catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (e: Exception) { error = userFacingMessage(e) }
            finally { loading = false }
        }
    } }
    val first: @Composable () -> Unit = { when (firstRow) {
        PickerFirstRow.scratch -> PickerRow(tr("project.none"), null, markCurrent && current?.isScratch == true, ::pickFirst)
        PickerFirstRow.unassigned -> PickerRow(tr("library.unknownProject"), tr("project.noneHint"), markCurrent && current == null, ::pickFirst)
        null -> {}
    } }
    fun choose(p: RelayProject) { ServiceLocator.prefs.useRecentProject(p.id); onSelect(p) }

    LightStatusBar()
    // Spec 5 (P6): follows the phone's appearance; the sheet bar with the round X (back to capture) and "Browse files"
    // as its trailing text button; a search field on `raised`; rows from the kit's measures; loading as a line.
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        SheetTopBar(tr(titleKey ?: "project.title"), onClose = onClose, modifier = Modifier.readableWidth(),
            trailing = onBrowse?.let { browse -> { TextLinkButton(tr("project.files"), browse, small = false) } })
        Column(Modifier.weight(1f).readableWidth().padding(horizontal = Tk.Sp.s5)) {
            hintKey?.let { Text(tr(it), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(bottom = Tk.Sp.s3)) }
            removedProject?.takeIf { markCurrent }?.let {
                StatusLine(tr("project.removedOnDesktop", mapOf("name" to it)), error = true, modifier = Modifier.padding(bottom = Tk.Sp.s2))
            }
            FormField(query, { query = it }, tr("workspace.searchProjects"), imeAction = androidx.compose.ui.text.input.ImeAction.Search)
            Box(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2).height(2.dp)) { if (loading) LoadingLine() }
            // 内容区吃掉中间所有空间，页脚（退出登录）永远贴在底下。
            Column(Modifier.weight(1f)) {
                when {
                    loading && content == PickerContent.empty -> {}
                    error != null && !listStays -> Column {
                        first()
                        shownError?.let { StatusLine(it, error = true, actions = listOf(tr("project.retry") to { scope.launch { load() } })) }
                    }
                    else -> LazyColumn {
                        if (listStays && shownError != null) item(key = "maintenance") {
                            StatusLine(shownError, error = true, actions = listOf(tr("project.retry") to { scope.launch { load() } }))
                        }
                        if (q.isEmpty()) item(key = "none") {
                            first()
                        }
                        if (content == PickerContent.empty) item(key = "empty") {
                            GateState(tr("project.emptyTitle"), tr("empty.projects"), primary = tr("project.reload") to { scope.launch { load() } },
                                modifier = Modifier.padding(top = Tk.Sp.s8))
                        } else {
                            if (recent.isNotEmpty()) {
                                item(key = "h-recent") { SectionLabel(tr("project.recent")) }
                                items(recent, key = { "r-" + it.id }) { p ->
                                    PickerRow(p.name, p.deviceName.takeIf { showsDevice }, markCurrent && current?.isScratch != true && current?.id == p.id) { choose(p) }
                                }
                                item(key = "h-all") { SectionLabel(tr("personal.allProjects")) }
                            }
                            items(matches, key = { it.id }) { p ->
                                PickerRow(p.name, p.deviceName.takeIf { showsDevice }, markCurrent && current?.isScratch != true && current?.id == p.id) { choose(p) }
                            }
                            if (content == PickerContent.noMatch) item(key = "no-match") {
                                Text(tr("project.noMatch"), style = Fonts.lead(), color = Tk.L.fgMuted, modifier = Modifier.padding(vertical = Tk.Sp.s6))
                            }
                        }
                    }
                }
            }
        }
        if (recordingFirst) ConfirmDialog(tr("settings.stopRecordingFirst"), null, confirm = tr("common.ok"),
            onConfirm = { recordingFirst = false }, onDismiss = { recordingFirst = false }, dismiss = null)
        if (titleKey == null) {
            TextLinkButton(tr("common.signOut"), { RecordingState.leaveAccount({ recordingFirst = true }) { model.signOut() } }, color = Tk.L.fgMuted, small = true,
                modifier = Modifier.align(Alignment.CenterHorizontally).padding(bottom = Tk.Sp.s2))
        }
    }
}

@Composable
private fun SectionLabel(text: String) =
    Text(text, style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s5, bottom = Tk.Sp.s1))

/** 一行：名称 + 可选说明 + 当前项目打勾。Kit measures: 52 high, lead title, body second line, ripple. */
@Composable
private fun PickerRow(title: String, subtitle: String?, current: Boolean, onClick: () -> Unit) {
    Column {
        Row(
            Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(role = Role.Button, onClick = onClick)
                .semantics { selected = current }.padding(vertical = Tk.Sp.s2),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(title, style = Fonts.lead(), color = Tk.L.fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
                subtitle?.takeIf { it.isNotEmpty() }?.let {
                    Text(it, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            // 勾选只是图形；读屏靠上面的 selected 语义，不念「对勾」
            if (current) Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = Tk.L.accentText, modifier = Modifier.size(22.dp))
        }
        Hairline(color = Tk.L.rule)
    }
}
