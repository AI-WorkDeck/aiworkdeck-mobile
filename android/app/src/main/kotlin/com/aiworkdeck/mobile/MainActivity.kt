package com.aiworkdeck.mobile

import android.os.Bundle
import android.content.Intent
import com.aiworkdeck.mobile.features.personal.PersonalWorkspaceScreen
import com.aiworkdeck.mobile.features.personal.PersonalWorkspaceState
import com.aiworkdeck.mobile.features.assistants.AssistantScreen
import com.aiworkdeck.mobile.features.assistants.AssistantsScreen
import com.aiworkdeck.mobile.services.CalendarReminders
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.repeatOnLifecycle
import androidx.compose.ui.platform.LocalContext
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.draw.clip
import com.aiworkdeck.mobile.design.layoutFor
import com.aiworkdeck.mobile.design.LocalWindowLayout
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRail
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.tr
import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.WorkdeckTheme
import com.aiworkdeck.mobile.design.OverlayHost
import com.aiworkdeck.mobile.features.auth.LoginScreen
import com.aiworkdeck.mobile.features.auth.ProjectPickerScreen
import com.aiworkdeck.mobile.features.home.HomeScreen
import com.aiworkdeck.mobile.features.workspace.WorkspaceScreen
import com.aiworkdeck.mobile.features.settings.BackupConsentScreen
import com.aiworkdeck.mobile.features.library.LibraryScreen
import com.aiworkdeck.mobile.features.library.ViewerScreen
import com.aiworkdeck.mobile.features.queue.QueueScreen
import com.aiworkdeck.mobile.features.settings.SettingsScreen
import com.aiworkdeck.mobile.features.settings.PrivacyConsentScreen
import com.aiworkdeck.contract.ContractCapabilities
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.services.AlbumSaver
import com.aiworkdeck.mobile.services.ServiceLocator
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.util.logging.Logger

private val albumLogger = Logger.getLogger("AlbumScope")

/**
 * 存相册的协程作用域是进程级的：相册那一步与界面生命周期无关，Activity 没了也要把已经拍到的
 * 东西写完。失败不回滚——库里那份原件才是唯一可信的一份。
 *
 * 兜底两层（协程里漏出去的异常会直接崩进程，而相册只是锦上添花，不值得赔上一条现场记录）：
 * 作用域自带 handler 记一笔，lambda 体再各自 runCatching。
 */
private val albumScope = CoroutineScope(
    SupervisorJob() + Dispatchers.IO + CoroutineExceptionHandler { _, e ->
        albumLogger.warning("存相册协程异常: ${e.message}")
    },
)

