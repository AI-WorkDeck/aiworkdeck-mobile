// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

@MainActor @Observable
final class PersonalWorkspaceModel {
    private(set) var selectedTab = "capture"
    private(set) var pendingCalendarEventID: String?

    func selectTab(_ tab: String, cameraBusy: Bool) {
        guard !cameraBusy else { return }
        selectedTab = tab
    }

    /// The Reviews tab exists only while firm access is approved; if it goes away while selected, fall back to Capture.
    func firmTabAvailable(_ available: Bool) {
        if !available, selectedTab == "firm" { selectedTab = "capture" }
    }

    func requestCalendarEvent(_ id: String?, cameraBusy: Bool) {
        pendingCalendarEventID = id
        resumeCalendarNavigation(cameraBusy: cameraBusy)
    }

    func resumeCalendarNavigation(cameraBusy: Bool) {
        guard pendingCalendarEventID != nil else { return }
        selectTab("calendar", cameraBusy: cameraBusy)
    }

    func reminderEvent(cameraBusy: Bool) -> PersonalCalendarEvent? {
        guard !cameraBusy, selectedTab == "calendar", let id = pendingCalendarEventID else { return nil }
        return calendar?.events.first { $0.id == id }
    }

    func consumeReminder(cameraBusy: Bool) -> PersonalCalendarEvent? {
        guard let event = reminderEvent(cameraBusy: cameraBusy) else { return nil }
        pendingCalendarEventID = nil
        return event
    }

