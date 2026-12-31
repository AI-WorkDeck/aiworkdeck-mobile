import SwiftUI

/// 上传队列。存在的理由只有一个：**出事的时候能看懂、能自救。**
/// 只给一个红点，用户既不知道该重试还是该找人，也不知道是自己网络的问题还是我们的问题。
///
/// 汇总全部项目和未归类资料；切换采集目标不改变这里的范围。
struct QueueView: View {
    @Environment(AppModel.self) private var model
    var onClose: () -> Void
    @State private var selectedID: UUID?
    @State private var lastDisplayedID: UUID?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var projectAction: ProjectAction?
    @State private var copiedHashID: UUID?
    @State private var opening: CloudOpening?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private struct ProjectAction: Identifiable {
        let item: CaptureItem
        let kind: Kind
        enum Kind { case move, copy, file }
        var id: UUID { item.id }
        var titleKey: String {
            switch kind { case .move: "library.move"; case .copy: "queue.copy"; case .file: "library.assign" }
        }
        var hintKey: String {
            if kind == .copy || (kind == .file && !item.canMoveToProject) { return "queue.copyHint" }
            return kind == .file || item.canMoveToProject ? "library.moveHint" : "queue.moveHint"
        }
    }

    private var scoped: [CaptureItem] { model.items }
    private var sections: QueueSections { QueueSections.of(scoped, hold: model.uploadHolds()) }

    @Environment(\.colorScheme) private var colorScheme
    private var onDark: Bool { colorScheme == .dark }

