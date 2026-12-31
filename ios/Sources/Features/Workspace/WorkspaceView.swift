import SwiftUI
import QuickLook
import SafariServices

/// One navigation hierarchy survives compact/regular transitions. Browsing never
/// changes the destination of an in-flight capture.
struct WorkspaceView: View {
    var onClose: (() -> Void)? = nil
    var initialProject: RelayProject? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var projects: [RelayProject] = []
    @State private var selected: RelayProject?
    @State private var search = ""
    @State private var loading = false
    @State private var error: String?
    @State private var client: (any ProjectFilesServing)?
    @State private var route: Route?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var readingBusy = false

    private enum Route: String, Identifiable {
        case capture, library, queue, settings, probe, dueDiligence
        var id: String { rawValue }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { selected == nil ? .all : columnVisibility },
            set: { columnVisibility = selected == nil ? .all : $0 }
        ), preferredCompactColumn: $compactColumn) {
            List(selection: $selected) {
                Group {
                    if loading {
                        HStack(spacing: T.Sp.s2) {
                            ProgressView().controlSize(.small)
                            Text(tr("project.loading")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        }
                        .accessibilityIdentifier("workspace.loading")
                    }
                    if let error = MaintenanceState.shared.text(error) {
                        StatusLine(text: error, isError: true, retry: { Task { await load() } })
                    }
                    if AccountRegion.current == .cn, !ContractBrand.ddClientPortalURL.isEmpty {
                        Button { route = .dueDiligence } label: {
                            Label(tr("dd.title"), systemImage: "checklist")
                        }
                        .accessibilityIdentifier("workspace.dueDiligence")
                    }
                    ForEach(projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { project in
                        NavigationLink(value: project) {
                            VStack(alignment: .leading, spacing: 2) {
                                // A lawyer finds a project by its name: two lines before it is cut.
                                Text(project.name).font(T.F.lead()).foregroundStyle(T.LD.fg).lineLimit(2)
                                // 电脑名只在项目分布在多台电脑上时才帮得上忙；内部 id 不给用户看。
                                if Set(projects.compactMap(\.deviceName)).count > 1, let device = project.deviceName {
                                    Text(device).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                }
                            }
                        }
                        .accessibilityIdentifier("workspace.project.\(project.key)")
                        .listRowBackground(selected == project ? T.LD.selection : T.LD.page)
                    }
                    if !loading, error == nil, projects.isEmpty {
                        VStack(alignment: .leading, spacing: T.Sp.s2) {
                            Text(tr("project.emptyTitle")).font(T.F.title()).foregroundStyle(T.LD.fg)
                            Text(tr("project.emptyHint")).foregroundStyle(T.LD.fgMuted)
                        }
                        .padding(.vertical, T.Sp.s4)
                    }
                }
                .font(T.F.lead())
                .frame(minHeight: 52 - 2 * T.Sp.s1)
                // Same margin as the system title and search field above, lines included.
                .listRowInsets(EdgeInsets(top: T.Sp.s1, leading: T.Sp.s4, bottom: T.Sp.s1, trailing: T.Sp.s4))
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .listRowSeparatorTint(T.LD.rule)
                .listSectionSeparator(.hidden, edges: .top)
                .listRowBackground(T.LD.page)
            }
            .flatList()
            .disabled(readingBusy)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("workspace.searchProjects"))
            .navigationTitle(tr("workspace.title"))
            // A large title that collapses disappears when iPhone split navigation goes
            // back to portrait, shifting the list. This one is large and stays in the bar.
            .toolbarTitleDisplayMode(.inlineLarge)
            .refreshable { await load() }
            // Reserve list space above the global tabs instead of sharing their system bar.
            // Two real buttons on the page: capture now is the one primary action of this screen.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Side by side when both labels fit; stacked (capture now on top) with long words or large text,
                // except when the window is short (landscape), where two stacked buttons would cover the list.
                Group {
                    if verticalSizeClass == .compact {
                        HStack(spacing: T.Sp.s3) { libraryButton; quickCaptureButton }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: T.Sp.s3) { libraryButton; quickCaptureButton }
                            VStack(spacing: T.Sp.s2) { quickCaptureButton; libraryButton }
                        }
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s3)
                .padding(.bottom, T.Sp.s2)
                .background(T.LD.page)
            }
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(tr("workspace.closeProjects"), action: onClose).accessibilityIdentifier("workspace.close").tint(T.LD.pillText)
                            .accessibilityHidden(route != nil)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { route = .settings } label: { Image(systemName: "slider.horizontal.3") }.tint(T.LD.pillText)
                        .accessibilityLabel(tr("home.settings"))
                        .accessibilityHidden(route != nil)
                }
            }
        } detail: {
            if let selected, let client {
                ProjectContentsView(project: selected, client: client, onReadingChanged: { reading in
                    columnVisibility = reading ? .detailOnly : .all
                }, onBusyChanged: { busy in
                    if self.selected?.id == selected.id { readingBusy = busy }
                })
                    .environment(model)
                    .navigationTitle(selected.name)
                    .toolbar {
                        if horizontalSizeClass == .compact, let onClose {
                            ToolbarItem(placement: .topBarTrailing) {
                                // Icon, so the project name and the capture button keep their room in every language.
                                Button(action: onClose) { Label(tr("workspace.closeProjects"), systemImage: "xmark") }
                                    .accessibilityIdentifier("workspace.close")
                                    .accessibilityHidden(route != nil)
                            }
                        }
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button { openCapture(selected) } label: {
                                Label(tr(AudioRecorderService.shared.isRecording ? "workspace.resumeRecording" : "workspace.capture"), systemImage: "camera")
                            }
                            .accessibilityIdentifier("workspace.capture")
                            .accessibilityHidden(route != nil)
                            Button { route = .queue } label: { Label(tr("queue.title"), systemImage: "arrow.up.circle") }
                                .accessibilityHidden(route != nil)
                            #if DEBUG
                            Menu {
                                Button(tr("dual.prototype.title")) { route = .probe }
                            } label: { Image(systemName: "wrench.and.screwdriver") }
                            #endif
                        }
                    }
            } else {
                GateState(title: tr("workspace.choose"), message: tr("workspace.unassignedHint")) { EmptyView() }
                    .background(T.LD.page)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: selected?.id) { _, _ in
            readingBusy = false
            columnVisibility = .all
        }
        .tint(T.LD.accentText)
        .afterMaintenance(loading ? nil : error) { await load() }
        .task {
            client = model.workspaceFiles()
            if selected == nil, let initialProject { selected = initialProject; compactColumn = .detail }
            await load()
        }
        .accessibilityHidden(route != nil)
        .fullScreenCover(item: $route) { route in
            switch route {
            case .capture:
                CaptureFlowView(onClose: { self.route = nil }).environment(model)
            case .library:
                LibraryView(onClose: { self.route = nil }).environment(model)
            case .queue:
                QueueView(onClose: { self.route = nil }).environment(model)
            case .settings:
                SettingsView(onClose: { self.route = nil }).environment(model)
            case .dueDiligence:
                DdClientPortalView()
                    .ignoresSafeArea()
            case .probe:
                #if DEBUG
                DualCapturePrototypeView(project: selected, onClose: { self.route = nil })
                #else
                EmptyView()
                #endif
            }
        }
    }

    private var libraryButton: some View {
        Button { route = .library } label: { Label(tr("library.open"), systemImage: "photo.on.rectangle").fixedSize() }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("workspace.library")
    }

    private var quickCaptureButton: some View {
        Button {
            if !AudioRecorderService.shared.isRecording && !AudioRecorderService.shared.isBusy { model.captureWithoutProject() }
            route = .capture
        } label: { Label(tr("workspace.quickCapture"), systemImage: "mic.fill").fixedSize() }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityIdentifier("workspace.quickCapture")
    }

    private func load() async {
        guard let client else { return }
        loading = true; error = nil
        do {
            let loaded = try await client.projects()
            try Task.checkCancellation()
            // A good catalog load without the capture project means the desktop deleted it (R1 D1).
            model.reconcileSelection(with: loaded)
            if AppModel.selectionRemoved(selected, from: loaded) { selected = nil }
            // A restored capture destination remains usable offline, even when
            // the desktop no longer advertises it in the current directory.
            projects = loaded
            if let current = model.selectedProject, !projects.contains(where: { $0.matches(current) }) {
                projects.append(current)
            }
            if selected == nil { selected = model.selectedProject }
        } catch is CancellationError {
        } catch {
            self.error = userFacingMessage(for: error)
            if projects.isEmpty, let current = model.selectedProject {
                projects = [current]; selected = current
            }
        }
        loading = false
    }

    private func openCapture(_ project: RelayProject) {
        Task {
            if !AudioRecorderService.shared.isRecording && !AudioRecorderService.shared.isBusy {
                await model.selectProject(project)
            }
            route = .capture
        }
    }
}

