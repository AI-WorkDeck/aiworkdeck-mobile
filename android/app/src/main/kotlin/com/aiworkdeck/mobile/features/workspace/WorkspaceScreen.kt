package com.aiworkdeck.mobile.features.workspace

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import com.aiworkdeck.mobile.design.GateState
import com.aiworkdeck.mobile.design.LoadingLine
import com.aiworkdeck.mobile.design.OverlayHost
import com.aiworkdeck.mobile.design.RoundIconButton
import com.aiworkdeck.mobile.design.SecondaryButton
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.contract.ContractBrand
import com.aiworkdeck.mobile.AppModel
import com.aiworkdeck.mobile.selectionRemoved
import com.aiworkdeck.mobile.workspaceProjects
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.Overlay
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Hairline
import com.aiworkdeck.mobile.design.RowItem
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.library.LibraryScreen
import com.aiworkdeck.mobile.features.library.ViewerScreen
import com.aiworkdeck.mobile.features.queue.QueueScreen
import com.aiworkdeck.mobile.features.queue.noRipple
import com.aiworkdeck.mobile.features.settings.SettingsScreen
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.showsCaseLibrary
import com.aiworkdeck.mobile.services.RecordingState
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.Unauthorized
import com.aiworkdeck.mobile.services.userFacingMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.io.File

private enum class Route { Library, Queue, Settings }

/**
 * 项目工作区，镜像 iOS `WorkspaceView`：项目列表 → 项目（项目文件 / 现场记录）。
 * 浏览不改采集目标；只有点「采集」才把这个项目设为拍摄目标。
 *
 * [browse] 为 false 时只看 [initialProject] 一个项目（日程里点项目进来），返回即关闭。
 */
