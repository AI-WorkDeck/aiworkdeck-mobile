package com.aiworkdeck.mobile

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.work.WorkManager
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.model.ArchiveMoveStatus
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.services.CaptureOrganization
import com.aiworkdeck.mobile.services.userFacingMessage
import com.aiworkdeck.mobile.model.MediaKind
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.model.TransferTally
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.switchAccountRegion
import com.aiworkdeck.mobile.services.BillingBalance
import com.aiworkdeck.mobile.services.CaptureVisibility
import com.aiworkdeck.mobile.services.HiddenCaptures
import com.aiworkdeck.mobile.services.Loc
import com.aiworkdeck.mobile.services.Maintenance
import com.aiworkdeck.mobile.services.LoginResult
import com.aiworkdeck.mobile.services.MediaUsage
import com.aiworkdeck.mobile.services.RecordingState
import com.aiworkdeck.mobile.services.ServiceLocator
import com.aiworkdeck.mobile.services.SessionSaveFailed
import com.aiworkdeck.mobile.services.Unauthorized
import com.aiworkdeck.mobile.services.UploadWorker
import com.aiworkdeck.mobile.features.assistants.AssistantsHome
import com.aiworkdeck.mobile.services.AssistantsService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import java.util.logging.Logger

/** 主界面之上盖着的整屏。None = 只有取景器。 */
enum class Overlay { None, Library, Queue, Settings, Projects, Files, Backup, Firm }

/**
 * 全局状态。界面只读它，写入一律经过这里，保证磁盘上的库与屏幕上的画面不会各说各话。
 * 镜像 iOS `AppModel`（ios/Sources/App/AppModel.swift），差别只在 Flow 与 ViewModel 的形制。
 *
 * 依赖从 [ServiceLocator] 取而不是构造参数注入：UploadWorker 也走同一份实例，两边必须是
 * 同一个队列、同一份库，否则会出现「界面显示待传、Worker 说没活干」。
 */
class AppModel(app: Application) : AndroidViewModel(app) {
    private val logger = Logger.getLogger("AppModel")
    private val evidence = ServiceLocator.store
    private val backend = ServiceLocator.backend
    private val queue = ServiceLocator.queue
    private val prefs = ServiceLocator.prefs
    private val archiveMoves = ServiceLocator.archiveMoves

    private val _didRestore = MutableStateFlow(false)
    /** 恢复会话与项目之前不画任何一屏，免得登录页闪一下再跳走。 */
    val didRestore: StateFlow<Boolean> = _didRestore.asStateFlow()

    private val _isSignedIn = MutableStateFlow(false)
    val isSignedIn: StateFlow<Boolean> = _isSignedIn.asStateFlow()

    private val _account = MutableStateFlow<AccountUser?>(null)
    /** 本次登录拿到的账号；冷启动恢复会话后由 [refreshAccount] 在后台补上，拿到之前为 null。 */
    val account: StateFlow<AccountUser?> = _account.asStateFlow()

    private val _selectedProject = MutableStateFlow<RelayProject?>(null)
    val selectedProject: StateFlow<RelayProject?> = _selectedProject.asStateFlow()

    private val _removedProjectName = MutableStateFlow<String?>(null)
    /**
     * Name of the capture project that is no longer available from the desktop (R1 D1). The capture picker shows one
     * line until the user picks a project or chooses no project; persisted so a relaunch still says why.
     */
    val removedProjectName: StateFlow<String?> = _removedProjectName.asStateFlow()
    private fun setRemovedProjectName(name: String?) { prefs.removedProjectName = name; _removedProjectName.value = name }

    /** One [refresh] at a time: a slower earlier read must not put its older list over a newer one. */
    private val refreshing = Mutex()

    private val _items = MutableStateFlow<List<CaptureItem>>(emptyList())
    /** 当前账号能看的影像，跨项目（dev-board#3091）。页面只从这里取；其余的只有件数，见 [hiddenCaptures]。 */
    val items: StateFlow<List<CaptureItem>> = _items.asStateFlow()

    private val _hiddenCaptures = MutableStateFlow(HiddenCaptures())
    val hiddenCaptures: StateFlow<HiddenCaptures> = _hiddenCaptures.asStateFlow()