    var body: some View {
        GeometryReader { geometry in
            let wide = horizontalSizeClass == .regular && geometry.size.width >= 700 &&
                geometry.size.width > geometry.size.height && !dynamicTypeSize.isAccessibilitySize
            NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
                let sections = sections
                let isEmpty = [sections.failed, sections.unassigned, sections.held, sections.active, sections.staged, sections.landed].allSatisfy(\.isEmpty)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if model.hiddenCaptures.verifying > 0 {
                            StatusLine(text: tr("library.hiddenVerifying", ["n": String(model.hiddenCaptures.verifying)]),
                                       retry: { Task { await model.verifyAccount() } }, retryID: "queue.verifyAccount")
                                .padding(.horizontal, T.Sp.s5)
                                .padding(.vertical, T.Sp.s3)
                        }
                        if !sections.failed.isEmpty { section(tr("queue.section.failed"), sections.failed, tint: T.LD.danger) }
                        if !sections.unassigned.isEmpty { section(tr("library.unknownProject"), sections.unassigned, tint: T.LD.fgMuted) }
                        if !sections.held.isEmpty { section(tr("where.waiting"), sections.held, tint: T.LD.fgMuted) }
                        if !sections.active.isEmpty { section(tr("queue.section.uploading"), sections.active, tint: T.LD.warning) }
                        if !sections.staged.isEmpty { section(tr("queue.section.staged"), sections.staged, tint: T.LD.moving) }
                        if !sections.landed.isEmpty { section(tr("queue.section.landed"), sections.landed, tint: T.LD.arrived) }
                    }
                    .padding(.bottom, T.Sp.s6)
                }
                .overlay { if isEmpty && model.hiddenCaptures.verifying == 0 { empty } }
                .safeAreaInset(edge: .top, spacing: 0) { errorLine }
                .background(T.LD.page.ignoresSafeArea())
                .foldAwareSidebarWidth(in: geometry, minimum: 280, ideal: 340)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(tr("queue.title")).font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg)
                            Text(tr("queue.allProjects")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                                .accessibilityIdentifier("queue.scope")
                        }
                        .lineLimit(1)
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        SheetCloseButton(action: onClose).accessibilityIdentifier("queue.close")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if sections.failed.contains(where: { $0.archiveMove == nil }) || sections.held.contains(where: { canRetry($0, model.uploadHold($0)) }) {
                            Button(tr("queue.retryAll")) { model.retryFailedUploads() }
                        }
                    }
                }
            } detail: {
                Group {
                    if let item = scoped.first(where: { $0.id == (selectedID ?? (wide ? nil : lastDisplayedID)) }) {
                        details(item)
                    } else if wide {
                        GateState(message: tr("queue.chooseItem")) { EmptyView() }
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Beside the list one line is enough; the narrow page covers the list, so it needs its own.
                .safeAreaInset(edge: .top, spacing: 0) { if !wide || columnVisibility == .detailOnly { errorLine } }
                .background(T.LD.groupedPage.ignoresSafeArea())
                .onChange(of: selectedID, initial: true) { _, id in if let id { lastDisplayedID = id } }
                .navigationBarBackButtonHidden()
                .navigationTitle(tr("queue.details"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            selectedID = nil
                            compactColumn = .sidebar
                            columnVisibility = .all
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .accessibilityLabel(tr("common.back"))
                        .accessibilityIdentifier("queue.back")
                    }
                }
            }
            .navigationSplitViewStyle(.automatic)
            .environment(\.horizontalSizeClass, wide ? .regular : .compact)
            // Compact navigation uses compactColumn. Hiding the sidebar there
            // can be written back by UIKit after the window expands again.
            .onChange(of: wide, initial: true) { _, _ in
                columnVisibility = .all
            }
        }
        .tint(T.LD.accentText)
        .sheet(item: $projectAction) { action in
            ProjectPickerView(onClose: { projectAction = nil }, onSelect: { target in
                switch action.kind {
                case .copy:
                    let copy = try await model.copy(action.item, to: target)
                    selectedID = queueSelection(selectedID, after: action.item.id, carrier: copy.id, copied: true)
                    compactColumn = .detail
                case .move: try await model.move(action.item, to: target)
                case .file:
                    let carrier = try await model.assign(action.item, to: target)
                    selectedID = queueSelection(selectedID, after: action.item.id, carrier: carrier.id, copied: false)
                }
            }, titleKey: action.titleKey, hintKey: action.hintKey, purpose: action.kind == .file ? .assign : .relocate)
                .environment(model)
        }
        .alert(model.retryPrompt?.title ?? "", isPresented: Binding(
            get: { model.retryPrompt != nil }, set: { if !$0 { model.dismissRetryPrompt() } }
        ), presenting: model.retryPrompt) { prompt in
            Button(tr("queue.confirmUpload")) { Task { await model.confirmRetry(prompt) } }
            Button(tr("common.cancel"), role: .cancel) { model.dismissRetryPrompt() }
        } message: { prompt in
            Text(prompt.text)
        }
        .cloudOpeningSheet($opening, model: model)
        .onAppear { model.showsQueue = true }
        .onDisappear { model.leaveQueue() }
        .task { await model.refreshBackupConsent(promptIfNeeded: false) }
        .task {
            while !Task.isCancelled {
                model.checkDelivered()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    /// What went wrong with a retry, on the page itself: nothing else is visible while the queue is open.
    @ViewBuilder
    private var errorLine: some View {
        VStack(spacing: 0) {
            if let down = MaintenanceState.shared.line {
                StatusLine(text: down, retry: { model.probeMaintenance() }, retryID: "queue.maintenance.retry")
                    .accessibilityIdentifier("queue.maintenance")
                    .padding(.horizontal, T.Sp.s5)
                    .padding(.vertical, T.Sp.s2)
                    .background(T.LD.raised)
            }
            if let error = model.lastError, !Maintenance.shared.isLine(error) {
                HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
                    StatusLine(text: error, isError: true).accessibilityIdentifier("queue.error")
                    Button(tr("common.close")) { model.lastError = nil }
                        .buttonStyle(TextButtonStyle(font: T.F.body()))
                        .accessibilityIdentifier("queue.error.close")
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.vertical, T.Sp.s2)
                .background(T.LD.raised)
            }
        }
    }

    /// One transfer: what it is and where it is, then the facts as rows, the actions, and the fingerprint last.
    private func details(_ item: CaptureItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: T.Sp.s6) {
                preview(item)
                VStack(alignment: .leading, spacing: T.Sp.s1) {
                    ForEach(Array(queueDetailLines(item, hold: model.uploadHold(item)).enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(index == 0 ? T.F.title() : T.F.body()).foregroundStyle(index == 0 ? T.LD.fg : T.LD.fgMuted)
                            .accessibilityIdentifier(index == 0 ? "queue.selectedStatus" : "queue.selectedDetail")
                    }
                    if item.state == .uploading {
                        Group {
                            if item.progress < 1 {
                                ProgressView(value: item.progress.isFinite ? max(0, min(item.progress, 1)) : 0)
                            } else {
                                ProgressView()
                            }
                        }
                        .tint(T.LD.moving)
                        .padding(.top, T.Sp.s2)
                        Text(tr("organize.uploading")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                    }
                }
                .padding(.horizontal, T.Sp.s1)

                GroupedSection(footnote: expiry(item)) {
                    if let project = item.shownProject {
                        ValueRow(title: tr("project.eyebrow"), value: project.name)
                    }
                    ValueRow(title: tr(item.kind == .audio ? "details.recordedAt" : "details.capturedAt"),
                             value: item.capturedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(L10n.formatLocale)))
                    if let organization = CaptureOrganizationStore.result(id: item.effectiveClientMediaId) {
                        organizationRow(organization)
                    }
                }

                actions(item)

                // 文件指纹只在详情里出现，并说明用途，支持一键复制。
                VStack(alignment: .leading, spacing: T.Sp.s2) {
                    HStack {
                        Text(tr("details.fingerprint")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                        Spacer(minLength: T.Sp.s2)
                        Button {
                            UIPasteboard.general.string = item.manifest.sha256
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            let id = item.id
                            copiedHashID = id
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                if copiedHashID == id { copiedHashID = nil }
                            }
                        } label: {
                            Image(systemName: copiedHashID == item.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(copiedHashID == item.id ? T.LD.accentText : T.LD.fgMuted)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("personal.copy"))
                    }
                    .padding(.horizontal, T.Sp.s4)
                    GroupCard {
                        Text(item.manifest.sha256).font(T.F.mono(13)).foregroundStyle(T.LD.fg)
                            .textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                            .padding(T.Sp.s4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, T.Sp.s4)
            .padding(.top, T.Sp.s5)
            .padding(.bottom, T.Sp.s10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityIdentifier("queue.detail." + item.id.uuidString)
    }

    /// Photos and videos show their frame; a recording has no picture, so a quiet block with the waveform symbol.
    @ViewBuilder
    private func preview(_ item: CaptureItem) -> some View {
        Group {
            if item.kind == .audio {
                Image(systemName: "waveform")
                    .font(T.F.display())
                    .foregroundStyle(T.LD.fgMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(T.LD.raised)
                    .accessibilityHidden(true)
            } else {
                EvidenceThumb(item: item, onDark: onDark)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: item.kind == .audio ? 120 : 200)
        .clipShape(RoundedRectangle(cornerRadius: T.R.lg, style: .continuous))
    }

    private func expiry(_ item: CaptureItem) -> String? {
        guard item.state == .uploaded,
              let date = model.cloudExpiry[item.effectiveClientMediaId.uuidString.lowercased()] else { return nil }
        return tr("queue.expiresOn", ["date": Self.monthDay(date)])
    }

    private func organizationRow(_ organization: CaptureOrganization) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(organization.caption).font(T.F.lead()).foregroundStyle(T.LD.fg)
            if let name = organization.archiveName ?? organization.fileName, organization.state == "ready" {
                Text(name).font(T.F.body()).foregroundStyle(T.LD.fgMuted).textSelection(.enabled)
            }
            if !organization.tags.isEmpty {
                Text(organization.tags.joined(separator: " · ")).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
            }
        }
        .padding(.horizontal, T.Sp.s4)
        .padding(.vertical, T.Sp.s3)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .rowSeparator()
    }

    /// Move, copy, a pending move and a failed upload. Each state keeps its words; only the layout changed.
    @ViewBuilder
    private func actions(_ item: CaptureItem) -> some View {
        let move = item.archiveMove.flatMap { $0.status != .done ? $0 : nil }
        VStack(alignment: .leading, spacing: T.Sp.s3) {
            let hold = model.uploadHold(item)
            if let hold {
                StatusLine(text: tr(hold.messageKey), isError: hold == .otherAccount).padding(.horizontal, T.Sp.s4)
                    .accessibilityIdentifier("queue.hold")
            }
            if let error = item.lastError, item.state == .failed, item.archiveMove == nil {
                StatusLine(text: error, isError: true).padding(.horizontal, T.Sp.s4)
            }
            if canRetry(item, hold) && (item.lastError != nil || hold == .confirmAccount || hold == .verifyingAccount || hold == .organizing) {
                Button(tr("project.retry")) { model.retry(item) }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("queue.retrySelected")
            }
            if let move {
                VStack(alignment: .leading, spacing: T.Sp.s2) {
                    Label(move.target.name, systemImage: "arrow.forward")
                        .font(T.F.lead()).foregroundStyle(T.LD.fg)
                        .accessibilityIdentifier("queue.moveTarget")
                    if move.accountBinding != ArchiveMoveAccount.current?.binding {
                        StatusLine(text: tr("queue.moveAccountChanged"), isError: true)
                    }
                    if let error = move.lastError { StatusLine(text: error, isError: true) }
                }
                .padding(.horizontal, T.Sp.s4)
                // Waiting targets can outlive relay TTL; explicitly retry the same request.
                Button(tr("queue.moveRetry")) { model.retry(item) }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(move.accountBinding != ArchiveMoveAccount.current?.binding)
                    .accessibilityIdentifier("queue.moveRetry")
            }
            if offersFiling(item) || offersCopy(item) { GroupedSection(footnote: item.moveBlocksMutation ? tr("queue.moveHint") : nil) {
                if offersFiling(item) {
                    NavRow(title: tr("library.assign")) { projectAction = ProjectAction(item: item, kind: .file) }
                        .accessibilityIdentifier("queue.move")
                    if let entry = model.cloudOpening {
                        NavRow(title: tr("queue.openCloudStorage")) { opening = entry }
                            .accessibilityIdentifier("queue.openCloudStorage")
                    }
                } else {
                    if item.canMoveToProject || item.canRequestArchiveMove {
                        NavRow(title: tr("library.move")) { projectAction = ProjectAction(item: item, kind: .move) }
                            .accessibilityIdentifier("queue.move")
                    }
                    NavRow(title: tr("queue.copy")) { projectAction = ProjectAction(item: item, kind: .copy) }
                        .disabled(item.moveBlocksMutation)
                        .opacity(item.moveBlocksMutation ? 0.4 : 1)
                        .accessibilityIdentifier("queue.copy")
                }
            } }
        }
    }

    private func section(_ title: String, _ items: [CaptureItem], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            FlatSectionLabel(text: title, trailing: "\(items.count)", trailingColor: tint)

            ForEach(items) { item in
                HStack(spacing: 0) {
                    Button {
                        selectedID = item.id
                        compactColumn = .detail
                    } label: { row(item) }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("queue.item." + item.id.uuidString)
                    .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                    if offersFiling(item) {
                        Button(tr("library.assign")) { projectAction = ProjectAction(item: item, kind: .file) }
                            .buttonStyle(TextButtonStyle(font: T.F.body()))
                            .accessibilityIdentifier("queue.assign." + item.id.uuidString)
                            .padding(.trailing, T.Sp.s5)
                    } else if canRetry(item, model.uploadHold(item)) {
                        Button(tr("project.retry")) { model.retry(item) }
                            .buttonStyle(TextButtonStyle(font: T.F.body()))
                            .padding(.trailing, T.Sp.s5)
                    }
                }
                .background(selectedID == item.id ? T.LD.selection : Color.clear)
                .contextMenu { projectActions(item) }
                .flatRowSeparator(inset: T.Sp.s5 + 44 + T.Sp.s3)
            }
        }
    }

    private func row(_ item: CaptureItem) -> some View {
        HStack(alignment: .center, spacing: T.Sp.s3) {
            EvidenceThumb(item: item, onDark: onDark)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: T.R.sm, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: T.Sp.s2) {
                    StatusDot(item: item, hold: model.uploadHold(item), state: item.queueState, size: 6, onDark: onDark)
                    Text(queueTitle(item, hold: model.uploadHold(item)))
                        .font(T.F.lead())
                        .foregroundStyle(T.LD.fg)
                        .lineLimit(1)
                    Spacer(minLength: T.Sp.s2)
                    Text(RelativeTime.clock(item.capturedAt))
                        .font(T.F.body())
                        .monospacedDigit()
                        .foregroundStyle(T.LD.fgMuted)
                }

                let projectSubtitle = item.shownProject?.name ?? tr("library.unknownProject")
                Text(projectSubtitle)
                    .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                    .lineLimit(1)
                    .accessibilityLabel(item.shownProject?.name ?? tr("library.unknownProject"))
                    .accessibilityIdentifier("queue.project." + item.id.uuidString)
                if let hint = item.unassignedHint { Text(hint).font(T.F.small()).foregroundStyle(T.LD.fgMuted) }

                if item.state == .uploading {
                    ProgressView(value: max(item.progress, 0.05))
                        .tint(T.LD.moving)
                        .padding(.top, T.Sp.s1)
                }

                // 失败原因照实显示。区分「你的网络」与「我们这边」，
                // 用户才知道是该换个地方重试还是该找人。
                if let err = item.queueError {
                    Text(err)
                        .font(T.F.small())
                        .foregroundStyle(T.LD.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // dev-board#2949: say why a capture is held for its account instead of leaving it looking stuck.
                if let hold = model.uploadHold(item) {
                    Text(tr(hold.messageKey))
                        .font(T.F.small())
                        .foregroundStyle(hold == .otherAccount ? T.LD.danger : T.LD.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 中转区不是网盘：到期未被桌面端取走就会被清理。
                // 只在还剩不到 3 天时说话，平时不打扰。
                if item.state == .uploaded,
                   let exp = model.cloudExpiry[item.effectiveClientMediaId.uuidString.lowercased()],
                   exp.timeIntervalSinceNow < 3 * 86_400 {
                    Text(tr("queue.expiresOn", ["date": Self.monthDay(exp)]))
                        .font(T.F.small())
                        .foregroundStyle(T.LD.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Chevron()
        }
        .padding(.horizontal, T.Sp.s5)
        .padding(.vertical, T.Sp.s3)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A capture with no recorded account is retried to confirm its account, one waiting for the account to be
    /// verified to verify it again; a failed one unless it is another account's.
    private func canRetry(_ item: CaptureItem, _ hold: UploadHold?) -> Bool {
        guard item.archiveMove == nil else { return false }
        return hold == .confirmAccount || hold == .verifyingAccount || hold == .organizing || (item.state == .failed && hold != .otherAccount)
    }

    private static func monthDay(_ d: Date) -> String {
        // 模板而不是写死「M月d日」：中文出「9月12日」，英文出「Sep 12」，跟着界面语言走。
        let f = DateFormatter()
        f.locale = L10n.formatLocale
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f.string(from: d)
    }

    /// Nothing in the queue: the empty block (spec 2.7), aligned with Android (`library.empty` + `queue.emptyHint`).
    private var empty: some View {
        GateState(title: tr("library.empty"), message: tr("queue.emptyHint")) { EmptyView() }
    }

    @ViewBuilder
    private func projectActions(_ item: CaptureItem) -> some View {
        if offersFiling(item) {
            Button { projectAction = ProjectAction(item: item, kind: .file) } label: {
                Label(tr("library.assign"), systemImage: "folder")
            }.accessibilityIdentifier("queue.move")
        } else {
            if item.canMoveToProject || item.canRequestArchiveMove {
                Button { projectAction = ProjectAction(item: item, kind: .move) } label: {
                    Label(tr("library.move"), systemImage: "folder")
                }.accessibilityIdentifier("queue.move")
            }
            Button { projectAction = ProjectAction(item: item, kind: .copy) } label: {
                Label(tr("queue.copy"), systemImage: "doc.on.doc")
            }.disabled(item.moveBlocksMutation).accessibilityIdentifier("queue.copy")
        }
    }
}