    var status: AssistantStatus?
    var calendar: PersonalCalendar?
    var messages: [PersonalMessage] = []
    var sources: [AssistantSource] = []
    var conversationID: String?
    var draft = ""
    var pending: PendingPersonalQuestion?
    var busy = false
    var loading = false
    var error: String?
    var calendarError: String?
    var desktopCopy: PersonalDesktopCopy?
    var copyBusy = false
    var service = PersonalWorkspaceService()
    private let storageScope = PersonalConversationStore.scope
    private var restored = false
    init() {
        if let saved = PersonalConversationStore.read(scope: storageScope) { conversationID = saved.conversationId; pending = saved.pending; draft = saved.pending?.message ?? ""; desktopCopy = saved.desktopCopy }
#if DEBUG
        if PersonalUITestSeed.isOn { service = PersonalUITestSeed.service() }
#endif
    }
    func load() async {
        guard !loading else { return }; loading = true
        defer { loading = false }
        await fetch()
        if !restored && status?.enabled == true { await restore() }
    }
    private func fetch() async {
        do {
            status = try await service.status(); error = nil
            if status?.consentEnabled == false { messages = []; sources = []; conversationID = nil; pending = nil; desktopCopy = nil; draft = ""; PersonalConversationStore.clear() }
        } catch is CancellationError { return } catch { self.error = userFacingMessage(for: error) }
        do {
            calendar = try await service.calendar(); calendarError = nil
            // Only a successful response can prove that the requested event is gone.
            if let id = pendingCalendarEventID, calendar?.events.contains(where: { $0.id == id }) == false {
                pendingCalendarEventID = nil
                if CalendarReminders.shared.selectedEventID == id { CalendarReminders.shared.selectedEventID = nil }
            }
            let allowed = calendar?.enabled == true && calendar?.canReadCloud == true
            if allowed && CalendarReminders.shared.enabled { await CalendarRemotePush.shared.prepare() }
            if !allowed { CalendarRemotePush.shared.clear() }
            CalendarReminders.shared.replace(allowed ? (calendar?.events ?? []) : [])
        } catch is CancellationError {} catch { calendarError = userFacingMessage(for: error) }
    }
    func send() async {
        guard !busy, status?.enabled == true else { return }
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        // Keep the same request UUID for retries, including after switching tabs.
        let question = pending?.message == message ? pending! : PendingPersonalQuestion(conversationId: conversationID, message: message)
        pending = question; save(); busy = true; error = nil
        defer { busy = false }
        do {
            let reply = try await service.ask(question)
            guard reply.requestId == question.requestId else { throw APIError(message: tr("error.badResponse")) }
            messages.append(PersonalMessage(role: "user", content: question.message, createdAt: question.requestId))
            messages.append(PersonalMessage(role: "assistant", content: reply.answer, createdAt: reply.requestId))
            conversationID = reply.conversationId; sources = reply.sources; pending = nil; draft = ""; save()
        } catch is CancellationError {} catch { self.error = userFacingMessage(for: error) }
    }
    private func save() { PersonalConversationStore.write(SavedPersonalConversation(conversationId: conversationID, pending: pending, desktopCopy: desktopCopy), scope: storageScope) }
    func newConversation() {
        guard !busy, !copyBusy, pending == nil else { return }
        messages = []; sources = []; conversationID = nil; desktopCopy = nil; draft = ""; save()
    }
    func queueDesktopCopy(_ target: PersonalCopyDestination) async throws {
        guard !busy, !copyBusy, pending == nil, let source = conversationID,
              let location = target.desktop, PersonalCopyDestination.eligible(location), let uid = location.projectUid else {
            throw APIError(message: tr("error.badResponse"))
        }
        copyBusy = true
        defer { copyBusy = false }
        let request = DesktopCopyRequest(sourceConversationId: source, targetProjectUid: uid, targetDeviceId: location.deviceId, targetProjectKey: location.key)
        if let previous = desktopCopy, previous.request.sourceConversationId == source,
           previous.request.targetDeviceId == request.targetDeviceId, previous.request.targetProjectKey == request.targetProjectKey,
           previous.request.targetProjectUid == uid, previous.receipt?.terminal != true {
            // A missing receipt may mean the server accepted a request whose response was lost.
        } else {
            let recent = try await service.desktopCopies(source)
            guard conversationID == source else { throw CancellationError() }
            if let prior = recent.first(where: { $0.targetProjectUid == uid && $0.targetDeviceId == location.deviceId && $0.targetProjectKey == location.key }), !prior.terminal {
                desktopCopy = PersonalDesktopCopy(request: prior.request, receipt: prior)
            } else { desktopCopy = PersonalDesktopCopy(request: request) }
        }
        save()
        try await submitDesktopCopy()
    }
    private func submitDesktopCopy() async throws {
        guard let value = desktopCopy else { return }
        let receipt = try await service.copyToDesktop(value.request)
        guard desktopCopy?.request == value.request, conversationID == value.request.sourceConversationId else { return }
        desktopCopy?.receipt = receipt; save()
    }
    func refreshDesktopCopy() async {
        guard let value = desktopCopy, !copyBusy else { return }
        copyBusy = true
        defer { copyBusy = false }
        do {
            let receipt = try await service.desktopCopyStatus(value.request)
            guard desktopCopy?.request == value.request else { return }
            desktopCopy?.receipt = receipt; error = nil; save()
        } catch is CancellationError {} catch { self.error = tr("personal.copy.unknown") }
    }
    func retryDesktopCopy() async {
        guard desktopCopy?.canRetry == true, !copyBusy, !busy else { return }
        copyBusy = true
        defer { copyBusy = false }
        if desktopCopy?.receipt?.terminal == true { desktopCopy?.request.requestId = UUID().uuidString.lowercased(); desktopCopy?.receipt = nil; save() }
        do { try await submitDesktopCopy(); error = nil }
        catch is CancellationError {} catch { self.error = tr("personal.copy.unknown") }
    }
    private func restore() async {
        guard !busy else { return }; busy = true
        defer { busy = false }
        do {
            if let question = pending {
                let reply = try await service.recover(question)
                let history = try await service.history(reply.conversationId)
                messages = history.messages; sources = reply.sources; conversationID = reply.conversationId; pending = nil; draft = ""; save()
            } else if let conversationID {
                messages = try await service.history(conversationID).messages
            }
            if desktopCopy == nil, let conversationID {
                if let latest = try? await service.desktopCopies(conversationID).first {
                    desktopCopy = PersonalDesktopCopy(request: latest.request, receipt: latest); save()
                }
            }
            restored = true
        } catch is CancellationError {} catch { self.error = userFacingMessage(for: error) }
    }
    func configure(_ feature: String, enabled: Bool) async {
        guard !loading, !busy else { return }; loading = true
        defer { loading = false }
        do {
            try await service.configure(feature, enabled: enabled)
            if feature == "assistant" && !enabled { messages = []; sources = []; conversationID = nil; pending = nil; desktopCopy = nil; draft = ""; PersonalConversationStore.clear() }
            await fetch()
        }
        catch { if feature == "calendar" { calendarError = userFacingMessage(for: error) } else { self.error = userFacingMessage(for: error) }; loading = false }
    }
}