    private val _currentItems = MutableStateFlow<List<CaptureItem>>(emptyList())
    val currentItems: StateFlow<List<CaptureItem>> = _currentItems.asStateFlow()

    private val _tally = MutableStateFlow(TransferTally.zero)
    /** 三段计数只数当前项目——进度跟着项目走。 */
    val tally: StateFlow<TransferTally> = _tally.asStateFlow()

    private val _otherPendingCount = MutableStateFlow(0)
    val otherPendingCount: StateFlow<Int> = _otherPendingCount.asStateFlow()

    private val _cloudExpiry = MutableStateFlow<Map<String, String>>(emptyMap())
    /** 未投递件的中转区到期时刻（键 clientMediaId 小写）。队列页做到期提醒用。 */
    val cloudExpiry: StateFlow<Map<String, String>> = _cloudExpiry.asStateFlow()

    private val _desktopOnline = MutableStateFlow(false)
    val desktopOnline: StateFlow<Boolean> = _desktopOnline.asStateFlow()

    val uploadProgress: StateFlow<Map<String, Double>> = queue.progress

    private val _organizations = MutableStateFlow<Map<String, CaptureOrganization>>(emptyMap())
    /** 自动整理结果（键为本机 id）。refresh 时一次读好，队列行不在组合期间算账号范围哈希、读偏好。 */
    val organizations: StateFlow<Map<String, CaptureOrganization>> = _organizations.asStateFlow()

    /**
     * 存相册的挂钩，由相机层（Task 8）装上。AppModel 不直接依赖 MediaStore：
     * 相册与上传是两条互不影响的链，任何一条断了另一条都要继续走。
     */
    var albumSaver: ((CaptureItem) -> Unit)? = null
    /** Puts a copy in the album, or a recording in Download. False when it could not. Installed by MainActivity too. */
    var copySaver: ((CaptureItem) -> Boolean)? = null

    private var lastProjectsSeenAt: Long? = null
    /** When the selected project's desktop was last seen online; kept while it is offline (iOS 'waiting {t}'). */
    private val _desktopLastSeen = MutableStateFlow<Long?>(null)
    val desktopLastSeen: StateFlow<Long?> = _desktopLastSeen.asStateFlow()
    private var heartbeat: Job? = null

    init {
        // 录音由前台服务落库（用户可能从通知栏按停，界面未必活着），库变了这里跟着重读
        viewModelScope.launch { RecordingState.stored.collect { refresh() } }
        // The upload queue changes captures on its own (sent, failed, handed back from 临时项目): show it at once.
        viewModelScope.launch { queue.changes.collect { refresh() } }
        archiveMoves.onChange = { refresh() }
        viewModelScope.launch {
            var down = emptySet<String>()
            Maintenance.shared.lines.collect { lines ->
                val here = backend.origin
                val over = here in down && here !in lines
                down = lines.keys
                if (over && _isSignedIn.value) launch { catchUp() }
            }
        }
    }

    /** Maintenance is over: everything the heartbeat would do, now, and the captures that waited go out. */
    private suspend fun catchUp() {
        UploadWorker.enqueue(getApplication<Application>())
        refreshMissingAccount()
        kickArchiveMoves()
        refreshDesktopOnline()
        readDelivered()
        queue.autoKick()
        queue.kick()
        refresh()
    }

    override fun onCleared() {
        archiveMoves.onChange = null
    }

    private fun kickArchiveMoves() {
        if (ScreenshotMode.enabled) return
        viewModelScope.launch {
            try { archiveMoves.kick() } catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (e: Exception) { logger.warning("移动事务出错: ${e.message}") }
        }
    }

    // MARK: - 启动