@Composable
fun WorkspaceScreen(model: AppModel, initialProject: RelayProject?, browse: Boolean = true,
                    onClose: () -> Unit, onOpen: (Overlay) -> Unit) {
    val context = LocalContext.current
    val current by model.selectedProject.collectAsStateWithLifecycle()
    val service = remember { runCatching { ServiceLocator.backend.projectFiles(File(context.filesDir, "project-previews")) }.getOrNull() }
    DisposableEffect(service) { onDispose { service?.close() } }
    val scope = rememberCoroutineScope()
    var projects by remember { mutableStateOf(emptyList<RelayProject>()) }
    var selected by remember { mutableStateOf(initialProject) }
    var search by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var route by remember { mutableStateOf<Route?>(null) }
    var viewer by remember { mutableStateOf<Pair<List<CaptureItem>, Int>?>(null) }
    var readingBusy by remember { mutableStateOf(false) }
    var chromeHidden by remember { mutableStateOf(false) }

    suspend fun load() {
        loading = true; error = null
        try {
            // A restored capture destination stays usable even when the catalogue no longer lists it.
            val loaded = if (ScreenshotMode.enabled) ScreenshotMode.projects else ServiceLocator.backend.myProjects()
            // A good catalog load without the capture project means the desktop deleted it (R1 D1).
            if (!ScreenshotMode.enabled) {
                model.reconcileSelection(loaded)
                if (selectionRemoved(selected, loaded)) selected = null
            }
            // Read the model, not `current`: that Compose state still holds a project reconcileSelection just cleared.
            projects = workspaceProjects(loaded, model.selectedProject.value)
        } catch (e: CancellationException) { throw e }
        catch (_: Unauthorized) { model.signOut() }
        catch (e: Exception) {
            error = userFacingMessage(e)
            if (projects.isEmpty()) current?.let { projects = listOf(it) }
        } finally { loading = false }
    }
    if (browse) LaunchedEffect(Unit) { load() }
    val shownError = maintained(error) { load() }

    fun capture(project: RelayProject) {
        // A running recording keeps its destination; the button then only returns to it.
        if (!RecordingState.isRecording) model.selectProject(project)
        onClose()
    }

    BackHandler {
        when {
            viewer != null -> viewer = null
            route != null -> route = null
            readingBusy -> Unit
            selected != null && browse -> { selected = null; chromeHidden = false }
            else -> onClose()
        }
    }

    WorkdeckTheme(dark = false) {
        val project = selected
        // The project list ends in a coloured bar that continues under the system navigation bar; it pads itself there.
        val insets = if (service != null && project == null) WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal) else WindowInsets.safeDrawing
        Column(Modifier.fillMaxSize().background(Tk.L.page).windowInsetsPadding(insets)) {
            if (service == null) {
                SheetTopBar(tr("workspace.title"), onClose = onClose)
                StatusLine(tr("files.error.closed"), error = true, modifier = Modifier.padding(horizontal = Tk.Sp.s5))
            } else if (project == null) {
                ProjectList(projects, search, { search = it }, loading, shownError, failed = error != null,
                    showsDueDiligence = showsCaseLibrary(BuildConfig.FLAVOR, ServiceLocator.prefs.accountRegion),
                    onRefresh = { scope.launch { load() } }, onClose = onClose,
                    onSettings = { route = Route.Settings }, onSelect = { selected = it },
                    onQuickCapture = { if (!RecordingState.isRecording) model.captureWithoutProject(); onClose() },
                    onLibrary = { route = Route.Library })
            } else {
                // The project's bar (spec 2.6): back at the leading edge, the name, then capture and the queue as round icons.
                if (!chromeHidden) SheetTopBar(project.name, onClose = null,
                    leading = { RoundIconButton(R.drawable.ic_back, tr("common.back"), { if (!readingBusy) { if (browse) selected = null else onClose() } }, filled = false) },
                    trailing = { Row {
                        RoundIconButton(R.drawable.ic_tab_capture, tr(if (RecordingState.isRecording) "workspace.resumeRecording" else "workspace.capture"),
                            { if (!readingBusy) capture(project) }, filled = false)
                        RoundIconButton(R.drawable.ic_queue, tr("queue.title"), { route = Route.Queue }, filled = false)
                    } })
                ProjectContents(model, project, service, onBusyChanged = { readingBusy = it },
                    onChromeHidden = { chromeHidden = it }, onOpenViewer = { items, index -> viewer = items to index })
            }
        }
        var shownRoute by remember { mutableStateOf(route) }
        if (route != null) shownRoute = route
        OverlayHost(route != null) {
            when (shownRoute) {
                Route.Library -> LibraryScreen(model, onOpenViewer = { items, index -> viewer = items to index }, onClose = { route = null })
                Route.Queue -> QueueScreen(model, onClose = { route = null })
                Route.Settings -> SettingsScreen(model, onClose = { route = null }, onOpen = onOpen)
                null -> Unit
            }
        }
        viewer?.let { (items, index) -> ViewerScreen(items = items, start = index, onClose = { viewer = null }) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ProjectList(
    projects: List<RelayProject>, search: String, onSearch: (String) -> Unit, loading: Boolean, error: String?, failed: Boolean,
    showsDueDiligence: Boolean, onRefresh: () -> Unit, onClose: () -> Unit, onSettings: () -> Unit,
    onSelect: (RelayProject) -> Unit, onQuickCapture: () -> Unit, onLibrary: () -> Unit,
) {
    val context = LocalContext.current
    val q = search.trim()
    val matches = if (q.isEmpty()) projects else projects.filter { it.name.contains(q, ignoreCase = true) }
    // 电脑名只在项目分布在多台电脑上时才帮得上忙；内部 id 不给用户看。
    val showsDevice = projects.mapNotNull { it.deviceName?.takeIf(String::isNotEmpty) }.toSet().size > 1
    Column(Modifier.fillMaxSize()) {
        // The sheet bar (spec 2.6): the round X closes the projects (its label says so), settings as a round icon.
        SheetTopBar(tr("workspace.title"), onClose = null,
            leading = { RoundIconButton(R.drawable.ic_close, tr("workspace.closeProjects"), onClose) },
            trailing = { RoundIconButton(R.drawable.ic_tune, tr("home.settings"), onSettings, filled = false) })
        SearchField(search, onSearch, tr("workspace.searchProjects"), Modifier.padding(horizontal = Tk.Sp.s5))
        PullToRefreshBox(isRefreshing = loading, onRefresh = onRefresh, modifier = Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize()) {
                if (loading && projects.isEmpty()) item(key = "loading") { LoadingLine(Modifier.padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s2)) }
                error?.let { message -> item(key = "error") {
                    StatusLine(message, error = true, actions = listOf(tr("project.retry") to onRefresh), modifier = Modifier.padding(horizontal = Tk.Sp.s5))
                } }
                if (showsDueDiligence) item(key = "dd") {
                    RowItem(onClick = {
                        // 受邀尽调在独立的浏览器页里打开，不碰本机会话与采集目标（与 iOS 同）。
                        androidx.browser.customtabs.CustomTabsIntent.Builder().setShowTitle(true).build()
                            .launchUrl(context, android.net.Uri.parse(ContractBrand.ddClientPortalUrl))
                    }, leading = { Icon(painterResource(R.drawable.ic_checklist), null, tint = Tk.L.accentText, modifier = Modifier.size(20.dp)) }) {
                        Text(tr("dd.title"), style = Fonts.lead(), color = Tk.L.accentText)
                    }
                    Hairline(Modifier.padding(horizontal = Tk.Sp.s5), color = Tk.L.rule)
                }
                items(matches, key = { it.id }) { p ->
                    RowItem(onClick = { onSelect(p) },
                        trailing = { Icon(painterResource(R.drawable.ic_chevron_right), null, tint = Tk.L.fgFaint, modifier = Modifier.size(20.dp)) }) {
                        Column(Modifier.padding(vertical = Tk.Sp.s2)) {
                            Text(p.name, style = Fonts.lead(), color = Tk.L.fg, maxLines = 2, overflow = TextOverflow.Ellipsis) // found by name: two lines before it is cut
                            if (showsDevice) p.deviceName?.takeIf(String::isNotEmpty)?.let {
                                Text(it, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1)
                            }
                        }
                    }
                    Hairline(Modifier.padding(horizontal = Tk.Sp.s5), color = Tk.L.rule)
                }
                if (!loading && !failed && projects.isEmpty()) item(key = "empty") {
                    GateState(tr("project.emptyTitle"), tr("project.emptyHint"), primary = tr("project.reload") to onRefresh,
                        modifier = Modifier.padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s10))
                } else if (projects.isNotEmpty() && matches.isEmpty()) item(key = "no-match") {
                    Text(tr("project.noMatch"), style = Fonts.lead(), color = Tk.L.fgMuted, modifier = Modifier.padding(Tk.Sp.s5))
                }
            }
        }
        // P4: two real buttons on the page instead of two text links on a Mist slab.
        Row(Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)).padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3),
            horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            SecondaryButton(tr("workspace.quickCapture"), onClick = onQuickCapture, modifier = Modifier.weight(1f))
            SecondaryButton(tr("library.open"), onClick = onLibrary, modifier = Modifier.weight(1f))
        }
    }
}

