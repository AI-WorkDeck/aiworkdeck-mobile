import SwiftUI

@main
struct WorkdeckApp: App {
    @UIApplicationDelegateAdaptor(CalendarPushDelegate.self) private var pushDelegate
    @State private var model = AppModel()
    @State private var privacyAccepted = PrivacyConsent.initiallyAccepted()

    init() {
        // 锁屏卡片 / 灵动岛的「停止录音」在主进程执行，落到录音单例。
        // 顺带在启动时就把单例建起来：它的 init 会收掉上次进程遗留的 Live Activity。
        let recorder = AudioRecorderService.shared
        StopRecordingIntent.handler = { await recorder.stop() }
        // 界面语言跟账号区域走（dev-board#837）：大陆版中文、海外版英文，不跟设备语言。
        // 存量用户没有区域键 → 缺省大陆版 → 中文，与升级前一致。
        L10n.apply(region: .current)
        WatchPhoneBridge.shared.activate()
        _ = CalendarReminders.shared
    }

    var body: some Scene {
        WindowGroup {
            if !privacyAccepted {
                // Before restoring the session or touching any permission (same gate as Android).
                PrivacyConsentView { PrivacyConsent.accept(); privacyAccepted = true }
            } else {
                RootView()
                    .environment(model)
                    .task { await model.bootstrap() }
                    // 内购的双通道重放（design §4）：挂上 Transaction.updates 听进程外完成的交易，
                    // 再补一次 Transaction.unfinished——钱已经付了、上次没入成账的就躺在那里。
                    // 两件事都放在这个 .task 里：起监听写进 App 的属性初始化式会被 SwiftUI 反复执行，
                    // 起出无数个监听把主线程拖死在启动屏（见 IAP.startObservingUpdates 的注释）。
                    .task {
                        IAP.startObservingUpdates()
                        await IAP.replayUnfinished()
                    }
            }
        }
    }
}

private struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    private let recorder = AudioRecorderService.shared
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if !model.didRestore {
                // 恢复会话前先给一张与主界面同色的空屏，避免登录页闪一下再跳走
                T.LD.page.ignoresSafeArea()
            } else if isScreenshotting {
                // 上架截图：用启动参数直接落到第 n 屏，不靠坐标点击一层层点进去
                screenshotStage
            } else if !model.isSignedIn {
                // Login follows the phone's appearance (visual upgrade round 2). The viewfinder and the library
                // force dark themselves: that dark is functional, not a theme preference.
                LoginView().environment(model)
            } else {
                PersonalWorkspaceView().environment(model).id(model.accountGeneration)
            }
        }
        .task(id: "\(model.accountGeneration)-\(model.didRestore)-\(model.isSignedIn)") {
            if model.didRestore { await model.refreshBackupConsent() }
        }
        .sheet(isPresented: Binding(get: { model.showBackupPrompt }, set: { model.showBackupPrompt = $0 })) {
            // Opened over Capture, whose window is dark by function: the prompt follows the phone instead.
            BackupConsentView().environment(model).followsSystemAppearance()
        }
        // 未登录时不弹：恢复照常在后台做，提醒留到登录后，别盖在登录页上。
        .alert(tr("rec.notice.title"), isPresented: Binding(
            get: { runsRecordingLifecycle && model.isSignedIn && recorder.notice != nil },
            set: { if !$0 { recorder.dismissNotice() } }
        )) {
            if recorder.canRetrySave {
                Button(tr("rec.retrySave")) { Task { await recorder.recoverPending(retry: true) } }
            }
            if recorder.canDiscardUnreadable {
                Button(tr("rec.discardUnreadable"), role: .destructive) { Task { await recorder.discardUnreadable() } }
            }
            Button(tr("common.close"), role: .cancel) { recorder.dismissNotice() }
        } message: { Text(recorder.notice ?? "") }
        .alert(tr("rec.silence.title"), isPresented: Binding(
            get: { runsRecordingLifecycle && recorder.silence.needsConfirmation && recorder.isRecording && scenePhase == .active },
            set: { if !$0 && scenePhase == .active { recorder.continueAfterSilence() } }
        )) {
            Button(tr("rec.silence.stop")) { Task { await recorder.stop() } }
            Button(tr("rec.silence.continue"), role: .cancel) { recorder.continueAfterSilence() }
        } message: { Text(tr("rec.silence.message")) }
        .task(id: model.didRestore) {
            if model.didRestore && runsRecordingLifecycle {
                await recorder.recoverPending()
            }
        }
        // A phone language change applies when the app comes back, without killing it (spec 6).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.followPhoneLanguage(); model.probeMaintenance() }
        }
        .onChange(of: MaintenanceState.shared.line == nil) { _, over in
            if over, model.isSignedIn { Task { await model.catchUp() } }
        }
        .onChange(of: scenePhase) { _, phase in
            guard runsRecordingLifecycle else { return }
            recorder.recordingSceneChanged(active: phase == .active)
            if phase == .active {
                Task {
                    await recorder.checkRecordingStatus()
                    await recorder.recoverPending()
                }
            }
        }
        .animation(T.A.base, value: model.isSignedIn)
        .animation(T.A.base, value: model.selectedProject)
        .environment(\.layoutDirection, L10n.isRTL ? .rightToLeft : .leftToRight)
        // Alerts are UIKit's and take their direction from the phone's language, not from the app's: give them ours.
        .onChange(of: L10n.isRTL, initial: true) { _, isRTL in
            UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).semanticContentAttribute =
                isRTL ? .forceRightToLeft : .forceLeftToRight
        }
    }

    // A dedicated StoreKit test cannot recover recordings left by another UI test.
    private var runsRecordingLifecycle: Bool {
#if DEBUG
        !SubscriptionUITestSeed.isOn
#else
        true
#endif
    }

    /// Release 里恒为 false，整段截图分支被优化掉。
    private var isScreenshotting: Bool {
#if DEBUG
        Shot.isOn || SubscriptionUITestSeed.isOn
#else
        false
#endif
    }

    /// 第 n 屏对应哪一页，见 docs/specs/2026-09-13-store-assets-design.md §2。
    /// 1 / 2 首页取景，3 队列，4 图集，5 查看器，6 录音中，7 设置，8 项目选择器。
    @ViewBuilder
    private var screenshotStage: some View {
#if DEBUG
        if SubscriptionUITestSeed.isOn {
            if SubscriptionUITestSeed.recharge { RechargeView(onClose: {}) } else { SubscriptionView() }
        } else {
        switch Shot.screen {
        case 3:
            QueueView(onClose: {}).environment(model).followsSystemAppearance()
        case 4:
            LibraryView(onClose: {}).environment(model).followsSystemAppearance()
        case 5:
            screenshotViewer
        case 7:
            SettingsView(onClose: {}).environment(model).followsSystemAppearance()
        case 8:
            ProjectPickerView().environment(model).followsSystemAppearance()
        default:
            HomeView(paused: false, onOpenLibrary: {}, onOpenQueue: {}, onOpenSettings: {})
                .environment(model)
                .preferredColorScheme(.dark)
        }
        }
#else
        EmptyView()
#endif
    }

#if DEBUG
    /// 查看器直接铺满，不必先进图集再点开——它本来就是全屏页。
    @ViewBuilder
    private var screenshotViewer: some View {
        let day = LibraryGrouping.days(model.currentItems).first
        let items = day?.items ?? []
        if items.isEmpty {
            Color(T.D.bg).ignoresSafeArea()
        } else {
            // 挑一张已落盘的照片：顶栏的状态点、时间、哈希前缀都要有内容
            let i = items.firstIndex { $0.kind == .photo && $0.state == .arrived } ?? 0
            ViewerView(items: items, index: i, onClose: {})
        }
    }