    fun bootstrap() {
        viewModelScope.launch {
            // 上架截图模式：不碰网络、不起上传，只把界面摆到「已登录 + 桌面端在线」这一格。
            // 影像与当前项目由 capture 脚本灌进应用私有目录，这里照常从磁盘读。
            if (ScreenshotMode.enabled) {
                _isSignedIn.value = !ScreenshotMode.walkthrough
                _account.value = ScreenshotMode.account
                _selectedProject.value = prefs.selectedProject
                _desktopOnline.value = true
                refresh()
                _didRestore.value = true
                return@launch
            }
            // 本地有会话就直接进主界面。这里只判断「有没有」，会话是否还有效交给第一次真实
            // 请求的 401——启动多打一次网络请求会让离线开 App 卡住，而离线拍照正是主场景。
            _isSignedIn.value = backend.hasSession()
            val savedProject = prefs.selectedProject
            // The saved project is there before anything is asked: a photo taken right after a cold start keeps it (dev-board#2949).
            _selectedProject.value = startupProject(savedProject, _isSignedIn.value)
            if (savedProject?.isScratch == true && _isSignedIn.value) {
                val snapshot = backend.accountSnapshot()
                viewModelScope.launch {
                    val restored = restoredCaptureProject(savedProject) { snapshot.persistentCloudWritable() }
                    if (restored == null && _isSignedIn.value && snapshot.personalAccountScope() != null &&
                        backend.personalAccountScope() == snapshot.personalAccountScope() &&
                        _selectedProject.value == savedProject && prefs.selectedProject == savedProject) captureWithoutProject()
                }
            }
            _removedProjectName.value = prefs.removedProjectName
            if (!RecordingState.isRecording && !RecordingState.isSaving) {
                RecordingState.applyRecovery(recordingDrafts().recover(evidence))
            }
            evidence.sweepOrphans()
            refresh()
            _didRestore.value = true
            if (_selectedProject.value != null) {
                UploadWorker.enqueue(getApplication<Application>())
                readDelivered()
                kickArchiveMoves()
                refresh()
            }
            if (_isSignedIn.value) { replayPendingPlayPurchases(); refreshAccount() }
            startHeartbeat()
        }
    }

    private suspend fun readDelivered() {
        if (backend.maintenanceLine() != null) return   // what is shown stays
        val asked = backend.identity()
        val expiry = queue.checkDelivered()
        if (backend.identity() == asked) _cloudExpiry.value = expiry
    }

    /** Debug-only in-process login for single-launch walkthrough recordings (`ScreenshotMode.walkthrough`). */
    fun completeWalkthroughLogin() {
        if (!BuildConfig.DEBUG || !ScreenshotMode.walkthrough) return
        _isSignedIn.value = true
        _account.value = ScreenshotMode.account
        _selectedProject.value = prefs.selectedProject
        _desktopOnline.value = true
        viewModelScope.launch { refresh() }
    }

    private fun replayPendingPlayPurchases() {
        if (ScreenshotMode.enabled) return
        if (!com.aiworkdeck.mobile.services.recoversPlayPurchases(BuildConfig.FLAVOR, prefs.accountRegion)) return
        viewModelScope.launch {
            try {
                ServiceLocator.playRecharge.replayUnconsumed(backend.personalAccountScope())
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                logger.warning("恢复未消耗 Google Play 订单出错: ${e.message}")
            }
        }
    }

    /**
     * 上传自愈心跳（dev-board#241 的 Android 对应）：滞留的「传输中」与失败件不能等用户来点，
     * 现场拍完手机就揣兜里了。顺带刷新桌面端在线判定与投递回执。
     */
    private fun startHeartbeat() {
        if (heartbeat?.isActive == true) return
        heartbeat = viewModelScope.launch {
            while (isActive) {
                delay(60_000)
                if (!_isSignedIn.value) continue
                if (backend.maintenanceLine() == null) { // otherwise only the one probe asks
                    refreshMissingAccount()
                    queue.autoKick()
                    readDelivered()
                    kickArchiveMoves()
                }
                refreshDesktopOnline()
                refresh()
                if (queue.consumeUnauthorized()) signOut()
            }
        }
    }

