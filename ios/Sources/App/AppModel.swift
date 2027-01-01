import Foundation
import SwiftUI

/// 全局状态。界面只读它，写入一律经过这里，保证 store 与 UI 不会各说各话。
@MainActor
@Observable
final class AppModel {
    // 用 AppModel.today 而不是 Self.today：类的存储属性初始化式里不能引用
    // 协变的 Self，编译器直接拒。
    var project = FieldProject(
        id: "local",
        name: captureProjectName(nil),
        archivePath: tr("archive.path", ["date": AppModel.today])
    )
    /// What the signed-in account may see, across projects (dev-board#3091). Screens read captures only from here;
    /// of the others they get only a number, see `hiddenCaptures`.
    var items: [CaptureItem] = []
    private(set) var hiddenCaptures = HiddenCaptures()
    /// Every capture on the phone; tests replace it.
    @ObservationIgnored var evidence: EvidenceStore = .shared
    /// The current session as captures record it; no network.
    private var stamp: CaptureStamp { CaptureStamp.of(session: currentSession(), baseURL: Backend.baseURL) }
    private var watchBinding: String? { WatchAccountScope.binding(session: currentSession(), baseURL: Backend.baseURL) }

    /// Before another account's page is drawn: nothing of the previous one is left in memory.
    private func clearCaptures() {
        items = []
        hiddenCaptures = HiddenCaptures()
        cloudExpiry = [:]
        albumWarning = nil
    }

    /// Shows the captures without a recorded account that the user was asked about, to the account that was asked.
    func viewUnrecorded(_ asked: HiddenCaptures) async {
        guard let scope = asked.accountScope, scope == stamp.accountScope else { return }
        Prefs.addViewedOldCaptures(asked.unrecorded, accountScope: scope)
        await refresh()
    }

    /// A copy of a capture this account asked to see has no recorded account either, and stays in sight.
    private func keepViewed(_ copy: CaptureItem) {
        guard let scope = stamp.accountScope, !CaptureVisibility.hasRecordedAccount(copy) else { return }
        Prefs.addViewedOldCaptures([copy.id], accountScope: scope)
    }

    private var accountUnverified: String { MaintenanceState.shared.line ?? tr("queue.accountUnverified") }

    /// A retry or coming back asks at once whether maintenance is over; nothing happens outside maintenance.
    func probeMaintenance() { Maintenance.shared.probeNow(Backend.baseURL) }

    /// Maintenance is over: everything the heartbeat would do, now, and the captures that waited go out.
    func catchUp() async {
        if Maintenance.shared.isLine(lastError) { lastError = nil }
        await refreshMissingAccount()
        if Maintenance.shared.isLine(backupError) { await refreshBackupConsent(promptIfNeeded: false) }
        await UploadQueue.shared.autoKick()
        await UploadQueue.shared.kick()
        await ArchiveMoveQueue.shared.kick()
        await readDelivered()
        await refreshDesktopOnline()
        await refresh()
    }

    /// The queue page's retry while the account is not verified: some captures cannot be shown until it is.
    func verifyAccount() async {
        lastError = nil
        probeMaintenance()
        let generation = accountGeneration
        if stamp.accountScope == nil { await refreshAccount() }
        guard generation == accountGeneration else { return }
        guard stamp.accountScope != nil else { lastError = accountUnverified; return }
        await refresh()
        kickUpload()
    }

    /// Signing out is refused while something is being recorded, so it is saved for the account that recorded it.
    static var isRecording: Bool {
        AudioRecorderService.shared.isRecording || AudioRecorderService.shared.isBusy
            || CameraService.shared.isRecording || CameraService.shared.isStartingRecording
    }

    /// The project of a running recording, unless another account started it.
    func shownProject(of draft: RecordingDraft) -> RelayProject? {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { return draft.project }
#endif
        let now = stamp, taken = draft.stamp
        let own = taken.accountScope != nil ? taken.accountScope == now.accountScope
            : taken.captureSession != nil && taken.captureSession == now.captureSession
        return own ? draft.project : nil
    }
    /// Capture is in audio mode: the screen follows the phone's light or dark setting instead of the viewfinder's dark (R2, dev-board#2342).
    var captureAudioMode = false

    /// 当前项目的键。图集与计数只看它。
    var currentProjectID: String { selectedProject?.id ?? LibraryProject.unknownID }
    var currentItems: [CaptureItem] { LibraryGrouping.items(items, in: currentProjectID, project: selectedProject) }
    /// 三段计数，只数当前项目——进度跟着项目走。
    var tally: TransferTally { TransferTally.of(currentItems, hold: uploadHolds()) }
    /// 别的项目里还没落盘的件数。队列页末尾提一句，免得它们被完全藏起来。
    var otherPendingCount: Int {
        let currentIDs = Set(currentItems.map(\.id))
        return items.filter { $0.filedTo == nil && !currentIDs.contains($0.id) && $0.state != .arrived }.count
    }
    /// 桌面端连接，只认当前项目所在桌面在 `/api/mobile/catalog` 里的 `locations.online`（与 Android 同源）。
    /// **不要为了界面好看假装在线**，那会让人以为照片已经在往电脑走。
    var link = DesktopLink(isOnline: false, lastSyncedAt: nil, deviceName: nil)
    /// 最近一次成功读目录、且当前项目的桌面端在线的时刻；读到「不在线」即清空，读失败则保留，交给窗口过期。
    @ObservationIgnored private var desktopSeenAt: Date?
    /// The unified catalog; tests replace it.
    @ObservationIgnored var catalogFetcher: @MainActor () async throws -> [RelayProject] = { try await API.shared.myProjects() }