/// Used by the recording panel. The client and file navigation live for this capture flow.
struct CaptureProjectContentsView: View {
    @Environment(AppModel.self) private var model
    let project: RelayProject
    @State private var client: (any ProjectFilesServing)?

    var body: some View {
        Group {
            if let client {
                ProjectContentsView(project: project, client: client)
            } else { LoadingLine(text: tr("workspace.loading")).frame(maxHeight: .infinity, alignment: .top) }
        }
        .task { if client == nil { client = model.workspaceFiles() } }
    }
}

struct ProjectContentsView: View {
    @Environment(AppModel.self) private var model
    let project: RelayProject
    let client: any ProjectFilesServing
    var onReadingChanged: (Bool) -> Void = { _ in }
    var onBusyChanged: (Bool) -> Void = { _ in }
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingFileList = false
    @State private var focusReading = false
    @State private var downloadBusy = false
    @State private var tab = "files"
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var listing: ProjectFileListing?
    @State private var loadedProjectID: String?
    @State private var loading = false
    @State private var error: String?
    @State private var generation = UUID()
    @State private var scrollID: String?
    @State private var download: DownloadSelection?
    @State private var locationID: String?
    @State private var directory = ""

    private var storageProject: RelayProject {
        let preferred = project.locations?.first(where: { $0.kind == "desktop" && $0.online == true })?.alias ?? project.legacyID
        guard let location = project.locations?.first(where: { $0.alias == (locationID ?? preferred) }) else { return project }
        return RelayProject(deviceId: location.deviceId, deviceName: location.deviceName, key: location.key,
                            name: project.name, projectUid: project.projectUid, locations: project.locations)
    }
    private var storageKey: String { project.id + ":" + storageProject.legacyID }