    /** 统一目录长期保留项目；在线状态只认来源位置的真实心跳。 */
    private suspend fun refreshDesktopOnline() {
        val current = _selectedProject.value ?: return
        if (backend.maintenanceLine() == null) try {
            val projects = backend.myProjects()
            // Only if the user did not pick another project while this poll was in flight.
            if (_selectedProject.value == current && reconcileSelection(projects)) return
            lastProjectsSeenAt = if (projects.any { project -> project.locations.orEmpty().any {
                it.kind == "desktop" && it.deviceId == current.deviceId && it.online == true
            } }) System.currentTimeMillis() else null
        } catch (e: Unauthorized) {
            signOut()
            return
        } catch (_: Exception) {
            // 读不到不等于对面不在——网络抖一下就宣布离线是噪音，交给三分钟窗口自己过期
        }
        lastProjectsSeenAt?.let { _desktopLastSeen.value = it }
        _desktopOnline.value = isDesktopOnline(lastProjectsSeenAt, System.currentTimeMillis())
    }

    // MARK: - 账号与项目

    /** 登录接口成功但本机没存住会话（[Backend] 已在 save 时抛过；这里兜底）就不算登录成功。 */
    fun didLogin(result: LoginResult) {
        if (!backend.hasSession()) throw SessionSaveFailed()
        backend.identity()?.let { (url, session) -> prefs.rememberVerifiedUser(result.user.id, session, url) }
        retryGate.accountChanged()
        clearCaptures()
        _account.value = result.user
        _isSignedIn.value = true
        replayPendingPlayPurchases()
        startHeartbeat()
        viewModelScope.launch { refresh() }
    }

    /**
     * Name, username and photo of the signed-in account from /api/auth/me (visual upgrade spec 4, code-map 5.3): a
     * restored session starts with no account, so the sheet showed a glyph and no name. Called on session restore and
     * when the account sheet opens; it never blocks the UI and a failure keeps whatever is shown.
     */
    fun refreshAccount() {
        if (ScreenshotMode.enabled || !backend.hasSession()) return
        viewModelScope.launch { fetchAccount() }
    }

    /** On the heartbeat: a start without network leaves the session without its account until something asks again. */
    internal fun refreshMissingAccount() {
        if (accountName(_account.value) == null) refreshAccount()
    }

    /** The signed-in account from the server, shown from now on; null when it cannot be read or the session changed meanwhile. */
    private suspend fun fetchAccount(): AccountUser? {
        val snapshot = backend.accountSnapshot()
        return restoredAccount(snapshot)?.takeIf { _isSignedIn.value && backend.personalAccountScope() == snapshot.personalAccountScope() }
            ?.also { user ->
                _account.value = user
                if (archiveMoveBinding() == null) {
                    snapshot.identity()?.let { (url, session) -> prefs.rememberVerifiedUser(user.id, session, url) }
                    refresh() // whose captures these are is known from now on (dev-board#3091)
                }
            }
    }

    private fun accountUnverified(): String = backend.maintenanceLine() ?: tr("queue.accountUnverified")

    /** The queue page's retry while the account is not verified: some captures cannot be shown until it is. */
    fun verifyAccount(onError: (String) -> Unit = {}) {
        viewModelScope.launch {
            if (archiveMoveBinding() == null && fetchAccount() == null) { onError(accountUnverified()); return@launch }
            refresh()
            queue.kick()
        }
    }

    /** Shows the captures without a recorded account that the user was asked about, to the account that was asked. */
    fun viewUnrecorded(asked: HiddenCaptures, shown: () -> Unit = {}) {
        val scope = asked.accountScope ?: return
        if (scope != archiveMoveBinding()) return
        prefs.addViewedOldCaptures(scope, asked.unrecorded)
        viewModelScope.launch { refresh(); shown() }
    }

    /** A copy of a capture this account asked to see has no recorded account either, and stays in sight. */
    private fun keepViewed(copies: List<CaptureItem>) {
        val scope = archiveMoveBinding() ?: return
        val ids = copies.filter { it.accountScope == null }.map { it.id }.toSet()
        if (ids.isNotEmpty()) prefs.addViewedOldCaptures(scope, ids)
    }

    /** Before another account's page is drawn: nothing of the previous one is left in memory (dev-board#3091). */
    private fun clearCaptures() {
        _items.value = emptyList()
        _hiddenCaptures.value = HiddenCaptures()
        _currentItems.value = emptyList()
        _tally.value = TransferTally.zero
        _otherPendingCount.value = 0
        _cloudExpiry.value = emptyMap()
        _organizations.value = emptyMap()
    }