struct PersonalWorkspaceView: View {
    @Environment(AppModel.self) private var account
    @State private var model = PersonalWorkspaceModel()
    @State private var reminders = CalendarReminders.shared
    @State private var firm = FirmPortal.shared
    @Environment(\.scenePhase) private var scenePhase
    private var cameraBusy: Bool {
        let camera = CameraService.shared
        return camera.isRecording || camera.isStartingRecording || camera.isCapturingPhoto
    }
    var body: some View {
        TabView(selection: Binding(get: { model.selectedTab }, set: { model.selectTab($0, cameraBusy: cameraBusy) })) {
            CaptureFlowView(isActive: model.selectedTab == "capture").tabItem { Label(tr("workspace.capture"), systemImage: "camera") }.tag("capture")
            PersonalCalendarView(model: model, cameraBusy: cameraBusy).tabItem { Label(tr("personal.calendar"), systemImage: "calendar") }.tag("calendar")
            AssistantView(model: model).tabItem { Label(tr("personal.assistant"), systemImage: "bubble.left.and.bubble.right") }.tag("assistant")
            // Firm review appears only for an account its firm has approved (docs/specs/2026-11-19-firm-review.md).
            if firm.access == .approved {
                FirmInboxView().tabItem { Label(tr("firm.tab"), systemImage: "doc.text") }.tag("firm")
                    .badge(firm.needsYouCount)
            }
        }
        .tint(T.LD.accentText)
        // Status bar and tab bar go dark with the viewfinder only; the other tabs, and Capture's audio mode, follow the system (POLISH M42, R2).
        .preferredColorScheme(model.selectedTab == "capture" && !account.captureAudioMode ? .dark : nil)
        .task { await model.load() }
        .task(id: account.account?.id) { await firm.restore(userID: account.account?.id) }
        .onChange(of: reminders.selectedEventID, initial: true) { _, value in
            model.requestCalendarEvent(value, cameraBusy: cameraBusy)
        }
        .onChange(of: cameraBusy) { _, value in model.resumeCalendarNavigation(cameraBusy: value) }
        .onChange(of: firm.access == .approved) { _, value in model.firmTabAvailable(value) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await model.load()
                    // Retry firm access that could not be established (offline launch, portal error).
                    if firm.scope == nil { await firm.restore(userID: account.account?.id) }
                    else { await firm.retry() }
                }
            }
        }
    }
}

