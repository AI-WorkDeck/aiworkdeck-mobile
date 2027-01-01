import SwiftUI
import WatchConnectivity

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var confirmDelete = false
    @State private var recordingFirst = false
    @State private var copying = false
    /// After a copy was made or tried: ask again before deleting, with what is still missing.
    @State private var askAfterCopy = false
    @State private var copyFailure: String?
    @State private var recordingExport: RecordingExport?
    /// The same export, kept until its sheet has closed.
    @State private var exported: RecordingExport?
    @State private var storedRecordings: [URL] = []
    @State private var showFirm = false
    @State private var showDiagnostics = false
    @State private var deleting = false
    @State private var deleteError: String?
    var onClose: () -> Void

    @State private var saveToAlbum = Prefs.saveToAlbum
    @State private var organizeCaptures = CaptureOrganizationStore.enabled()
    private let organizationScope = CaptureOrganizationStore.scope()
    @State private var cloudConsent: API.CloudConsent?
    @State private var cloudQuestion: CloudConsentQuestion?
    @State private var cloudConsentFailed = false
    @State private var albumError: String?
    @State private var usage: API.MediaUsage?
    @State private var balanceState: BalanceState = .unknown
    @State private var showRecharge = false
    @State private var showSubscription = false
    @State private var showBackup = false
    /// 本端走内购（契约 capabilities.recharge = "iap"）。取这个值而不是写死 true：
    /// 契约改成别的通道时这一行会跟着变，界面不会偷偷留着一个错的入口。
    private static let canRecharge = ContractCapabilities.recharge == "iap" && ContractBrand.sellsTopUp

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

    @State private var organizeAfterConsent = false
    /// The latest use of the switch: an older request that comes back late must not undo it.
    @State private var organizeRequest = 0

    private func storeOrganize(_ on: Bool) {
        guard organizationScope == CaptureOrganizationStore.scope() else { organizeCaptures = false; return }
        CaptureOrganizationStore.setEnabled(on, scope: organizationScope)
        organizeCaptures = on
    }

    /// Switching on needs the separate consent first (dev-board#2650); the switch stays off until it is given.
    private func setOrganize(_ on: Bool) {
        organizeRequest += 1
        let request = organizeRequest
        guard on else { storeOrganize(false); return }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-AWDOrganizeUITest") { storeOrganize(true); return }
#endif
        organizeCaptures = true
        Task {
            do {
                let consent = try await API.shared.cloudConsent()
                guard request == organizeRequest else { return }
                if consent.state == .ok { storeOrganize(true); return }
                organizeCaptures = false
                organizeAfterConsent = true
                cloudQuestion = consent.state == .blocked ? .afterNo : .first
            } catch {
                guard request == organizeRequest else { return }
                organizeCaptures = false; cloudConsentFailed = true
            }
        }
    }

    private func loadCloudConsent() async {
#if DEBUG
        if Shot.isOn || (WorkspaceUITestSeed.isOn && !CloudConsentUITestSeed.isOn) { return }
#endif
        guard let consent = try? await API.shared.cloudConsent(), organizationScope == CaptureOrganizationStore.scope() else { return }
        cloudConsent = consent
        // Said no on the computer or in Word: the switch here goes off too.
        if consent.state == .blocked { storeOrganize(false) }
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
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    header
                    if let down = MaintenanceState.shared.line {
                        StatusLine(text: down, retry: { model.probeMaintenance() }, retryID: "settings.maintenance.retry")
                            .accessibilityIdentifier("settings.maintenance")
                            .padding(.horizontal, T.Sp.s4)
                    }

                    // 费用：余额与充值放一起，国际区不计费时整组不出现。
                    if AccountRegion.current.billingEnabled {
                        balanceCard
                        GroupedSection {
                            if AccountRegion.current.sellsPlan, case .ok(let b) = balanceState, let sub = b.subscription,
                               sub.sandbox == true, let test = sub.sandboxSubscription {
                                ValueRow(title: tr("subscription.sandbox.title"), value: tr(test.active ? "subscription.sandbox.active" : "subscription.sandbox.inactive"))
                                if let date = test.expiryDate {
                                    ValueRow(title: tr("subscription.sandbox.expires"), value: date.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                            if isBqt {
                                // App Store 3.1.1: no other place to pay is named on iPhone.
                                Text(tr("bqt.accountManaged"))
                                    .font(T.F.body())
                                    .foregroundStyle(T.LD.fgMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, T.Sp.s4)
                                    .padding(.vertical, T.Sp.s3)
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                    .rowSeparator()
                                    .accessibilityIdentifier("settings.bqtHint")
                            } else {
                                if AccountRegion.current.sellsPlan {
                                    NavRow(title: tr("subscription.store.title"), value: subscriptionStatus) { showSubscription = true }
                                        .accessibilityIdentifier("settings.subscription")
                                }
                                if AccountRegion.current.showsPostpaid {
                                    PostpaidSection(canRepay: true, repay: { showRecharge = true })
                                }
                            }
                        }
                    }

                    // 云端：用量与备份，都是「我的东西在云上占多少、有没有备份」。
                    VStack(alignment: .leading, spacing: T.Sp.s2) {
                        GroupedSection(label: tr("settings.cloud")) {
                            UsageBar(label: tr("settings.relay"), caption: usageCaption, fraction: usage.flatMap { Self.fraction($0.usedBytes, $0.quotaBytes) })
                            if let caption = persistentCaption {
                                UsageBar(label: tr("settings.persistent"), caption: caption, fraction: persistentFraction)
                            }
                            NavRow(title: tr("backup.title"), value: model.backupConsent.map { tr($0.enabled ? "backup.enabled" : "backup.disabled") }) {
                                showBackup = true
                            }
                            .accessibilityIdentifier("settings.backup")
                            // 品牌什么都不卖时不出现。不计费区域也照旧渲染后付费段（它自己决定显示什么），只是不给还款入口。
                            if !AccountRegion.current.billingEnabled && AccountRegion.current.showsPostpaid {
                                PostpaidSection(canRepay: false, repay: {})
                            }
                        }
                        if let error = model.backupError, !Maintenance.shared.isLine(error) { StatusLine(text: error, isError: true).padding(.horizontal, T.Sp.s4) }
                    }

                    // Firm review: a lawyer joins the firm's portal here; the Reviews tab appears once approved.
                    if !ContractBrand.firmPortals.isEmpty {
                        GroupedSection(label: tr("firm.tab")) {
                            NavRow(title: tr("firm.settings.title"), value: firmStatus) { showFirm = true }
                                .accessibilityIdentifier("settings.firm")
                        }
                    }

                    // 本地原图不是开关，是一条说明：放成这一组的脚注，不和开关长得一样。
                    VStack(alignment: .leading, spacing: T.Sp.s2) {
                        GroupedSection(label: tr("settings.media"), footnote: tr("settings.originals") + " · " + tr("settings.originals.hint")) {
                            ToggleRow(title: tr("organize.title"), detail: tr("organize.hint"),
                                      isOn: Binding(get: { organizeCaptures }, set: { setOrganize($0) }), id: "settings.organizeCaptures")
                            if let answer = cloudConsent?.answer, answer != .none {
                                NavRow(title: tr("cloudConsent.setting"), value: tr(answer == .yes ? "cloudConsent.yes" : "cloudConsent.no")) {
                                    cloudQuestion = answer == .yes ? .agreed : .afterNo
                                }
                                .accessibilityIdentifier("settings.cloudConsent")
                            }
                            // 把权衡摆在这儿，让每次选择都是知情的：尽调影像进相册，手机丢了或被查时它就躺在那儿。
                            ToggleRow(title: tr("settings.saveToAlbum"), detail: tr("settings.saveToAlbum.hint"), isOn: $saveToAlbum)
                                .onChange(of: saveToAlbum) { _, v in
                                    Prefs.saveToAlbum = v
                                    if v { Task { await requestAlbumPermission() } }
                                }
                        }
                        if let albumError { StatusLine(text: albumError, isError: true).padding(.horizontal, T.Sp.s4) }
                    }

                    // 没配对手表的人用不到这一组。
                    if WCSession.isSupported(), WCSession.default.isPaired {
                        GroupedSection(label: tr("watch.title")) {
                            VStack(alignment: .leading, spacing: T.Sp.s2) {
                                Text(tr("watch.phoneHint")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let error = WatchPhoneBridge.shared.lastError { StatusLine(text: error, isError: true) }
                            }
                            .padding(.horizontal, T.Sp.s4)
                            .padding(.vertical, T.Sp.s3)
                            Button {
                                WatchPhoneBridge.shared.publishContext()
                                Task { await WatchPhoneBridge.shared.importPending() }
                            } label: {
                                RowLabel(title: tr("watch.retry"), titleColor: T.LD.accentText)
                            }
                            .buttonStyle(RowPressStyle())
                            .rowSeparator()
                        }
                    }

                    GroupedSection(label: tr("settings.general")) {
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
                            RowLabel(title: tr("settings.language"), value: languageName, chevron: true, chevronSymbol: "chevron.up.chevron.down")
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("settings.language")
                        .rowSeparator()
                        // 区域登录后固定，这里只读；换区要退出登录后在登录页重选。
                        ValueRow(title: tr("settings.region"), value: tr(AccountRegion.current.labelKey))
                    }

                    GroupedSection(label: tr("settings.about")) {
                        Button { showDiagnostics = true } label: {
                            RowLabel(title: tr("settings.version"), value: Device.facts.appVersion)
                        }
                        .buttonStyle(RowPressStyle())
                        .accessibilityIdentifier("settings.about")
                        .rowSeparator()
                        Link(destination: URL(string: "mailto:" + ContractBrand.supportEmail)!) {
                            RowLabel(title: tr("settings.help"), value: ContractBrand.supportEmail, valueColor: T.LD.accentText)
                        }
                        .buttonStyle(RowPressStyle())
                        .rowSeparator()
                        NavRow(title: tr("privacy.policy")) { openURL(AccountRegion.current.privacyURL) }
                            .accessibilityIdentifier("settings.privacy")
                        NavRow(title: tr("login.terms")) { openURL(AccountRegion.current.termsURL) }
                            .accessibilityIdentifier("settings.terms")
                    }

                    VStack(spacing: T.Sp.s2) {
                        GroupedSection {
                            DestructiveRow(title: tr("common.signOut")) {
                                if AppModel.isRecording { recordingFirst = true } else { model.signOut(); onClose() }
                            }
                        }
                        // 审核指南 5.1.1(v)：支持注册就必须在 App 内能删账号。
                        // 放在退出登录下面、字号更小、颜色更淡，是因为它比退出重得多，不该跟退出长得一样容易误点。
                        Button(tr("settings.deleteAccount")) {
                            if AppModel.isRecording { recordingFirst = true } else { Task { await model.refresh(); confirmDelete = true } }
                        }
                            .font(T.F.small())
                            .foregroundStyle(T.LD.fgMuted)
                            .frame(minHeight: T.touchMin)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s10)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(T.LD.groupedPage.ignoresSafeArea())
            .navigationBarBackButtonHidden()
            // 进页面拉一次用量。失败静默——占位「—」比一条报错更符合这行信息的分量
            .task {
#if DEBUG
                // 截图模式不打网络请求：等超时只会截到一行「—」
                if Shot.isOn || WorkspaceUITestSeed.isOn {
                    usage = API.MediaUsage(usedBytes: Shot.usage.used, quotaBytes: Shot.usage.quota)
                    if WorkspaceUITestSeed.accountSeedOn {
                        usage = API.MediaUsage(usedBytes: Shot.usage.used, quotaBytes: Shot.usage.quota,
                                               persistentUsedBytes: 3_199_793_643, persistentQuotaBytes: 3_221_225_472,
                                               persistentQuotaAvailable: true)
                    }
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
            .task { await loadCloudConsent() }
            .onChange(of: MaintenanceState.shared.line == nil) { _, over in
                guard over else { return }
                Task { if let fresh = try? await API.shared.mediaUsage() { usage = fresh } }
                Task { await loadBalance() }
                Task { await loadCloudConsent() }
            }
            .cloudConsentAlert($cloudQuestion) { agreed in
                // Agreeing here answers the question the switch asked; from the row it only changes the answer.
                if agreed, organizeAfterConsent { storeOrganize(true) }
                organizeAfterConsent = false
                Task { await loadCloudConsent() }
            }
            .alert(MaintenanceState.shared.line ?? tr("cloudConsent.failed"), isPresented: $cloudConsentFailed) { Button(tr("common.ok"), role: .cancel) {} }
            // A relaunch keeps only the session: fetch the name and photo again whenever the sheet opens (code-map 5.3).
            .task { await model.refreshAccount() }
            .sheetTopBar(tr("home.settings"), closeID: "settings.close", onClose: onClose)
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await loadBalance() } }) { SubscriptionView() }
            .sheet(isPresented: $showBackup) { BackupConsentView().environment(model) }
            .sheet(isPresented: $showFirm) { FirmJoinView() }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack {
                    ScrollView {
                        GroupedSection {
                            ValueRow(title: tr("settings.version"), value: Device.facts.appVersion)
                            ValueRow(title: tr("settings.server"), value: Backend.baseURL.host ?? "—")
                        }
                        .padding(.horizontal, T.Sp.s4)
                        .padding(.top, T.Sp.s2)
                    }
                    .background(T.LD.groupedPage.ignoresSafeArea())
                    .sheetTopBar(tr("settings.about"), closeID: "settings.diagnostics.close", onClose: { showDiagnostics = false })
                }
                .presentationDetents([.medium])
            }
            // 充值回来重拉一次余额：刚充的钱要在这一行上看得见，否则用户不知道到没到账
            .sheet(isPresented: $showRecharge, onDismiss: { Task { await loadBalance() } }) {
                RechargeView(onClose: { showRecharge = false })
            }
            // 不可逆，所以用 alert 而不是直接执行；文案要把「删什么、不删什么」
            // 都说全——只写「无法恢复」等于没说清代价。
            .alert(tr("settings.stopRecordingFirst"), isPresented: $recordingFirst) { Button(tr("common.ok"), role: .cancel) {} }
            .alert(tr("settings.deleteAccount.title"), isPresented: $confirmDelete) {
                Button(tr("common.cancel"), role: .cancel) {}
                if !model.uncopied.isEmpty { Button(tr("settings.deleteAccount.save")) { Task { await copyFirst() } } }
                Button(tr("settings.deleteAccount.action"), role: .destructive) { Task { await runDelete() } }
            } message: {
                Text(deleteMessage)
            }
            .alert(tr("settings.deleteAccount.title"), isPresented: $askAfterCopy) {
                Button(tr("common.cancel"), role: .cancel) {}
                if !model.uncopied.isEmpty { Button(tr("settings.deleteAccount.saveAgain")) { Task { await copyFirst() } } }
                Button(tr("settings.deleteAccount.action"), role: .destructive) { Task { await runDelete() } }
            } message: {
                Text(model.uncopied.isEmpty ? tr("settings.deleteAccount.saved")
                     : [copyFailure, tr("settings.deleteAccount.saveLeft", ["n": String(model.uncopied.count)])].compactMap { $0 }.joined(separator: "\n\n"))
            }
            // Closed in any way, also by swiping it down: what was not stored counts as missing.
            .sheet(item: $recordingExport, onDismiss: { Task { await finishCopy() } }) { export in
                RecordingExportPicker(export: export) { urls in
                    storedRecordings = urls
                    recordingExport = nil
                }
                .ignoresSafeArea()
            }
            .alert(tr("settings.deleteAccount.failed"), isPresented: Binding(
                get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button(tr("common.ok"), role: .cancel) { deleteError = nil }
            } message: {
                Text(deleteError ?? "")
            }
            .overlay {
                if deleting || copying {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        ProgressView(tr(deleting ? "settings.deleteAccount.deleting" : "settings.deleteAccount.saving"))
                    }
                }
            }
    }

    // MARK: - Header and balance (visual upgrade spec 4)

    /// Avatar 64, the person's name, then the masked phone or email. With no personal name the phone or email is the
    /// title and there is no second line. "Signed in" is not shown anywhere; before the account loads only the avatar shows.
    private var header: some View {
        let account = model.account
        let name = account?.personalName
        let contact = account.map { maskedPhone($0.username) }.flatMap { $0.isEmpty ? nil : $0 }
        let title = name ?? contact
        let subtitle = name != nil && account?.username != name ? contact : nil
        return VStack(spacing: 0) {
            Avatar(name: name, url: account?.avatarURL, size: 64)
            if let title {
                Text(title)
                    .font(T.F.title())
                    .foregroundStyle(T.LD.fg)
                    .multilineTextAlignment(.center)
                    .padding(.top, T.Sp.s3)
            }
            if let subtitle {
                Text(subtitle)
                    .font(T.F.body())
                    .foregroundStyle(T.LD.fgMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, T.Sp.s2)
        .animation(T.A.arrive, value: title)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.account")
    }

    /// The balance as the one large number with Top up beside it; under it, when a subscription is active, what is
    /// available and two usage bars. Which rows exist is decided exactly as before (`plan`, `balanceState`).
    @ViewBuilder
    private var balanceCard: some View {
        let caption = balanceCaption
        let sub = activeSubscription
        if caption != nil || plan.showRecharge || sub != nil {
            GroupCard {
                if caption == nil && plan.showRecharge {
                    Button { showRecharge = true } label: {
                        RowLabel(title: tr("recharge.entry"), titleColor: T.LD.accentText)
                    }
                    .buttonStyle(RowPressStyle())
                    .rowSeparator()
                } else if caption != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: T.Sp.s3) {
                            balanceFigure(caption)
                            Spacer(minLength: T.Sp.s3)
                            // 充值入口与余额行分开算：NOT_CONNECTED 时行在、入口也要在
                            // （dev-board#535：触发 NOT_CONNECTED 的正是最该去充值把账户开出来的人）。
                            if plan.showRecharge { rechargeButton }
                        }
                        VStack(alignment: .leading, spacing: T.Sp.s3) {
                            balanceFigure(caption)
                            if plan.showRecharge { rechargeButton }
                        }
                    }
                    .padding(T.Sp.s4)
                }
                if plan.showRecharge, case .failed(.notConnected) = balanceState {
                    Text(tr("recharge.openHint"))
                        .font(T.F.small())
                        .foregroundStyle(T.LD.fgFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, T.Sp.s4)
                        .padding(.bottom, T.Sp.s3)
                }
                if let sub, case .ok(let b) = balanceState {
                    ValueRow(title: tr("subscription.available"), value: Self.formatAmount(cents: sub.availableCents, currency: b.currency))
                    if Self.hasWeeklyLimit(monthly: sub.monthlyLimitCents, weekly: sub.weeklyLimitCents) {
                        UsageBar(label: tr("subscription.weekly"), caption: Self.usageCaption(used: sub.weeklyUsedCents, limit: sub.weeklyLimitCents, currency: b.currency),
                                 fraction: Self.fraction(sub.weeklyUsedCents, sub.weeklyLimitCents))
                    }
                    UsageBar(label: tr("subscription.monthly"), caption: Self.usageCaption(used: sub.monthlyUsedCents, limit: sub.monthlyLimitCents, currency: b.currency),
                             fraction: Self.fraction(sub.monthlyUsedCents, sub.monthlyLimitCents))
                }
            }
        }
    }

    private func balanceFigure(_ caption: String?) -> some View {
        VStack(alignment: .leading, spacing: T.Sp.s1) {
            Text(tr("balance.title")).font(T.F.small()).foregroundStyle(T.LD.fgFaint)
            if let caption {
                if case .ok = balanceState {
                    Text(Self.figure(caption)).foregroundStyle(T.LD.fg).lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    Text(caption).font(T.F.body()).foregroundStyle(T.LD.fgMuted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The contract-formatted amount, drawn with the currency sign in the title size and the number in `figure`.
    /// Handles both prefix currency signs (¥10914.23, -$12.34) and suffix currencies (12,34 €).
    static func figure(_ amount: String) -> AttributedString {
        guard let firstDigit = amount.firstIndex(where: \.isNumber),
              let lastDigit = amount.lastIndex(where: \.isNumber) else {
            var plain = AttributedString(amount)
            plain.font = T.F.figure()
            return plain
        }
        let numStart: String.Index
        if firstDigit > amount.startIndex {
            let prev = amount.index(before: firstDigit)
            numStart = amount[prev] == "-" ? prev : firstDigit
        } else {
            numStart = firstDigit
        }
        let numEnd = amount.index(after: lastDigit)
        var result = AttributedString()
        if numStart > amount.startIndex {
            var prefix = AttributedString(String(amount[..<numStart]))
            prefix.font = T.F.title().weight(.regular)
            result += prefix
        }
        var number = AttributedString(String(amount[numStart..<numEnd]))
        number.font = T.F.figure()
        result += number
        if numEnd < amount.endIndex {
            var suffix = AttributedString(String(amount[numEnd...]))
            suffix.font = T.F.title().weight(.regular)
            result += suffix
        }
        return result
    }

    private var activeSubscription: API.SubscriptionBalance? {
        guard AccountRegion.current.sellsPlan, case .ok(let b) = balanceState, let sub = b.subscription, sub.active else { return nil }
        return sub
    }

    /// used / limit for a usage bar; nil when there is no limit to measure against.
    /// 国际站 Pro 没有每周上限，官网把周上限写成与每 30 天相同：不显示「每周」那一行（dev-board#2991）。
    static func hasWeeklyLimit(monthly: Int64, weekly: Int64) -> Bool { weekly > 0 && (monthly <= 0 || weekly < monthly) }

    static func fraction(_ used: Int64, _ limit: Int64) -> Double? {
        limit > 0 ? Double(max(used, 0)) / Double(limit) : nil
    }

    private var persistentFraction: Double? {
        guard let used = usage?.persistentUsedBytes, usage?.persistentQuotaAvailable != false,
              let quota = usage?.persistentQuotaBytes else { return nil }
        return Self.fraction(used, quota)
    }


    /// 读余额永不建号（C1）：这是一次纯读，未关联时服务端也不会替用户建号。
    /// 按 kind 分支，不匹配 message 措辞（C2）；网络错误或解码失败一并落到 `.failed(nil)`，
    /// 怎么渲染见 `plan`。
    private func loadBalance() async {
#if DEBUG
        // 截图模式不打网络请求。余额行留在 .unknown（整行不渲染）——
        // 上架截图上摆一个编出来的余额，等于对着审核和用户报一个假数。
        if WorkspaceUITestSeed.accountSeedOn, AccountRegion.current.billingEnabled {
            balanceState = .ok(WorkspaceUITestSeed.seededBalance); return
        }
        if Shot.isOn || WorkspaceUITestSeed.isOn { return }
#endif
        guard AccountRegion.current.billingEnabled else { return }
        do {
            switch try await API.shared.billingBalance() {
            case .ok(let b): balanceState = .ok(b)
            case .failed(let kind): balanceState = .failed(kind)
            }
        } catch is MaintenanceError {
            // What was read stays; the line under the name says why nothing newer is.
        } catch {
            balanceState = .failed(nil)
        }
    }

    private var deleteMessage: String {
        var parts = [tr("settings.deleteAccount.confirm")]
        if !model.uncopied.isEmpty { parts.append(tr("settings.deleteAccount.saveHint", ["n": String(model.uncopied.count)])) }
        let hidden = model.hiddenCaptures
        if !hidden.unrecorded.isEmpty { parts.append(tr("library.hiddenUnrecorded", ["n": String(hidden.unrecorded.count)])) }
        if hidden.verifying > 0 { parts.append(tr("library.hiddenVerifying", ["n": String(hidden.verifying)])) }
        if ContractBrand.sellsPlan { parts.append(tr("subscription.store.deleteWarning")) }
        return parts.joined(separator: "\n\n")
    }

    /// Saves a copy, then asks again. Never goes on to delete by itself.
    private func copyFirst() async {
        copying = true
        try? await Task.sleep(for: .milliseconds(400))  // the alert that was tapped has to close before the next one opens
        copyFailure = await model.copyPhotosToAlbum()
        copying = false
        if let export = RecordingExport(model.uncopied) { exported = export; recordingExport = export } else { askAfterCopy = true }
    }

    private func finishCopy() async {
        if let export = exported {
            await model.markCopied(export.captures(savedAt: storedRecordings))
            try? FileManager.default.removeItem(at: export.folder)
        }
        exported = nil; storedRecordings = []
        askAfterCopy = true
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

    /// Firm review status beside the firm row.
    private var firmStatus: String? {
        let portal = FirmPortal.shared
        switch portal.access {
        case .approved: return portal.approved.map(\.firmName).joined(separator: ", ")
        case .pending, .checking: return portal.links.first.map { tr("firm.status.pending", ["firm": $0.firmName]) }
        default: return nil
        }
    }

    private var rechargeButton: some View {
        Button(tr("recharge.entry")) { showRecharge = true }
            .buttonStyle(PrimaryButtonStyle(compact: true))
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
        if case .ok(let b) = balanceState { return postpaidEntry(b) == .bqt }
        return false
    }

    /// Used / limit of a subscription period, as money in the balance's currency: "¥186.00 / ¥200.00".
    static func usageCaption(used: Int64, limit: Int64, currency: String) -> String {
        "\(formatAmount(cents: used, currency: currency)) / \(formatAmount(cents: limit, currency: currency))"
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