    private fun recordingDrafts() = com.aiworkdeck.mobile.services.RecordingDrafts(File(getApplication<Application>().filesDir, "recording-drafts"))

    fun retryRecordingDrafts() = recoverRecordingDrafts(discardUnreadable = false)

    /** 用户确认丢弃读不出的录音草稿，再把其余草稿重试一遍。 */
    fun discardUnreadableRecordings() = recoverRecordingDrafts(discardUnreadable = true)

    private fun recoverRecordingDrafts(discardUnreadable: Boolean) {
        if (RecordingState.isRecording || RecordingState.isSaving) return
        RecordingState.isSaving = true
        viewModelScope.launch {
            try {
                val drafts = recordingDrafts()
                if (discardUnreadable) drafts.discardUnreadable()
                RecordingState.message = null
                RecordingState.applyRecovery(drafts.recover(evidence))
                refresh()
                if (!ScreenshotMode.enabled) UploadWorker.enqueue(getApplication<Application>())
            } finally { RecordingState.isSaving = false }
        }
    }

    /**
     * 改投项目。镜像 iOS `AppModel.move`：没尝试过上传的直接改目标；已发出的走远端移动事务
     * （先核实账号，再登记、传目标、等服务端 DONE）。
     */
    suspend fun move(item: CaptureItem, target: RelayProject) {
        if (item.canMoveToProject) {
            evidence.moveToProject(item.id, target)
        } else {
            verifyArchiveMoveAccount()
            archiveMoves.begin(item.id, target)
        }
        refresh()
        UploadWorker.enqueue(getApplication<Application>())
        viewModelScope.launch { queue.kick() }
        kickArchiveMoves()
    }

    /** 复制到另一个项目：独立的新传输，原件与原回执不动。返回新件。 */
    suspend fun copy(item: CaptureItem, target: RelayProject): CaptureItem {
        val copy = evidence.copyToProject(item.id, target)
        keepViewed(listOf(copy))
        refresh()
        UploadWorker.enqueue(getApplication<Application>())
        viewModelScope.launch { queue.kick() }
        return copy
    }

    /** 当前账号的移动事务绑定；没核实过为 null。队列详情据此判断「账号已换、不能重试」。 */
    fun archiveMoveBinding(): String? = backend.identity()?.let { (url, session) -> prefs.stableAccountBinding(session, url) }

    /** 冷启动只恢复会话不恢复账号：第一次移动前向服务端核实一次是谁，按用户绑定事务。 */
    private suspend fun verifyArchiveMoveAccount() {
        val (url, session) = backend.identity() ?: throw com.aiworkdeck.mobile.services.Unauthorized()
        if (prefs.stableAccountBinding(session, url) != null) return
        val userId = backend.verifiedUserId()
        if (backend.identity() != (url to session)) throw com.aiworkdeck.mobile.services.ApiError(1, com.aiworkdeck.mobile.design.tr("queue.moveAccountChanged"))
        prefs.rememberVerifiedUser(userId, session, url)
    }

    suspend fun assignCaptures(ids: Set<String>, project: RelayProject): List<CaptureItem> {
        val carriers = ids.mapNotNull { evidence.assignToProject(it, project) }
        keepViewed(carriers)
        refresh()
        UploadWorker.enqueue(getApplication<Application>())
        viewModelScope.launch { queue.kick() }
        return carriers
    }

    /** 临时项目 kept on the phone: later captures stay unassigned until the user files them. */
    fun captureWithoutProject() {
        prefs.selectedProject = null
        _selectedProject.value = null
        setRemovedProjectName(null)
        _desktopOnline.value = false
        lastProjectsSeenAt = null
        _desktopLastSeen.value = null
    }

    /**
     * Call only after a SUCCESSFUL catalog load, never on error or offline (R1 D1). Clears a capture project that
     * is no longer available from the desktop (see [selectionRemoved]); captured and queued items keep their own project.
     * Returns true when it cleared the selection.
     */
    fun reconcileSelection(catalog: List<RelayProject>): Boolean {
        val current = _selectedProject.value
        if (!selectionRemoved(current, catalog)) return false
        captureWithoutProject()
        setRemovedProjectName(current?.name)
        return true
    }