    private struct DownloadSelection: Identifiable {
        let file: RemoteProjectFile
        let project: RelayProject
        var id: String { project.id + ":" + file.rowID }
    }

    private var directoryListing: ProjectFileDirectory {
        ProjectFileDirectory(files: loadedProjectID == storageKey ? (listing?.files ?? []) : [])
    }
    private var visibleFiles: [RemoteProjectFile] { directoryListing.files(in: directory, matching: query) }
    private var visibleFolders: [ProjectFileDirectory.Folder] { query.isEmpty ? directoryListing.folders(in: directory) : [] }

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("workspace.fileDetails"), selection: $tab) {
                Text(tr("workspace.files")).tag("files")
                Text(tr("workspace.records")).tag("records")
            }
            .pickerStyle(.segmented)
            .disabled(downloadBusy)
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s2)
            .onChange(of: tab) { _, _ in closeReading() }
            if tab != "records" { readerBar }
            if tab == "records" {
                LibraryView(onClose: { tab = "files" }, fixedProject: project, embedded: true)
                    .environment(model)
                    .preferredColorScheme(.dark)
            } else {
                GeometryReader { proxy in
                    let geometry = FilePaneGeometry(size: proxy.size, reserved: reservedFrames(in: proxy),
                                                    reading: download != nil, showList: showingFileList,
                                                    focus: focusReading || typeSize.isAccessibilitySize)
                    FilePaneLayout(geometry: geometry) {
                        files
                            .clipped()
                            .opacity(geometry.listVisible ? 1 : 0)
                            .allowsHitTesting(geometry.listVisible)
                            .accessibilityHidden(!geometry.listVisible)
                        ZStack {
                            if let target = download {
                                FileDownloadView(project: target.project, file: target.file, client: client,
                                                 onBusyChanged: { busy in
                                                     if download?.id == target.id { downloadBusy = busy }
                                                 })
                                    .id(target.id)
                            }
                        }
                        .clipped()
                        .opacity(geometry.readerVisible ? 1 : 0)
                        .allowsHitTesting(geometry.readerVisible)
                        .accessibilityHidden(!geometry.readerVisible)
                    }
                    .clipped()
                }
            }
        }
        .background(T.LD.page)
        .onChange(of: download?.id) { _, value in onReadingChanged(value != nil) }
        .onChange(of: downloadBusy) { _, value in onBusyChanged(value) }
        .task(id: storageKey) {
            if loadedProjectID != storageKey {
                query = ""; scrollID = nil; directory = ""
                closeReading()
                await load()
            }
        }
    }

    /// While a file is open: one bar with the file's name and its controls (list, focus, close the file).
    @ViewBuilder
    private var readerBar: some View {
        if let target = download {
            HStack(spacing: 0) {
                BarIconButton(symbol: showingFileList ? "doc.text" : "list.bullet",
                              label: tr(showingFileList ? "workspace.returnReading" : "workspace.fileList")) {
                    showingFileList.toggle()
                    focusReading = false
                }
                .accessibilityIdentifier("workspace.toggleFileList")
                Text(target.file.name)
                    .font(T.F.lead(.semibold))
                    .foregroundStyle(T.LD.fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, T.Sp.s1)
                BarIconButton(symbol: focusReading ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                              label: tr("workspace.focusReading")) {
                    focusReading.toggle(); showingFileList = false
                }
                .accessibilityIdentifier("workspace.focusReading")
                Button(tr("workspace.closeFile"), action: closeReading)
                    .buttonStyle(TextButtonStyle())
                    .disabled(downloadBusy)
                    .fixedSize()
                    .padding(.leading, T.Sp.s2)
                    .accessibilityIdentifier("workspace.closeReading")
            }
            .padding(.horizontal, T.Sp.s3)
            .background(T.LD.page)
            .flatRowSeparator(inset: 0)
            .transition(.opacity)
        }
    }

    private func closeReading() {
        download = nil; showingFileList = false; focusReading = false; downloadBusy = false
    }

    private func reservedFrames(in proxy: GeometryProxy) -> [CGRect] {
        if #available(iOS 27.1, *) {
            return (proxy.reservedRegions(kind: .division) + proxy.reservedRegions(kind: .occlusion))
                .filter(\.isActive).map { region in
                    CGRect(x: region.frame.minX - region.margins.leading, y: region.frame.minY - region.margins.top,
                           width: region.frame.width + region.margins.leading + region.margins.trailing,
                           height: region.frame.height + region.margins.top + region.margins.bottom)
                }
        }
        return []
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let locations = project.locations, locations.count > 1 {
                Picker(tr("workspace.storageLocation"), selection: Binding(
                    get: { storageProject.legacyID }, set: { locationID = $0 }
                )) {
                    ForEach(locations, id: \.alias) { location in
                        Text(location.kind == "cloud" ? tr("project.cloud") : (location.deviceName ?? location.deviceId))
                            .tag(location.alias)
                    }
                }
                .padding(.horizontal)
                .accessibilityIdentifier("workspace.storageLocation")
                .disabled(downloadBusy)
            }
            // Same look as the project list's system search field: pill with a magnifier (lane X review of #177).
            HStack(spacing: T.Sp.s2) {
                Image(systemName: "magnifyingglass").foregroundStyle(T.LD.fgFaint).accessibilityHidden(true)
                TextField(tr("workspace.searchFiles"), text: $query)
                    .font(T.F.lead())
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { searchFocused = false }
                    .accessibilityIdentifier("workspace.fileSearch")
            }
            .padding(.horizontal, T.Sp.s3)
            .frame(minHeight: T.touchMin)
            .background(T.LD.raised, in: Capsule())
            .padding(.horizontal, T.Sp.s4)
            .padding(.bottom, T.Sp.s1)
            if query.isEmpty {
                HStack(spacing: T.Sp.s1) {
                    Button(tr("workspace.folderRoot")) { directory = ""; scrollID = nil }
                        .buttonStyle(TextButtonStyle(font: T.F.body()))
                        .fixedSize()
                        .accessibilityIdentifier("workspace.folderRoot")
                    if !directory.isEmpty {
                        Text("/ " + directory).lineLimit(1).truncationMode(.head)
                            .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        Spacer(minLength: T.Sp.s2)
                        BarIconButton(symbol: "arrow.up", label: tr("workspace.folderUp")) {
                            directory = directory.split(separator: "/").dropLast().joined(separator: "/")
                            scrollID = nil
                        }
                        .accessibilityIdentifier("workspace.folderUp")
                    }
                }
                .padding(.horizontal, T.Sp.s5)
            }
            if listing?.truncated == true, loadedProjectID == storageKey {
                StatusLine(text: tr("workspace.limit")).padding(.horizontal, T.Sp.s5).padding(.vertical, T.Sp.s2)
            }
            if loading { LoadingLine(text: tr("workspace.loading")) }
            if let error = MaintenanceState.shared.text(error) {
                StatusLine(text: error, isError: true, retry: { Task { await load() } })
                    .padding(.horizontal, T.Sp.s5)
                    .frame(minHeight: 52)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleFolders) { folder in
                        Button { directory = folder.path; scrollID = nil } label: {
                            FlatRowLabel(title: folder.name, icon: "folder") { Chevron() }
                        }
                        .buttonStyle(RowPressStyle())
                        .flatRowSeparator(inset: T.Sp.s5 + 24 + T.Sp.s3)
                        .accessibilityIdentifier("workspace.folder.\(folder.path)")
                    }
                    ForEach(visibleFiles, id: \.rowID) { file in
                        Button {
                            searchFocused = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            download = DownloadSelection(file: file, project: storageProject)
                            showingFileList = false
                        } label: {
                            // The folder is already on screen; the path only helps when a search spans folders.
                            FlatRowLabel(title: file.name, subtitle: query.isEmpty ? nil : file.path, icon: "doc", titleLines: 2) {
                                Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                    .font(T.F.body()).monospacedDigit().foregroundStyle(T.LD.fgMuted)
                            }
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(downloadBusy)
                        .background(download?.file.rowID == file.rowID ? T.LD.selection : Color.clear)
                        .flatRowSeparator(inset: T.Sp.s5 + 24 + T.Sp.s3)
                        .id(file.rowID)
                        .accessibilityIdentifier("workspace.file.\(file.id)")
                    }
                    if !loading, error == nil, visibleFiles.isEmpty, visibleFolders.isEmpty {
                        EmptyBlock(title: tr(query.isEmpty ? "workspace.noFiles" : "workspace.noMatches"),
                                   message: tr(storageProject.isCloud ? "workspace.cloudHint" : "workspace.desktopHint"))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $scrollID)
            .refreshable { await load() }
            .afterMaintenance(loading ? nil : error) { await load() }
        }
    }

    private func load() async {
        let request = UUID()
        let target = storageProject
        let targetKey = storageKey
        generation = request
        loading = true; error = nil
        if loadedProjectID != targetKey { listing = nil; loadedProjectID = nil }
        do {
            let result = try await client.files(in: target)
            try Task.checkCancellation()
            guard generation == request else { return }
            listing = result; loadedProjectID = targetKey
        } catch is CancellationError {
            guard generation == request else { return }
        } catch {
            guard generation == request else { return }
            self.error = userFacingMessage(for: error)
        }
        loading = false
    }
}

