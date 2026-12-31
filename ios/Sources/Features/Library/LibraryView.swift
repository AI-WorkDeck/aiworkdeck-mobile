import AVFoundation
import SwiftUI

/// 影像浏览 —— 方向 B「影像优先」。
///
/// 深色，影像铺满，玻璃条压在影像上。这是全局唯一真正用得上毛玻璃的地方：
/// 玻璃需要下面有东西可透，压在纯色背景上等于白做。
///
/// 只看一个项目：默认当前项目，顶栏可切换看别的项目（只切看的对象，不切拍摄目标）。
/// 项目内按自然日分段。列数、网格/列表、多选删除都在这一页。
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    var onClose: () -> Void
    var fixedProject: RelayProject? = nil
    var embedded = false

    @State private var audioOnly = false
    @State private var viewingID: String?
    @AppStorage("libraryColumns") private var columns = 3
    @AppStorage("libraryViewMode") private var viewMode = "grid"
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var confirmDelete = false
    @State private var viewer: ViewerTarget?
    @State private var opening: CloudOpening?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var focusPreview = false
    @State private var scrollID: UUID?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    private var onDark: Bool { colorScheme == .dark }
    @State private var appeared = false
    @State private var movingItem: CaptureItem?
    @State private var deleteError: String?
    @State private var audioDurations: [UUID: String] = [:]

    /// 预览目标：同一天的件 + 当前下标。
    private struct ViewerTarget: Identifiable {
        let dayID: Date
        var items: [CaptureItem]
        var index: Int
        var id: Date { dayID }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - 派生

    private var projects: [LibraryProject] {
        LibraryGrouping.projects(in: model.items, current: model.selectedProject)
    }
    private var viewing: LibraryProject {
        if let fixedProject { return LibraryProject(fixedProject) }
        let id = viewingID ?? model.currentProjectID
        return projects.first { $0.id == id } ?? projects.first ?? .unknown
    }
    private var items: [CaptureItem] {
        LibraryGrouping.items(model.items, in: viewing.id, project: fixedProject ?? (model.selectedProject?.id == viewing.id ? model.selectedProject : nil)).filter { !audioOnly || $0.kind == .audio }
    }
    private var days: [LibraryGrouping.DaySection] { LibraryGrouping.days(items) }
    private var tally: TransferTally { TransferTally.of(items, hold: model.uploadHolds()) }
    private var selectedItems: [CaptureItem] { items.filter { selected.contains($0.id) } }
    private var isGrid: Bool { viewMode == "grid" }

    private func gridColumns(width: CGFloat) -> [GridItem] {
        let minimumWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 156 : 104
        let count = max(1, min(columns, Int(width / minimumWidth)))
        return Array(repeating: GridItem(.flexible(), spacing: 1.5), count: count)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = horizontalSizeClass == .regular && geometry.size.width >= 700 &&
                geometry.size.width > geometry.size.height && !dynamicTypeSize.isAccessibilitySize
            let compactViewer = Binding<ViewerTarget?>(
                get: { wide || embedded ? nil : viewer },
                set: { if $0 == nil { closePreview() } else { viewer = $0 } }
            )
            Group {
                if embedded {
                    // The workspace already owns split navigation. Keep its record
                    // browser mounted while a record is being inspected.
                    ZStack {
                        browser
                            .opacity(viewer == nil ? 1 : 0)
                            .allowsHitTesting(viewer == nil)
                            .accessibilityHidden(viewer != nil)
                        if viewer != nil { detail(wide: false, inlineCompact: true) }
                    }
                } else {
                    NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
                        browser
                            .foldAwareSidebarWidth(in: geometry, minimum: 280, ideal: 320)
                            .toolbar(.hidden, for: .navigationBar)
                    } detail: {
                        detail(wide: wide)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                    .navigationSplitViewStyle(.automatic)
                    .environment(\.horizontalSizeClass, wide ? .regular : .compact)
                    .fullScreenCover(item: compactViewer) { target in
                        let currentItems = target.items.map { original in items.first(where: { $0.id == original.id }) ?? original }
                        ViewerView(items: currentItems, index: target.index, onClose: closePreview,
                                   onSelect: { viewer?.index = $0 })
                            .id(target.id)
                            .preferredColorScheme(.dark)
                    }
                }
            }
            .onChange(of: wide, initial: true) { _, wide in
                columnVisibility = focusPreview && wide ? .detailOnly : .all
                if !wide { compactColumn = .sidebar }
            }
            .onChange(of: viewer?.id) { _, _ in
                columnVisibility = focusPreview && wide ? .detailOnly : .all
            }
        }
        .onAppear { appeared = true }
        .task { await model.refreshBackupConsent(promptIfNeeded: false) }
        .cloudOpeningSheet($opening, model: model)
        .onChange(of: fixedProject?.id) { _, _ in selected = []; selecting = false; closePreview() }
        .onChange(of: audioOnly) { _, _ in selected = []; selecting = false; closePreview() }
        .onChange(of: items.map(\.id)) { _, validIDs in
            guard var target = viewer else { return }
            let selectedID = target.items[target.index].id
            target.items.removeAll { !validIDs.contains($0.id) }
            if let index = target.items.firstIndex(where: { $0.id == selectedID }) {
                target.index = index
                viewer = target
            } else { closePreview() }
        }
        .sheet(item: $movingItem) { item in projectPicker(for: item) }
        .alert(tr("library.delete"), isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button(tr("common.ok"), role: .cancel) { deleteError = nil }
        } message: { Text(deleteError ?? "") }
        // 用 alert 不用 confirmationDialog：后者在 iOS 26 模拟器上把「取消」画丢了，
        // 删除这种事两个按钮必须都看得见
        .alert(tr("delete.title", ["n": String(selected.count)]), isPresented: $confirmDelete) {
            Button(tr("library.delete"), role: .destructive) {
                let ids = Array(selected)
                selected = []
                selecting = false
                Task {
                    if !(await model.delete(ids: ids)) { deleteError = tr("queue.moveInProgress") }
                }
            }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: {
            Text(LibraryGrouping.deleteWarning(for: selectedItems))
        }
    }

    /// Shows the old captures, and goes to a project they are in: otherwise the line goes away and nothing appears.
    private func viewOld(_ batch: HiddenCaptures) {
        Task {
            await model.viewUnrecorded(batch)
            guard let id = LibraryGrouping.projectShowing(batch.unrecorded, of: model.items, viewing: viewing.id, current: model.selectedProject) else { return }
            viewingID = id
            audioOnly = false
            selected = []
            selecting = false
        }
    }

    private var browser: some View {
        GeometryReader { geometry in
            ScrollView {
                if items.isEmpty {
                    // The line about the captures not shown has to be on the first screen, small phones included.
                    emptyState.frame(minHeight: model.hiddenCaptures.isEmpty ? geometry.size.height * 0.6 : nil)
                }
                else if isGrid { grid(width: geometry.size.width) }
                else { list }
                if !model.hiddenCaptures.isEmpty {
                    HiddenCaptureLines(hidden: model.hiddenCaptures, onView: fixedProject == nil ? { viewOld($0) } : nil)
                        .padding(.horizontal, T.Sp.gutter)
                        .padding(.vertical, T.Sp.s4)
                }
            }
            .scrollPosition(id: $scrollID)
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: T.Sp.s2) {
                    topBar
                    Picker(tr("library.open"), selection: $audioOnly) {
                        Text(tr("library.all")).tag(false)
                        Text(tr("library.audio")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, T.Sp.gutter)
                    unassignedNotice
                }
                .padding(.bottom, T.Sp.s2)
                .background(T.LD.page)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selecting { deleteDock } else { dock }
            }
        }
        .background(T.LD.page.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.browser")
    }

    private func projectPicker(for item: CaptureItem) -> some View {
        let filing = item.isUnassignedWaiting
        return ProjectPickerView(onClose: { movingItem = nil }, onSelect: { target in
            if filing { try await model.assign(item, to: target) }
            else { try await model.move(item, to: target) }
            selected = []
            selecting = false
            if fixedProject == nil { viewingID = target.id }
        }, titleKey: filing ? "library.assign" : "library.move",
           hintKey: filing && !item.canMoveToProject ? "queue.copyHint" : "library.moveHint",
           purpose: filing ? .assign : .relocate)
            .environment(model).followsSystemAppearance()
    }

    /// Why captures are unassigned is said once, above the list, with the way to turn on cloud storage where this account can.
    @ViewBuilder
    private var unassignedNotice: some View {
        let unassigned = items.filter(\.isUnassignedWaiting)
        let hint = unassigned.lazy.compactMap(\.unassignedHint).first
        if !unassigned.isEmpty, hint != nil || model.cloudOpening != nil {
            VStack(alignment: .leading, spacing: 0) {
                Text(hint ?? tr("queue.unassigned"))
                    .font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("library.unassignedNotice")
                if let entry = model.cloudOpening {
                    Button(tr("queue.openCloudStorage")) { opening = entry }
                        .buttonStyle(TextButtonStyle(font: T.F.body()))
                        .accessibilityIdentifier("library.openCloudStorage")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, T.Sp.gutter)
        }
    }

    @ViewBuilder
    private func detail(wide: Bool, inlineCompact: Bool = false) -> some View {
        if let target = viewer, wide || inlineCompact {
            let currentItems = target.items.map { original in items.first(where: { $0.id == original.id }) ?? original }
            ViewerView(items: currentItems, index: target.index, onClose: closePreview,
                       onSelect: { viewer?.index = $0 },
                       onToggleFocus: wide ? {
                           focusPreview.toggle()
                           columnVisibility = focusPreview ? .detailOnly : .all
                       } : nil,
                       isFocused: focusPreview)
                .id(target.id)
        } else if wide {
            GateState(message: tr("library.chooseRecord")) { EmptyView() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(T.LD.page)
        } else {
            T.LD.page.ignoresSafeArea()
        }
    }

    private func closePreview() {
        viewer = nil
        focusPreview = false
        compactColumn = .sidebar
        columnVisibility = .all
    }

    // MARK: - 网格

    private func grid(width: CGFloat) -> some View {
        LazyVGrid(columns: gridColumns(width: width), spacing: 1.5, pinnedViews: [.sectionHeaders]) {
            ForEach(days) { day in
                Section {
                    ForEach(Array(day.items.enumerated()), id: \.element.id) { index, item in
                        cell(item, in: day)
                            .id(item.id)
                            .opacity(appeared || reduceMotion ? 1 : 0)
                            .offset(y: appeared || reduceMotion ? 0 : 10)
                            .animation(
                                T.A.rise.delay(Double(min(index, 12)) * 0.045),
                                value: appeared
                            )
                    }
                } header: {
                    dayHeader(day)
                }
            }
        }
        .scrollTargetLayout()
    }

    /// 非选择态点一件 = 预览，左右滑同一天的其他件
    private func open(_ item: CaptureItem, in day: LibraryGrouping.DaySection) {
        guard let i = day.items.firstIndex(where: { $0.id == item.id }) else { return }
        viewer = ViewerTarget(dayID: day.id, items: day.items, index: i)
    }

    private func cell(_ item: CaptureItem, in day: LibraryGrouping.DaySection) -> some View {
        let checked = selected.contains(item.id)
        let isAudio = item.kind == .audio
        let hold = model.uploadHold(item)
        let saysWhere = item.restsOnPhone || isHeld(item, hold)
        return Button {
            if selecting { toggle(item.id) } else { open(item, in: day) }
        } label: {
            EvidenceThumb(item: item, onDark: isAudio ? onDark : true)
                .aspectRatio(1, contentMode: .fill)
                .overlay {
                    if isAudio { Rectangle().stroke(T.LD.rule, lineWidth: 0.75) }
                }
                .overlay(alignment: .topTrailing) {
                    StatusDot(item: item, hold: hold, onDark: isAudio ? onDark : true)
                        .padding(2.5)
                        .background(isAudio && !onDark ? T.LD.page.opacity(0.9) : Color.black.opacity(0.75), in: Circle())
                        .padding(6)
                }
                .overlay(alignment: .bottom) {
                    if !isAudio {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.62)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 34)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        if saysWhere {
                            Text(queueTitle(item, hold: hold)).font(T.F.small()).foregroundStyle(isAudio ? T.LD.fg : .white)
                        }
                        Text(isAudio ? (audioDurations[item.id] ?? RelativeTime.clock(item.capturedAt)) : RelativeTime.clock(item.capturedAt))
                            .font(T.F.small()).monospacedDigit()
                            .foregroundStyle(isAudio ? T.LD.fgMuted : .white.opacity(0.92))
                    }
                    .padding(T.Sp.s2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(saysWhere && !isAudio ? Color.black.opacity(0.65) : .clear)
                }
                .task(id: isAudio ? item.id : nil) {
                    guard isAudio, audioDurations[item.id] == nil else { return }
                    await loadAudioDuration(for: item)
                }
                .overlay(alignment: .bottom) {
                    if item.state == .uploading {
                        // 进度直接画在图上。单独开一栏进度条会把注意力从影像上拉走。
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(isAudio && !onDark ? T.LD.track : .black.opacity(0.45))
                                Rectangle()
                                    .fill(isAudio && !onDark ? T.LD.accent : T.S.arrivedOnDark)
                                    .frame(width: max(geo.size.width * item.progress, geo.size.width * 0.05), height: 3)
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .overlay { if selecting { selectionMark(checked) } }
                .overlay {
                    if !selecting, viewer?.items[viewer?.index ?? 0].id == item.id {
                        Rectangle().stroke(T.LD.accent, lineWidth: 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { moveButton(item) }
        .accessibilityElement()
        .accessibilityIdentifier("library.item.\(item.id)")
        .accessibilityLabel(
            [kindLabel(item.kind), RelativeTime.clock(item.capturedAt), queueTitle(item, hold: hold), item.unassignedHint].compactMap { $0 }.joined(separator: "，")
        )
        .accessibilityAddTraits(selecting && checked ? [.isButton, .isSelected] : .isButton)
    }

    private func selectionMark(_ checked: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(checked ? 0.35 : 0)
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(checked ? T.LD.accent : .white.opacity(0.85))
                .padding(8)
        }
    }

    private func dayHeader(_ day: LibraryGrouping.DaySection) -> some View {
        HStack {
            Text(day.title).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
            Spacer()
        }
        .padding(.horizontal, T.Sp.gutter)
        .padding(.vertical, T.Sp.s2)
        .background(T.LD.page.opacity(0.95))
    }

    // MARK: - 列表

    private var list: some View {
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(days) { day in
                Section {
                    ForEach(day.items) { item in
                        row(item, in: day).id(item.id)
                        Hairline(color: T.LD.rule)
                    }
                } header: {
                    dayHeader(day)
                }
            }
        }
        .scrollTargetLayout()
    }

    private func row(_ item: CaptureItem, in day: LibraryGrouping.DaySection) -> some View {
        let checked = selected.contains(item.id)
        return HStack(alignment: .top, spacing: T.Sp.s3) {
            if selecting {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(checked ? T.LD.accent : T.LD.fgMuted)
                    .frame(width: 24, height: 44)
            }
            EvidenceThumb(item: item, onDark: onDark)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: T.R.sm, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: T.Sp.s1) {
                    StatusDot(item: item, hold: model.uploadHold(item), size: 5, onDark: onDark)
                    Text(queueTitle(item, hold: model.uploadHold(item)))
                        .font(T.F.lead())
                        .foregroundStyle(T.LD.fg)
                    let timeLabel = item.kind == .audio
                        ? [RelativeTime.clock(item.capturedAt), audioDurations[item.id]].compactMap { $0 }.joined(separator: " · ")
                        : RelativeTime.clock(item.capturedAt)
                    Text(timeLabel)
                        .font(T.F.body())
                        .monospacedDigit()
                        .foregroundStyle(T.LD.fgMuted)
                }
                if let err = item.lastError, item.state == .failed {
                    Text(err)
                        .font(T.F.small())
                        .foregroundStyle(T.LD.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if offersFiling(item) && !selecting {
                    Button(tr("library.assign")) { movingItem = item }
                        .font(T.F.body()).foregroundStyle(T.LD.accentText)
                        .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, T.Sp.gutter)
        .padding(.vertical, T.Sp.s3)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .onTapGesture { if selecting { toggle(item.id) } else { open(item, in: day) } }
        .task(id: item.kind == .audio ? item.id : nil) {
            guard item.kind == .audio, audioDurations[item.id] == nil else { return }
            await loadAudioDuration(for: item)
        }
        .contextMenu { moveButton(item) }
        .accessibilityIdentifier("library.item.\(item.id)")
    }

    /// 只在真能移动时出现（规则与队列页一致：未上传的直接改目标，已落盘的走桌面端移动请求）。
    @ViewBuilder
    private func moveButton(_ item: CaptureItem) -> some View {
        if item.canMoveToProject || item.canRequestArchiveMove || offersFiling(item) {
            Button { movingItem = item } label: { Label(tr(item.isUnassignedWaiting ? "library.assign" : "library.move"), systemImage: "folder") }
        }
    }

    /// The empty block (component 7), following the system appearance: title and one sentence, nothing to tap.
    private var emptyState: some View {
        GateState(title: tr("library.empty"), message: tr("library.emptyHint")) { EmptyView() }
    }

    private func toggle(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func loadAudioDuration(for item: CaptureItem) async {
        guard let duration = try? await AVURLAsset(url: item.localURL).load(.duration) else { return }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        let total = max(1, Int(seconds.rounded()))
        audioDurations[item.id] = String(format: "%d:%02d", total / 60, total % 60)
    }

    private func kindLabel(_ kind: MediaKind) -> String {
        switch kind {
        case .photo: tr("home.mode.photo")
        case .video: tr("home.mode.video")
        case .audio: tr("home.mode.audio")
        }
    }

    // MARK: - 顶栏（玻璃压在影像上）

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: T.Sp.s2) {
                if !embedded {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(T.LD.fgMuted)
                            .frame(width: 30, height: 30)
                            .background(T.LD.raised, in: Circle())
                            .frame(width: T.touchMin, height: T.touchMin)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("common.close"))
                    .accessibilityIdentifier("library.close")
                }
                if let fixedProject { Text(fixedProject.name).font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg).lineLimit(1) }
                else { projectMenu }
                Spacer(minLength: 0)
                selectButton
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    tallyRow.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    tools
                }
                VStack(alignment: .leading, spacing: 0) {
                    tallyRow
                    tools
                }
            }
            .padding(.leading, T.Sp.s2)
        }
        .padding(.leading, T.Sp.s2)
        .padding(.trailing, T.Sp.s3)
        .padding(.bottom, T.Sp.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            T.LD.page
                .overlay(alignment: .bottom) { Hairline(color: T.LD.rule) }
                .ignoresSafeArea(edges: .top)
        }
    }

    /// 项目名就是切换入口。只切看的对象，不动拍摄目标。
    private var projectMenu: some View {
        Menu {
            ForEach(projects) { p in
                Button {
                    viewingID = p.id
                    selected = []
                    closePreview()
                } label: {
                    if p.id == viewing.id {
                        Label(p.name, systemImage: "checkmark")
                    } else {
                        Text(p.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(viewing.name)
                    .font(T.F.lead(.semibold))
                    .foregroundStyle(T.LD.fg)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(T.F.small().weight(.semibold))
                    .foregroundStyle(T.LD.fgMuted)
            }
        }
        .accessibilityLabel(tr("library.viewing.a11y", ["name": viewing.name]))
    }

    private var tallyRow: some View {
        let tally = tally
        let activeUploading = tally.uploading - tally.failed
        let unassignedCount = items.filter(\.isUnassignedWaiting).count
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            if unassignedCount > 0 { pill(unassignedCount, tr("library.unknownProject"), T.LD.fgMuted) }
            if tally.held > 0 { pill(tally.held, tr("where.waiting"), T.LD.fgMuted) }
            if activeUploading > 0 { pill(activeUploading, TransferPhase.uploading.caption, T.LD.warning) }
            if tally.failed > 0 {
                Text(tr("tally.failedSuffix", ["m": String(tally.failed)]))
                    .font(T.F.small())
                    .foregroundStyle(T.LD.danger)
                    .padding(.trailing, T.Sp.s2)
            }
            if tally.staged > 0 { pill(tally.staged, TransferPhase.staged.caption, T.LD.moving) }
            if tally.landed > 0 || (unassignedCount == 0 && tally.held == 0 && activeUploading == 0 && tally.staged == 0) {
                pill(tally.landed, TransferPhase.landed.caption, T.LD.arrived)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pill(_ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Text("\(n)")
                .font(T.F.small().weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(label)
                .font(T.F.small())
                .foregroundStyle(T.LD.fgMuted)
        }
        .padding(.trailing, T.Sp.s2)
    }

    /// 列数和视图工具。
    private var tools: some View {
        HStack(spacing: 0) {
            if isGrid && !selecting {
                toolButton(
                    columns == 2 ? "square.grid.2x2" : columns == 3 ? "square.grid.3x3" : "square.grid.4x3.fill",
                    label: tr("library.columns.a11y", ["n": String(columns)])
                ) {
                    columns = columns >= 4 ? 2 : columns + 1
                }
            }
            if !selecting {
                toolButton(isGrid ? "list.bullet" : "square.grid.2x2",
                           label: isGrid ? tr("library.toList.a11y") : tr("library.toGrid.a11y")) {
                    viewMode = isGrid ? "list" : "grid"
                }
            }
        }
    }

    private var selectButton: some View {
        Button(selecting ? tr("common.cancel") : tr("library.select")) {
            selecting.toggle()
            selected = []
        }
        .font(T.F.lead())
        .foregroundStyle(T.LD.fg)
        .frame(minWidth: T.touchMin, minHeight: T.touchMin)
        .disabled(items.isEmpty)
    }

    private func toolButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(T.F.body().weight(.medium))
                .foregroundStyle(T.LD.fg)
                .frame(width: T.touchMin, height: T.touchMin)
        }
        .accessibilityLabel(label)
    }

    // MARK: - 底座

    private var dock: some View {
        HStack {
            HStack(spacing: T.Sp.s2) {
                BreathingDot(isOn: model.link.isOnline, color: T.LD.arrived)
                Text(model.link.isOnline ? tr("home.desktop.online") : tr("home.desktop.offline"))
                    .font(T.F.small())
                    .foregroundStyle(T.LD.fgMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, T.Sp.gutter)
        .padding(.vertical, T.Sp.s3)
        .background { dockBackground }
    }

    private var deleteDock: some View {
        HStack {
            Text(selected.isEmpty ? tr("library.selectHint") : tr("library.selectedCount", ["n": String(selected.count)]))
                .font(T.F.body())
                .foregroundStyle(T.LD.fgMuted)
            Spacer()
            Button {
                if selectedItems.contains(where: { $0.moveBlocksMutation }) { deleteError = tr("queue.moveInProgress") }
                else { confirmDelete = true }
            } label: {
                Text(tr("delete.title", ["n": String(selected.count)]))
                    .font(T.F.lead(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, T.Sp.s4)
                    .frame(minHeight: 36)
                    .background(T.S.failed, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressFeedbackStyle())
            .disabled(selected.isEmpty)
            .opacity(selected.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, T.Sp.gutter)
        .padding(.top, T.Sp.s3)
        .padding(.bottom, T.Sp.s2)
        .background { dockBackground }
    }

    private var dockBackground: some View {
        T.LD.page
            .overlay(alignment: .top) { Hairline(color: T.LD.rule) }
            .ignoresSafeArea(edges: .bottom)
    }
}

#Preview {
    LibraryView(onClose: {})
        .environment(AppModel())
}