    fun selectProject(project: RelayProject) {
        prefs.selectedProject = project
        _selectedProject.value = project
        setRemovedProjectName(null)
        val online = project.locations.orEmpty().any { it.kind == "desktop" && it.deviceId == project.deviceId && it.online == true }
        lastProjectsSeenAt = if (online) System.currentTimeMillis() else null
        _desktopLastSeen.value = lastProjectsSeenAt
        _desktopOnline.value = online
        viewModelScope.launch {
            refresh()
            UploadWorker.enqueue(getApplication<Application>())
            queue.kick()
        }
    }

    /**
     * 登录页翻区域（只在未登录态）。除了偏好里的项目，内存里恢复出来的当前项目也一并清掉：
     * 本地有项目、会话却没了的情况下 bootstrap 会把它读进来，不清的话登进另一站会直接落到它上面。
     */
    fun switchAccountRegion(): AccountRegion {
        com.aiworkdeck.mobile.services.PersonalConversationStore.clear(getApplication())
        dropAssistants()
        val next = switchAccountRegion(prefs)
        clearCaptures()
        _selectedProject.value = null
        setRemovedProjectName(null)
        _desktopOnline.value = false
        lastProjectsSeenAt = null
        _desktopLastSeen.value = null
        viewModelScope.launch { refresh() }
        return next
    }

    /** 切项目：清掉选择回到选择页。已拍的影像各自记着自己的项目，切项目不改变它们的去向。 */
    fun clearProjectSelection() {
        prefs.selectedProject = null
        _selectedProject.value = null
        _desktopOnline.value = false
        viewModelScope.launch { refresh() }
    }

    /**
     * What the Assistants area shows, for this session: lists, open pages and drafts outlive the activity and end with
     * the account. Memory only; the computer is the one place that keeps them.
     */
    fun assistants(): AssistantsHome = assistantsHome ?: AssistantsHome(AssistantsService(backend::assistantsCall, ::signOut),
        CoroutineScope(viewModelScope.coroutineContext + SupervisorJob(viewModelScope.coroutineContext[Job]))).also { assistantsHome = it }
    private var assistantsHome: AssistantsHome? = null
    private fun dropAssistants() { assistantsHome?.scope?.cancel(); assistantsHome = null }

    /**
     * 退出登录。**不清本地影像**——退出不等于放弃已经拍到的东西，现场是不可复现的，
     * 登出就删是灾难性的默认。
     */
    fun signOut() {
        clearCaptures()
        com.aiworkdeck.mobile.services.ServiceLocator.firmOrNull()?.reset()
        // Signed client PDFs never outlive the session that opened them.
        com.aiworkdeck.mobile.services.firm.FirmPdf.folder(getApplication<Application>().filesDir).deleteRecursively()
        val organizationScope = backend.personalAccountScope()
        synchronized(prefs) {
            backend.logout()
            prefs.clearOrganization(organizationScope)
        }
        com.aiworkdeck.mobile.services.PersonalConversationStore.clear(getApplication())
        dropAssistants()
        com.aiworkdeck.mobile.services.CalendarReminders.clear(getApplication())
        heartbeat?.cancel()
        heartbeat = null
        queue.consumeScratchRefused()   // an answer for the account that is leaving
        // 排着的上传任务也撤掉：会话没了再被唤起只会对着每一件打一次 401
        runCatching { WorkManager.getInstance(getApplication()).cancelUniqueWork("upload") }
        retryGate.accountChanged()
        _isSignedIn.value = false
        _account.value = null
        prefs.selectedProject = null
        _selectedProject.value = null
        setRemovedProjectName(null)
        _desktopOnline.value = false
        lastProjectsSeenAt = null
        _desktopLastSeen.value = null
        viewModelScope.launch { refresh() }
    }

    /**
     * 注销账号。删的是**云端**的账号与数据；手机本地的影像不动——理由同 [signOut]。
     * App Store 审核指南 5.1.1(v) 与各安卓应用商店的账号删除要求都指向这个入口。
     */
    suspend fun deleteAccount() {
        val scope = backend.personalAccountScope()
        backend.deleteAccount()
        // Links and trial codes leave the device with the account (firm review spec).
        com.aiworkdeck.mobile.services.ServiceLocator.firmOrNull()?.disconnectAll()
        signOut()
        prefs.clearOrganization(scope)
    }

