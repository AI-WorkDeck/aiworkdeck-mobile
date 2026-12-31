import SwiftUI

/// Select a capture destination or explicitly assign an existing local item.
struct ProjectPickerView: View {
    @Environment(AppModel.self) private var model

    var onClose: () -> Void = {}
    var onSelect: ((RelayProject) async throws -> Void)? = nil
    var titleKey: String? = nil
    var hintKey: String? = nil
    var onBrowse: (() -> Void)? = nil
    var purpose = PickerPurpose.capture
    /// Whether this account has cloud storage, asked with the project list.
    @State private var cloud = CloudWritable.unknown
    @State private var choosing = false
    /// The row being chosen shows its progress in place of the check (immediate feedback, no overlay).
    @State private var choosingID: String?

    @State private var projects: [RelayProject] = []
    @State private var loading = true
    @State private var error: String?
    @State private var query = ""

    private var captureInProgress: Bool {
        onSelect == nil && (AudioRecorderService.shared.isRecording || AudioRecorderService.shared.isBusy ||
            CameraService.shared.isRecording || CameraService.shared.isStartingRecording || CameraService.shared.isCapturingPhoto)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    notices
                    if !loading, query.isEmpty { firstRow }
                    if loading {
                        LoadingLine(text: tr("project.loading"))
                    } else if let error, projects.isEmpty || !Maintenance.shared.isLine(error) {
                        errorLine(error)
                    } else if pickerContent(projects, matches: matches) == .empty {
                        EmptyBlock(title: tr("project.emptyTitle"), message: tr("project.emptyHint")) {
                            Button(tr("project.reload")) { Task { await load() } }
                                .buttonStyle(PrimaryButtonStyle(compact: true))
                        }
                    } else {
                        // Under maintenance the projects already read stay, with the reason above them.
                        if let error { errorLine(error) }
                        list
                    }
                }
                .padding(.bottom, T.Sp.s6)
            }
            .scrollDismissesKeyboard(.immediately)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(T.LD.page)
            .task { await load() }
            .afterMaintenance(loading ? nil : error) { await load() }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("workspace.searchProjects"))
            .sheetTopBar(tr(titleKey ?? (onSelect == nil ? "project.title" : "library.move")), closeID: "projectPicker.back", onClose: onClose)
            .disabled(choosing)
        }
        .tint(T.LD.accentText)
    }

    @ViewBuilder private func errorLine(_ error: String) -> some View {
        if let text = MaintenanceState.shared.text(error) {
            StatusLine(text: text, isError: true, retry: { Task { await load() } })
                .padding(.horizontal, T.Sp.s5)
                .frame(minHeight: 52)
        }
    }

    private var hintText: String? {
        hintKey.map { tr($0) } ?? (onSelect == nil ? tr("project.hint", ["date": AppModel.today]) : tr("library.moveHint"))
    }

    /// Where the media goes, and the notices that change what can be chosen: one quiet block above the rows.
    private var notices: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            if let hint = hintText {
                Text(hint).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if captureInProgress {
                StatusLine(text: tr("project.captureInProgress"))
            }
            // Capture picker only (R1 D1): a move/assign sheet neither clears the capture project nor explains it.
            if onSelect == nil, let removed = model.removedProjectName {
                StatusLine(text: tr("project.removedOnDesktop", ["name": removed]))
                    .accessibilityIdentifier("projectPicker.removed")
            }
        }
        .padding(.horizontal, T.Sp.s5)
        .padding(.top, T.Sp.s2)
        .padding(.bottom, T.Sp.s3)
    }

    /// 选择页只做一件事：尽快点到要的项目。
    /// 顺序：临时项目或未归类（见 pickerFirstRow）→ 最近用过 → 全部；有搜索词时只显示匹配。
    private var candidates: [RelayProject] { projects.filter { !$0.isScratch } }
    private var matches: [RelayProject] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? candidates : candidates.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }
    private var recent: [RelayProject] {
        guard query.isEmpty, candidates.count > 6 else { return [] }
        return RecentProjects.ids.compactMap { id in candidates.first { $0.id == id } }
    }
    /// 只有项目分布在多台电脑上时，电脑名才帮得上忙。
    private var showsDevice: Bool { Set(candidates.compactMap(\.deviceName)).count > 1 }

    @ViewBuilder
    private var list: some View {
        if !recent.isEmpty {
            FlatSectionLabel(text: tr("project.recent"))
            ForEach(recent) { row($0) }
            FlatSectionLabel(text: tr("personal.allProjects"))
        }
        ForEach(matches) { row($0) }
        if pickerContent(projects, matches: matches) == .noMatch {
            Text(tr("project.noMatch"))
                .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                .padding(.horizontal, T.Sp.s5)
                .frame(minHeight: 52)
        }
    }

    /// The row does what it says: 临时项目 needs cloud storage, 未归类 keeps captures on the phone.
    @ViewBuilder
    private var firstRow: some View {
        if let first = pickerFirstRow(purpose, cloud: cloud, current: model.selectedProject) {
            Button { pick(first) } label: {
                rowLabel(title: first == .scratch ? tr("project.none") : captureProjectName(nil),
                         subtitle: first == .scratch ? nil : tr("project.noneHint"), icon: "tray", id: "none",
                         current: onSelect == nil && (first == .scratch ? model.selectedProject?.isScratch == true : model.selectedProject == nil))
            }
            .buttonStyle(RowPressStyle())
            .flatRowSeparator()
            .disabled(captureInProgress)
            .accessibilityIdentifier("projectPicker.none")
        }
    }

    private func pick(_ first: PickerFirstRow) {
        if first == .unassigned { model.captureWithoutProject(); onClose(); return }
        guard cloud == .yes else { onClose(); return }  // storage not known: 临时项目 is already the choice and stays
        Task {
            choosing = true; choosingID = "none"
            do {
                if let onSelect {
                    try await onSelect(try await model.workspaceFiles().defaultProject())
                    onClose()
                } else {
                    let chosen = try await model.selectDefaultProject()
                    if chosen, let onBrowse { onBrowse() } else { onClose() }
                }
            } catch { self.error = userFacingMessage(for: error) }
            choosing = false; choosingID = nil
        }
    }

    private func row(_ p: RelayProject) -> some View {
        Button {
            Task {
                choosing = true; choosingID = p.id
                do {
                    if let onSelect { try await onSelect(p) }
                    else { await model.selectProject(p) }
                    RecentProjects.use(p.id)
                    onClose()
                } catch { self.error = userFacingMessage(for: error) }
                choosing = false; choosingID = nil
            }
        } label: {
            rowLabel(title: p.name, subtitle: showsDevice ? p.deviceName : nil, icon: nil, id: p.id,
                     current: onSelect == nil && model.selectedProject?.id == p.id)
        }
        .buttonStyle(RowPressStyle())
        .flatRowSeparator()
        .disabled(captureInProgress)
        .accessibilityIdentifier("projectPicker.project.\(p.key)")
    }

    private func rowLabel(title: String, subtitle: String?, icon: String?, id: String, current: Bool) -> some View {
        FlatRowLabel(title: title, subtitle: subtitle, icon: icon, titleLines: 2) {
            if choosingID == id {
                ProgressView().controlSize(.small)
            } else if current {
                Image(systemName: "checkmark")
                    .font(T.F.lead(.semibold))
                    .foregroundStyle(T.LD.accentText)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func load() async {
        loading = true; error = nil
#if DEBUG
        // 截图模式不打网络请求：等超时会截到一屏「正在读取」
        if Shot.isOn {
            projects = Shot.projects
            cloud = .yes
            loading = false
            return
        }
#endif
        do {
            let files = model.workspaceFiles()
            // Asked together, shown together: a row that appears later would move the list under the finger.
            let asks = purpose != .assign
            async let storage: CloudWritable = asks ? Self.cloudAnswer(files) : .unknown
            let catalog: Result<[RelayProject], Error>
            do { catalog = .success(try await files.projects()) } catch { catalog = .failure(error) }
            cloud = await storage
            let loaded = try catalog.get()
            if onSelect == nil { model.reconcileSelection(with: loaded) }
            projects = loaded
        } catch {
            self.error = userFacingMessage(for: error)
        }
        loading = false
    }

    private static func cloudAnswer(_ files: any ProjectFilesServing) async -> CloudWritable {
        await withTaskGroup(of: CloudWritable.self) { group in
            group.addTask { await files.persistentCloudWritable() }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return .unknown }
            defer { group.cancelAll() }
            return await group.next() ?? .unknown
        }
    }
}

/// 最近用过的项目（只存 id，最多 5 个）。项目条目不是凭据，存 UserDefaults 即可。
enum RecentProjects {
    private static let key = "recentProjectIDs"
    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func use(_ id: String) {
        UserDefaults.standard.set(Array(([id] + ids.filter { $0 != id }).prefix(5)), forKey: key)
    }
}