private struct FileDownloadView: View {
    let project: RelayProject
    let file: RemoteProjectFile
    let client: any ProjectFilesServing
    @State private var quote: ProjectFileQuote?
    @State private var preview: ProjectFilePreview?
    private var url: URL? { preview?.url }
    @State private var busy = false
    let onBusyChanged: (Bool) -> Void
    @State private var approved = false
    @State private var error: String?

    private var fromCloud: Bool { project.isCloud || file.source == "backup" || file.source == "cloud" }

    var body: some View {
        Group {
            if let url {
                FileQuickLook(url: url)
                    .accessibilityIdentifier("workspace.preview")
                    .transition(.opacity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: T.Sp.s4) {
                        if !file.supportsPreview {
                            Text(tr("workspace.unsupportedPreview"))
                                .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("workspace.unsupported")
                        }
                        if busy {
                            HStack(spacing: T.Sp.s2) {
                                ProgressView().controlSize(.small).tint(T.LD.fgMuted)
                                Text(tr(fromCloud ? "workspace.cloudDownload" : "workspace.downloading"))
                                    .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                            }
                            .frame(minHeight: T.touchMin)
                        }
                        if let error = MaintenanceState.shared.text(error) { StatusLine(text: error, isError: true) }
                        if let quote, !approved {
                            VStack(alignment: .leading, spacing: T.Sp.s2) {
                                if let amount = quote.monetaryEstimate {
                                    Text(tr("postpaid.estimate", ["amount": amount])).font(T.F.lead()).foregroundStyle(T.LD.fg)
                                    Text(tr("postpaid.partialCharge")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                } else if let amount = quote.amountText(currency: AccountRegion.current.currency) {
                                    Text(tr("workspace.quote", ["name": file.name, "amount": amount]))
                                        .font(T.F.lead()).foregroundStyle(T.LD.fg)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Button { approved = true; Task { await download() } } label: {
                                BusyLabel(title: tr(fromCloud ? "workspace.cloudOpen" : "workspace.download"), busy: busy)
                            }
                            .buttonStyle(PrimaryButtonStyle())
                            .accessibilityIdentifier("workspace.confirmDownload")
                            .disabled(busy)
                            .padding(.top, T.Sp.s2)
                        } else if approved, !busy {
                            Text(tr("workspace.downloadRetryHint")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(tr("workspace.retryDownload")) { Task { await download() } }
                                .buttonStyle(PrimaryButtonStyle())
                                .accessibilityIdentifier("workspace.retryDownload")
                        } else if !busy, error != nil {
                            Button(tr("project.retry")) { Task { await loadQuote() } }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(.horizontal, T.Sp.s5)
                    .padding(.vertical, T.Sp.s5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .animation(T.A.arrive, value: url != nil)
        .task { await loadQuote() }
        .afterMaintenance(busy || approved ? nil : error) { await loadQuote() }
        .onChange(of: busy) { _, value in onBusyChanged(value) }
    }

    private func loadQuote() async {
        guard file.supportsPreview, quote == nil, url == nil, !busy else { return }
        busy = true; error = nil
        do { quote = try await client.quote(for: file, in: project) }
        catch { self.error = userFacingMessage(for: error) }
        busy = false
    }

    private func download() async {
        guard file.supportsPreview else { return }
        busy = true; error = nil
        do {
            preview = try await client.preview(project: project, file: file)
        } catch let error as ProjectFileTerminalError {
            self.error = userFacingMessage(for: error)
            approved = false; quote = nil
        } catch {
            self.error = userFacingMessage(for: error)
            if project.isCloud || file.source == "backup" || file.source == "cloud" { approved = false; quote = nil }
        }
        busy = false
    }
}

private struct FileQuickLook: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let view = QLPreviewController()
        view.dataSource = context.coordinator
        return view
    }
    func updateUIViewController(_ view: QLPreviewController, context: Context) {}
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

/// An invitation opens within the full app and cannot overwrite SessionStore or the selected capture project.
private struct DdClientPortalView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: URL(string: ContractBrand.ddClientPortalURL)!)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