private struct AssistantView: View {
    @Bindable var model: PersonalWorkspaceModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var showConsent = false
    @State private var presentedReport: PersonalAssistantReportModel?
    @State private var report: PersonalAssistantReportModel?
    @State private var showCopy = false
    @State private var copyCompleted = false
    @State private var copied = false
    @State private var showSettings = false
    @State private var showSubscription = false
    @State private var showBackup = false
    @FocusState private var inputFocused: Bool
    @State private var source: AssistantSource?
    @Environment(AppModel.self) private var account
    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let status = model.status, !status.enabled || !status.canUseCloud {
                    Text(status.canUseCloud ? tr("personal.assistantConsent") : tr(status.cloudAccess?.frozen == true ? "postpaid.restricted" : "personal.subscription")).font(.callout).foregroundStyle(T.LD.fgMuted)
                    if status.canUseCloud && !status.backupEnabled { Button(tr("backup.title")) { showBackup = true } }
                    if !status.canUseCloud && AccountRegion.current.billingEnabled && status.cloudAccess?.frozen != true {
                        Button(tr("subscription.store.title")) { showSubscription = true }
                    }
                    if !status.canUseCloud { Button(tr("settings.account")) { showSettings = true } }
                    if status.canUseCloud && status.backupEnabled { Button(tr("personal.turnOn")) { showConsent = true }.disabled(model.loading) }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if model.messages.isEmpty {
                            Text(tr("personal.ask")).font(.title3).foregroundStyle(T.LD.fg).padding(.vertical, 32)
                            if let status = model.status { Text(tr("personal.summaries", ["count": String(status.summaryCount)])).font(T.F.small()).foregroundStyle(T.LD.fgMuted) }
                        }
                        ForEach(model.messages) { message in
                            PersonalMessageView(message: message)
                        }
                        if !model.sources.isEmpty {
                            Text(tr("personal.sources")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                            ForEach(model.sources, id: \.self) { item in
                                // R2: each source is a hairline pill with a document icon (prototype .a-src).
                                Button { source = item } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc.text").font(T.F.small()).accessibilityHidden(true)
                                        Text(item.projectName).font(T.F.small()).foregroundStyle(T.LD.fg)
                                        if let date = PersonalDates.display(item.sourceUpdatedAt) { Text(date).font(T.F.micro()).foregroundStyle(T.LD.fgMuted) }
                                    }
                                    .padding(.horizontal, 16).frame(minHeight: 40)
                                    .overlay(Capsule().stroke(T.LD.rule, lineWidth: 1))
                                    .contentShape(Capsule())
                                }
                                .frame(minHeight: 44)
                            }
                        }
                        if model.busy { ProgressView(tr("personal.processing")) }
                    }
                }
                if let error = model.error { Text(error).font(.caption).foregroundStyle(T.LD.failedText); Button(tr("project.retry")) { Task { if model.pending != nil { await model.send() } else { await model.load() } } }.disabled(model.busy) }
                if let copy = model.desktopCopy {
                    VStack(alignment: .leading) {
                        Text(tr(copy.statusKey)).font(.caption).accessibilityIdentifier("personal.copyStatus")
                        HStack {
                            Button(tr("common.refresh")) { Task { await model.refreshDesktopCopy() } }.accessibilityIdentifier("personal.copyRefresh")
                            if copy.canRetry { Button(tr("project.retry")) { Task { await model.retryDesktopCopy() } }.accessibilityIdentifier("personal.copyRetry") }
                        }.disabled(model.copyBusy)
                    }
                }
                HStack(alignment: .bottom) {
                    TextField(tr("personal.askShort"), text: $model.draft, prompt: Text(tr("personal.askShort")).foregroundStyle(colorScheme == .dark ? T.D.fgMuted : T.L.fgMuted), axis: .vertical)
                        .foregroundStyle(colorScheme == .dark ? T.D.fg : T.L.fg)
                        .lineLimit(1...5).focused($inputFocused).disabled(model.busy).accessibilityIdentifier("personal.input")
                    Button(tr("personal.send")) { inputFocused = false; Task { await model.send() } }.disabled(model.busy || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.status?.enabled != true || model.status?.canUseCloud != true).accessibilityIdentifier("personal.send")
                }.padding(.horizontal, 16).padding(.vertical, 12)
                    // R2: a rounded field with a hairline edge (prototype .a-field).
                    .background(T.LD.field, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(T.LD.rule, lineWidth: 1))
                    .tint(T.LD.pillText)
            }
            .padding().background(T.LD.page).navigationTitle(tr("personal.assistant")).toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { AccountAvatar() }
                        .accessibilityLabel(tr("home.settings"))
                        .accessibilityIdentifier("personal.settings")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(tr("personal.copy.title")) { copied = false; showCopy = true }
                            .disabled(model.busy || model.copyBusy || model.pending != nil || model.conversationID == nil || model.messages.isEmpty)
                            .accessibilityIdentifier("personal.copyToProject")
                        Button(tr("personal.report.conversation")) {
                            if report == nil, let id = model.conversationID { report = PersonalAssistantReportModel(conversationID: id, service: model.service) }
                            presentedReport = report
                        }
                        .disabled(model.conversationID == nil || !model.messages.contains { $0.role == "assistant" })
                        .accessibilityIdentifier("personal.reportConversation")
                        Button(tr("personal.newChat")) { model.newConversation() }.disabled(model.busy || model.copyBusy || model.pending != nil)
                        if model.status?.enabled == true { Button(tr("personal.turnOff")) { Task { await model.configure("assistant", enabled: false) } }.disabled(model.loading || model.busy) }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(tr("personal.assistant")) }
                    .accessibilityIdentifier("personal.actions").tint(T.LD.pillText)
                }
            }
            .alert(tr("personal.assistant"), isPresented: $showConsent) {
                Button(tr("common.ok")) { Task { await model.configure("assistant", enabled: true) } }; Button(tr("common.cancel"), role: .cancel) {}
            } message: { Text(tr("personal.assistantConsent")) }
            .sheet(isPresented: $showCopy, onDismiss: { if copied { copyCompleted = true } }) {
                ConversationCopyView(model: model, files: account.workspaceFiles(), onClose: { showCopy = false }, onCloudCopied: { copied = true })
            }
            .sheet(item: $presentedReport) { report in
                PersonalAssistantReportView(model: report)
            }
            .onChange(of: model.conversationID) { _, _ in presentedReport = nil; report = nil }
            .alert(tr("personal.copy.success"), isPresented: $copyCompleted) { Button(tr("common.ok"), role: .cancel) {} }
            .sheet(isPresented: $showSettings, onDismiss: { Task { await model.load() } }) { SettingsView(onClose: { showSettings = false }).environment(account) }
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await model.load() } }) { SubscriptionView() }
            .sheet(isPresented: $showBackup, onDismiss: { Task { await model.load() } }) { BackupConsentView().environment(account) }
            .sheet(isPresented: Binding(get: { source != nil }, set: { if !$0 { source = nil } })) {
                if let source { NavigationStack { ProjectContentsView(project: source.project, client: account.workspaceFiles()).navigationTitle(source.projectName) } }
            }
        }
    }
}