    /// 桌面端在线的判定窗口。项目目录由桌面端每分钟上报一次，三分钟没见着就当它离线了（Android DESKTOP_ONLINE_WINDOW_MS）。
    static let desktopOnlineWindow: TimeInterval = 3 * 60

    /// 从没见过（nil）或时钟倒流一律离线——宁可说离线也不要假装在线。
    static func isDesktopOnline(lastSeen: Date?, now: Date) -> Bool {
        guard let lastSeen else { return false }
        let age = now.timeIntervalSince(lastSeen)
        return age >= 0 && age < desktopOnlineWindow
    }

    /// The catalog lists the desktop of [project] as online (any entry on that device, as Android).
    static func desktopOnline(for project: RelayProject, in catalog: [RelayProject]) -> Bool {
        catalog.contains { entry in
            (entry.locations ?? []).contains { $0.kind == "desktop" && $0.deviceId == project.deviceId && $0.online == true }
        }
    }

    /// [seen] nil = not seen online in the latest catalog. The last time it was seen stays in `lastSyncedAt` so the
    /// capture page can say how long it has been away.
    private func setDesktopSeen(_ seen: Date?) {
        desktopSeenAt = seen
        link = DesktopLink(isOnline: Self.isDesktopOnline(lastSeen: seen, now: Date()),
                           lastSyncedAt: seen ?? link.lastSyncedAt, deviceName: nil)
    }

    /// Project changed or cleared: nothing is known about its desktop yet.
    private func resetDesktopLink() {
        desktopSeenAt = nil
        link = DesktopLink(isOnline: false, lastSyncedAt: nil, deviceName: nil)
    }

    /// 心跳里重读目录，刷新当前项目的桌面端在线判定。读不到不等于对面不在——网络抖一下就宣布离线是噪音，
    /// 交给三分钟窗口自己过期。
    func refreshDesktopOnline() async {
        guard let current = selectedProject else { return }
        var seen = desktopSeenAt
        if MaintenanceState.shared.line == nil, let catalog = try? await catalogFetcher() {
            seen = Self.desktopOnline(for: current, in: catalog) ? Date() : nil
        }
        // The user picked another project while this poll was in flight.
        guard selectedProject?.id == current.id else { return }
        setDesktopSeen(seen)
    }

    /// 当前账号。nil = 未登录，界面走登录页。
    var account: AccountUser?
    var isSignedIn: Bool { account != nil }
    /// 启动时先按 Keychain 里有没有会话决定初屏，避免登录页闪一下再跳走。
    private(set) var didRestore = false