class MainActivity : ComponentActivity() {
    private val model: AppModel by viewModels()
    private var calendarEventId by mutableStateOf<String?>(null)
    /**
     * The interface follows the phone (spec 6): re-resolve the language each time the app comes to the foreground, so a
     * phone language change made while the process lived applies without killing the app. An explicit in-app choice
     * still wins (applyPreference keeps it); a screenshot run that chose its language keeps it.
     */
    override fun onStart() {
        super.onStart()
        if (!ScreenshotMode.localeForced) L10n.applyPreference(ServiceLocator.prefs.appLocale, ServiceLocator.prefs.accountRegion)
        com.aiworkdeck.mobile.services.Maintenance.shared.probeNow(ServiceLocator.backend.origin)
    }

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); calendarEventId = intent.getStringExtra("calendarEventId") }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 内容画到系统栏下面：状态栏与底部系统导航栏均透明，各屏自己按 safeDrawing 让位；
        // 不用默认浅色半透明遮罩，避免深色取景器/资料库底部出现一条白带。
        enableEdgeToEdge(
            statusBarStyle = androidx.activity.SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
            navigationBarStyle = androidx.activity.SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT),
        )
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        // 相册挂钩装在这里而不是 AppModel 里：AppModel 不认识 MediaStore，
        // 相册与上传是两条互不影响的链（是否要存由 Prefs.saveToAlbum 在 AppModel 里判定）。
        model.albumSaver = { item ->
            albumScope.launch {
                runCatching {
                    if (AlbumSaver.save(applicationContext, item.localFile, item.kind)) {
                        ServiceLocator.store.markSavedToAlbum(item.id)
                    }
                }.onFailure {
                    albumLogger.warning("存相册失败: ${it.message}")
                    // Say so instead of failing silently (iOS shows its album message); the capture itself is safe.
                    runOnUiThread {
                        android.widget.Toast.makeText(this@MainActivity,
                            tr("error.saveFailed", mapOf("reason" to tr("home.album.short"))), android.widget.Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }
        model.copySaver = { item ->
            AlbumSaver.save(applicationContext, item.localFile, item.kind, com.aiworkdeck.mobile.services.UploadNaming.fileName(item))
        }
        // 上架截图模式（debug-only，见 ScreenshotMode）。必须在 bootstrap 之前定下来。
        ScreenshotMode.configure(
            on = intent.getBooleanExtra(ScreenshotMode.EXTRA, false),
            screen = intent.getStringExtra(ScreenshotMode.EXTRA_SCREEN),
            filesDir = filesDir,
            locale = intent.getStringExtra(ScreenshotMode.EXTRA_LOCALE),
            demo = intent.getBooleanExtra(ScreenshotMode.EXTRA_DEMO, false),
            assistant = intent.getStringExtra(ScreenshotMode.EXTRA_ASSISTANT),
            sheet = intent.getStringExtra(ScreenshotMode.EXTRA_SHEET),
            calendar = intent.getStringExtra(ScreenshotMode.EXTRA_CALENDAR),
            firmFixture = intent.getBooleanExtra(ScreenshotMode.EXTRA_FIRM_FIXTURE, false),
            name = intent.getStringExtra(ScreenshotMode.EXTRA_NAME),
            walkthrough = intent.getBooleanExtra(ScreenshotMode.EXTRA_WALKTHROUGH, false),
        )
        // Debug-only staging host for account traffic; a different host means the stored session belongs elsewhere.
        if (com.aiworkdeck.mobile.services.DebugAccountBase.apply(this, intent.getStringExtra(com.aiworkdeck.mobile.services.DebugAccountBase.EXTRA))) ServiceLocator.backend.logout()
        // Debug-only firm review seed (FirmSeed): local portal server + synthetic session, with screenshot mode.
        com.aiworkdeck.mobile.services.firm.FirmSeed.base(intent.getStringExtra(com.aiworkdeck.mobile.services.firm.FirmSeed.EXTRA_BASE))
            ?.takeIf { ScreenshotMode.enabled }?.let { base ->
                ServiceLocator.firm = com.aiworkdeck.mobile.services.firm.FirmSeed.portal(base,
                    com.aiworkdeck.mobile.services.firm.MemoryFirmTrialStore(), com.aiworkdeck.mobile.services.firm.MemoryFirmSettings())
            }
        // Debug-only in-process firm portal for review shots (FirmFixture): inbox, matter and sign-off without a server.
        if (ScreenshotMode.enabled && ScreenshotMode.firmFixture) com.aiworkdeck.mobile.services.firm.FirmFixture.portal()?.let { ServiceLocator.firm = it }
        calendarEventId = intent.getStringExtra("calendarEventId")
        setContent {
            var accepted by remember { mutableStateOf(!ScreenshotMode.walkthrough && ServiceLocator.prefs.hasPrivacyConsent) }
            if (accepted || ScreenshotMode.walkthrough) {
                LaunchedEffect(Unit) { model.bootstrap() }
            }
            if (accepted) {
                val uploadHolds by model.uploadHolds.collectAsStateWithLifecycle()
                CompositionLocalProvider(com.aiworkdeck.mobile.design.LocalUploadHolds provides uploadHolds) { Root(model, calendarEventId) }
            } else {
                val consentLightBars = !com.aiworkdeck.mobile.design.systemDark()
                val consentView = androidx.compose.ui.platform.LocalView.current
                androidx.compose.runtime.SideEffect {
                    val w = (consentView.context as? android.app.Activity)?.window ?: return@SideEffect
                    @Suppress("DEPRECATION")
                    w.statusBarColor = android.graphics.Color.TRANSPARENT
                    @Suppress("DEPRECATION")
                    w.navigationBarColor = android.graphics.Color.TRANSPARENT
                    androidx.core.view.WindowCompat.getInsetsController(w, consentView).apply {
                        isAppearanceLightStatusBars = consentLightBars
                        isAppearanceLightNavigationBars = consentLightBars
                    }
                }
                CompositionLocalProvider(LocalLayoutDirection provides if (L10n.isRtl) LayoutDirection.Rtl else LayoutDirection.Ltr) {
                    WorkdeckTheme(dark = false) {
                        PrivacyConsentScreen(
                            onAccept = {
                                ServiceLocator.prefs.privacyConsentVersion = ContractCapabilities.privacyPolicyVersion
                                accepted = true
                            },
                            onDecline = { finishAndRemoveTask() },
                        )
                    }
                }
            }
        }
    }
}

/** 登录后的三栏，与 iOS `PersonalWorkspaceView` 的 TabView 同序：采集为首页。 */
enum class MainTab(val labelKey: String, val icon: Int) {
    capture("workspace.capture", R.drawable.ic_tab_capture),
    calendar("personal.calendar", R.drawable.ic_tab_calendar),
    assistant("assistants.tab", R.drawable.ic_tab_assistant),
    /** Shown only while a firm has approved the account (iOS PersonalWorkspaceView). */
    firm("firm.tab", R.drawable.ic_tab_firm),
}

/**
 * 根路由：恢复会话 → 登录 → 底部三栏（采集 / 日程 / 助理），采集为首页；
 * 资料库、队列、设置、选项目等是盖在三栏之上的全屏浮层。
 *
 * 深色不是主题跟随而是功能性的：取景器与影像浏览要深色（现场看屏、不干扰夜视），
 * 登录、日程、助理等普通表单屏走浅色。
 */
@Composable
fun Root(model: AppModel, notificationEventId: String? = null) {
    val context = LocalContext.current
    val didRestore by model.didRestore.collectAsStateWithLifecycle()
    val isSignedIn by model.isSignedIn.collectAsStateWithLifecycle()
    val project by model.selectedProject.collectAsStateWithLifecycle()
    val account by model.account.collectAsStateWithLifecycle()
    var tabBarHeight by remember { mutableStateOf(0.dp) }
    val density = androidx.compose.ui.platform.LocalDensity.current

    val initialTab = remember(ScreenshotMode.screen) {
        when (ScreenshotMode.screen) {
            "assistant" -> MainTab.assistant
            "calendar" -> MainTab.calendar
            "reviews", "matter", "signoff", "reply", "edit", "conversation" -> MainTab.firm
            else -> MainTab.capture
        }
    }
    var tab by remember { mutableStateOf(initialTab) }
    var overlay by remember { mutableStateOf(Overlay.None) }
    var returnOverlay by remember { mutableStateOf(Overlay.None) }
    var personalFileProject by remember { mutableStateOf<com.aiworkdeck.mobile.model.RelayProject?>(null) }
    var captureBusy by remember { mutableStateOf(false) }
    var finishedCaptures by remember { mutableStateOf(0) }
    /** Capture is in audio mode: that page follows the system setting, so the chrome is not forced dark (R2, dev-board#2342). */
    var captureAudio by remember { mutableStateOf(false) }
    var firmMatter by remember { mutableStateOf<com.aiworkdeck.mobile.services.firm.FirmMatterSummary?>(null) }
    val personal = remember(isSignedIn) { if (isSignedIn) PersonalWorkspaceState() else null }
    // The assistants on the user's computer. Null in screenshot runs, which have no session: the tab is the cloud assistant.
    val assistants = remember(isSignedIn) { if (isSignedIn && !ScreenshotMode.enabled) model.assistants() else null }
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    // Each time the app comes to the foreground; the list itself refreshes while it is on screen.
    LaunchedEffect(assistants) { if (assistants != null) lifecycleOwner.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) { assistants.refresh() } }
    val assistantBadge = assistants?.badge ?: 0
    /** The cloud assistant opened from the list. */
    var cloudAssistant by remember(isSignedIn) { mutableStateOf(false) }
    // Firm review: restore linked portals per account; the Reviews tab appears once any firm approves.
    val firmOverview by (if (BuildConfig.FIRM_REVIEW) ServiceLocator.firm.overview else kotlinx.coroutines.flow.flowOf(emptyList()))
        .collectAsStateWithLifecycle(initialValue = emptyList())
    LaunchedEffect(isSignedIn) { if (BuildConfig.FIRM_REVIEW) { if (isSignedIn) ServiceLocator.firm.restore() else ServiceLocator.firm.reset() } }
    val firmApproved = firmOverview.any { it.second.access == com.aiworkdeck.mobile.services.firm.FirmAccess.approved }
    val firmBadge = firmOverview.filter { it.second.access == com.aiworkdeck.mobile.services.firm.FirmAccess.approved }
        .sumOf { (_, s) -> s.matters.count { com.aiworkdeck.mobile.services.firm.FirmInbox.group(it) == com.aiworkdeck.mobile.services.firm.FirmInbox.Group.needsYou } }
    LaunchedEffect(firmApproved) { tab = com.aiworkdeck.mobile.services.firm.FirmTabs.keep(tab, MainTab.firm, MainTab.capture, firmApproved) }
    // An open matter belongs to this session and this tab: never kept across sign-out or into another tab.
    LaunchedEffect(isSignedIn, tab) {
        if (!isSignedIn || tab != MainTab.firm) firmMatter = null
        if (tab != MainTab.assistant) { cloudAssistant = false; assistants?.close() }
    }
    LaunchedEffect(notificationEventId) { if (notificationEventId != null && !captureBusy) { overlay = Overlay.None; tab = MainTab.calendar } }
    // 全屏看大图的目标：同一天的件 + 起始下标。它盖在图集之上，图集盖在取景器之上。
    var viewer by remember { mutableStateOf<Pair<List<CaptureItem>, Int>?>(null) }

    // 上架截图：由启动参数直接落到某一屏，不靠脚本点坐标（debug-only，见 ScreenshotMode）
    val shotItems by model.currentItems.collectAsStateWithLifecycle()
    var appliedShotScreen by remember(isSignedIn, ScreenshotMode.screen) { mutableStateOf(false) }
    // Keyed on sign-in too: the sign-in effect resets overlays, so a target screen is applied after it.
    // Guarded with appliedShotScreen so later shotItems mutations (e.g. saving a recording during walkthrough) never reset tab.
    LaunchedEffect(shotItems, ScreenshotMode.screen, isSignedIn) {
        if (!isSignedIn || appliedShotScreen) return@LaunchedEffect
        when (ScreenshotMode.screen) {
            "queue" -> { overlay = Overlay.Queue; appliedShotScreen = true }
            "library" -> { overlay = Overlay.Library; appliedShotScreen = true }
            "settings" -> { overlay = Overlay.Settings; appliedShotScreen = true }
            "files" -> { overlay = Overlay.Files; appliedShotScreen = true }
            "firm" -> { overlay = Overlay.Firm; appliedShotScreen = true }
            "backup" -> { overlay = Overlay.Backup; appliedShotScreen = true }
            "reviews", "matter", "signoff", "reply", "edit", "conversation" -> { tab = MainTab.firm; appliedShotScreen = true }
            "assistant" -> { tab = MainTab.assistant; appliedShotScreen = true }
            "calendar" -> { tab = MainTab.calendar; appliedShotScreen = true }
            "viewer" -> {
                overlay = Overlay.Library
                val shown = shotItems.filter { it.kind != com.aiworkdeck.mobile.model.MediaKind.audio }
                if (shown.isNotEmpty() && viewer == null) { viewer = shown to 0; appliedShotScreen = true }
            }
        }
    }

    // Review shots: open the fixture's matter (and, through ScreenshotMode.screen, one of its layers) once the inbox loaded.
    LaunchedEffect(firmOverview) {
        if (ScreenshotMode.enabled && firmMatter == null && ScreenshotMode.screen in setOf("matter", "signoff", "reply", "edit", "conversation"))
            firmOverview.flatMap { it.second.matters }.firstOrNull { it.id == "mtr-review" }?.let { firmMatter = it }
    }
    LaunchedEffect(isSignedIn) {
        if (!isSignedIn) { finishedCaptures = 0; tab = initialTab; overlay = Overlay.None; viewer = null; CalendarReminders.clear(context) }
        else if (!ScreenshotMode.enabled) {
            val consent = try { ServiceLocator.backend.backupConsent() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
            consent?.let {
                if (!it.decided) overlay = Overlay.Backup
            }
        }
    }

    val systemDark = com.aiworkdeck.mobile.design.systemDark()
    // 系统栏图标颜色跟着当前屏走：采集工作台（照片/录像/录音统一深色）与全屏查看器要白图标，其余浅色屏（含浅色资料库）要深图标；系统深色模式始终白图标
    val darkChrome = didRestore && isSignedIn && tab == MainTab.capture && overlay == Overlay.None
    val darkBars = darkChrome || (didRestore && isSignedIn && overlay == Overlay.Library && viewer != null)
    val lightBars = !darkBars && !systemDark
    val view = androidx.compose.ui.platform.LocalView.current
    fun applySystemBars(light: Boolean) {
        val window = (view.context as? android.app.Activity)?.window ?: return
        @Suppress("DEPRECATION")
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        androidx.core.view.WindowCompat.getInsetsController(window, view).apply {
            isAppearanceLightStatusBars = light
            isAppearanceLightNavigationBars = light
        }
    }
    androidx.compose.runtime.SideEffect { applySystemBars(lightBars) }
    LaunchedEffect(lightBars) { applySystemBars(lightBars) }
    val layoutDir = if (L10n.isRtl) LayoutDirection.Rtl else LayoutDirection.Ltr
    CompositionLocalProvider(LocalLayoutDirection provides layoutDir) {
        WorkdeckTheme(dark = darkChrome) {
          // 窗口尺寸类（M17）：平板与展开的折叠屏把底栏换成侧边导航栏，浮层据此决定是否并排分栏
          BoxWithConstraints(Modifier.fillMaxSize()) {
          val windowLayout = layoutFor(maxWidth.value, maxHeight.value)
          CompositionLocalProvider(LocalWindowLayout provides windowLayout) {
            when {
                // 恢复会话前先给一张与主界面同色的空屏，避免登录页闪一下再跳走
                !didRestore -> Column(Modifier.fillMaxSize().background(Tk.L.bg)) {}
                !isSignedIn -> LoginScreen(model)
                else -> Box(Modifier.fillMaxSize()) {
                    val rail = windowLayout.navRail
                    val selectTab: (MainTab) -> Unit = { tab = it }
                    Row(Modifier.fillMaxSize()) {
                    if (rail) MainTabRail(tab, dark = tab == MainTab.capture, enabled = !captureBusy, showFirm = firmApproved, firmBadge = firmBadge, assistantBadge = assistantBadge, onSelect = selectTab)
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        // 底栏模式下底栏自己垫系统导航条；侧栏模式下内容自己垫
                        // The keyboard covers the tab bar: the content above it consumes the bar's height, so imePadding (the
                        // Assistant composer) lands right on the keyboard instead of a tab bar's height above it.
                        // The bar's measured height already includes the navigation bar it pads for.
                        Box(Modifier.weight(1f).then(if (rail) Modifier else if (tabBarHeight == 0.dp) Modifier.consumeWindowInsets(WindowInsets.navigationBars)
                            else Modifier.consumeWindowInsets(PaddingValues(bottom = tabBarHeight)))) {
                            // 取景器一直留在组合里：切到日程/助理或盖上浮层时只放掉相机，切回来模式与计时都在
                            val captureActive = tab == MainTab.capture && overlay == Overlay.None
                            if (!ScreenshotMode.enabled) com.aiworkdeck.mobile.features.settings.CloudConsentAfterCapture(finishedCaptures, captureActive,
                                free = !captureBusy && !com.aiworkdeck.mobile.services.RecordingState.isRecording)
                            Box(if (captureActive) Modifier else Modifier.clearAndSetSemantics {}) {
                                HomeScreen(model, active = captureActive, account = account, onBusy = { captureBusy = it }, onCaptured = { finishedCaptures++ },
                                    onAudioMode = { isAudio -> captureAudio = isAudio },
                                    onOpen = { returnOverlay = Overlay.None; personalFileProject = null; overlay = it })
                            }
                            if (tab == MainTab.firm) com.aiworkdeck.mobile.features.firm.FirmInboxScreen(ServiceLocator.firm,
                                onOpenSettings = { returnOverlay = Overlay.None; overlay = Overlay.Settings }, onOpenMatter = { firmMatter = it }, account = account)
                            val listed = assistants?.takeIf { !it.hidden }
                            if (tab == MainTab.assistant && listed != null) AssistantsScreen(listed, covered = overlay != Overlay.None || cloudAssistant || listed.open != null,
                                account = account, onSettings = { returnOverlay = Overlay.None; overlay = Overlay.Settings }, onCloud = { listed.close(); cloudAssistant = true })
                            else if ((tab == MainTab.calendar || tab == MainTab.assistant) && personal != null) PersonalWorkspaceScreen(personal, tab.name, notificationEventId,
                                onOpen = { returnOverlay = Overlay.None; overlay = it },
                                onProject = { returnOverlay = Overlay.None; personalFileProject = it; overlay = Overlay.Files }, account = account)
                        }
                        if (!rail) MainTabBar(tab, dark = tab == MainTab.capture, enabled = !captureBusy, showFirm = firmApproved, firmBadge = firmBadge, assistantBadge = assistantBadge, onSelect = selectTab,
                            modifier = Modifier.onSizeChanged { tabBarHeight = with(density) { it.height.toDp() } })
                    }
                    }
                    // An assistant, or the cloud assistant, is pushed over the list and covers the tab bar. Leaving the tab leaves them.
                    if (tab == MainTab.assistant && assistants != null) {
                        var shownArea by remember(assistants) { mutableStateOf(assistants.open) }
                        assistants.open?.let { shownArea = it }
                        OverlayHost(assistants.open != null, push = true) {
                            shownArea?.let { AssistantScreen(it, assistants.scope, active = overlay == Overlay.None, onClose = { assistants.close() }) }
                        }
                        OverlayHost(cloudAssistant && !assistants.hidden, push = true) {
                            BackHandler(enabled = overlay == Overlay.None) { cloudAssistant = false }
                            if (personal != null) PersonalWorkspaceScreen(personal, tab.name, null,
                                onOpen = { returnOverlay = Overlay.None; overlay = it },
                                onProject = { returnOverlay = Overlay.None; personalFileProject = it; overlay = Overlay.Files }, account = account,
                                onBack = { cloudAssistant = false })
                        }
                    }
                    // Overlays arrive and leave with the motion tokens instead of popping (spec 1.3, X9).
                    OverlayHost(overlay == Overlay.Queue) { QueueScreen(model, onClose = { overlay = returnOverlay }) }
                    OverlayHost(overlay == Overlay.Settings) { SettingsScreen(model, onClose = { overlay = returnOverlay }, onOpen = { overlay = it }) }
                    OverlayHost(overlay == Overlay.Projects) {
                        ProjectPickerScreen(model, onClose = { overlay = returnOverlay }, onSelect = { model.selectProject(it); overlay = returnOverlay },
                            onNone = { model.captureWithoutProject(); overlay = returnOverlay },
                            onBrowse = { personalFileProject = null; overlay = Overlay.Files })
                    }
                    OverlayHost(overlay == Overlay.Files) {
                        // 采集顶栏/选项目页进来是整个工作区（先落在当前项目）；日程里点项目进来只看那一个项目
                        WorkspaceScreen(model, initialProject = personalFileProject ?: project, browse = personalFileProject == null,
                            onClose = { overlay = returnOverlay }, onOpen = { returnOverlay = Overlay.None; overlay = it })
                    }
                    OverlayHost(overlay == Overlay.Backup) { BackupConsentScreen(onClose = { overlay = returnOverlay }) }
                    // A matter is a focused task: it covers the tab bar, with its own action bar (iOS hides the tab bar).
                    // It is pushed over the inbox: in from the trailing edge, out the same way.
                    var shownMatter by remember { mutableStateOf(firmMatter) }
                    if (firmMatter != null) shownMatter = firmMatter
                    OverlayHost(firmMatter != null && tab == MainTab.firm && overlay == Overlay.None, push = true) {
                        shownMatter?.let { m -> com.aiworkdeck.mobile.features.firm.FirmMatterScreen(ServiceLocator.firm, m, onClose = { firmMatter = null }) }
                    }
                    OverlayHost(overlay == Overlay.Firm) { com.aiworkdeck.mobile.features.firm.FirmJoinScreen(ServiceLocator.firm, onClose = { overlay = Overlay.Settings }) }
                    OverlayHost(overlay == Overlay.Library) {
                        Box(Modifier.fillMaxSize()) {
                            LibraryScreen(
                                model = model,
                                onOpenViewer = { items, index -> viewer = items to index },
                                onClose = { overlay = returnOverlay },
                            )
                            viewer?.let { (items, index) ->
                                ViewerScreen(items = items, start = index, onClose = { viewer = null })
                            }
                        }
                    }
                    // Opaque navigation-bar backing while a modal overlay is open: keeps 3-button icons readable over
                    // matching light/dark surface and prevents sliding modal content from crossing the system nav bar.
                    // When opening a light overlay from always-dark Capture, animate from Tk.D.bg -> page after a short
                    // lead so SystemUI's 1-2 frame icon flip (white -> dark) never flashes white icons on pure white.
                    if (overlay != Overlay.None && viewer == null) {
                        WorkdeckTheme(dark = false) {
                            val targetNavBg = if (overlay == Overlay.Settings) Tk.L.groupedPage else Tk.L.page
                            val startFromDarkCapture = tab == MainTab.capture && !systemDark
                            val navBg = remember(overlay, startFromDarkCapture) {
                                androidx.compose.animation.Animatable(if (startFromDarkCapture) Tk.D.bg else targetNavBg)
                            }
                            LaunchedEffect(targetNavBg, startFromDarkCapture) {
                                if (startFromDarkCapture) {
                                    navBg.animateTo(
                                        targetNavBg,
                                        androidx.compose.animation.core.tween(
                                            durationMillis = com.aiworkdeck.mobile.design.Motion.fastMs,
                                            delayMillis = 48,
                                        ),
                                    )
                                } else {
                                    navBg.snapTo(targetNavBg)
                                }
                            }
                            Box(
                                Modifier
                                    .align(androidx.compose.ui.Alignment.BottomCenter)
                                    .fillMaxWidth()
                                    .background(navBg.value)
                                    .windowInsetsPadding(WindowInsets.navigationBars),
                            )
                        }
                    }
                }
            }
          }
          }
        }
    }

    // 系统返回键按浮层的层序逐层收回；没有浮层时从日程/助理回到采集，再按才退出应用
    // 备份同意页自己管返回（未做选择不能关），这里不接
    BackHandler(enabled = isSignedIn && overlay != Overlay.Backup && (overlay != Overlay.None || tab != MainTab.capture)) {
        when {
            viewer != null -> viewer = null
            overlay != Overlay.None -> overlay = returnOverlay
            !captureBusy -> tab = MainTab.capture
        }
    }
}

/** A tab's count. The Assistant tab's says what it counts to a screen reader. */
@Composable
private fun TabBadge(tab: MainTab, count: Int) = Badge {
    val label = if (tab == MainTab.assistant) tr("assistants.pendingCount", mapOf("count" to count)) else null
    Text(count.toString(), modifier = if (label == null) Modifier else Modifier.semantics { contentDescription = label })
}

/** 侧边三栏（平板、展开的折叠屏）：与底栏同样的三项、配色与「录制中锁住」规则。 */
@Composable
private fun MainTabRail(selected: MainTab, dark: Boolean, enabled: Boolean, showFirm: Boolean, firmBadge: Int, assistantBadge: Int, onSelect: (MainTab) -> Unit) {
    val bg = if (dark) Tk.D.bg else Tk.L.bg
    val on = if (dark) Tk.S.arrivedOnDark else Tk.L.accentText
    val off = if (dark) Tk.D.fgMuted else Tk.L.fgMuted
    Row(Modifier.fillMaxHeight().background(bg)) {
        NavigationRail(containerColor = bg, modifier = Modifier.fillMaxHeight()) {
            Spacer(Modifier.weight(1f))
            for (t in MainTab.entries.filter { it != MainTab.firm || showFirm }) {
                NavigationRailItem(
                    selected = t == selected,
                    enabled = enabled || t == selected,
                    onClick = { onSelect(t) },
                    icon = {
                        val count = if (t == MainTab.firm) firmBadge else if (t == MainTab.assistant) assistantBadge else 0
                        if (count > 0) BadgedBox(badge = { TabBadge(t, count) }) { Icon(painterResource(t.icon), contentDescription = null) }
                        else Icon(painterResource(t.icon), contentDescription = null)
                    },
                    // Rail items are 80dp wide: long labels (other languages) wrap to two centred lines instead of widening the rail.
                    label = { Text(tr(t.labelKey), style = Fonts.small(), textAlign = TextAlign.Center, maxLines = 2,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 72.dp)) },
                    colors = NavigationRailItemDefaults.colors(
                        selectedIconColor = on, selectedTextColor = on,
                        unselectedIconColor = off, unselectedTextColor = off,
                        indicatorColor = if (dark) Tk.D.surface else Tk.L.accentWash,
                        disabledIconColor = off.copy(alpha = 0.4f), disabledTextColor = off.copy(alpha = 0.4f),
                    ),
                )
            }
            Spacer(Modifier.weight(1f))
        }
        VerticalDivider(color = if (dark) Tk.D.rule else Tk.L.rule)
    }
}