private struct PersonalCalendarView: View {
    @Bindable var model: PersonalWorkspaceModel
    var cameraBusy: Bool
    @State private var days = 3
    @State private var project = ""
    @State private var showConsent = false
    @State private var reminders = CalendarReminders.shared
    @State private var notificationError = false
    @State private var showSettings = false
    @State private var showSubscription = false
    @State private var selected: PersonalCalendarEvent?
    @Environment(AppModel.self) private var account
    private var events: [PersonalCalendarEvent] { (model.calendar?.events ?? []).filter { $0.isWithin(days: days) && (project.isEmpty || $0.projectIdentity == project) }.sorted { ($0.dueDate + ($0.dueTime ?? "")) < ($1.dueDate + ($1.dueTime ?? "")) } }
    private var projects: [PersonalCalendarEvent] { var seen = Set<String>(); return (model.calendar?.events ?? []).filter { seen.insert($0.projectIdentity).inserted } }
    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let calendar = model.calendar, !calendar.enabled || !calendar.canReadCloud {
                        Text(calendar.canReadCloud ? tr("personal.calendarConsent") : tr(calendar.cloudAccess?.frozen == true ? "postpaid.restricted" : "personal.subscription"))
                        if !calendar.canReadCloud && AccountRegion.current.billingEnabled && calendar.cloudAccess?.frozen != true {
                            Button(tr("subscription.store.title")) { showSubscription = true }
                        }
                        if !calendar.canReadCloud { Button(tr("settings.account")) { showSettings = true } }
                        if calendar.canWriteCloud { Button(tr("personal.turnOn")) { showConsent = true }.disabled(model.loading) }
                    }
                    if model.calendar?.enabled == true {
                        Picker(tr("personal.calendar"), selection: $days) {
                            Text(tr("personal.today")).tag(1)
                            Text(tr("personal.nextDays", ["days": "3"])).tag(3)
                            Text(tr("personal.nextDays", ["days": "5"])).tag(5)
                        }.pickerStyle(.segmented)
                        Picker(tr("workspace.title"), selection: $project) {
                            Text(tr("personal.allProjects")).tag("")
                            ForEach(projects) { event in Text(event.projectName).tag(event.projectIdentity) }
                        }
                        Toggle(tr("personal.reminders"), isOn: Binding(get: { reminders.enabled }, set: { value in
                            Task { if value { notificationError = !((await reminders.allow())); reminders.replace(model.calendar?.events ?? []) } else { reminders.clear() } }
                        }))
                        if !CalendarRemotePush.shared.registered { Text(tr("personal.remindersHint")).font(.caption).foregroundStyle(T.LD.fgMuted) }
                        if notificationError { Text(tr("personal.remindersUnavailable")).font(.caption).foregroundStyle(T.LD.failedText) }
                        if model.calendar?.isTruncated == true { Text(tr("personal.calendarTruncated")).font(.caption).foregroundStyle(T.LD.fgMuted) }
                        if events.isEmpty { Text(tr("personal.noEvents")).foregroundStyle(T.LD.fgMuted) }
                        ForEach(events) { event in
                            Button { selected = event } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(event.title).font(.headline).foregroundStyle(T.LD.fg)
                                    Text(event.dueDate + " " + (event.dueTime ?? "") + " · " + event.timeZone).font(.caption)
                                    Text(event.projectName).font(.caption).foregroundStyle(T.LD.fgMuted)
                                }.padding(.vertical, 6)
                            }.id(event.id)
                        }
                    }
                    if let error = model.calendarError { Text(error).foregroundStyle(T.LD.failedText); Button(tr("project.retry")) { Task { await model.load() } } }
                    if model.loading { ProgressView() }
                    if let sync = PersonalDates.display(model.calendar?.syncedAt) { Text(sync).font(.caption2).foregroundStyle(T.LD.fgMuted) }
                }
                .listRowBackground(T.LD.surface)
            }.paperList()
            .navigationTitle(tr("personal.calendar"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { AccountAvatar() }
                        .accessibilityLabel(tr("home.settings"))
                        .accessibilityIdentifier("personal.settings")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button(tr("common.refresh")) { Task { await model.load() } }.disabled(model.loading)
                        if model.calendar?.enabled == true { Button(tr("personal.turnOff")) { Task { await model.configure("calendar", enabled: false); reminders.clear() } }.disabled(model.loading) }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(tr("personal.calendar")) }
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: { Task { await model.load() } }) { SettingsView(onClose: { showSettings = false }).environment(account) }
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await model.load() } }) { SubscriptionView() }
            .refreshable { await model.load() }
            .alert(tr("personal.calendar"), isPresented: $showConsent) {
                Button(tr("common.ok")) { Task { await model.configure("calendar", enabled: true) } }; Button(tr("common.cancel"), role: .cancel) {}
            } message: { Text(tr("personal.calendarConsent")) }
            .task(id: model.selectedTab == "calendar" ? model.pendingCalendarEventID : nil) {
                guard model.selectedTab == "calendar", model.pendingCalendarEventID != nil,
                      model.reminderEvent(cameraBusy: cameraBusy) == nil else { return }
                await model.load()
            }
            // Keep the ID while an existing sync is loading. A hidden calendar must
            // neither consume the notification nor present its sheet over the camera.
            .onChange(of: model.reminderEvent(cameraBusy: cameraBusy)?.id, initial: true) { _, id in
                guard id != nil, let event = model.consumeReminder(cameraBusy: cameraBusy) else { return }
                selected = event
                if reminders.selectedEventID == event.id { reminders.selectedEventID = nil }
            }
            .sheet(item: $selected) { event in
                NavigationStack {
                    List {
                        Group {
                            Text(event.title).font(.title2)
                            Text(event.dueDate + " " + (event.dueTime ?? "") + " · " + event.timeZone)
                            Text(event.projectName)
                            ForEach(event.files, id: \.fileId) { file in Text(file.fileName) }
                            NavigationLink(tr("project.files")) { ProjectContentsView(project: event.project, client: account.workspaceFiles()).navigationTitle(event.projectName) }
                        }
                        .listRowBackground(T.LD.surface)
                    }.paperList()
                    .toolbar { Button(tr("common.close")) { selected = nil } }
                }
            }
        }
    }
}

/// One account entry on each main screen, with the signed-in avatar when available.
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        AsyncImage(url: URL(string: model.account?.avatarUrl ?? "")) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "person.crop.circle").resizable().scaledToFit()
        }
        .frame(width: 28, height: 28).clipShape(Circle())
        .frame(width: T.touchMin, height: T.touchMin)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}