/** Android's minimum touch target; the shared token (44) is the iPhone's. */
private val AndroidTouch = 48.dp

/** Rounded search field with a search icon, as on the iPhone. */
@Composable
internal fun SearchField(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier) {
    val focus = androidx.compose.ui.platform.LocalFocusManager.current
    TextField(
        value = value, onValueChange = onChange, singleLine = true,
        placeholder = { Text(placeholder, style = Fonts.lead(), color = Tk.L.fgFaint) },
        leadingIcon = { Icon(painterResource(R.drawable.ic_search), null, tint = Tk.L.fgMuted, modifier = Modifier.size(22.dp)) },
        textStyle = Fonts.lead().copy(color = Tk.L.fg),
        shape = CircleShape,
        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Search),
        keyboardActions = androidx.compose.foundation.text.KeyboardActions(onSearch = { focus.clearFocus() }),
        colors = TextFieldDefaults.colors(
            focusedContainerColor = Tk.L.sunken, unfocusedContainerColor = Tk.L.sunken,
            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent, cursorColor = Tk.L.accentText,
        ),
        modifier = modifier.fillMaxWidth().heightIn(min = AndroidTouch).padding(bottom = Tk.Sp.s2),
    )
}

@Composable
internal fun IconAction(icon: Int, label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(Tk.touchMin).clip(CircleShape).clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { Icon(painterResource(icon), contentDescription = null, tint = if (enabled) Tk.L.accentText else Tk.L.fgFaint, modifier = Modifier.size(22.dp)) }
}

/** 次级动作：一段可点的强调色文字（与选项目页同一做法）。 */
@Composable
internal fun TextAction(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, color: Color = Tk.L.accentText, onClick: () -> Unit) {
    // The kit's text button (ripple, touch height); body size, as the second-level actions of these panes.
    TextLinkButton(text, onClick, modifier, enabled = enabled, color = color, small = true)
}