    /**
     * What the library shows and the phone's album or Download does not have yet (dev-board#3091). Old captures the
     * user asked to see count too: a copy is made by an explicit tap, unlike the automatic album switch.
     */
    fun uncopied(): List<CaptureItem> = items.value.filter { !it.savedToAlbum && it.localFile.exists() }

    /** Saves a copy of [uncopied] before the account is deleted. What failed stays in [uncopied]; originals stay put. */
    suspend fun saveCopies() = withContext(NonCancellable) {
        val me = backend.identity()
        for (item in uncopied()) {
            if (backend.identity() != me) break
            val saved = withContext(Dispatchers.IO) { runCatching { copySaver?.invoke(item) == true }.getOrDefault(false) }
            if (saved) evidence.markSavedToAlbum(item.id)
        }
        refresh()
    }

    /** 云端中转区用量。设置页进页面拉一次；失败让调用方自己决定怎么显示（那里用「—」占位）。 */
    suspend fun mediaUsage(): MediaUsage = if (ScreenshotMode.demo) ScreenshotMode.demoUsage else backend.mediaUsage()

    /** 统一账户余额。同样交调用方决定失败态怎么显示（读不到 vs 未关联账户）。 */
    suspend fun billingBalance(): BillingBalance = if (ScreenshotMode.demo) ScreenshotMode.demoBalance else backend.billingBalance()

    // MARK: - 影像

    /**
     * 落一件。顺序是「先进库、再存相册、最后排上传」：库是唯一可信的那一份，
     * 相册与上传都从它派生，任何一条失败都不该回滚已经落好的原件。
     */
    suspend fun store(
        kind: MediaKind,
        tempFile: File,
        capturedAt: Instant,
        loc: Loc?,
        project: RelayProject? = selectedProject.value,
    ): CaptureItem {
        val stamp = com.aiworkdeck.mobile.services.UploadAccounts.stamp(backend, prefs)
        val item = evidence.save(kind, tempFile, capturedAt, loc, project, accountScope = stamp.accountScope, captureSession = stamp.captureSession)
        refresh()
        if (prefs.saveToAlbum && kind != MediaKind.audio) albumSaver?.invoke(item)
        UploadWorker.enqueue(getApplication<Application>())
        viewModelScope.launch { queue.kick() }
        return item
    }

    private val _uploadHolds = MutableStateFlow<(CaptureItem) -> com.aiworkdeck.mobile.services.UploadHold?>({ null })
    /** Why a capture is not being sent (dev-board#2949); no network. Renewed by every [refresh], with the session read once. */
    val uploadHolds: StateFlow<(CaptureItem) -> com.aiworkdeck.mobile.services.UploadHold?> = _uploadHolds.asStateFlow()

    /** Retries of the upload queue; asks the user to confirm the account by name when a capture has none recorded (dev-board#2949). */
    private val retryGate = RetryGate(
        account = { _account.value },
        fetchAccount = { fetchAccount() },
        // "All" means all this account can see: the question names projects (dev-board#3091).
        plan = { ids ->
            if (ids == null && archiveMoveBinding() == null) fetchAccount()
            queue.retryPlan(ids ?: _items.value.mapTo(mutableSetOf()) { it.id })
        },
        send = { plan, confirmed ->
            queue.retry(plan, confirmed)
            refresh()
            UploadWorker.enqueue(getApplication<Application>())
        },
    )
    val retryPrompt: StateFlow<RetryPrompt?> get() = retryGate.prompt
    fun dismissRetryPrompt() = retryGate.dismiss()

    private fun saying(onError: (String) -> Unit, work: suspend () -> Unit) {
        probeMaintenance()
        viewModelScope.launch {
            try { work() } catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (e: Exception) { onError(userFacingMessage(e).let { if (it == tr("queue.accountUnverified")) accountUnverified() else it }) }
        }
    }