    static var today: String {
#if DEBUG
        // 截图模式把「今天」钉在归档日期上，否则水印上的真实日期与归档路径对不上
        if Shot.isOn { return Shot.dateString }
#endif
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private(set) var accountGeneration = UUID()
    var backupConsent: BackupConsent?
    /// Read before a consent without cloud access is shown, for its sentence and its button.
    private(set) var postpaidEntry = PostpaidEntry.unknown
    var backupError: String?
    var showBackupPrompt = false

    func refreshBackupConsent(promptIfNeeded: Bool = true) async {
        guard isSignedIn else { return }
#if DEBUG
        if Shot.isOn || ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { return }
#endif
        let generation = accountGeneration
        do {
            let consent = try await workspaceFiles().backupConsent()
            let entry = consent.canWriteCloud ? postpaidEntry : await API.shared.billingEntry()
            guard generation == accountGeneration else { return }
            if entry != .unknown { postpaidEntry = entry }   // a failed read keeps what is known
            backupConsent = consent; backupError = nil
            if promptIfNeeded { showBackupPrompt = !consent.decided && consent.canWriteCloud }
        } catch {
            guard generation == accountGeneration else { return }
            backupError = maintenanceOr(error, "backup.error")
        }
    }

    func setBackupConsent(enabled: Bool) async -> Bool {
        let generation = accountGeneration
        do {
            let consent = try await workspaceFiles().setBackupConsent(enabled: enabled)
            guard generation == accountGeneration else { return false }
            backupConsent = consent; backupError = nil; showBackupPrompt = !consent.decided
            return consent.decided
        } catch {
            guard generation == accountGeneration else { return false }
            backupError = maintenanceOr(error, "backup.error")
            return false
        }
    }

    private var filesClient: (any ProjectFilesServing)?

    func workspaceFiles() -> any ProjectFilesServing {
        if let filesClient { return filesClient }
        let client = ProjectFilesService(context: ProjectFilesContext(
            baseURL: Backend.baseURL, sessionID: SessionStore.current ?? "",
            language: L10n.wireCode))
        filesClient = client
        return client
    }

    /// What the assistants area shows, kept for the session: lists, open pages and drafts outlive the views that draw
    /// them and end with the account. Not observed, because views start over with `accountGeneration` anyway.
    var assistants: AssistantsModel {
        if let assistantsModel { return assistantsModel }
        let model = AssistantsModel()
        model.signedOut = { [weak self] in self?.signOut() }
        assistantsModel = model
        return model
    }
    @ObservationIgnored private var assistantsModel: AssistantsModel?

    private func closeWorkspaceFiles() {
        assistantsModel?.signedOut = nil
        assistantsModel = nil
        accountGeneration = UUID()
        dismissRetryPrompt()
        backupConsent = nil; postpaidEntry = .unknown; backupError = nil; showBackupPrompt = false
        let client = filesClient
        filesClient = nil
        Task { await client?.close() }
    }

    // MARK: - 账号

    /// 选中的归档目标。nil = 即时采集，资料保留在未归类。
    /// 存 UserDefaults 就够——项目条目不是凭据，泄露它没有意义。
    /// （旧版存的是 Int 型云端项目 id，键 selectedProjectId；目录镜像的 key 是
    /// 桌面机本地 id，两个命名空间不通，升级后旧选择一律作废、回到选择页。）
    private var selectionGeneration = 0
    var selectedProject: RelayProject? {
        didSet {
            selectionGeneration += 1
            if let p = selectedProject, let data = try? JSONEncoder().encode(p) {
                UserDefaults.standard.set(data, forKey: "selectedRelayProject")
            } else {
                UserDefaults.standard.removeObject(forKey: "selectedRelayProject")
            }
            WatchPhoneBridge.shared.publishContext()
        }
    }

    /// Name of the capture project that is no longer available from the desktop (R1 D1). The capture picker shows one
    /// line until the user picks a project or chooses no project; persisted so a relaunch still says why.
    var removedProjectName: String? = UserDefaults.standard.string(forKey: "removedProjectName") {
        didSet { UserDefaults.standard.set(removedProjectName, forKey: "removedProjectName") }
    }

    /// The server keeps the newest 1000 directory entries per desktop (MAX_DIR_ENTRIES) and does not say when it cut.
    static let catalogCapPerDesktop = 1000

    private static func desktopIDs(_ p: RelayProject) -> Set<String> {
        Set((p.locations ?? []).filter { $0.kind == "desktop" }.map(\.deviceId) + (p.isCloud ? [] : [p.deviceId]))
    }

    /// R1 D1 (main repo #2211): [selected] is a real project that a successfully loaded catalog no longer lists,
    /// so it is no longer available from the desktop. Kept (not removed) when:
    /// - the cloud scratch project is selected;
    /// - any entry shares a deviceId:key location with it, even with another uid (a desktop project linked to a
    ///   cloud project, or an upgraded desktop replacing its legacy uid);
    /// - one of its desktops is at `catalogCapPerDesktop`, because the server may have cut it from a full list.
    static func selectionRemoved(_ selected: RelayProject?, from catalog: [RelayProject]) -> Bool {
        guard let selected, !selected.isScratch else { return false }
        let aliases = selected.aliases
        if catalog.contains(where: { $0.matches(selected) || !$0.aliases.isDisjoint(with: aliases) }) { return false }
        return !desktopIDs(selected).contains { id in
            catalog.filter { desktopIDs($0).contains(id) }.count >= catalogCapPerDesktop
        }
    }

    /// Call only after a SUCCESSFUL catalog load, never on error or offline. New captures then have no project
    /// (as after "no project"); captured and queued items keep the project stored on each item.
    func reconcileSelection(with catalog: [RelayProject]) {
        guard let current = selectedProject, Self.selectionRemoved(current, from: catalog) else { return }
        captureWithoutProject()
        removedProjectName = current.name
    }

    func didLogin(_ result: LoginResult) async {
        closeWorkspaceFiles()
        WatchAccountScope.didLogin(userID: result.user.id)
        selectedProject = nil
        removedProjectName = nil
        resetDesktopLink()
        clearCaptures()
        account = result.user
        await refresh()
    }

    func selectProject(_ p: RelayProject) async {
        selectedProject = p
        removedProjectName = nil
        project = FieldProject(id: p.id, name: p.name,
                               archivePath: tr("archive.path", ["date": AppModel.today]))
        resetDesktopLink()
        setDesktopSeen(Self.desktopOnline(for: p, in: [p]) ? Date() : nil)
#if DEBUG
        if WorkspaceUITestSeed.isOn { return }
#endif
        await UploadQueue.shared.configure() { [weak self] in
            await self?.refresh()
        }
        kickUpload()
    }

    /// 拍完立刻踢一脚队列。不等用户手动点上传——现场没人会记得点。
    func kickUpload() {
#if DEBUG
        if Shot.isOn || WorkspaceUITestSeed.isOn || ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { return }
#endif
        Task {
            await UploadQueue.shared.kick()
            await ArchiveMoveQueue.shared.kick()
        }
    }

    /// What the user is asked before captures without a recorded account go out (dev-board#2949); `account` is the
    /// name they confirm. Shown by the queue page.
    struct RetryPrompt: Identifiable {
        let id = UUID()
        let plan: RetryPlan
        let account: String
        let generation: UUID
        let title: String
        let text: String
    }
    var retryPrompt: RetryPrompt?
    /// The queue page is open and shows `lastError` itself; an alert below it would not be seen.
    var showsQueue = false
    /// The retry being prepared; only the last one asked for may answer.
    @ObservationIgnored private var retryRequest = 0

    /// The question is closed or the page left: a retry still being prepared must not ask, send or report any more.
    func dismissRetryPrompt() {
        retryRequest += 1
        retryPrompt = nil
    }

    func leaveQueue() {
        dismissRetryPrompt()
        lastError = nil
        showsQueue = false
    }
    /// The upload queue; tests replace both.
    @ObservationIgnored var planRetry: (Set<UUID>?) async throws -> RetryPlan = { try await UploadQueue.shared.retryPlan($0) }
    @ObservationIgnored var sendRetry: (RetryPlan, Bool) async throws -> Void = { try await UploadQueue.shared.retry($0, confirmed: $1) }

    /// Why the queue page shows a capture as held (dev-board#2949); no network.
    func uploadHold(_ item: CaptureItem) -> UploadHold? { UploadHold.of(item, now: .current) }
    /// The same for a whole list, reading the session once.
    func uploadHolds() -> (CaptureItem) -> UploadHold? {
        let now = CaptureStamp.current
        return { UploadHold.of($0, now: now) }
    }

    /// The name a person recognises the account by, or nil when there is none to show.
    private var accountName: String? {
        guard let account else { return nil }
        return [account.displayName, account.username]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    private func skippedLines(_ plan: RetryPlan) -> [String] {
        (plan.skippedUnassigned > 0 ? [tr("queue.skippedUnassigned", ["count": String(plan.skippedUnassigned)])] : [])
            + (plan.skippedOtherAccount > 0 ? [tr("queue.skippedOtherAccount", ["count": String(plan.skippedOtherAccount)])] : [])
    }

    private func makeRetryPrompt(for plan: RetryPlan, account: String, generation: UUID, single: Bool) -> RetryPrompt {
        if single {
            return RetryPrompt(plan: plan, account: account, generation: generation, title: tr("queue.confirmOne.title"),
                               text: tr("queue.confirmOne.text", ["account": account, "project": plan.projects.first?.name ?? ""]))
        }
        let lines = plan.projects.map { tr("queue.confirmAll.project", ["project": $0.name, "count": String($0.count)]) }
            + [tr("queue.confirmAll.note")] + skippedLines(plan)
        let count = plan.ready.count + plan.needsConfirmation.count
        return RetryPrompt(plan: plan, account: account, generation: generation,
                           title: tr("queue.confirmAll.title", ["count": String(count), "account": account]),
                           text: lines.joined(separator: "\n"))
    }

    /// Sends the captures of `prompt` to the account it names; refused without a name, and once somebody signed in or out.
    func confirmRetry(_ prompt: RetryPrompt) async {
        dismissRetryPrompt()
        do {
            guard !prompt.account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw APIError(message: accountUnverified)
            }
            guard prompt.generation == accountGeneration else { throw APIError(message: tr("queue.retryAccountChanged")) }
            try await sendRetry(prompt.plan, true)
            await refresh()
        } catch { lastError = userFacingMessage(for: error) }
    }

    /// Retries `ids` (nil: every failed capture). One confirmation for every capture without a recorded account;
    /// skipped captures are said, not hidden. Nothing happens once the account, the page or the request changed.
    func retryUploads(_ ids: Set<UUID>?) async {
        dismissRetryPrompt()
        lastError = nil
        probeMaintenance()
        let generation = accountGeneration, asked = retryRequest
        do {
            // "All" means all this account can see: the question names projects (dev-board#3091).
            if ids == nil, currentSession() != nil, stamp.accountScope == nil { await refreshAccount() }
            guard asked == retryRequest else { return }
            let plan = try await planRetry(ids ?? Set(items.map(\.id)))
            guard asked == retryRequest else { return }
            if !plan.needsConfirmation.isEmpty {
                if accountName == nil { await refreshAccount() }
                guard asked == retryRequest else { return }
                guard let name = accountName else { throw APIError(message: accountUnverified) }
                retryPrompt = makeRetryPrompt(for: plan, account: name, generation: generation, single: ids != nil)
                return
            }
            let skipped = skippedLines(plan)
            if !skipped.isEmpty { lastError = skipped.joined(separator: "\n") }
            if !plan.isEmpty {
                try await sendRetry(plan, false)
                await refresh()
            }
        } catch {
            guard asked == retryRequest else { return }
            lastError = userFacingMessage(for: error)
        }
    }

    func retryFailedUploads() { Task { await retryUploads(nil) } }

    /// 单条重试。队列页每行都有，不用为了一条失败去点「全部重试」。
    func retry(_ item: CaptureItem) {
        if let move = item.archiveMove, move.status != .done {
            probeMaintenance()
            Task {
                do {
                    try await ArchiveMoveQueue.shared.retry(item.id)
                    await refresh()
                    await ArchiveMoveQueue.shared.kick()
                } catch { lastError = userFacingMessage(for: error) }
            }
            return
        }
        // dev-board#2949: the retry also clears the cloud pause, and only sends the capture to the account it belongs to.
        Task { await retryUploads([item.id]) }
    }

    /// 临时项目. Returns false when captures stay on the phone instead: without persistent cloud
    /// storage the cloud scratch project refuses every upload, so it must not become a target.
    /// Without an answer the current choice stays.
    @discardableResult
    func selectDefaultProject() async throws -> Bool {
        let generation = accountGeneration
        let files = workspaceFiles()
        let writable = await files.persistentCloudWritable()
        guard generation == accountGeneration else { throw APIError(message: tr("error.unauthorized")) }
        guard writable == .yes else {
            if writable == .no { captureWithoutProject() }
            return false
        }
        let target = try await files.defaultProject()
        guard generation == accountGeneration else { throw APIError(message: tr("error.unauthorized")) }
        await selectProject(target)
        return true
    }

    func captureWithoutProject() {
        selectedProject = nil
        removedProjectName = nil
        resetDesktopLink()
        project = FieldProject(id: "local", name: captureProjectName(nil),
                               archivePath: tr("archive.path", ["date": AppModel.today]))
    }

    /// The saved project is the camera's destination at once, before any request. Only the server saying this account
    /// has no cloud storage takes a restored scratch project away again; the returned task is that check.
    @discardableResult
    func restoreCaptureProject(_ saved: RelayProject, cloudWritable: @escaping @MainActor () async -> CloudWritable) -> Task<Void, Never>? {
        let session = currentSession()
        guard let restored = startupProject(saved, signedIn: session != nil) else { return nil }
        selectedProject = restored
        project = FieldProject(id: restored.id, name: restored.name,
                               archivePath: tr("archive.path", ["date": AppModel.today]))
        guard restored.isScratch else { return nil }
        let generation = accountGeneration
        let selection = selectionGeneration
        return Task {
            let writable = await cloudWritable()
            guard writable == .no, generation == accountGeneration, selection == selectionGeneration,
                  currentSession() == session else { return }
            captureWithoutProject()
        }
    }

    func move(_ item: CaptureItem, to project: RelayProject) async throws {
        if item.canMoveToProject {
            try await evidence.moveToProject(item.id, project)
        } else {
            try await verifyArchiveMoveAccount()
            try await ArchiveMoveQueue.shared.begin(item.id, target: project)
        }
        await refresh()
        kickUpload()
    }

    /// Files an unassigned capture to a project; filing it again changes nothing.
    @discardableResult
    func assign(_ item: CaptureItem, to project: RelayProject) async throws -> CaptureItem {
        let carrier = try await evidence.assignToProject(item.id, project)
        keepViewed(carrier)
        await refresh()
        kickUpload()
        return carrier
    }

    /// How this account can turn cloud storage on now; nil hides the entry.
    var cloudOpening: CloudOpening? { Workdeck.cloudOpening(backupConsent, entry: postpaidEntry) }

    private func verifyArchiveMoveAccount() async throws {
        guard ArchiveMoveAccount.current == nil else { return }
        guard let sessionID = SessionStore.current else { throw APIError(message: tr("error.unauthorized")) }
        let baseURL = Backend.baseURL
        let generation = accountGeneration
        let user = try await API.shared.verifiedAccount(sessionID: sessionID, baseURL: baseURL)
        guard generation == accountGeneration, SessionStore.current == sessionID, Backend.baseURL == baseURL else {
            throw APIError(message: tr("queue.moveAccountChanged"))
        }
        WatchAccountScope.rememberVerifiedUser(user.id, session: sessionID, baseURL: baseURL)
        account = user
    }

    func copy(_ item: CaptureItem, to project: RelayProject) async throws -> CaptureItem {
        let copy = try await evidence.copyToProject(item.id, project)
        keepViewed(copy)
        await refresh()
        kickUpload()
        return copy
    }

    /// 登录页切账号区域（dev-board#837）。两个区域是两套账号体系：上一区域的项目目录是另一个
    /// 账号的桌面端推上来的，拿到新区域用等于把新拍的影像寻址到一台新账号不认识的电脑上。
    /// 所以切区域时把跟上一账号项目目录挂钩的状态全部清掉——已选项目（含持久化）、首页项目名、
    /// 中转区到期表；未归类资料不会自动匹配到新区域的项目。
    /// 已拍影像各自记着拍摄时的项目，不动（队列行为见报告，沿用现状）。
    func switchRegion(to region: AccountRegion) {
        PersonalConversationStore.clear()
        AssistantsMemo.clear()
        CalendarReminders.shared.clear()
        closeWorkspaceFiles()
        AccountRegion.current = region
        L10n.apply(region: region)
        selectedProject = nil
        removedProjectName = nil
        resetDesktopLink()
        project = FieldProject(id: "local", name: captureProjectName(nil),
                               archivePath: tr("archive.path", ["date": AppModel.today]))
        clearCaptures()
    }

    /// 用户在图集里多选删除：原图与记录一起删。
    @discardableResult
    func delete(ids: [UUID]) async -> Bool {
        let shown = Set(items.map(\.id))
        let deleted = await evidence.delete(ids: ids.filter(shown.contains))
        await refresh()
        return deleted
    }

    /// 未投递件的中转区到期时刻（键 clientMediaId 小写）。队列页做到期提醒用。
    var cloudExpiry: [String: Date] = [:]

    /// 查投递回执：停在中转区的影像被桌面端取走后改成「已抵达」。
    func checkDelivered() {
#if DEBUG
        if Shot.isOn { return }
#endif
        Task {
            await readDelivered()
            if MaintenanceState.shared.line == nil { await ArchiveMoveQueue.shared.kick() }
            await refresh()
        }
    }

    /// The expiry dates are the asking account's: dropped when somebody signed in or out meanwhile.
    private func readDelivered() async {
        guard MaintenanceState.shared.line == nil else { return }  // what is shown stays
        let generation = accountGeneration
        let expiry = await UploadQueue.shared.checkDelivered()
        if generation == accountGeneration { cloudExpiry = expiry }
    }

    func signOut() {
        // A session that ends by itself does not stop a recording; only its lock-screen card, which names the project, goes.
        AudioRecorderService.shared.endActivity()
        let organizationScope = CaptureOrganizationStore.scope()
        API.shared.logout()
        CaptureOrganizationStore.clear(scope: organizationScope)
        PersonalConversationStore.clear()
        AssistantsMemo.clear()
        CalendarReminders.shared.clear()
        FirmPortal.shared.reset()
        closeWorkspaceFiles()
        Task { _ = await UploadQueue.shared.consumeScratchRefused() }  // that answer was the signed-out account's
        selectedProject = nil
        resetDesktopLink()
        project = FieldProject(id: "local", name: captureProjectName(nil),
                               archivePath: tr("archive.path", ["date": AppModel.today]))
        account = nil
        clearCaptures()
        // **不清本地影像。** 退出登录不等于放弃已经拍到的东西——
        // 现场是不可复现的，登出就删是灾难性的默认。
    }

    /// 注销账号。删的是**云端**的账号与数据；手机本地的影像不动——理由同 signOut，
    /// 现场不可复现，替用户销毁原图不是清理是毁证。界面上写明了这一点。
    ///
    /// App Store 审核指南 5.1.1(v) 要求支持注册的 App 必须在 App 内提供这个入口。
    func deleteAccount() async throws {
        let organizationScope = CaptureOrganizationStore.scope()
        try await API.shared.deleteAccount()
        CaptureOrganizationStore.clear(scope: organizationScope)
        PersonalConversationStore.clear()
        AssistantsMemo.clear()
        CalendarReminders.shared.clear()
        FirmPortal.shared.disconnectAll()  // the deleted account's firm link and trial code leave the device too
        closeWorkspaceFiles()
        account = nil
        clearCaptures()
        selectedProject = nil
        resetDesktopLink()
    }

    // MARK: - A copy before the account is deleted (dev-board#3091)

    /// What the library shows and the phone's album or Files does not have yet. Old captures the user asked to see
    /// count too: this is saved by an explicit tap, unlike `saveToAlbumIfEnabled`.
    var uncopied: [CaptureItem] {
        items.filter { !$0.savedToAlbum && FileManager.default.fileExists(atPath: $0.localURL.path) }
    }

    /// Photos and videos go to the album; recordings need the user to pick a place (`RecordingExport`).
    /// Returns what the user can do about it: allow access to the album. What failed stays in `uncopied`.
    func copyPhotosToAlbum() async -> String? {
        let generation = accountGeneration
        var failure: String?
        for item in uncopied where item.kind != .audio {
            guard generation == accountGeneration else { return failure }
            do {
                try await albumSave(item.localURL, item.kind)
                try await evidence.markSavedToAlbum(item.id)
            } catch AlbumSaver.SaveError.denied { failure = tr("album.denied")
            } catch {}  // counted as missing
        }
        await refresh()
        return failure
    }

    /// The user stored these recordings in Files.
    func markCopied(_ ids: [UUID]) async {
        for id in ids { try? await evidence.markSavedToAlbum(id) }
        await refresh()
    }

    /// The one place that turns the phone's captures into what the signed-in account sees (dev-board#3091).
    func refresh() async {
#if DEBUG
        // 截图模式的画面全在内存里（Shot.items），本地仓库是空的——
        // 这里照常读一次就会把演示数据冲成空屏（队列页每 20 秒问一次回执，第一下就冲没了）。
        if Shot.isOn { return }
#endif
        if await UploadQueue.shared.consumeScratchRefused(), selectedProject?.isScratch == true { captureWithoutProject() }
        do {
            let all = try await evidence.loadAllAccounts()
#if DEBUG
            // These runs sign in a made-up account without a session.
            if WorkspaceUITestSeed.isOn || ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { items = all; return }
#endif
            // Read after the disk, with no suspension before the split: it is always for the account signed in now.
            let now = stamp
            (items, hiddenCaptures) = CaptureVisibility.split(all, now: now, watchBinding: watchBinding,
                                                              viewed: Prefs.viewedOldCaptures(now.accountScope))
            // Taken in this session before its account was known: write the account down before the session ends.
            guard let verified = now.accountScope, let session = now.captureSession else { return }
            let unclaimed = items.filter { $0.watchAccountBinding == nil && $0.accountScope == nil && $0.captureSession == session }
            if !unclaimed.isEmpty { try await evidence.claimAccount(Set(unclaimed.map(\.id)), accountScope: verified) }
            if all.contains(where: { $0.watchAccountBinding == session }) {
                try await evidence.claimWatchRecordings(session: session, binding: verified)
            }
        } catch {
            // 读不出来不该清空界面——宁可显示上一次的状态，也不要让用户以为照片没了
        }
    }

#if DEBUG
    /// 只给截图流程用：跳过登录与网络，直接摆出 Shot 的画面。
    private func seedForScreenshots() {
        account = Shot.account
        // 项目要和 Shot.items 里每件记的项目一致：计数与图集现在都按件内项目派生，
        // 对不上就是一屏「0 / 0 / 0」
        selectedProject = Shot.project
        project = Shot.field
        items = Shot.items
        link = Shot.link
        didRestore = true
    }
#endif

    func bootstrap() async {
#if DEBUG
        if SubscriptionUITestSeed.isOn {
            L10n.locale = "zh-Hans"
            didRestore = true
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-AWDLoginUITest") {
            didRestore = true
            return
        }
        if WorkspaceUITestSeed.isOn {
            if ProcessInfo.processInfo.arguments.contains("-AWDOrganizeUITest") { CaptureOrganizationStore.setEnabled(false) }
            if CloudConsentUITestSeed.isOn { CaptureOrganizationStore.setEnabled(CloudConsentUITestSeed.sortingOn) }
            L10n.locale = UserDefaults.standard.string(forKey: "AWDUITestLocale") ?? "en"
            account = WorkspaceUITestSeed.accountSeedOn ? WorkspaceUITestSeed.seededAccount : Shot.account
            selectedProject = nil
            filesClient = WorkspaceUITestSeed()
            AudioRecorderService.shared.onStored = { [weak self] in await self?.refresh() }
            items = []
            didRestore = true
            return
        }

        if ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") {
            L10n.locale = UserDefaults.standard.string(forKey: "AWDUITestLocale") ?? "en"
            account = Shot.account
            selectedProject = Shot.project
            project = Shot.field
            AudioRecorderService.shared.onStored = { [weak self] in await self?.refresh() }
            didRestore = true
            await refresh()
            return
        }

        // 上架截图用的假状态。**只编进 Debug**——截图本来就不需要 Release 包，
        // 而把演示数据留在发行二进制里，早晚会有人在真机上撞进这条分支。
        if Shot.isOn {
            seedForScreenshots()
            return
        }
#endif
        // Keychain 里有会话就直接进主界面。这里只做「有没有」的判断，
        // 会话是否还有效由第一次真实请求的 401 来发现——启动时多打一次
        // 网络请求会让离线开 App 卡在转圈，而离线拍照恰恰是这个 App 的主场景。
        restoreSession()
        // 旧版的 Int 键作废（命名空间已换），顺手清掉
        UserDefaults.standard.removeObject(forKey: "selectedProjectId")
        if let data = UserDefaults.standard.data(forKey: "selectedRelayProject"),
           let saved = try? JSONDecoder().decode(RelayProject.self, from: data) {
            let files = workspaceFiles()
            restoreCaptureProject(saved, cloudWritable: { await files.persistentCloudWritable() })
        }
        await UploadQueue.shared.configure() { [weak self] in await self?.refresh() }
        await ArchiveMoveQueue.shared.configure() { [weak self] in await self?.refresh() }
        AudioRecorderService.shared.onStored = { [weak self] in
            await self?.refresh()
            self?.kickUpload()
        }
        WatchPhoneBridge.shared.onImport = { [weak self] in await self?.refresh() }
        WatchPhoneBridge.shared.publishContext()
        await WatchPhoneBridge.shared.importPending()
        didRestore = true
        await AudioRecorderService.shared.recoverPending()
        try? await EvidenceStore.shared.sweepOrphans()
        await refresh()
        // 上次没传完的，启动就接着传；停在中转区的顺手查一次回执
        if isSignedIn {
            await UploadQueue.shared.kick()
            await readDelivered()
            await ArchiveMoveQueue.shared.kick()
            await refresh()
            await refreshDesktopOnline()
        }
        // 上传自愈心跳（dev-board#241）：滞留的「传输中」与失败件不能等用户来点，
        // 现场拍完手机就揣兜里了——每分钟自动续传，失败按退避重试
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await WatchPhoneBridge.shared.importPending()
                WatchPhoneBridge.shared.publishContext()
                if self.isSignedIn, MaintenanceState.shared.line != nil {  // only the one probe asks
                    await self.refreshDesktopOnline()
                } else if self.isSignedIn {
                    await self.refreshMissingAccount()
                    await UploadQueue.shared.autoKick()
                    await ArchiveMoveQueue.shared.kick()
                    await self.refreshDesktopOnline()
                }
            }
        }
    }

    // MARK: - Account details (visual upgrade spec 4, code-map 5.3)

    /// Who this session is. Tests replace it; the app asks `GET /api/auth/me`.
    @ObservationIgnored var accountFetcher: @MainActor (String, URL) async throws -> AccountUser = { session, base in
        try await API.shared.verifiedAccount(sessionID: session, baseURL: base)
    }
    /// The stored session; tests replace it.
    @ObservationIgnored var currentSession: () -> String? = { SessionStore.current }

    /// A stored session opens the app at once with an empty account (no network wait: offline capture is the main
    /// case). Only the session survives a relaunch, so the name and photo are then fetched in the background.
    @discardableResult
    func restoreSession() -> Task<Void, Never>? {
        guard currentSession() != nil, account == nil else { return nil }
        account = AccountUser(id: 0, username: "", displayName: "", avatarUrl: "", role: "USER")
        return Task { await refreshAccount() }
    }

    /// On the heartbeat: a start without network leaves the session without its account until something asks again.
    func refreshMissingAccount() async {
        if accountName == nil || (currentSession() != nil && stamp.accountScope == nil) { await refreshAccount() }
    }

    /// Fills in display name, user name and photo for the signed-in session. Never blocks the interface and never
    /// signs out: a failure keeps what is shown. A late answer for a session that has since changed is dropped.
    func refreshAccount() async {
#if DEBUG
        if Shot.isOn || WorkspaceUITestSeed.isOn || SubscriptionUITestSeed.isOn
            || ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { return }
#endif
        guard account != nil, let session = currentSession() else { return }
        let base = Backend.baseURL
        let generation = accountGeneration
        guard let user = try? await accountFetcher(session, base) else { return }
        guard account != nil, generation == accountGeneration, currentSession() == session, Backend.baseURL == base else { return }
        account = user
        if WatchAccountScope.stableBinding(session: session, baseURL: base) == nil {
            WatchAccountScope.rememberVerifiedUser(user.id, session: session, baseURL: base)
            WatchPhoneBridge.shared.publishContext()
            await refresh()  // whose captures these are is known from now on (dev-board#3091)
        }
    }

    // MARK: - Language (spec 6)

    /// Back in the foreground: follow a phone language change without a relaunch. An explicit in-app choice still
    /// wins (`L10n.apply` reads the stored preference first). UI-test seeds set their own language and keep it.
    func followPhoneLanguage() {
#if DEBUG
        if WorkspaceUITestSeed.isOn || SubscriptionUITestSeed.isOn
            || ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") { return }
#endif
        L10n.apply(region: .current)
    }

    func store(data: Data, kind: MediaKind, at: Date, location: (lat: Double, lon: Double, accuracy: Double)?, project: RelayProject?) async {
        do {
            _ = try await evidence.save(
                data: data, kind: kind, capturedAt: at,
                location: location, device: Device.facts, project: project
            )
            await refresh()
            kickUpload()
            await saveToAlbumIfEnabled()
        } catch {
            lastError = tr("error.saveFailed", ["reason": userFacingMessage(for: error)])
        }
    }

    /// 存进系统相册（开关打开时）。**与上传彼此独立**——
    /// 相册存不进去不该影响上传，反之亦然，两条链任何一条断了另一条都要继续走。
    @ObservationIgnored var albumSave: (URL, MediaKind) async throws -> Void = { try await AlbumSaver.save(url: $0, kind: $1) }
    func saveToAlbumIfEnabled() async {
        guard Prefs.saveToAlbum else { return }
        // 录音不进相册：PhotoKit 没有音频资产，混进来只会在这个循环里反复空转。
        // Only this account's own: an old capture without a recorded account may be somebody else's, even once viewed.
        let now = stamp, binding = watchBinding, generation = accountGeneration
        let pending = items.filter { !$0.savedToAlbum && $0.kind != .audio && CaptureVisibility.owns($0, now: now, watchBinding: binding) }
        for item in pending {
            guard generation == accountGeneration else { return }
            do {
                try await albumSave(item.localURL, item.kind)
                try? await evidence.markSavedToAlbum(item.id)
            } catch {
                // 不打断、不弹窗。相册失败最常见的原因是没给权限，
                // 设置页里已经把这件事说清楚了，这里再弹一次是噪音。
                albumWarning = userFacingMessage(for: error)
            }
        }
        await refresh()
    }

    var albumWarning: String?
    var lastError: String?
}
