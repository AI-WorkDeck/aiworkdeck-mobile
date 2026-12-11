import SwiftUI
import WatchConnectivity

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var confirmDelete = false
    @State private var showFirm = false
    @State private var deleting = false
    @State private var deleteError: String?
    var onClose: () -> Void

    @State private var saveToAlbum = Prefs.saveToAlbum
    @State private var organizeCaptures = CaptureOrganizationStore.enabled()
    private let organizationScope = CaptureOrganizationStore.scope()
    @State private var albumError: String?
    @State private var usage: API.MediaUsage?
    @State private var balanceState: BalanceState = .unknown
    @State private var showRecharge = false
    @State private var showSubscription = false
    @State private var showBackup = false
    /// 本端走内购（契约 capabilities.recharge = "iap"）。取这个值而不是写死 true：
    /// 契约改成别的通道时这一行会跟着变，界面不会偷偷留着一个错的入口。
    private static let canRecharge = ContractCapabilities.recharge == "iap"

    /// 还没读完时（`.unknown`）不渲染余额那一行，避免加载中闪一下无意义占位再消失
    /// （N6：未知态不渲染，不是先显示占位再消失）。失败态怎么渲染**不在这里判**，
    /// 交给 `API.balanceRowPlan`（唯一来源是 contract/schema/billing.schema.json 的 UI 映射，
    /// 与小程序 utils/money.ts 逐条对齐）——自从 iOS 有了充值入口，NOT_CONNECTED 与
    /// DISABLED / REVIEW_ACCOUNT 的呈现不再一样（dev-board#535）。
    private enum BalanceState {
        case unknown
        case ok(API.BillingBalance)
        case failed(API.BillingKind?)
    }

    /// 余额行 + 充值入口的渲染方案；`.unknown` 时两个都不渲染。
    /// 国际区计费未开通（dev-board#664）：行与入口一律不渲染，也不去拉余额。
    private var plan: API.BalanceRowPlan {
        guard AccountRegion.current.billingEnabled else {
            return API.BalanceRowPlan(showRow: false, showRecharge: false, textKey: nil)
        }
        // 包晴天律师只在包晴天 App 充值：本站充值会被服务端拒绝（bqt_recharge_via_bqt），
        // 内购是先扣钱后到账，入口必须藏掉。
        if isBqt {
            return API.BalanceRowPlan(showRow: true, showRecharge: false, textKey: nil)
        }
        switch balanceState {
        case .unknown:
            return API.BalanceRowPlan(showRow: false, showRecharge: false, textKey: nil)
        case .ok:
            return API.BalanceRowPlan(showRow: true, showRecharge: Self.canRecharge, textKey: nil)
        case .failed(let kind):
            return API.balanceRowPlan(kind: kind, canRecharge: Self.canRecharge)
        }
    }

    var body: some View {
        NavigationStack {
            if #available(iOS 27.0, *) {
                settings.toolbarMinimizationBehavior(.never, for: .navigationBar)
            } else {
                settings
            }
        }
    }

    private var settings: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // 账号：头像 + 名字，一眼知道登的是谁。
                    HStack(spacing: T.Sp.s3) {
                        AccountAvatar()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(accountName).font(T.F.heading()).foregroundStyle(T.L.fg)
                            if let username = model.account?.username, username != accountName {
                                // 手机号注册的账号 username 就是手机号：像小程序一样只露前三后四。
                                Text(maskedPhone(username)).font(T.F.nano()).foregroundStyle(T.L.fgFaint)
                            }
                        }
                    }
                    .padding(.top, T.Sp.s4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.account")

                    // 费用：余额与充值放一起，国际区不计费时整组不出现。
                    if AccountRegion.current.billingEnabled {
                        group(tr("settings.billing")) {
                            // 还没读完时整行不渲染，见 BalanceState 上的注释。
                            if let caption = balanceCaption {
                                HStack {
                                    infoRow(tr("balance.title"), caption)
                                    // 充值入口与余额行分开算：NOT_CONNECTED 时行在、入口也要在
                                    // （dev-board#535：触发 NOT_CONNECTED 的正是最该去充值把账户开出来的人）。
                                    if plan.showRecharge { rechargeButton }
                                }
                            } else if plan.showRecharge {
                                rechargeButton
                            }
                            if plan.showRecharge, case .failed(.notConnected) = balanceState {
                                Text(tr("recharge.openHint"))
                                    .font(T.F.nano())
                                    .foregroundStyle(T.L.fgFaint)
                            }
                            if case .ok(let b) = balanceState, let sub = b.subscription, sub.active {
                                infoRow(tr("subscription.available"), credits(sub.availableCents))
                                infoRow(tr("subscription.weekly"), "\(credits(sub.weeklyUsedCents)) / \(credits(sub.weeklyLimitCents))")
                                infoRow(tr("subscription.monthly"), "\(credits(sub.monthlyUsedCents)) / \(credits(sub.monthlyLimitCents))")
                            }
                            if case .ok(let b) = balanceState, let sub = b.subscription,
                               sub.sandbox == true, let test = sub.sandboxSubscription {
                                infoRow(tr("subscription.sandbox.title"), tr(test.active ? "subscription.sandbox.active" : "subscription.sandbox.inactive"))
                                if let date = test.expiryDate {
                                    infoRow(tr("subscription.sandbox.expires"), date.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                            if isBqt {
                                Text(tr("bqt.rechargeInBqt"))
                                    .font(T.F.small())
                                    .foregroundStyle(T.L.fgMuted)
                                    .accessibilityIdentifier("settings.bqtHint")
                            } else {
                                navRow(tr("subscription.store.title"), value: subscriptionStatus) { showSubscription = true }
                                    .accessibilityIdentifier("settings.subscription")
                                PostpaidSection(canRepay: true, repay: { showRecharge = true })
                            }
                        }
                    }

                    // 云端：用量与备份，都是「我的东西在云上占多少、有没有备份」。
                    group(tr("settings.cloud")) {
                        infoRow(tr("settings.relay"), usageCaption)
                        if let caption = persistentCaption { infoRow(tr("settings.persistent"), caption) }
                        if let error = model.backupError { Text(error).font(T.F.small()).foregroundStyle(T.S.failed) }
                        navRow(tr("backup.title"), value: model.backupConsent.map { tr($0.enabled ? "backup.enabled" : "backup.disabled") }) {
                            showBackup = true
                        }
                        .accessibilityIdentifier("settings.backup")
                        // 不计费区域也照旧渲染后付费段（它自己决定显示什么），只是不给还款入口。
                        if !AccountRegion.current.billingEnabled {
                            PostpaidSection(canRepay: false, repay: {})
                        }
                    }

                    // Firm review: a lawyer joins the firm's portal here; the Reviews tab appears once approved.
                    group(tr("firm.settings.title")) {
                        navRow(tr("firm.settings.title"), value: firmStatus) { showFirm = true }
                            .accessibilityIdentifier("settings.firm")
                    }

                    group(tr("settings.media")) {
                        Toggle(isOn: $organizeCaptures) {
                            VStack(alignment: .leading, spacing: T.Sp.s1) {
                                Text(tr("organize.title")).font(T.F.body())
                                Text(tr("organize.hint")).font(T.F.nano()).foregroundStyle(T.L.fgFaint)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(T.L.accent)
                        .accessibilityIdentifier("settings.organizeCaptures")
                        .onChange(of: organizeCaptures) { _, value in
                            guard organizationScope == CaptureOrganizationStore.scope() else { organizeCaptures = false; return }
                            CaptureOrganizationStore.setEnabled(value, scope: organizationScope)
                        }

                        Toggle(isOn: $saveToAlbum) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tr("settings.saveToAlbum"))
                                    .font(T.F.body())
                                    .foregroundStyle(T.L.fg)
                                // 把权衡摆在这儿，让每次选择都是知情的。
                                // 这不是吓唬人——尽调影像进相册，手机丢了或被查时
                                // 它就躺在那儿。
                                Text(tr("settings.saveToAlbum.hint"))
                                    .font(T.F.nano())
                                    .foregroundStyle(T.L.fgFaint)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(T.L.accent)
                        .onChange(of: saveToAlbum) { _, v in
                            Prefs.saveToAlbum = v
                            if v { Task { await requestAlbumPermission() } }
                        }

                        if let albumError {
                            Text(albumError)
                                .font(T.F.nano())
                                .foregroundStyle(T.S.failed)
                                .padding(.top, T.Sp.s2)
                        }

                        // 本地原图不是开关，是一条说明：放成脚注，不和开关长得一样。
                        (Text(tr("settings.originals")).bold() + Text(" · " + tr("settings.originals.hint")))
                            .font(T.F.nano())
                            .foregroundStyle(T.L.fgFaint)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 没配对手表的人用不到这一组。
                    if WCSession.isSupported(), WCSession.default.isPaired {
                        group(tr("watch.title")) {
                            Text(tr("watch.phoneHint"))
                                .font(T.F.small()).foregroundStyle(T.L.fgMuted)
                            if let error = WatchPhoneBridge.shared.lastError {
                                Text(error).font(T.F.small()).foregroundStyle(T.S.failed)
                            }
                            Button(tr("watch.retry")) {
                                WatchPhoneBridge.shared.publishContext()
                                Task { await WatchPhoneBridge.shared.importPending() }
                            }
                            .frame(minHeight: T.touchMin)
                        }
                    }

                    group(tr("settings.general")) {
                        HStack {
                            Text(tr("settings.language")).font(T.F.small()).foregroundStyle(T.L.fg)
                            Spacer()
                            // 系统菜单式 Picker 不认字号，标签会比别的行大一号：包一层 Menu 自己画标签
                            Menu {
                                Picker(tr("settings.language"), selection: Binding(
                                    get: { L10n.preference },
                                    set: { L10n.selectLanguage($0) }
                                )) {
                                    Text(tr("settings.languageFollowSystem")).tag(L10n.systemPreference)
                                    ForEach(L10n.supportedLocales) { loc in
                                        Text(loc.nativeName).tag(loc.code)
                                    }
                                }
                            } label: {
                                HStack(spacing: T.Sp.s1) {
                                    Text(languageName).font(T.F.small()).foregroundStyle(T.L.fgMuted)
                                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(T.L.fgFaint)
                                }
                                .frame(minHeight: T.touchMin)
                            }
                            .accessibilityIdentifier("settings.language")
                        }
                        // 区域登录后固定，这里只读；换区要退出登录后在登录页重选。
                        infoRow(tr("settings.region"), tr(AccountRegion.current.labelKey))
                    }

                    group(tr("settings.about")) {
                        infoRow(tr("settings.version"), Device.facts.appVersion).accessibilityIdentifier("settings.about")
                        HStack {
                            Text(tr("settings.help")).font(T.F.small()).foregroundStyle(T.L.fg)
                            Spacer()
                            Link("hi@aiworkdeck.com", destination: URL(string: "mailto:hi@aiworkdeck.com")!)
                                .font(T.F.small())
                                .foregroundStyle(T.L.accent)
                        }
                        .frame(minHeight: T.touchMin)
                        infoRow(tr("settings.server"), Backend.baseURL.host ?? "—")
                        navRow(tr("privacy.policy")) { openURL(AccountRegion.current.privacyURL) }
                            .accessibilityIdentifier("settings.privacy")
                        navRow(tr("login.terms")) { openURL(AccountRegion.current.termsURL) }
                            .accessibilityIdentifier("settings.terms")
                    }

                    Button(tr("common.signOut")) { model.signOut(); onClose() }
                        .font(T.F.small())
                        .foregroundStyle(T.S.failed)
                        .frame(minHeight: T.touchMin, alignment: .leading)
                        .padding(.top, T.Sp.s4)

                    // 审核指南 5.1.1(v)：支持注册就必须在 App 内能删账号。
                    // 放在退出登录下面、字号更小，是因为它比退出重得多，
                    // 不该跟退出长得一样容易误点。
                    Button(tr("settings.deleteAccount")) { confirmDelete = true }
                        .font(T.F.micro())
                        .foregroundStyle(T.L.fgMuted)
                        .frame(minHeight: T.touchMin, alignment: .leading)
                }
                .padding(.horizontal, T.Sp.gutter)
                .padding(.bottom, T.Sp.s16)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(T.L.bg)
            .navigationBarBackButtonHidden()
            // 进页面拉一次用量。失败静默——占位「—」比一条报错更符合这行信息的分量
            .task {
#if DEBUG
                // 截图模式不打网络请求：等超时只会截到一行「—」
                if Shot.isOn || WorkspaceUITestSeed.isOn {
                    usage = API.MediaUsage(usedBytes: Shot.usage.used, quotaBytes: Shot.usage.quota)
                    return
                }
#endif
                usage = try? await API.shared.mediaUsage()
            }
            // 读余额永不建号（C1）：这是一次纯读，未关联时服务端也不会替用户建号。
            // 按 kind 分支，不匹配 message 措辞（C2）；网络错误或解码失败一并落到
            // .unavailable。NOT_CONNECTED / DISABLED / REVIEW_ACCOUNT 归并成 .hidden——
            // 三者都不会自己恢复，整行不渲染（N2）；映射表见 API.decodeBillingBalance。
            .task { await loadBalance() }
            .navigationTitle(tr("home.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(tr("common.close"), action: onClose).accessibilityIdentifier("settings.close")
                }
            }
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await loadBalance() } }) { SubscriptionView() }
            .sheet(isPresented: $showBackup) { BackupConsentView().environment(model) }
            .sheet(isPresented: $showFirm) { FirmJoinView() }
            // 充值回来重拉一次余额：刚充的钱要在这一行上看得见，否则用户不知道到没到账
            .sheet(isPresented: $showRecharge, onDismiss: { Task { await loadBalance() } }) {
                RechargeView(onClose: { showRecharge = false })
            }
            // 不可逆，所以用 alert 而不是直接执行；文案要把「删什么、不删什么」
            // 都说全——只写「无法恢复」等于没说清代价。
            .alert(tr("settings.deleteAccount.title"), isPresented: $confirmDelete) {
                Button(tr("common.cancel"), role: .cancel) {}
                Button(tr("settings.deleteAccount.action"), role: .destructive) { Task { await runDelete() } }
            } message: {
                Text(tr("settings.deleteAccount.confirm") + "\n\n" + tr("subscription.store.deleteWarning"))
            }
            .alert(tr("settings.deleteAccount.failed"), isPresented: Binding(
                get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button(tr("common.ok"), role: .cancel) { deleteError = nil }
            } message: {
                Text(deleteError ?? "")
            }
            .overlay {
                if deleting {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        ProgressView(tr("settings.deleteAccount.deleting"))
                    }
                }
            }
    }


    /// 读余额永不建号（C1）：这是一次纯读，未关联时服务端也不会替用户建号。
    /// 按 kind 分支，不匹配 message 措辞（C2）；网络错误或解码失败一并落到 `.failed(nil)`，
    /// 怎么渲染见 `plan`。
    private func loadBalance() async {
#if DEBUG
        // 截图模式不打网络请求。余额行留在 .unknown（整行不渲染）——
        // 上架截图上摆一个编出来的余额，等于对着审核和用户报一个假数。
        if Shot.isOn || WorkspaceUITestSeed.isOn { return }
#endif
        guard AccountRegion.current.billingEnabled else { return }
        if let result = try? await API.shared.billingBalance() {
            switch result {
            case .ok(let b): balanceState = .ok(b)
            case .failed(let kind): balanceState = .failed(kind)
            }
        } else {
            balanceState = .failed(nil)
        }
    }

    /// 注销成功后直接关掉设置页——账号没了，停在这一页没有意义，
    /// RootView 会因为 account 变 nil 自己回到登录页。
    private func runDelete() async {
        deleting = true
        do {
            try await model.deleteAccount()
            deleting = false
            onClose()
        } catch {
            deleting = false
            deleteError = userFacingMessage(for: error)
        }
    }

    @ViewBuilder
    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: T.Sp.s3) {
            Eyebrow(text: title)
                .padding(.top, T.Sp.s5)
                .padding(.bottom, T.Sp.s1)
            content()
            Hairline().padding(.top, T.Sp.s2)
        }
    }

    /// 一行一项：名称在左，值在右，行高统一。
    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
            Text(k).font(T.F.small()).foregroundStyle(T.L.fg)
            Spacer(minLength: T.Sp.s3)
            Text(v)
                .font(T.F.small())
                .foregroundStyle(T.L.fgMuted)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
    }

    /// 可点的一行：名称、可选状态、右箭头。
    private var firmStatus: String? {
        let portal = FirmPortal.shared
        switch portal.access {
        case .approved: return portal.approved.map(\.firmName).joined(separator: ", ")
        case .pending, .checking: return portal.links.first.map { tr("firm.status.pending", ["firm": $0.firmName]) }
        default: return nil
        }
    }

    private func navRow(_ title: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: T.Sp.s3) {
                Text(title).font(T.F.small()).foregroundStyle(T.L.fg)
                Spacer(minLength: T.Sp.s3)
                if let value { Text(value).font(T.F.small()).foregroundStyle(T.L.fgMuted) }
                Image(systemName: "chevron.forward").font(.system(size: 12, weight: .semibold)).foregroundStyle(T.L.fgFaint)
            }
            .frame(minHeight: T.touchMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rechargeButton: some View {
        Button(tr("recharge.entry")) { showRecharge = true }
            .font(T.F.small())
            .foregroundStyle(T.L.accent)
            .frame(minHeight: T.touchMin)
    }

    /// 余额没读到时不猜，留空。
    private var subscriptionStatus: String? {
        guard case .ok(let b) = balanceState else { return nil }
        return tr(b.subscription?.active == true ? "subscription.status.active" : "subscription.status.none")
    }

    private var languageName: String {
        L10n.supportedLocales.first { $0.code == L10n.preference }?.nativeName ?? tr("settings.languageFollowSystem")
    }

    private var isBqt: Bool {
        if case .ok(let b) = balanceState { return b.billingLine == "bqt" }
        return false
    }

    private var accountName: String {
        guard let a = model.account else { return "—" }
        // 手机号注册的账号可能两个都空：名字位不能空着，至少告诉用户「已登录」
        let name = [a.displayName, a.username].map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return name ?? tr("settings.signedIn")
    }

    /// 「已用 / 配额」。满了之后上传会被拒并提示去桌面端收件，这行让用户提前有数。
    private func credits(_ cents: Int64) -> String {
        tr("subscription.credits", ["amount": String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(cents) / 100)])
    }

    private var persistentCaption: String? {
        guard let used = usage?.persistentUsedBytes else { return nil }
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowsNonnumericFormatting = false
        let usedText = f.string(fromByteCount: used)
        guard usage?.persistentQuotaAvailable != false, let quota = usage?.persistentQuotaBytes else {
            return tr("settings.quotaUnavailable", ["used": usedText])
        }
        return "\(usedText) / \(f.string(fromByteCount: quota))"
    }

    private var usageCaption: String {
        guard let usage else { return "—" }
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowsNonnumericFormatting = false
        return "\(f.string(fromByteCount: usage.usedBytes)) / \(f.string(fromByteCount: usage.quotaBytes))"
    }

    /// 统一账户余额展示。`nil` 表示这一行整个不渲染——`.unknown` 还没读完（N6：未知态不渲染，
    /// 不是先显示占位再消失），失败态按 `plan` 走（DISABLED / REVIEW_ACCOUNT 整行不渲染，
    /// 不给对这些终态无效的补救指引）。
    private var balanceCaption: String? {
        if case .ok(let balance) = balanceState {
            return tr("balance.amount", ["amount": Self.formatAmount(cents: balance.balanceCents, currency: balance.currency)])
        }
        let p = plan
        guard p.showRow, let key = p.textKey else { return nil }
        return tr(key)
    }

    /// 金额展示口径唯一来源：contract/schema/billing.schema.json 的展示口径说明段，
    /// fixtures/billing.json 的 balance.display 是期望输出，与 ContractFixturesTests 对拍。
    /// **不用 `NumberFormatter`**：它默认带千分位、小数点字符跟设备 locale 走——德语设备上
    /// 123456 分会被格式化成「¥1.234,56」，与安卓/小程序的「¥1234.56」对不上
    /// （dev-board#425 二轮复审 N7）。整数除法/取余手动拼字符串，不经过任何 locale。
    /// 去掉 `private` 是为了让测试能直接调这个函数验证展示口径，不是为了给外部调用方开放。
    static func formatAmount(cents: Int64, currency: String) -> String {
        let symbol = currency == "USD" ? "$" : "¥"
        let sign = cents < 0 ? "-" : ""
        let absCents = cents.magnitude
        let whole = absCents / 100
        let frac = absCents % 100
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(symbol)\(sign)\(whole).\(fracStr)"
    }

    private func requestAlbumPermission() async {
        if await AlbumSaver.ensureAuthorized() {
            albumError = nil
        } else {
            albumError = tr("settings.album.denied")
        }
    }
}
