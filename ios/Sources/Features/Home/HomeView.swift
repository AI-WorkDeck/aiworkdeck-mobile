import SwiftUI

/// Capture opens directly to the camera. Project and account stay at the top;
/// photo/video and one-tap audio controls share the lower capture area.
///
/// 水印只叠加在取景与展示层，**不烧录进照片字节**：
/// 照片是 JPEG 直出保 SHA-256「原始采集」，烧录会毁掉证据链（决策 D3）。
struct HomeView: View {
    /// Photo/video share the shutter; the independent audio button starts recording.
    private enum CapMode: Hashable { case photo, video, audio }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Dark over the viewfinder; the phone's setting in audio mode (CaptureFlowView sets it, R2).
    @Environment(\.colorScheme) private var colorScheme
    /// Phone landscape: too short for the large clock above the button, so the controls stay first (R2).
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var compactHeight: Bool { verticalSizeClass == .compact }

    /// 有全屏浮层（队列/影像/设置）压在上面时停相机省电；录像中除外，不能断录。
    let paused: Bool

    var onOpenLibrary: () -> Void
    var onOpenQueue: () -> Void
    var onOpenSettings: () -> Void
    var onOpenProjects: () -> Void = {}
    var projectContents: ((RelayProject) -> AnyView)? = nil

    /// 三个采集服务都是进程级单例。@Observable 对象不必用 @State 持有，body 里读它的
    /// 属性照样被观察；反过来用 @State 持有反而有害——初始值表达式每次重建结构体都会
    /// 求值一次，等于每次 RootView body 都在主线程上白建一个 AVCaptureSession /
    /// CLLocationManager 再丢掉（dev-board#418）。
    private let camera = CameraService.shared
    /// 锁屏卡片 / 灵动岛的停止意图要找到正在录的这一个
    var recorder = AudioRecorderService.shared
#if DEBUG
    /// Runs the real view lifecycle in host tests without requesting camera hardware.
    var cameraStartForTesting: (() async -> Void)?
#endif
    private let stamper = LocationStamper.shared
    @State private var mode: CapMode = .photo
    @State private var confirmDiscardUnreadable = false
    @State private var showFlash = false
    @State private var visiblePreviews: Set<UUID> = []
    @State private var recordingDestination: FieldProject?
    @State private var recordingProject: RelayProject?
    @State private var recentViewer: RecentViewer?

    private struct RecentViewer: Identifiable {
        let items: [CaptureItem]
        let index: Int
        var id: UUID { items[index].id }
    }

    private var audioMode: Bool { mode == .audio || recorder.isRecording }
    private var onDark: Bool { colorScheme == .dark }

    /// White over the viewfinder; in audio mode the page's ink (R2, dev-board#2342). Strong opacities map to fg, the rest to fgMuted.
    private func ink(_ opacity: Double = 1) -> Color {
        audioMode ? (opacity >= 0.7 ? T.LD.fg : T.LD.fgMuted) : .white.opacity(opacity)
    }
    private var waitingTint: Color { onDark ? T.S.waitingOnDark : T.S.waiting }
    private var capturing: Bool { camera.isRecording || camera.isStartingRecording || recorder.isRecording || recorder.isBusy }
    private var destination: FieldProject {
        if let draft = recorder.activeDraft {
            return FieldProject(id: draft.project?.id ?? LibraryProject.unknownID,
                                name: draft.project?.name ?? tr("project.none"),
                                archivePath: tr("archive.path", ["date": Self.archiveDate.string(from: draft.startedAt)]))
        }
        let current = FieldProject(id: model.project.id,
            name: model.selectedProject?.name ?? tr("project.none"), archivePath: model.project.archivePath)
        return capturing ? (recordingDestination ?? current) : current
    }
    private var destinationProject: RelayProject? {
        if let draft = recorder.activeDraft { return draft.project }
        return capturing && recordingDestination != nil ? recordingProject : model.selectedProject
    }
    private var destinationItems: [CaptureItem] {
        LibraryGrouping.items(model.items, in: destinationProject?.id ?? LibraryProject.unknownID, project: destinationProject)
    }

    private static let archiveDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    // CameraService defers startup while audio is busy. Observe completion so
    // the camera starts automatically without a mode switch.
    private var shouldRunCamera: Bool {
        !visiblePreviews.isEmpty && !paused && scenePhase == .active && mode != .audio && !recorder.isRecording && !recorder.isBusy
    }