/** 底部三栏。采集栏选中时用深色（照片/录像/录音全程统一），其余用浅色；单帧同步切换，无灰屏过渡、无 1 帧滞后、无超大滞留水波纹。 */
@Composable
private fun MainTabBar(selected: MainTab, dark: Boolean, enabled: Boolean, showFirm: Boolean, firmBadge: Int, assistantBadge: Int, onSelect: (MainTab) -> Unit, modifier: Modifier = Modifier) {
    val bg = if (dark) Tk.D.bg else Tk.L.bg
    val rule = if (dark) Tk.D.rule else Tk.L.rule
    val on = if (dark) Tk.S.arrivedOnDark else Tk.L.accentText
    val off = if (dark) Tk.D.fgMuted else Tk.L.fgMuted
    val indicator = if (dark) Tk.D.surface else Tk.L.accentWash
    Column(modifier.fillMaxWidth().background(bg)) {
        HorizontalDivider(color = rule)
        Row(
            Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.navigationBars)
                .heightIn(min = 68.dp)
                .padding(horizontal = Tk.Sp.s2, vertical = Tk.Sp.s2),
            verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
        ) {
            for (t in MainTab.entries.filter { it != MainTab.firm || showFirm }) {
                val isSelected = t == selected
                val isEnabled = enabled || isSelected
                val tint = when {
                    !isEnabled -> off.copy(alpha = 0.4f)
                    isSelected -> on
                    else -> off
                }
                val pillColor = if (isSelected) indicator else androidx.compose.ui.graphics.Color.Transparent
                Column(
                    Modifier
                        .weight(1f)
                        .heightIn(min = Tk.touchMin)
                        .selectable(
                            selected = isSelected,
                            enabled = isEnabled,
                            role = androidx.compose.ui.semantics.Role.Tab,
                            interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                            indication = null,
                            onClick = { onSelect(t) },
                        )
                        .padding(vertical = 4.dp),
                    horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally,
                    verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(4.dp),
                ) {
                    Box(
                        Modifier
                            .width(64.dp)
                            .height(32.dp)
                            .clip(androidx.compose.foundation.shape.CircleShape)
                            .background(pillColor),
                        contentAlignment = androidx.compose.ui.Alignment.Center,
                    ) {
                        val count = if (t == MainTab.firm) firmBadge else if (t == MainTab.assistant) assistantBadge else 0
                        if (count > 0) {
                            BadgedBox(badge = { TabBadge(t, count) }) {
                                Icon(painterResource(t.icon), contentDescription = null, tint = tint)
                            }
                        } else {
                            Icon(painterResource(t.icon), contentDescription = null, tint = tint)
                        }
                    }
                    Text(tr(t.labelKey), style = Fonts.small(), color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}
