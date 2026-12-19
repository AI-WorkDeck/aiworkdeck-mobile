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
                    if loading { ProgressView().accessibilityIdentifier("workspace.loading") }
                    if let error {
                        Text(error).foregroundStyle(T.LD.failedText)
                        Button(tr("project.retry")) { Task { await load() } }
                    }
                    if AccountRegion.current == .cn {
                        Button { route = .dueDiligence } label: {
                            Label(tr("dd.title"), systemImage: "checklist")
                        }
                        .accessibilityIdentifier("workspace.dueDiligence")
                    }
                    ForEach(projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { project in
                        NavigationLink(value: project) {
                            VStack(alignment: .leading, spacing: T.Sp.s1) {
                                // A lawyer finds a project by its name: two lines before it is cut.
                                Text(project.name).foregroundStyle(T.LD.fg).lineLimit(2)
                                // 电脑名只在项目分布在多台电脑上时才帮得上忙；内部 id 不给用户看。
                                if Set(projects.compactMap(\.deviceName)).count > 1, let device = project.deviceName {
                                    Text(device).font(.caption).foregroundStyle(T.LD.fgMuted)
                                }
                            }
                        }
                        .accessibilityIdentifier("workspace.project.\(project.key)")
                        .listRowBackground(selected == project ? T.LD.selection : T.LD.page)
                    }
                    if !loading, error == nil, projects.isEmpty {
                        Text(tr("project.emptyHint")).foregroundStyle(T.LD.fgMuted)
                    }
                }
                .font(T.F.body())
                .frame(minHeight: T.touchMin)
                // Same margin as the system title and search field above, lines included.
                .listRowInsets(EdgeInsets(top: T.Sp.s2, leading: T.Sp.s4, bottom: T.Sp.s2, trailing: T.Sp.s4))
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack {
                    Button {
                        if !AudioRecorderService.shared.isRecording && !AudioRecorderService.shared.isBusy { model.captureWithoutProject() }
                        route = .capture
                    } label: { Label(tr("workspace.quickCapture"), systemImage: "mic") }
                    .accessibilityIdentifier("workspace.quickCapture")
                    Spacer()
                    Button { route = .library } label: { Label(tr("library.open"), systemImage: "photo.on.rectangle") }
                        .accessibilityIdentifier("workspace.library")
                }
                .frame(minHeight: T.touchMin)
                .font(T.F.body())
                .padding(.horizontal, T.Sp.s4)
                .padding(.vertical, T.Sp.s2)
                .background(T.LD.bar)
                .overlay(alignment: .top) { T.LD.rule.frame(height: 1) }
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
                ContentUnavailableView(tr("workspace.choose"), systemImage: "folder", description: Text(tr("workspace.unassignedHint")))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: selected?.id) { _, _ in
            readingBusy = false
            columnVisibility = .all
        }
        .tint(T.LD.accentText)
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
            } else { ProgressView() }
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
            .padding()
            .onChange(of: tab) { _, _ in closeReading() }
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
                                                 onClose: closeReading, onBusyChanged: { busy in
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
        .safeAreaInset(edge: .top, spacing: 0) {
            if download != nil {
                HStack {
                    Button {
                        showingFileList.toggle()
                        focusReading = false
                    } label: {
                        Label(tr(showingFileList ? "workspace.returnReading" : "workspace.fileList"), systemImage: "list.bullet")
                    }
                    .accessibilityIdentifier("workspace.toggleFileList")
                    Spacer()
                    Button {
                        focusReading.toggle(); showingFileList = false
                    } label: {
                        Label(tr("workspace.focusReading"), systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityIdentifier("workspace.focusReading")
                }
                .buttonStyle(.bordered)
                .padding(.horizontal)
            }
        }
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
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(T.LD.fgMuted).accessibilityHidden(true)
                TextField(tr("workspace.searchFiles"), text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { searchFocused = false }
                    .accessibilityIdentifier("workspace.fileSearch")
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(T.LD.field, in: Capsule())
            .padding(.horizontal)
            if query.isEmpty {
                HStack {
                    Button(tr("workspace.folderRoot")) { directory = ""; scrollID = nil }
                        .accessibilityIdentifier("workspace.folderRoot")
                    if !directory.isEmpty {
                        Text("/ " + directory).lineLimit(2).font(.caption)
                        Spacer()
                        Button {
                            directory = directory.split(separator: "/").dropLast().joined(separator: "/")
                            scrollID = nil
                        } label: { Image(systemName: "arrow.up") }
                        .accessibilityLabel(tr("workspace.folderUp"))
                        .accessibilityIdentifier("workspace.folderUp")
                    }
                }.padding()
            }
            if listing?.truncated == true, loadedProjectID == storageKey {
                Text(tr("workspace.limit")).font(.caption).foregroundStyle(T.LD.fgMuted).padding()
            }
            if loading { ProgressView(tr("workspace.loading")).padding() }
            if let error {
                Text(error).foregroundStyle(T.LD.failedText).padding()
                Button(tr("project.retry")) { Task { await load() } }.padding(.horizontal)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleFolders) { folder in
                        Button { directory = folder.path; scrollID = nil } label: {
                            HStack {
                                Image(systemName: "folder")
                                Text(folder.name)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.padding().frame(maxWidth: .infinity, minHeight: T.touchMin, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("workspace.folder.\(folder.path)")
                        Hairline(color: T.LD.rule)
                    }
                    ForEach(visibleFiles, id: \.rowID) { file in
                        Button {
                            searchFocused = false
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            download = DownloadSelection(file: file, project: storageProject)
                            showingFileList = false
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "doc")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(file.name).foregroundStyle(T.LD.fg)
                                    Text(file.path).font(.caption).foregroundStyle(T.LD.fgMuted)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                    .font(.caption).foregroundStyle(T.LD.fgMuted)
                            }
                            .padding().frame(maxWidth: .infinity, minHeight: T.touchMin, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(downloadBusy)
                        .background(download?.file.rowID == file.rowID ? T.LD.selection : Color.clear)
                        .id(file.rowID)
                        .accessibilityIdentifier("workspace.file.\(file.id)")
                        Hairline(color: T.LD.rule)
                    }
                    if !loading, error == nil, visibleFiles.isEmpty, visibleFolders.isEmpty {
                        ContentUnavailableView(tr(query.isEmpty ? "workspace.noFiles" : "workspace.noMatches"), systemImage: "doc", description: Text(tr(storageProject.isCloud ? "workspace.cloudHint" : "workspace.desktopHint")))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $scrollID)
            .refreshable { await load() }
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
    let onClose: () -> Void
    let onBusyChanged: (Bool) -> Void
    @State private var approved = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.name).font(.headline).lineLimit(2)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button(tr("workspace.closeFile"), action: onClose).disabled(busy)
                    .fixedSize().frame(minHeight: T.touchMin).layoutPriority(1)
                    .accessibilityIdentifier("workspace.closeReading")
            }.padding()
            Group {
                if let url {
                    FileQuickLook(url: url)
                        .accessibilityIdentifier("workspace.preview")
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: T.Sp.s4) {
                            Text(file.path).font(.subheadline).foregroundStyle(T.LD.fgMuted)
                            if !file.supportsPreview { Text(tr("workspace.unsupportedPreview")).accessibilityIdentifier("workspace.unsupported") }
                            if busy { ProgressView(tr((project.isCloud || file.source == "backup" || file.source == "cloud") ? "workspace.cloudDownload" : "workspace.downloading")) }
                            if let error { Text(error).foregroundStyle(T.LD.failedText) }
                            if let quote, !approved {
                                if let amount = quote.monetaryEstimate {
                                    Text(tr("postpaid.estimate", ["amount": amount]))
                                    Text(tr("postpaid.partialCharge"))
                                } else { Text(tr("workspace.quote", ["name": file.name, "credits": String(quote.credits)])) }
                                Button(tr((project.isCloud || file.source == "backup" || file.source == "cloud") ? "workspace.cloudOpen" : "workspace.download")) { approved = true; Task { await download() } }
                                    .buttonStyle(.borderedProminent).tint(T.LD.accent).foregroundStyle(T.LD.onAccent)
                                    .accessibilityIdentifier("workspace.confirmDownload")
                                    .disabled(busy)
                            } else if approved, !busy {
                                Text(tr("workspace.downloadRetryHint"))
                                Button(tr("workspace.retryDownload")) { Task { await download() } }
                                    .accessibilityIdentifier("workspace.retryDownload")
                            } else if !busy, error != nil {
                                Button(tr("project.retry")) { Task { await loadQuote() } }
                            }
                            Spacer()
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .task { await loadQuote() }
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
        SFSafariViewController(url: URL(string: ContractCapabilities.ddClientPortalURL)!)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