    /** A retry asks at once whether maintenance is over; nothing happens outside maintenance. */
    fun probeMaintenance() { Maintenance.shared.probeNow(backend.origin) }

    /** Sends the captures of [prompt] to the account it names; refused once that account is no longer the signed-in one. */
    fun confirmRetry(prompt: RetryPrompt, onError: (String) -> Unit = {}) = saying(onError) { retryGate.confirm(prompt) }

    /** 单件重试。队列页每行都有，不用为了一条失败去点「全部重试」。 */
    fun retry(id: String, onError: (String) -> Unit = {}) {
        probeMaintenance()
        val move = _items.value.firstOrNull { it.id == id }?.archiveMove
        if (move != null && move.status != ArchiveMoveStatus.done) {
            viewModelScope.launch {
                try {
                    archiveMoves.retry(id)
                    refresh()
                    archiveMoves.kick()
                } catch (e: kotlinx.coroutines.CancellationException) { throw e }
                catch (e: Exception) { onError(userFacingMessage(e)) }
            }
            return
        }
        // dev-board#2949: the retry also clears the cloud pause, and only sends the capture to the account it belongs to
        saying(onError) { retryGate.retry(setOf(id), onError) }
    }

    /** One confirmation for every capture without a recorded account; skipped captures are said, not hidden. */
    fun retryFailedUploads(onError: (String) -> Unit = {}) = saying(onError) { retryGate.retry(null, onError) }

    fun checkDelivered() {
        viewModelScope.launch {
            readDelivered()
            if (backend.maintenanceLine() == null) kickArchiveMoves()
            refresh()
        }
    }

    /** 有件还在远端移动中时整批不删，回调 [onRefused]（界面提示 queue.moveInProgress）。 */
    fun delete(ids: Set<String>, onRefused: () -> Unit = {}) {
        val shown = _items.value.filter { it.id in ids }
        val shownIds = shown.map { it.id }.toSet()
        viewModelScope.launch {
            try {
                if (!evidence.delete(shownIds)) { onRefused(); return@launch }
                prefs.removeOrganizationResults(shownIds + shown.map { it.effectiveClientMediaId })
                refresh()
            } catch (e: Exception) {
                logger.warning("删除出错: ${e.message}")
            }
        }
    }

    /** The one place that turns the phone's captures into what the signed-in account sees (dev-board#3091).
     * 从磁盘重读一遍并派生出各个视图值。读不出来不清空界面——宁可显示上一次的状态。 */
    suspend fun refresh() {
        refreshing.withLock {
            if (queue.consumeScratchRefused() && _selectedProject.value?.isScratch == true) captureWithoutProject()
            val stored = try { evidence.loadAllAccounts() } catch (_: Exception) { return }
            val selected = _selectedProject.value
            // Read after the disk, with no suspension from here on: the split is always for the account signed in now.
            val now = com.aiworkdeck.mobile.services.UploadAccounts.stamp(backend, prefs)
            val (all, hidden) = if (ScreenshotMode.enabled) stored to HiddenCaptures()
                else CaptureVisibility.split(stored, now, prefs.viewedOldCaptures(now.accountScope))
            _hiddenCaptures.value = hidden
            val hold = { item: CaptureItem -> com.aiworkdeck.mobile.services.UploadAccounts.hold(item, now) }
            _uploadHolds.value = hold
            _items.value = all
            _currentItems.value = all.filter { if (selected == null) it.shownProject == null else it.shownProject?.matches(selected) == true }
            _tally.value = TransferTally.of(_currentItems.value, hold)
            _otherPendingCount.value = otherPendingCount(all, selected)
            val scope = backend.personalAccountScope()
            _organizations.value = if (scope == null) emptyMap() else all.mapNotNull { item ->
                prefs.organizationResult(scope, item.effectiveClientMediaId)?.let { item.id to it }
            }.toMap()
            // Taken in this session before its account was known: write the account down before the session ends.
            val verified = now.accountScope
            val unclaimed = all.filter { it.accountScope == null && it.captureSession != null && it.captureSession == now.captureSession }
            if (verified != null && unclaimed.isNotEmpty()) evidence.claimAccount(unclaimed.map { it.id }.toSet(), verified)
        }
    }
}