#endif

}

struct CaptureFlowView: View {
    @Environment(AppModel.self) private var model
    /// Uniform dark capture workbench across photo, video, and audio so mode switches never flash white.
    private var scheme: ColorScheme { .dark }
    var onClose: (() -> Void)? = nil
    var isActive = true
    @State private var route: Route?
    private enum Route: Hashable, Identifiable {
        case library, queue, settings, projects, workspace
        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onClose {
            HStack {
                Button(action: onClose) {
                    Image(systemName: "chevron.backward")
                        .font(T.F.lead(.semibold))
                        .foregroundStyle(T.LD.fg)
                        .frame(width: 36, height: 36)
                        .background(T.LD.raised, in: Circle())
                        .frame(width: T.touchMin, height: T.touchMin)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityLabel(tr("common.back"))
                    .accessibilityIdentifier("capture.close")
                    .accessibilityHidden(obscured)
                    .disabled(CameraService.shared.isRecording || CameraService.shared.isStartingRecording || CameraService.shared.isCapturingPhoto || AudioRecorderService.shared.isBusy)
                Spacer()
            }.padding(.horizontal, T.Sp.s3).padding(.top, T.Sp.s1)
            }
            capture
        }
        .background(T.LD.page)
        .accessibilityHidden(obscured)
        .allowsHitTesting(!obscured)
        .fullScreenCover(item: $route) { r in
            Group {
                switch r {
                case .queue:
                    QueueView(onClose: { route = nil }).environment(model)
                        .followsSystemAppearance()
                case .settings:
                    // The account sheet follows the phone from every entry point (visual upgrade spec 4, D1).
                    SettingsView(onClose: { route = nil }).environment(model)
                        .followsSystemAppearance()
                case .projects:
                    ProjectPickerView(onClose: { route = nil }, onBrowse: { route = .workspace }).environment(model)
                        .followsSystemAppearance()
                case .workspace:
                    WorkspaceView(onClose: { route = nil }, initialProject: model.selectedProject).environment(model)
                        .followsSystemAppearance()
                case .library:
                    LibraryView(onClose: { route = nil })
                        .environment(model)
                        .followsSystemAppearance()
                }
            }
            .environment(\.layoutDirection, L10n.isRTL ? .rightToLeft : .leftToRight)
        }
        .toolbar(onClose == nil ? .visible : .hidden, for: .tabBar)
#if DEBUG
        .onAppear { PersonalUITestSeed.startCaptureFixture() }
#endif
        .alert(tr("error.generic"), isPresented: Binding(get: { model.lastError != nil && !Maintenance.shared.isLine(model.lastError) && !model.showsQueue }, set: { if !$0 { model.lastError = nil } })) {
            Button(tr("common.close")) { model.lastError = nil }
        } message: { Text(model.lastError ?? "") }
        // The viewfinder is dark by function, not by theme. Scope it to this subtree: preferredColorScheme is
        // window-wide, so inside the Personal TabView it forced Assistant, Calendar and Reviews dark too (POLISH M42).
        // The TabView sets the window dark only while Capture is selected; as Workspace's full-screen cover this
        // view is its own presentation and may set it.
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(onClose == nil ? nil : .dark)
        .onDisappear {
            if !CameraService.shared.isRecording { CameraService.shared.stop() }
            LocationStamper.shared.end()
        }
    }

    private var obscured: Bool { !isActive || route != nil || model.showBackupPrompt }

    private var capture: some View {
        HomeView(
            paused: !isActive || route != nil || model.showBackupPrompt,
            onOpenLibrary: { route = .library },
            onOpenQueue: { route = .queue },
            onOpenSettings: { route = .settings },
            onOpenProjects: { route = .projects },
            projectContents: { AnyView(CaptureProjectContentsView(project: $0)) }
        )
        .environment(model)
        .environment(\.colorScheme, scheme)
    }
}
