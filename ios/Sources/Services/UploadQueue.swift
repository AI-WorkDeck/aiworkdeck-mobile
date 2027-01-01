import Foundation

/// 上传队列。
///
/// **串行，一次一条。** 现场是弱网，并发上传会让每一条都变慢、且失败面变大；
/// 一条一条走，失败只影响一条，进度也说得清。
///
/// 状态推进全部经过 EvidenceStore 落盘——进程被杀、App 被切走再回来，
/// 队列能从磁盘恢复，不依赖内存里的任何东西。
actor UploadQueue {
    static let shared = UploadQueue()

    typealias Send = @Sendable (CaptureItem, RelayProject, String, Int) async throws -> Void
    private let store: EvidenceStore
    private let send: Send
    /// The sentence while the server is in maintenance: nothing is sent, and captures wait for the end of it.
    private let maintenance: @Sendable () -> String?
    private let now: @Sendable () -> Date
    /// When a capture still being organized may be sent again; in memory, so a reopened app asks at once.
    private var organizingNextAt: [UUID: Date] = [:]
    /// Tests pass their own store and sender.
    init(store: EvidenceStore = .shared, send: @escaping Send = { item, project, name, generation in
        try await API.shared.upload(item: item, project: project, fileName: name, cloudGeneration: generation) { _ in }
    }, maintenance: @escaping @Sendable () -> String? = { Maintenance.shared.line(Backend.baseURL) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.send = send
        self.maintenance = maintenance
        self.now = now
    }

    private var running = false

    /// 进度回调，UI 层订阅。
    private var onChange: (@Sendable () async -> Void)?

    func configure(onChange: (@Sendable () async -> Void)?) {
        self.onChange = onChange
    }

    private var scratchWritableCheck: @Sendable () async -> CloudWritable = { await API.shared.persistentCloudWritable() }
    func configure(scratchWritable: @escaping @Sendable () async -> CloudWritable) { scratchWritableCheck = scratchWritable }

    private var scratchRefused = false
    /// True once after the server said this account has no cloud storage, so the camera stops using the scratch project.
    func consumeScratchRefused() -> Bool {
        defer { scratchRefused = false }
        return scratchRefused
    }

    /// Who the queue sends for (dev-board#2949). Only captures recorded for this account are sent; a capture of
    /// another account waits for that account. Nil from the provider = nothing is sent this round.
    private var accountProvider: @Sendable () async -> UploadAccount? = { await UploadAccounts.current() }
    func configure(account: @escaping @Sendable () async -> UploadAccount?) { accountProvider = account }

    private var statusReader: @Sendable ([String]) async throws -> [API.MediaStatus] = { try await API.shared.mediaStatus(clientMediaIds: $0) }
    func configure(mediaStatus: @escaping @Sendable ([String]) async throws -> [API.MediaStatus]) { statusReader = mediaStatus }

    /// Captures without a recorded account that the server was already asked about for this account, once per run.
    private var askedUnrecorded: [String: Set<UUID>] = [:]

    /// 失败后自动重试的退避：首败 60 秒，逐次翻倍，封顶 15 分钟；一旦传成即复位。
    private var autoRetryBackoff: TimeInterval = 60
    private var lastFailedRoundAt: Date?

    /// 启动一轮。已经在跑就直接返回，不排队叠加。
    func kick() async {
        guard !running else { return }
        running = true
        defer { running = false }

        // 滞留的「传输中」= 上一次进程死在上传半路（catch 没机会跑）。队列是串行 actor，
        // 走到这里时没有任何在途上传，所以此刻所有 moving 都是尸体——复位回 waiting
        // 重传，幂等键（clientMediaId）保证服务端不产生重复件。dev-board#241。
        let stale = (try? await store.loadAllAccounts())?
            .filter { !$0.moveBlocksMutation && $0.state == .uploading } ?? []
        for s in stale {
            try? await store.updateState(s.id, to: s.state.recovered(), progress: 0)
        }
        if !stale.isEmpty { await onChange?() }
        guard maintenance() == nil else { return }

        // 临时项目 is cloud-only: without persistent cloud storage the server refuses it, so those
        // captures go back to the phone instead of failing. Asked once per round, only when needed, and only for
        // the verified account's own captures: the answer is that account's (dev-board#2949).
        guard let roundAccount = await accountProvider() else { return }
        let watchBinding = WatchAccountScope.current
        let pending = (try? await store.loadAllAccounts()) ?? []
        let scratchWritable = pending.contains { $0.project?.isScratch == true && ($0.state == .waiting || $0.state == .failed)
            && Self.sendable($0, for: roundAccount, watchBinding: watchBinding) }
            ? await scratchWritableCheck() : .yes

        while true {
            // Generation first, then the account: a sign-in in between makes the upload stop at CloudEpoch.
            let cloudGeneration = await CloudEpoch.shared.revision()
            // Another account mid-round: the scratch answer was not its own; the next round asks again.
            guard let account = await accountProvider(), account == roundAccount else { break }
            if scratchWritable == .no { scratchRefused = true }
            // Unassigned captures stay local until the user explicitly moves them.
            let time = now(), later = Set(organizingNextAt.filter { $0.value > time }.keys)
            guard let item = try? await store.claimNextUpload(scratchWritable: scratchWritable, account: account, skipping: later, now: time),
                  let target = item.project else { break }
            do {
                await onChange?()

                try await send(item, target, Self.fileName(for: item), cloudGeneration)

                // 进了中转区 ≠ 到了电脑：真正的 arrived 由 checkDelivered 按回执改
                try await store.updateState(item.id, to: .uploaded, progress: 1)
                autoRetryBackoff = 60
                await onChange?()
            } catch is MaintenanceError {   // not a failure: not counted, no backoff
                try? await store.updateState(item.id, to: .waiting, progress: 0)
                await onChange?()
                break
            } catch is CaptureOrganizingError { // not a failure and not counted; it says nothing about the others, so they go on
                let time = now()
                guard let since = try? await store.recordOrganizing(item.id, at: time) else { break }
                organizingNextAt[item.id] = time.addingTimeInterval(Organizing.delay(since: since, at: time))
                await onChange?()
            } catch {
                // 失败退回 failed 而不是 waiting：否则会立刻被下一轮捞起来无限重试，
                // 把弱网下本来能成的那几条也挤掉。重试由用户或下次启动触发。
                // 原因照实落盘——队列页要显示「为什么失败」，光一个红点用户没法自救。
                let reason = userFacingMessage(for: error)
                if (error as? APIError)?.status == 502 { // counted on disk, up to a limit (dev-board#3198)
                    try? await store.recordGatewayFailure(item.id, error: reason)
                } else {
                    try? await store.updateState(item.id, to: .failed, progress: 0, error: reason)
                }
                lastFailedRoundAt = Date()
                autoRetryBackoff = min(autoRetryBackoff * 2, 15 * 60)
                await onChange?()
                break
            }
        }
        // The captures handed back to the phone show it now.
        if scratchWritable == .no { await onChange?() }
    }

    /// 周期性自愈（AppModel 每分钟叫一次，回前台立刻叫）：滞留/待传直接续跑，
    /// 失败按退避自动重排——现场没人会盯着队列页点重试。dev-board#241。
    func autoKick() async {
        guard !running, maintenance() == nil, let account = await accountProvider() else { return }
        let time = now()
        let due = organizingNextAt.filter { $0.value <= time }.keys
        for id in due { organizingNextAt[id] = nil }
        if !due.isEmpty { await onChange?() } // sent again now, or past its time and shown as such
        let items = ((try? await store.loadAllAccounts()) ?? []).filter { !$0.restsOnPhone && Self.sendable($0, for: account) }
        let hasFailed = items.contains { $0.state == .failed }
        let hasWork = items.contains { ($0.state == .waiting && organizingNextAt[$0.id] == nil && !Organizing.isHeld($0.organizingSince, at: time)) || $0.state == .uploading }
        if hasFailed {
            let waited = lastFailedRoundAt.map { Date().timeIntervalSince($0) } ?? .infinity
            if waited >= autoRetryBackoff {
                for f in items where f.state == .failed && !f.moveBlocksMutation && !f.cloudResumeRequired && !f.gatewayExhausted {
                    try? await store.updateState(f.id, to: .waiting, progress: 0)
                }
                await onChange?()
                await kick()
                return
            }
        }
        if hasWork { await kick() }
    }

    /// 对停在中转区的影像查投递回执，桌面端确认落盘的改成 arrived。
    /// 查询失败静默返回——回执只是状态汇报，不该产生任何打扰。
    /// 返回未投递件的中转区到期时刻（键 clientMediaId 小写），队列页拿去做到期提醒。
    ///
    /// Only asks about the current account's own captures, plus those with no recorded account (dev-board#3091): the
    /// server answers for the signed-in account's own receipts only, so a receipt proves the capture is this account's.
    /// An answer that arrives after the account changed is dropped.
    @discardableResult
    func checkDelivered() async -> [String: Date] {
        guard let account = await accountProvider() else { return [:] }
        let sent = ((try? await store.loadAllAccounts()) ?? [])
            .filter { !$0.moveBlocksMutation && ($0.state == .uploaded || $0.state == .arrived) }
        let watchBinding = WatchAccountScope.current
        let mine = sent.filter { $0.state == .uploaded && Self.sendable($0, for: account, watchBinding: watchBinding) }
        let asked = askedUnrecorded[account.binding] ?? []
        let unrecorded = sent.filter {
            $0.watchAccountBinding == nil && $0.accountScope == nil && $0.captureSession != account.session && !asked.contains($0.id)
        }
        let all = mine + unrecorded
        var changed = false
        var expiry: [String: Date] = [:]
        for start in stride(from: 0, to: all.count, by: 50) {
            let batch = Array(all[start..<min(start + 50, all.count)])
            let ids = batch.map { $0.effectiveClientMediaId.uuidString.lowercased() }
            guard let status = try? await statusReader(ids) else { continue }
            guard await accountProvider() == account else { return [:] }
            let byID = Dictionary(status.map { ($0.clientMediaId.lowercased(), $0) },
                                  uniquingKeysWith: { _, last in last })
            let old = batch.filter { $0.watchAccountBinding == nil && $0.accountScope == nil }
            let proven = Set(old.filter { byID[$0.effectiveClientMediaId.uuidString.lowercased()] != nil }.map(\.id))
            if !proven.isEmpty, let owned = try? await store.claimAccount(proven, accountScope: account.binding), !owned.isEmpty { changed = true }
            askedUnrecorded[account.binding, default: []].formUnion(old.map(\.id))
            for item in batch {
                let key = item.effectiveClientMediaId.uuidString.lowercased()
                guard let st = byID[key] else { continue }
                // 合并规则走契约迁移表（status_delivered / status_pending），这里不再手写 .arrived。
                let merged = item.state.applyingStatus(delivered: st.delivered,
                                                       waitingSeconds: st.waitingSeconds,
                                                       expiresAt: st.expiresAt)
                if merged.state != item.state {
                    try? await store.updateState(item.id, to: merged.state, progress: 1)
                    changed = true
                }
                // CaptureItem 与 EvidenceStore 都没有 waitingSeconds / expiresAt 字段，等待信息不落盘；
                // 未投递件按 applyingStatus 回填的 expiresAt 解析成到期时刻，返给队列页做提醒。
                if let s = merged.expiresAt, let d = Self.parseExpiry(s) { expiry[key] = d }
            }
        }
        if changed { await onChange?() }
        return expiry
    }

    /// expiresAt 是服务端给的 ISO 本地时间字符串（无时区、可能带小数秒）。
    /// 提醒是「天」级颗粒度，按本机时区解析足够。
    private static func parseExpiry(_ s: String) -> Date? {
        let trimmed = s.split(separator: ".").first.map(String.init) ?? s
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: trimmed)
    }

    /// 把失败的重新排回待传。用户手动点「重试」时调用。
    func pauseCloudUploads() async throws {
        for item in try await store.loadAllAccounts() where item.filedTo == nil && [.waiting, .uploading, .failed].contains(item.state) {
            try await store.updateState(item.id, to: .failed, cloudResumeRequired: true)
        }
        await onChange?()
    }

    /// What retrying `ids` (nil: every failed capture) would send. Throws when the signed-in account cannot be
    /// verified: nothing is retried for an account nobody confirmed.
    func retryPlan(_ ids: Set<UUID>?) async throws -> RetryPlan {
        guard let account = await accountProvider() else {
            if let line = maintenance() { throw MaintenanceError(message: line) }
            throw APIError(message: tr("queue.accountUnverified"))
        }
        return try await store.retryPlan(ids, account: account, now: now())
    }

    /// Puts a plan back in the queue, clearing the cloud pause of what it retries; `confirmed` = the user confirmed
    /// sending the unconfirmed captures to the plan's account. Refuses when the account changed since the plan.
    func retry(_ plan: RetryPlan, confirmed: Bool) async throws {
        guard let account = await accountProvider(), account == plan.account else {
            throw APIError(message: tr("queue.retryAccountChanged"))
        }
        try await store.retry(plan, confirmed: confirmed)
        for id in plan.ready + (confirmed ? plan.needsConfirmation : []) { organizingNextAt[id] = nil }
        await onChange?()
        await kick()
    }

    /// Captures the queue may send for `account`: its own, ones of this same session still waiting for the account
    /// to be verified, and watch recordings / remote moves bound to this account's `watchAccountBinding`.
    nonisolated static func sendable(_ item: CaptureItem, for account: UploadAccount,
                                     watchBinding: String? = WatchAccountScope.current) -> Bool {
        item.belongs(to: account, watchBinding: watchBinding)
    }

    /// 文件名带上采集时刻，桌面端按名字排序即是时间序。
    /// 不用原始 UUID 当名字——律师在文件夹里看到一串十六进制没有任何意义。
    nonisolated static func fileName(for item: CaptureItem) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: item.capturedAt)
        let (prefix, ext) = switch item.kind {
        case .photo: (tr("file.prefix.media"), "jpg")
        case .video: (tr("file.prefix.media"), "mov")
        case .audio: (tr("file.prefix.audio"), "m4a")
        }
        let short = item.id.uuidString.prefix(4)
        return "\(prefix)-\(stamp)-\(short).\(ext)"
    }
}