    private var capturePaused: Bool {
        recorder.isRecording ? recorder.isPaused : camera.isRecordingPaused
    }

    private var resumeLabel: String {
        tr(recorder.isRecording ? "rec.resume.audio" : "rec.resume.video")
    }

    private func toggleCapturePause() {
        if recorder.isRecording { Task { await recorder.togglePause() } }
        else { camera.toggleRecordingPause() }
    }

    var body: some View {
        VStack(spacing: 0) {
        header
        GeometryReader { geometry in
            CaptureLayout(viewport: geometry.size, audio: audioMode,
                          reservedAreas: CaptureLayout.reservedAreas(in: geometry),
                          allowsColumns: !dynamicTypeSize.isAccessibilitySize) {
                Group {
                    if audioMode { recordingMaterials }
                    else { stage }
                }
                .clipped()
                ScrollView {
                    VStack(spacing: 0) {
                        // R2: in audio mode the clock and its destination come first, then the button (prototype order);
                        // in phone landscape the button stays first so it is never pushed off the screen.
                        if audioMode && !compactHeight { audioStage.padding(.horizontal, T.Sp.gutter) }
                        controls
                        if audioMode && compactHeight { audioStage.padding(.horizontal, T.Sp.gutter) }
                        if audioMode && !recorder.permissionDenied { audioNotes.padding(.horizontal, T.Sp.gutter).padding(.bottom, T.Sp.s3) }
                        if !audioMode { recentCaptures }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("capture.controls")
            }
        }
        }
        .background(T.LD.page.ignoresSafeArea())
        .onChange(of: audioMode, initial: true) { _, value in model.captureAudioMode = value }
        // Set again on appear: after a tab round trip audioMode has not changed, so onChange would not fire (#239 review L5).
        .onAppear { model.captureAudioMode = audioMode }
        .onDisappear { model.captureAudioMode = false }
        .fullScreenCover(item: $recentViewer) { target in
            ViewerView(items: target.items, index: target.index, onClose: { recentViewer = nil })
        }
        .task {
            // 采集失败与落库失败走同一个字段：失败必须有个落点，不能只留在日志里
            camera.onError = { msg in model.lastError = msg }
#if DEBUG
            // Recording/navigation fixtures do not need real location services.
            // Keep the host simulator's location daemon out of these isolated tests.
            if cameraStartForTesting == nil && !WorkspaceUITestSeed.isOn && !ProcessInfo.processInfo.arguments.contains("-AWDRecordingUITest") {
                stamper.begin()
            }
#else
            stamper.begin()
#endif
#if DEBUG
            // 截图模式不点相机、不录音：模拟器没有摄像头，权限弹窗还会挡住画面。
            // 第 6 屏要的是「录音进行中」的首页，直接把录音的展示状态摆出来。
            if Shot.isOn {
                if Shot.screen == 6 {
                    mode = .audio
                    recorder.beginFakeRecording(seconds: 12 * 60 + 41)
                }
                return
            }
#endif
            if recorder.isRecording { mode = .audio }
            else if camera.isRecording { mode = .video }
        }
        .onChange(of: mode) { _, m in
            // 离开录像档就把麦克风还回去：只有录像收声需要它，留着就会在下一次
            // 现场录音时与 AVAudioRecorder 抢设备（dev-board#461）。
            if m != .video { camera.releaseMicrophone() }
            switch m {
            case .photo:
                camera.mode = .photo
            case .video:
                camera.mode = .video
            case .audio:
                // 录音不需要取景，停掉相机会话省电；切回来再启
                camera.stop()
            }
        }
        // A sheet's task can run before its preview is attached to a window.
        // Drive startup from actual visibility and foreground state, including
        // the return from the first permission prompt and full-screen covers.
        .task(id: shouldRunCamera) {
            if shouldRunCamera {
#if DEBUG
                if let cameraStartForTesting { await cameraStartForTesting(); return }
#endif
                await camera.start()
            }
            else if !camera.isRecording { camera.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if recorder.isRecording { mode = .audio }
                Task {
                    await recorder.checkRecordingStatus()
                    await recorder.recoverPending()
                }
                // 回前台立刻续传：后台被杀的上传此刻已是滞留态，kick 入口会回收
                model.kickUpload()
            case .background:
                // 录像退后台：停表并落库，不丢已录的内容——现场不可复现。
                // 录音不停：靠 UIBackgroundModes audio 在后台 / 锁屏继续录（dev-board#404）。
                if camera.isRecording { Task { await camera.toggleRecording() } }
                camera.stop()
            default:
                break
            }
        }
    }

    // MARK: - 顶部信息

    private var header: some View {
        HStack(spacing: T.Sp.s1) {
            Button(action: onOpenProjects) {
                HStack(spacing: T.Sp.s2) {
                    Text(destination.name).font(T.F.body()).lineLimit(1)
                        .accessibilityIdentifier("capture.destination")
                    Image(systemName: "chevron.down").font(T.F.small())
                }
                .frame(minHeight: T.touchMin).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(capturing || camera.isCapturingPhoto)
            .accessibilityIdentifier("capture.project")
            .accessibilityHidden(paused)
            Spacer(minLength: T.Sp.s1)
            Button(action: onOpenQueue) {
                Image(systemName: "arrow.up.circle")
                    .font(.title3).frame(width: T.touchMin, height: T.touchMin)
            }
            .accessibilityLabel(tr("queue.title"))
            .accessibilityIdentifier("capture.queue")
            .accessibilityHidden(paused)
            Button(action: onOpenSettings) { AccountAvatar() }
                .accessibilityLabel(tr("home.settings"))
                .accessibilityIdentifier("capture.settings")
                .accessibilityHidden(paused)
        }
        .foregroundStyle(T.LD.fg)
        .padding(.horizontal, T.Sp.gutter)
        .padding(.vertical, T.Sp.s1)
    }

    // MARK: - 取景舞台

    private var stage: some View {
        ZStack {
            if let seed = screenshotSeed {
                // 模拟器没有摄像头，取景区是全黑的。截图模式下用一张现场照片顶上，
                // 水印照旧叠在上面——叠加层本来就与相机会话无关。
                GeometryReader { geo in
                    Image(uiImage: seed)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
                .overlay(alignment: .bottomLeading) { watermark }
            } else {
                CameraPreview(session: camera.session, device: camera.device, revision: camera.configurationRevision,
                              onVisibilityChanged: { id, visible in
                                  if visible { visiblePreviews.insert(id) }
                                  else { visiblePreviews.remove(id) }
                              })
                    .overlay(alignment: .bottomLeading) { watermark }
                    .overlay {
                        if camera.permissionDenied { denied.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black) }
                    }
            }

            if camera.isRecordingPaused {
                pauseNotice
                    .padding(T.Sp.s4)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.85))
                    .padding(T.Sp.s4)
            }

            // 快门白闪：唯一的「拍到了」即时反馈，比任何提示都快
            if showFlash {
                Color.white.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .stroke(T.D.rule, lineWidth: 1)
        }
        .padding(.horizontal, T.Sp.s2)
    }

    /// 淡水印：时间到秒、项目名、坐标与精度。白字低透明度加投影，
    /// 深浅背景都读得清，又不抢画面。只叠加显示，不写进照片。
    private var watermark: some View {
        VStack(alignment: .leading, spacing: 2) {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(Self.stamp(ctx.date))
                    .font(T.F.mono(12, .medium))
                    .foregroundStyle(.white.opacity(0.78))
            }
            Text(destination.name)
                .font(T.F.micro())
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Text(coordLine)
                .font(T.F.mono(10))
                .foregroundStyle(.white.opacity(0.6))
        }
        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
        .padding(T.Sp.s3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var coordLine: String {
        guard let l = stamper.last else { return tr(stamper.unavailable ? "home.gps.unavailable" : "home.gps.locating") }
        return String(format: "%.5f, %.5f · ±%.0fm", l.lat, l.lon, l.accuracy)
    }

    /// 截图模式下取景区放哪一张现场照片。Release 里恒为 nil，走真相机。
    private var screenshotSeed: UIImage? {
#if DEBUG
        Shot.isOn ? Shot.sceneImage(Shot.screen) : nil
#else
        nil
#endif
    }

    private static func stamp(_ d: Date) -> String {
#if DEBUG
        // 水印上的秒也要定住：同一屏截两次不该差一秒
        if Shot.isOn { return stampFormatter.string(from: Shot.stampDate) }
#endif
        return stampFormatter.string(from: d)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    // MARK: - 底部控制

    private var controls: some View {
        VStack(spacing: T.Sp.s3) {
            if camera.isRecording || recorder.isRecording {
                HStack(spacing: T.Sp.s1) {
                    if capturePaused {
                        Image(systemName: "pause.fill").foregroundStyle(waitingTint)
                    } else {
                        Circle().fill(T.S.failed).frame(width: 7, height: 7)
                    }
                    // Audio shows its time on the large clock above (R2); video keeps it here over the viewfinder.
                    if !recorder.isRecording {
                        Text(timeString(camera.recordingSeconds))
                            .font(T.F.mono(13, .medium))
                            .accessibilityIdentifier("recording.elapsed")
                            .foregroundStyle(.white)
                    }
                    Text(capturePaused ? tr("rec.pause.status") : camera.isRecording ? tr("home.recording.video") : tr("home.recording.audio"))
                        .font(T.F.nano())
                        .foregroundStyle(ink(0.55))
                    if capturePaused {
                        Button(tr("rec.silence.stop")) {
                            if recorder.isRecording { Task { await recorder.stop() } }
                            else { Task { await camera.toggleRecording() } }
                        }
                        .font(T.F.small())
                        .foregroundStyle(T.LD.failedText)
                        .frame(minHeight: T.touchMin)
                        .disabled(recorder.isBusy)
                        .accessibilityIdentifier("capture.stopPaused")
                    } else if recorder.isRecording || camera.canPauseRecording {
                        Button(action: toggleCapturePause) {
                            Label(tr(recorder.isRecording ? "rec.pause.audio" : "rec.pause.video"), systemImage: "pause.fill")
                                .font(T.F.small())
                                .frame(minHeight: T.touchMin)
                                .padding(.leading, T.Sp.s3)
                        }
                        .foregroundStyle(ink())
                        .disabled(recorder.isBusy || camera.isChangingRecordingPause)
                        .accessibilityIdentifier("capture.pause")
                    }
                }
                .frame(minHeight: 28)
            } else {
                modeRow.disabled(camera.isCapturingPhoto || camera.isStartingRecording)
            }

            HStack {
                libraryEntry
                    .frame(maxWidth: .infinity, alignment: .leading)
                shutter
                audioEntry
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Hairline(color: T.LD.rule)

            HStack {
                HStack(spacing: T.Sp.s1) {
                    BreathingDot(isOn: model.link.isOnline, color: onDark ? T.S.arrivedOnDark : T.S.arrived)
                    Text(linkCaption)
                        .font(T.F.nano())
                        .tracking(0.4)
                        .foregroundStyle(ink(0.5))
                }
                Spacer()
                Text(tr("home.stampFeatures"))
                    .font(T.F.nano())
                    .tracking(0.4)
                    .foregroundStyle(ink(0.35))
            }
        }
        .padding(.horizontal, T.Sp.gutter)
        .padding(.top, T.Sp.s3)
        .padding(.bottom, T.Sp.s2)
    }

    /// 拍照与录像显式切换，录音使用独立的一键按钮。
    /// 不做横滑模式条，也不做快门手势切换——手滑录错模式是取证事故。
    private var modeRow: some View {
        HStack(spacing: T.Sp.s8) {
            modeButton(tr("home.mode.photo"), .photo)
            modeButton(tr("home.mode.video"), .video)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 28)
    }

    private func modeButton(_ label: String, _ m: CapMode) -> some View {
        Button {
            guard mode != m else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(T.A.fast) { mode = m }
        } label: {
            VStack(spacing: 3) {
                Text(label)
                    .font(.system(size: 13, weight: mode == m ? .semibold : .regular))
                    .tracking(1)
                    .foregroundStyle(mode == m ? ink() : ink(0.45))
                Circle()
                    .fill(ink())
                    .frame(width: 3, height: 3)
                    .opacity(mode == m ? 1 : 0)
            }
            .frame(minWidth: T.touchMin, minHeight: T.touchMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("capture.mode.\(m)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(mode == m ? [.isButton, .isSelected] : .isButton)
    }

    /// 最近一件的真缩略图，也是影像浏览的入口。
    private var libraryEntry: some View {
        Button(action: onOpenLibrary) {
            VStack(spacing: 3) {
                Group {
                    if let last = destinationItems.first {
                        EvidenceThumb(item: last, onDark: onDark)
                            .overlay(alignment: .topLeading) {
                                StatusDot(state: last.state, size: 4, onDark: onDark)
                                    .padding(3)
                            }
                    } else {
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .stroke(T.LD.rule, lineWidth: 1)
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.system(size: 13))
                                    .foregroundStyle(ink(0.3))
                            }
                    }
                }
                .frame(width: 44, height: 44)
                Text(tr("library.open")).font(T.F.nano()).foregroundStyle(ink(0.7))
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("capture.library")
        .accessibilityLabel(tr("library.open"))
    }

    private var audioEntry: some View {
        Button {
            guard !capturing, !camera.isCapturingPhoto else { return }
            recordingDestination = destination
            recordingProject = model.selectedProject
            let project = model.selectedProject
            mode = .audio
            camera.stop()
            Task { await recorder.start(project: project, location: stamper.last) }
        } label: {
            VStack(spacing: T.Sp.s1) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 22))
                    .frame(width: 48, height: 48)
                    .background(audioMode ? T.LD.field : .white.opacity(0.12), in: Circle())
                Text(tr("home.shutter.startAudio")).font(T.F.nano())
            }
            .foregroundStyle(ink())
            .frame(minWidth: T.touchMin, minHeight: T.touchMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(capturing || camera.isCapturingPhoto)
        .opacity(capturing ? 0 : 1)
        .accessibilityHidden(capturing)
        .accessibilityIdentifier("capture.recordAudio")
    }

    /// CameraCaptureRequests snapshots this callback at shutter time. Returning
    /// from Settings can change the next destination without rewriting a capture.
    private func bindCaptureDestination() {
        recordingDestination = destination
        recordingProject = model.selectedProject
        let captureProject = model.selectedProject
        camera.onCaptured = { data, kind, at in
            let loc = stamper.last
            Task { await model.store(data: data, kind: kind, at: at, location: loc, project: captureProject) }
        }
    }

    private var shutter: some View {
        Button {
            if capturePaused { toggleCapturePause(); return }
            if recorder.isRecording {
                // Keep a resumed draft's destination visible while stop saves it.
                recordingDestination = destination
                recordingProject = destinationProject
                Task { await recorder.stop() }
                return
            }
            switch mode {
            case .photo:
                bindCaptureDestination()
                camera.shoot()
                flash()
            case .video:
                if !camera.isRecording { bindCaptureDestination() }
                Task { await camera.toggleRecording() }
            case .audio:
                recordingDestination = destination
                recordingProject = model.selectedProject
                let project = model.selectedProject
                Task { await recorder.start(project: project, location: stamper.last) }
            }
        } label: {
            if audioMode { audioShutterFace } else {
            ZStack {
                Circle().stroke(.white.opacity(0.9), lineWidth: 2).frame(width: 74, height: 74)
                if capturePaused {
                    Image(systemName: "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(T.S.waitingOnDark)
                } else if camera.isRecording || recorder.isRecording {
                    RoundedRectangle(cornerRadius: 5).fill(T.S.failed).frame(width: 30, height: 30)
                } else {
                    Circle()
                        .fill(mode == .photo ? Color.white : T.S.failed)
                        .frame(width: 60, height: 60)
                }
            }
            .frame(width: 76, height: 76)
            .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(recorder.isBusy || camera.isCapturingPhoto || camera.isStartingRecording || (capturePaused && camera.isChangingRecordingPause))
        .accessibilityIdentifier("capture.shutter")
        .accessibilityLabel(shutterLabel)
    }

    /// R2 (prototype .c-btn): one round accent button with a thin ring; a dot to start, a square to stop, play when paused.
    private var audioShutterFace: some View {
        ZStack {
            Circle().stroke(T.LD.rule, lineWidth: 1).frame(width: 100, height: 100)
            Circle().fill(T.LD.accent).frame(width: 84, height: 84)
            if capturePaused {
                Image(systemName: "play.fill").font(T.F.display()).foregroundStyle(T.LD.onAccent)
            } else if recorder.isRecording {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(T.LD.onAccent).frame(width: 26, height: 26)
            } else {
                Circle().fill(T.LD.onAccent).frame(width: 28, height: 28)
            }
        }
        .frame(width: 100, height: 100)
        .contentShape(Circle())
    }

    private var shutterLabel: String {
        if capturePaused { return resumeLabel }
        if camera.isRecording { return tr("home.shutter.stopVideo") }
        if recorder.isRecording { return tr("home.shutter.stopAudio") }
        switch mode {
        case .photo: return tr("home.shutter.photo")
        case .video: return tr("home.shutter.startVideo")
        case .audio: return tr("home.shutter.startAudio")
        }
    }

    private var linkCaption: String {
        guard model.link.isOnline else {
            // 离线时说清楚已经等了多久 —— 照片悬在中转区这件事不能藏
            if let t = model.link.lastSyncedAt {
                return "\(tr("home.desktop.offline")) · \(tr("home.desktop.waited", ["t": RelativeTime.short(t)]))"
            }
            return tr("home.desktop.offline")
        }
        if let t = model.link.lastSyncedAt {
            return "\(tr("home.desktop.online")) · \(RelativeTime.short(t))"
        }
        return tr("home.desktop.online")
    }

    private func flash() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.linear(duration: 0.06)) { showFlash = true }
        Task {
            try? await Task.sleep(for: .milliseconds(70))
            withAnimation(.easeOut(duration: 0.18)) { showFlash = false }
        }
    }

    private func timeString(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: - 录音舞台

    /// Keep the recording status compact so project materials remain readable.
    private var audioStage: some View {
        Group {
            if recorder.permissionDenied {
                micDenied
            } else {
                VStack(spacing: T.Sp.s3) {
                    if recorder.isBusy && !recorder.isRecording {
                        ProgressView(tr("common.loading")).tint(T.LD.fg)
                    } else {
                        // R2 (prototype .c-time / .c-to): a large clock and where the recording is saved.
                        Text(timeString(recorder.recordingSeconds))
                            .accessibilityIdentifier("recording.elapsed")
                            .font(compactHeight ? T.F.title() : T.F.clock())
                            .monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(T.LD.fg)
                            .padding(.top, compactHeight ? 0 : T.Sp.s4)
                        Text(tr("home.audio.savingTo", ["project": destination.name]))
                            .font(T.F.body())
                            .foregroundStyle(T.LD.fgMuted)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("recording.destination")
                    }
                    if recorder.isPaused {
                        // Above the button, so the paused state is seen with the clock on every screen size (#239 review, Duo).
                        audioPauseNotice
                    } else {
                        HStack(spacing: T.Sp.s2) {
                            if recorder.isRecording {
                                Circle().fill(T.S.failed).frame(width: 7, height: 7)
                            }
                            Eyebrow(text: recorder.isRecording ? tr("home.recording.audio") : tr("home.audio.hint"),
                                    color: T.LD.fgMuted)
                        }
                    }
                }
            }
        }
    }

    /// Notes and actions of audio mode. R2: below the button, so a long list never pushes the button out of view.
    private var audioNotes: some View {
        VStack(spacing: T.Sp.s3) {
            if let error = recorder.lastError {
                Text(error).font(T.F.micro()).foregroundStyle(T.LD.failedText)
            }
            if recorder.canRetrySave, !recorder.isRecording {
                Button(tr("rec.retrySave")) { Task { await recorder.recoverPending(retry: true) } }
                    .disabled(recorder.isBusy)
            }
            if recorder.canDiscardUnreadable, !recorder.isRecording {
                // 删文件不可撤销：这里是常驻按钮，误触成本高，先确认一次。
                Button(tr("rec.discardUnreadable"), role: .destructive) { confirmDiscardUnreadable = true }
                    .disabled(recorder.isBusy)
                    .confirmationDialog(tr("rec.discardUnreadable"), isPresented: $confirmDiscardUnreadable) {
                        Button(tr("rec.discardUnreadable"), role: .destructive) { Task { await recorder.discardUnreadable() } }
                    }
            }
            if recorder.lastSavedID != nil, !recorder.isRecording {
                Button(tr("rec.saved.open"), action: onOpenLibrary)
                    .font(T.F.small()).foregroundStyle(T.LD.fg)
            }
            if recorder.isRecording && !recorder.isPaused {
                // 中断后不会自动开麦；强制退出只能在下次启动检查草稿。
                Text(tr("rec.background.limit"))
                    .font(T.F.micro())
                    .foregroundStyle(T.LD.fgMuted)
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private var recordingMaterials: some View {
        if let project = destinationProject, let projectContents {
            projectContents(project)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s3) {
                    Text(tr("workspace.records"))
                        .font(T.F.heading()).foregroundStyle(T.LD.fg)
                    if destinationItems.isEmpty {
                        Text(tr("home.recent.empty"))
                            .font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                    }
                    ForEach(destinationItems) { item in
                        Button { openRecent(item) } label: {
                            HStack(spacing: T.Sp.s3) {
                                EvidenceThumb(item: item, onDark: onDark).frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: T.Sp.s1) {
                                    Text(RelativeTime.clock(item.capturedAt)).font(T.F.mono(13))
                                    Text(item.state.caption).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .foregroundStyle(T.LD.fg)
                            .frame(minHeight: T.touchMin)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("capture.record.\(item.id)")
                    }
                }
                .padding(T.Sp.gutter)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var recentCaptures: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            Text(tr("home.recent")).font(T.F.nano()).foregroundStyle(T.D.fgMuted)
            if destinationItems.isEmpty {
                Text(tr("home.recent.empty")).font(T.F.micro()).foregroundStyle(T.D.fgMuted)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: T.Sp.s2) {
                        ForEach(destinationItems.prefix(8)) { item in
                            Button { openRecent(item) } label: {
                                EvidenceThumb(item: item, onDark: true)
                                    .frame(width: 56, height: 56)
                                    .overlay(alignment: .bottomTrailing) {
                                        StatusDot(state: item.state, size: 5, onDark: true).padding(T.Sp.s1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tr("library.open") + " " + RelativeTime.clock(item.capturedAt))
                            .accessibilityIdentifier("capture.recent.\(item.id)")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, T.Sp.gutter)
        .padding(.vertical, T.Sp.s3)
    }

    private func openRecent(_ item: CaptureItem) {
        let items = destinationItems
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        recentViewer = RecentViewer(items: items, index: index)
    }

    private var audioPauseNotice: some View {
        HStack(spacing: T.Sp.s3) {
            VStack(alignment: .leading, spacing: T.Sp.s1) {
                Text(tr("rec.pause.status"))
                    .font(T.F.small())
                    .foregroundStyle(waitingTint)
                    .accessibilityIdentifier("recording.paused")
                Text(tr("rec.pause.remember")).font(T.F.small()).foregroundStyle(T.LD.fg)
            }
            Spacer(minLength: 0)
            Button(action: toggleCapturePause) {
                Image(systemName: "play.fill").frame(width: T.touchMin, height: T.touchMin)
            }
            .buttonStyle(.borderedProminent)
            .tint(T.S.waitingOnDark)
            .foregroundStyle(.black)
            .disabled(recorder.isBusy)
            .accessibilityLabel(resumeLabel)
            .accessibilityIdentifier("capture.resume")
        }
    }

    private var pauseNotice: some View {
        VStack(spacing: T.Sp.s3) {
            Label(tr("rec.pause.status"), systemImage: "pause.circle.fill")
                .font(T.F.heading())
                .foregroundStyle(T.S.waitingOnDark)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("recording.paused")
            Text(tr("rec.pause.remember"))
                .font(T.F.small())
                .foregroundStyle(.white)
            Button(action: toggleCapturePause) {
                Label(resumeLabel, systemImage: "play.fill")
                    .font(T.F.heading())
                    .padding(.horizontal, T.Sp.s4)
                    .frame(minHeight: T.touchMin)
            }
            .buttonStyle(.borderedProminent)
            .tint(T.S.waitingOnDark)
            .foregroundStyle(.black)
            .disabled(recorder.isBusy || camera.isChangingRecordingPause)
            .accessibilityIdentifier("capture.resume")
        }
    }

    private var micDenied: some View {
        permissionStage(
            title: tr("home.permission.mic"),
            hint: tr("home.permission.micHint")
        )
    }

    private var denied: some View {
        permissionStage(
            title: tr("home.permission.camera"),
            hint: tr("home.permission.cameraHint")
        )
    }

    private func permissionStage(title: String, hint: String) -> some View {
        VStack(spacing: T.Sp.s3) {
            Text(title)
                .font(T.F.heading())
                .foregroundStyle(ink())
            Text(hint)
                .font(T.F.small())
                .foregroundStyle(ink(0.6))
                .multilineTextAlignment(.center)
            Button(tr("home.permission.open")) {
                if let u = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(u)
                }
            }
            .font(T.F.small())
            .foregroundStyle(T.S.movingOnDark)
            .padding(.top, T.Sp.s2)
        }
        .padding(T.Sp.s8)
    }
}

#Preview {
    HomeView(paused: false, onOpenLibrary: {}, onOpenQueue: {}, onOpenSettings: {})
        .environment(AppModel())
}
