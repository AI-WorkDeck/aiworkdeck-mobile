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
    /// Read before a status or calendar without cloud access is shown, for its sentence and its buttons.
    var postpaidEntry = PostpaidEntry.unknown
    var messages: [PersonalMessage] = []
    var sources: [AssistantSource] = []
    var conversationID: String?
    var draft = ""
    var pending: PendingPersonalQuestion?
    /// The shown question whose request failed: it stays in the list with "Not sent" and Retry (same request id).
    var failedRequestID: String?
    /// What the server said about that failure, when it is something the user can act on (quota, access, rate limit).
    var failedReason: String?
    var busy = false
    var loading = false
    var error: String?
    var calendarError: String?
    var desktopCopy: PersonalDesktopCopy?
    var copyBusy = false
    var service: PersonalWorkspaceService
    var readPostpaidEntry: () async -> PostpaidEntry = { await API.shared.billingEntry() }
    private let storageScope = PersonalConversationStore.scope
    private var restored = false
    init(service: PersonalWorkspaceService = PersonalWorkspaceService()) {
        // Views start over with a new model after the account or site changes; a late request of this one must not follow.
        self.service = service.bound()
        // A question still waiting after a relaunch shows as its bubble (recovered in `restore`), not as text in the field.
        if let saved = PersonalConversationStore.read(scope: storageScope) { conversationID = saved.conversationId; pending = saved.pending; desktopCopy = saved.desktopCopy }
        if let pending { showQuestion(pending) }
#if DEBUG
        if PersonalUITestSeed.isOn { self.service = PersonalUITestSeed.service() }
#endif
    }
    func load() async {
        guard !loading else { return }; loading = true
        defer { loading = false }
        await fetch()
        if !restored && status?.enabled == true { await restore() }
    }
    private func fetch() async {
        var entry = PostpaidEntry.unknown
        do {
            let next = try await service.status()
            if !next.canUseCloud { await learnEntry(&entry) }
            status = next; error = nil
            if status?.consentEnabled == false && status?.reconfirmRequired != true { messages = []; sources = []; conversationID = nil; pending = nil; failedRequestID = nil; failedReason = nil; desktopCopy = nil; draft = ""; PersonalConversationStore.clear() }
        } catch is CancellationError { return } catch { self.error = userFacingMessage(for: error) }
        do {
            let next = try await service.calendar()
            if !next.canReadCloud { await learnEntry(&entry) }
            calendar = next; calendarError = nil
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
    /// Reads the kind of account at most until it is known in this load. A failed read never replaces a known kind;
    /// another account or region starts with a new model.
    private func learnEntry(_ entry: inout PostpaidEntry) async {
        guard entry == .unknown else { return }
        entry = await readPostpaidEntry()
        if entry != .unknown { postpaidEntry = entry }
    }
    /// Waiting for the answer to the question at the end of the list (drawn as the thinking line).
    var thinking: Bool { busy && pending != nil && failedRequestID == nil }

    /// Optimistic send (spec 3, C7): the field clears and the question appears at once; the request keeps its UUID
    /// (persisted as `pending`) so Retry and recovery after a relaunch never ask twice. `text` sends a suggestion.
    func send(_ text: String? = nil) async {
        guard !busy, status?.enabled == true else { return }
        let message = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        // Keep the same request UUID for retries, including after switching tabs.
        let question = pending?.message == message ? pending! : PendingPersonalQuestion(conversationId: conversationID, message: message)
        if text == nil { draft = "" }
        // A different question replaces one that was never answered.
        if let old = pending, old.requestId != question.requestId { messages.removeAll { $0.role == "user" && $0.createdAt == old.requestId } }
        showQuestion(question)
        pending = question; failedRequestID = nil; failedReason = nil; save(); busy = true; error = nil
        defer { busy = false }
        do {
            let reply = try await service.ask(question)
            guard reply.requestId == question.requestId else { throw APIError(message: tr("error.badResponse")) }
            messages.append(PersonalMessage(role: "assistant", content: reply.answer, createdAt: reply.requestId))
            conversationID = reply.conversationId; sources = reply.sources; pending = nil; save()
        } catch { failedRequestID = question.requestId; failedReason = Self.failureReason(error) }
    }
    /// A reason worth showing under "Not sent": a message the server or the access check gave for this account.
    /// Transport failures and generic texts give nil, since "Not sent" and Retry already say everything.
    static func failureReason(_ error: Error) -> String? {
        guard !(error is CancellationError), let known = error as? UserFacingError,
              let text = known.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let generic = Set(["error.network", "error.unreachable", "error.badResponse", "error.generic"].map { tr($0) })
        return generic.contains(text) ? nil : text
    }
    /// Sends the question that was not sent again, with the same request id.
    func retry() async {
        guard let pending else { return }
        await send(pending.message)
    }
    private func showQuestion(_ question: PendingPersonalQuestion) {
        guard !messages.contains(where: { $0.role == "user" && $0.createdAt == question.requestId }) else { return }
        messages.append(PersonalMessage(role: "user", content: question.message, createdAt: question.requestId))
    }
    private func save() { PersonalConversationStore.write(SavedPersonalConversation(conversationId: conversationID, pending: pending, desktopCopy: desktopCopy), scope: storageScope) }
    func newConversation() {
        guard !busy, !copyBusy, pending == nil else { return }
        messages = []; sources = []; conversationID = nil; desktopCopy = nil; failedRequestID = nil; failedReason = nil; draft = ""; save()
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
                showQuestion(question); failedRequestID = nil; failedReason = nil
                do {
                    let reply = try await service.recover(question)
                    let history = try await service.history(reply.conversationId)
                    messages = history.messages; sources = reply.sources; conversationID = reply.conversationId; pending = nil; save()
                } catch {
                    // Still unanswered: show the earlier turns if they load, and the question with Retry (same id).
                    if let conversationID, let history = try? await service.history(conversationID) { messages = history.messages; showQuestion(question) }
                    failedRequestID = question.requestId; failedReason = Self.failureReason(error)
                    return
                }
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
            if feature == "assistant" { status = try await service.configureAssistant(enabled: enabled); error = nil }
            else { _ = try await service.configureCalendar(enabled: enabled) }
            if feature == "assistant" && !enabled { messages = []; sources = []; conversationID = nil; pending = nil; failedRequestID = nil; failedReason = nil; desktopCopy = nil; draft = ""; PersonalConversationStore.clear() }
            await fetch()
        }
        catch is CancellationError {}
        catch { if feature == "calendar" { calendarError = userFacingMessage(for: error) } else { self.error = userFacingMessage(for: error) }; loading = false }
    }
}

struct PersonalWorkspaceView: View {
    @Environment(AppModel.self) private var account
    @State private var model = PersonalWorkspaceModel()
    @State private var reminders = CalendarReminders.shared
    @State private var firm = FirmPortal.shared
    @Environment(\.scenePhase) private var scenePhase
    private var assistants: AssistantsModel { account.assistants }
    private var cameraBusy: Bool {
        let camera = CameraService.shared
        return camera.isRecording || camera.isStartingRecording || camera.isCapturingPhoto
    }
    var body: some View {
        TabView(selection: Binding(get: { model.selectedTab }, set: { model.selectTab($0, cameraBusy: cameraBusy) })) {
            CaptureFlowView(isActive: model.selectedTab == "capture").tabItem { Label(tr("workspace.capture"), systemImage: "camera") }.tag("capture")
            PersonalCalendarView(model: model, cameraBusy: cameraBusy).tabItem { Label(tr("personal.calendar"), systemImage: "calendar") }.tag("calendar")
            AssistantsTab(area: assistants, personal: model).tabItem { Label(tr("assistants.tab"), systemImage: "bubble.left.and.bubble.right") }.tag("assistant")
                .badge(assistants.badge)
            // Firm review appears only for an account its firm has approved (docs/specs/2026-11-19-firm-review.md).
            if firm.access == .approved {
                FirmInboxView().tabItem { Label(tr("firm.tab"), systemImage: "doc.text") }.tag("firm")
                    .badge(firm.needsYouCount)
            }
        }
        .tint(T.LD.accentText)
        // Capture workbench (photo, video, and audio) stays uniformly dark so mode switches never flash white.
        .preferredColorScheme(model.selectedTab == "capture" ? .dark : nil)
        .task { await model.load() }
        .task { await assistants.refresh() }
        .onChange(of: model.selectedTab == "assistant" && scenePhase == .active, initial: true) { _, visible in assistants.setVisible(visible) }
        // Keyed on the account generation, not the id: the id of a restored session changes from 0 to the real one when
        // its details arrive (AppModel.refreshAccount), and that must not reset the Reviews tab under the user.
        .task(id: account.accountGeneration) { await firm.restore(userID: account.account?.id) }
        .onChange(of: account.account?.id) { _, id in
            if (id ?? 0) > 0, firm.scope == nil { Task { await firm.restore(userID: id) } }
        }
        .onChange(of: reminders.selectedEventID, initial: true) { _, value in
            model.requestCalendarEvent(value, cameraBusy: cameraBusy)
        }
        .onChange(of: cameraBusy) { _, value in model.resumeCalendarNavigation(cameraBusy: value) }
        .onChange(of: firm.access == .approved) { _, value in model.firmTabAvailable(value) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await assistants.refresh() }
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

/// The cloud assistant. The whole tab when the assistants area is not available; otherwise the last row of its list opens it.
struct AssistantView: View {
    @Bindable var model: PersonalWorkspaceModel
    /// Opened from the list: the list's navigation stack is already around it.
    var embedded = false
    @State private var showConsent = false
    @State private var reconfirmDismissed = false
    @State private var presentedReport: PersonalAssistantReportModel?
    @State private var report: PersonalAssistantReportModel?
    @State private var showCopy = false
    @State private var copyCompleted = false
    @State private var copied = false
    @State private var showSettings = false
    @State private var showSubscription = false
    @State private var showBackup = false
    @State private var sendTick = 0
    @FocusState private var inputFocused: Bool
    @State private var source: AssistantSource?
    @Environment(AppModel.self) private var account
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Not enabled, or no cloud access: the gate replaces the conversation and the composer is hidden.
    private var gated: Bool { model.status.map { !$0.enabled || !$0.canUseCloud } ?? false }
    private var canSend: Bool {
        !model.busy && model.status?.enabled == true && model.status?.canUseCloud == true
            && !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        if embedded { content } else { NavigationStack { content } }
    }

    private var content: some View {
        Group {
            VStack(spacing: 0) {
                if let status = model.status, gated {
                    gate(status)
                    if let error = model.error {
                        StatusLine(text: error, isError: true, retry: { Task { await model.load() } }, retryID: "personal.gateRetry")
                            .padding(.horizontal, T.Sp.s5)
                            .padding(.bottom, T.Sp.s3)
                    }
                } else {
                    if let error = model.error {
                        StatusLine(text: error, isError: true, retry: { Task { await model.load() } }, retryID: "personal.gateRetry")
                            .padding(.horizontal, T.Sp.s5)
                            .padding(.top, T.Sp.s3)
                    }
                    if model.messages.isEmpty && !model.thinking {
                        empty
                    } else {
                        conversation
                    }
                    footer
                }
            }
            .background(T.LD.page)
            .navigationTitle(tr(embedded ? "assistants.personal" : "personal.assistant"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                AccountToolbarItem { showSettings = true }
                // The back button has the leading edge when opened from the list.
                ToolbarItem(placement: embedded ? .topBarTrailing : .topBarLeading) {
                    Menu {
                        Button { copied = false; showCopy = true } label: {
                            Label(tr("personal.copy.title"), systemImage: "folder")
                        }
                            .disabled(model.busy || model.copyBusy || model.pending != nil || model.conversationID == nil || model.messages.isEmpty)
                            .accessibilityIdentifier("personal.copyToProject")
                        Button {
                            if report == nil, let id = model.conversationID { report = PersonalAssistantReportModel(conversationID: id, service: model.service) }
                            presentedReport = report
                        } label: {
                            Label(tr("personal.report.conversation"), systemImage: "flag")
                        }
                        .disabled(model.conversationID == nil || !model.messages.contains { $0.role == "assistant" })
                        .accessibilityIdentifier("personal.reportConversation")
                        Button { model.newConversation() } label: {
                            Label(tr("personal.newChat"), systemImage: "square.and.pencil")
                        }.disabled(model.busy || model.copyBusy || model.pending != nil)
                        if model.status?.enabled == true || model.status?.reconfirmRequired == true {
                            Divider()
                            Button(role: .destructive) { Task { await model.configure("assistant", enabled: false) } } label: {
                                Label(tr("personal.turnOffAssistant"), systemImage: "power")
                            }
                            .disabled(model.loading || model.busy)
                            .accessibilityIdentifier("personal.turnOffAssistant")
                        }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel(tr("personal.assistant")) }
                    .accessibilityIdentifier("personal.actions").tint(T.LD.fg)
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: sendTick)
            .sheet(isPresented: $showConsent, onDismiss: { reconfirmDismissed = model.status?.reconfirmRequired == true }) {
                AssistantConsentView(busy: model.loading || model.busy) { Task { await model.configure("assistant", enabled: true) } }
            }
            .sheet(isPresented: $showCopy, onDismiss: { if copied { copyCompleted = true } }) {
                ConversationCopyView(model: model, files: account.workspaceFiles(), onClose: { showCopy = false }, onCloudCopied: { copied = true })
            }
            .sheet(item: $presentedReport) { report in
                PersonalAssistantReportView(model: report)
            }
            .onAppear { presentReconfirmationIfNeeded() }
            .onDisappear { reconfirmDismissed = false }
            .onChange(of: model.status?.reconfirmRequired) { _, _ in presentReconfirmationIfNeeded() }
            .onChange(of: model.loading) { _, _ in presentReconfirmationIfNeeded() }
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

    static func shouldPresentReconfirmation(status: AssistantStatus?, dismissed: Bool, consentOpen: Bool, loading: Bool) -> Bool {
        status?.reconfirmRequired == true && !dismissed && !consentOpen && !loading
    }

    private func presentReconfirmationIfNeeded() {
        if Self.shouldPresentReconfirmation(status: model.status, dismissed: reconfirmDismissed, consentOpen: showConsent, loading: model.loading) {
            showConsent = true
        }
    }

    private func send(_ text: String? = nil) {
        sendTick += 1
        Task { await model.send(text) }
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: T.Sp.s5) {
                    ForEach(model.messages) { message in
                        PersonalMessageView(
                            message: message,
                            failed: message.role == "user" && message.createdAt != nil && message.createdAt == model.failedRequestID,
                            failureReason: model.failedReason,
                            retry: { sendTick += 1; Task { await model.retry() } }
                        )
                        .arrivalTransition(reduceMotion: reduceMotion)
                    }
                    if !model.sources.isEmpty {
                        VStack(alignment: .leading, spacing: T.Sp.s1) {
                            Text(tr("personal.sources")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                            ForEach(model.sources, id: \.self) { item in sourcePill(item) }
                        }
                        .arrivalTransition(reduceMotion: reduceMotion)
                    }
                    if model.thinking {
                        ThinkingLine().transition(.opacity)
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.vertical, T.Sp.s4)
                .animation(T.A.arrive, value: model.messages.count)
                .animation(T.A.arrive, value: model.thinking)
                .animation(T.A.arrive, value: model.failedRequestID)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            .onChange(of: model.messages.count) { _, _ in withAnimation(T.A.arrive) { proxy.scrollTo(Self.bottom, anchor: .bottom) } }
            .onChange(of: model.thinking) { _, _ in withAnimation(T.A.arrive) { proxy.scrollTo(Self.bottom, anchor: .bottom) } }
        }
    }

    private static let bottom = "assistant.bottom"

    // R2: each source is a hairline pill with a document icon (prototype .a-src); unchanged by the visual upgrade.
    private func sourcePill(_ item: AssistantSource) -> some View {
        Button { source = item } label: {
            HStack(spacing: T.Sp.s2) {
                Image(systemName: "doc.text").font(T.F.small()).accessibilityHidden(true)
                Text(item.projectName).font(T.F.small()).foregroundStyle(T.LD.fg)
                if let date = PersonalDates.dateOnly(item.sourceUpdatedAt) { Text(date).font(T.F.micro()).foregroundStyle(T.LD.fgMuted) }
            }
            .padding(.horizontal, T.Sp.s4).frame(minHeight: 40)
            .overlay(Capsule().stroke(T.LD.rule, lineWidth: 1))
            .contentShape(Capsule())
        }
        .tint(T.LD.accentText)
        .frame(minHeight: T.touchMin)
    }

    // MARK: Empty and gate

    /// A question and three plain questions to tap (C10), anchored 24 pt above the composer so they read as the start
    /// of the conversation; scrolls when the text is large or the keyboard is up.
    private var empty: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    if model.status?.enabled == true {
                        Text(tr("personal.ask"))
                            .font(T.F.title())
                            .foregroundStyle(T.LD.fg)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, T.Sp.s3)
                        ForEach(["personal.suggest.today", "personal.suggest.week", "personal.suggest.projects"], id: \.self) { key in
                            Button { send(tr(key)) } label: {
                                Text(tr(key))
                                    .font(T.F.lead())
                                    .foregroundStyle(T.LD.fg)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, T.Sp.s2)
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .overlay(alignment: .bottom) { Hairline(color: T.LD.rule) }
                            }
                            .buttonStyle(PressFeedbackStyle())
                            .disabled(model.busy || model.status?.canUseCloud != true)
                            .accessibilityIdentifier(key)
                        }
                    }
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.top, T.Sp.s6)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottomLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
        }
    }

    /// One sentence and one primary button, as today's logic decides: subscribe (or account) without cloud access,
    /// back up first, or turn on.
    private func gate(_ status: AssistantStatus) -> some View {
        let message = status.canUseCloud ? tr("personal.assistantConsent")
            : tr(cloudNoticeKey("personal.subscription", access: status.cloudAccess, billing: status.billing, entry: model.postpaidEntry))
        return GateState(title: tr("personal.assistant"), message: message) {
            if !status.canUseCloud {
                if offersPro(access: status.cloudAccess, entry: model.postpaidEntry) {
                    Button(tr("subscription.store.title")) { showSubscription = true }.buttonStyle(PrimaryButtonStyle())
                    Button(tr("settings.account")) { showSettings = true }.buttonStyle(TextButtonStyle())
                } else if subscriptionNoticeLinksAccount() {
                    Button(tr("settings.account")) { showSettings = true }.buttonStyle(PrimaryButtonStyle())
                }
            } else if !status.backupEnabled {
                Button(tr("backup.title")) { showBackup = true }.buttonStyle(PrimaryButtonStyle())
            } else {
                Button(tr("personal.turnOn")) { showConsent = true }.buttonStyle(PrimaryButtonStyle()).disabled(model.loading).accessibilityIdentifier("personal.turnOn")
            }
        }
    }

    // MARK: Status lines and composer

    private var footer: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            if let error = model.error {
                StatusLine(text: error, isError: true, retry: { Task { await model.load() } }).disabled(model.busy)
            }
            if let copy = model.desktopCopy {
                HStack(alignment: .firstTextBaseline, spacing: T.Sp.s2) {
                    Text(tr(copy.statusKey)).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.copyStatus")
                    Spacer(minLength: 0)
                    Button(tr("common.refresh")) { Task { await model.refreshDesktopCopy() } }
                        .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                        .accessibilityIdentifier("personal.copyRefresh")
                    if copy.canRetry {
                        Button(tr("project.retry")) { Task { await model.retryDesktopCopy() } }
                            .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                            .accessibilityIdentifier("personal.copyRetry")
                    }
                }
                .disabled(model.copyBusy)
            }
            composer
        }
        .padding(.horizontal, T.Sp.s3)
        .padding(.top, T.Sp.s2)
        .padding(.bottom, T.Sp.s3)
        .animation(T.A.arrive, value: model.error)
    }

    /// One rounded field; the round send button sits inside it at the trailing bottom (C6). Return adds a line break.
    private var composer: some View {
        HStack(alignment: .bottom, spacing: T.Sp.s2) {
            TextField(tr("personal.askShort"), text: $model.draft, prompt: Text(tr("personal.askShort")).foregroundStyle(T.LD.fgFaint), axis: .vertical)
                .font(T.F.lead())
                .foregroundStyle(T.LD.fg)
                .tint(T.LD.accentText)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.vertical, 11)
                .accessibilityIdentifier("personal.input")
            RoundSendButton(enabled: canSend) { inputFocused = false; send() }
                .accessibilityLabel(tr("personal.send"))
                .accessibilityIdentifier("personal.send")
        }
        .padding(.leading, T.Sp.s4)
        .padding(.trailing, 0)
        .frame(minHeight: 44)
        .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.field, style: .continuous))
    }
}

/// Calendar (spec 5): a flat list grouped by day. The range switch is the one control above the events; the project
/// filter, phone reminders, refresh and turning sync off live in the top-bar menu. Not enabled or no access: the gate.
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var timeColumn: CGFloat = 52
    private var events: [PersonalCalendarEvent] { (model.calendar?.events ?? []).filter { $0.isWithin(days: days) && (project.isEmpty || $0.projectIdentity == project) }.sorted { ($0.dueDate + ($0.dueTime ?? "")) < ($1.dueDate + ($1.dueTime ?? "")) } }
    private var projects: [PersonalCalendarEvent] { var seen = Set<String>(); return (model.calendar?.events ?? []).filter { seen.insert($0.projectIdentity).inserted } }
    /// The first open event after the chosen range, offered when the range is empty.
    private var nextEvent: PersonalCalendarEvent? {
        (model.calendar?.events ?? [])
            .filter { $0.status == "OPEN" && !$0.isWithin(days: days) && $0.isWithin(days: 366) && (project.isEmpty || $0.projectIdentity == project) }
            .min { ($0.dueDate + ($0.dueTime ?? "")) < ($1.dueDate + ($1.dueTime ?? "")) }
    }
    private var gated: Bool { model.calendar.map { !$0.enabled || !$0.canReadCloud } ?? false }

    var body: some View {
        NavigationStack {
            Group {
                if let calendar = model.calendar, gated {
                    gate(calendar)
                } else if model.calendar == nil {
                    VStack(alignment: .leading) {
                        if let error = model.calendarError {
                            StatusLine(text: error, isError: true, retry: { Task { await model.load() } })
                        } else {
                            LoadingSlot()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, T.Sp.s5).padding(.top, T.Sp.s4)
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(T.LD.page.ignoresSafeArea())
            .navigationTitle(tr("personal.calendar"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                AccountToolbarItem { showSettings = true }
                ToolbarItem(placement: .topBarLeading) { menu }
            }
            .sheet(isPresented: $showSettings, onDismiss: { Task { await model.load() } }) { SettingsView(onClose: { showSettings = false }).environment(account) }
            .sheet(isPresented: $showSubscription, onDismiss: { Task { await model.load() } }) { SubscriptionView() }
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
                CalendarEventSheet(event: event, onClose: { selected = nil })
                    .environment(account)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: List

    private var list: some View {
        let grouped = Dictionary(grouping: events, by: \.dueDate).sorted { $0.key < $1.key }
        return List {
            VStack(alignment: .leading, spacing: T.Sp.s2) {
                HStack(spacing: T.Sp.s3) {
                    Picker(tr("personal.calendar"), selection: $days) {
                        Text(tr("personal.today")).tag(1)
                        Text(tr("personal.nextDays", ["days": "3"])).tag(3)
                        Text(tr("personal.nextDays", ["days": "5"])).tag(5)
                    }
                    .pickerStyle(.segmented)
                    if model.loading { ProgressView().controlSize(.small).tint(T.LD.fgFaint).transition(.opacity) }
                }
                // The project filter in use is shown, and one tap clears it.
                if let name = projects.first(where: { $0.projectIdentity == project })?.projectName {
                    Button { withAnimation(T.A.arrive) { project = "" } } label: {
                        HStack(spacing: T.Sp.s1) { Text(name); Image(systemName: "xmark").font(T.F.small().weight(.semibold)).foregroundStyle(T.LD.fgFaint) }
                    }
                    .buttonStyle(ChipButtonStyle())
                    .accessibilityHint(tr("personal.allProjects"))
                }
                if notificationError { StatusLine(text: tr("personal.remindersUnavailable"), isError: true) }
                if model.calendar?.isTruncated == true { StatusLine(text: tr("personal.calendarTruncated")) }
                if let error = model.calendarError { StatusLine(text: error, isError: true, retry: { Task { await model.load() } }) }
            }
            .padding(.bottom, T.Sp.s2)
            .listRowInsets(EdgeInsets(top: T.Sp.s2, leading: T.Sp.s5, bottom: T.Sp.s2, trailing: T.Sp.s5))
            .listRowSeparator(.hidden)
            .listRowBackground(T.LD.page)

            if events.isEmpty {
                VStack(alignment: .leading, spacing: T.Sp.s2) {
                    Text(tr("personal.noEvents")).font(T.F.lead()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, T.Sp.s4)
                .listRowInsets(EdgeInsets(top: 0, leading: T.Sp.s5, bottom: 0, trailing: T.Sp.s5))
                .listRowSeparator(.hidden)
                .listRowBackground(T.LD.page)
                if let next = nextEvent {
                    Section { eventRow(next) } header: { dayHeader(next) }
                        .listSectionSeparator(.hidden)
                }
            }
            ForEach(grouped, id: \.key) { _, items in
                Section {
                    ForEach(items) { event in eventRow(event) }
                } header: {
                    if let first = items.first { dayHeader(first) }
                }
                .listSectionSeparator(.hidden)
            }
            if let sync = PersonalDates.display(model.calendar?.syncedAt) {
                Text(sync).font(T.F.small()).foregroundStyle(T.LD.fgFaint)
                    .listRowInsets(EdgeInsets(top: T.Sp.s4, leading: T.Sp.s5, bottom: T.Sp.s4, trailing: T.Sp.s5))
                    .listRowSeparator(.hidden)
                    .listRowBackground(T.LD.page)
            }
        }
        .flatList()
        .environment(\.defaultMinListRowHeight, 52)
        .refreshable { await model.load() }
        .animation(T.A.arrive, value: days)
        .animation(T.A.arrive, value: project)
        .animation(T.A.arrive, value: model.loading)
    }

    /// "Today · Fri 18 Dec" on the day the event is due (in its own time zone), else the date alone.
    private func dayHeader(_ event: PersonalCalendarEvent) -> some View {
        let date = CalendarText.day(event.dueDate)
        let text = CalendarText.isToday(event) ? tr("personal.today") + " · " + date : date
        return Text(text).font(T.F.small()).foregroundStyle(T.LD.fgFaint).textCase(nil)
            .padding(.top, T.Sp.s2)
            .accessibilityAddTraits(.isHeader)
    }

    /// Time in a fixed tabular column, then the title and the project; the time zone only when it is not the phone's.
    /// At accessibility text sizes the time stacks above the title so the title never wraps mid-word on narrow widths.
    private func eventRow(_ event: PersonalCalendarEvent) -> some View {
        Button { selected = event } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        if let time = event.dueTime, !time.isEmpty {
                            Text(time).font(T.F.body()).monospacedDigit().foregroundStyle(T.LD.fgMuted)
                        }
                        Text(event.title).font(T.F.lead()).foregroundStyle(T.LD.fg)
                            .multilineTextAlignment(.leading)
                        Text([event.projectName, CalendarText.foreignZone(event)].compactMap { $0 }.joined(separator: " · "))
                            .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
                        Text(event.dueTime ?? "").font(T.F.body()).monospacedDigit().foregroundStyle(T.LD.fgMuted)
                            .frame(width: timeColumn, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.title).font(T.F.lead()).foregroundStyle(T.LD.fg)
                                .multilineTextAlignment(.leading)
                            Text([event.projectName, CalendarText.foreignZone(event)].compactMap { $0 }.joined(separator: " · "))
                                .font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .id(event.id)
        .listRowInsets(EdgeInsets(top: T.Sp.s3, leading: T.Sp.s5, bottom: T.Sp.s3, trailing: T.Sp.s5))
        .alignmentGuide(.listRowSeparatorLeading) { _ in T.Sp.s5 }
        .listRowSeparatorTint(T.LD.rule)
        .listRowBackground(T.LD.page)
    }

    // MARK: Gate and menu

    /// One sentence and one primary button, decided as before: subscribe (or account) without cloud access, else turn on.
    private func gate(_ calendar: PersonalCalendar) -> some View {
        let message = calendar.canReadCloud ? tr("personal.calendarConsent")
            : tr(cloudNoticeKey("personal.subscription", access: calendar.cloudAccess, billing: calendar.billing, entry: model.postpaidEntry))
        // No title of its own: the screen's large title already says Calendar.
        return GateState(message: message) {
            if !calendar.canReadCloud {
                if offersPro(access: calendar.cloudAccess, entry: model.postpaidEntry) {
                    Button(tr("subscription.store.title")) { showSubscription = true }.buttonStyle(PrimaryButtonStyle())
                    Button(tr("settings.account")) { showSettings = true }.buttonStyle(TextButtonStyle())
                } else if subscriptionNoticeLinksAccount() {
                    Button(tr("settings.account")) { showSettings = true }.buttonStyle(PrimaryButtonStyle())
                }
            } else if calendar.canWriteCloud {
                Button { showConsent = true } label: { BusyLabel(title: tr("personal.turnOn"), busy: model.loading) }
                    .buttonStyle(PrimaryButtonStyle()).disabled(model.loading)
            }
        }
    }

    private var menu: some View {
        Menu {
            if model.calendar?.enabled == true {
                Picker(selection: $project) {
                    Text(tr("personal.allProjects")).tag("")
                    ForEach(projects) { event in Text(event.projectName).tag(event.projectIdentity) }
                } label: { Label(tr("workspace.title"), systemImage: "folder") }
                .pickerStyle(.menu)
                Toggle(isOn: Binding(get: { reminders.enabled }, set: { value in
                    Task { if value { notificationError = !((await reminders.allow())); reminders.replace(model.calendar?.events ?? []) } else { reminders.clear() } }
                })) { Label(tr("personal.reminders"), systemImage: "bell") }
            }
            Button { Task { await model.load() } } label: { Label(tr("common.refresh"), systemImage: "arrow.clockwise") }
                .disabled(model.loading)
            if model.calendar?.enabled == true {
                Divider()
                Button(role: .destructive) { Task { await model.configure("calendar", enabled: false); reminders.clear() } } label: {
                    Label(tr("personal.turnOffCalendar"), systemImage: "power")
                }
                .disabled(model.loading)
            }
        } label: { Image(systemName: "ellipsis").accessibilityLabel(tr("personal.calendar")) }
        .accessibilityIdentifier("calendar.actions")
        .tint(T.LD.fg)
    }
}

/// One event: title, when, and its project's files (the reader one tap further).
private struct CalendarEventSheet: View {
    let event: PersonalCalendarEvent
    let onClose: () -> Void
    @Environment(AppModel.self) private var account

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s6) {
                    VStack(alignment: .leading, spacing: T.Sp.s1) {
                        Text(event.title).font(T.F.title()).foregroundStyle(T.LD.fg)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([CalendarText.day(event.dueDate), event.dueTime, CalendarText.foreignZone(event)].compactMap { $0 }.joined(separator: " · "))
                            .font(T.F.body()).monospacedDigit().foregroundStyle(T.LD.fgMuted)
                    }
                    .padding(.horizontal, T.Sp.s4)
                    GroupedSection(label: event.projectName) {
                        ForEach(event.files, id: \.fileId) { file in
                            HStack(spacing: T.Sp.s3) {
                                Image(systemName: "doc.text").font(T.F.body()).foregroundStyle(T.LD.fgMuted).accessibilityHidden(true)
                                Text(file.fileName).font(T.F.lead()).foregroundStyle(T.LD.fg).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, T.Sp.s4)
                            .padding(.vertical, T.Sp.s3)
                            .frame(minHeight: 48)
                            .rowSeparator()
                        }
                        NavigationLink {
                            ProjectContentsView(project: event.project, client: account.workspaceFiles()).navigationTitle(event.projectName)
                        } label: {
                            RowLabel(title: tr("project.files"), chevron: true)
                        }
                        .buttonStyle(RowPressStyle())
                        .rowSeparator()
                    }
                }
                .padding(.horizontal, T.Sp.s4)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .background(T.LD.groupedPage.ignoresSafeArea())
            .toolbarBackground(.regularMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SheetCloseButton(action: onClose).accessibilityIdentifier("calendar.event.close") }
            }
        }
    }
}

/// Day and time-zone text for calendar events. The due date is a calendar day in the event's own time zone.
enum CalendarText {
    private static let utc = TimeZone(identifier: "UTC")!

    /// "Fri 18 Dec" / "12月18日 周五" in the interface language.
    static func day(_ dueDate: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX"); parser.timeZone = utc; parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: dueDate) else { return dueDate }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = utc
        return date.formatted(style.locale(L10n.formatLocale))
    }

    static func isToday(_ event: PersonalCalendarEvent, now: Date = Date()) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: event.timeZone) ?? .current
        return formatter.string(from: now) == event.dueDate
    }

    /// The event's localized time zone, only when it differs from the phone's right now (never raw IANA identifiers).
    static func foreignZone(_ event: PersonalCalendarEvent, now: Date = Date()) -> String? {
        guard let zone = TimeZone(identifier: event.timeZone) else { return event.timeZone.isEmpty ? nil : event.timeZone }
        if zone.secondsFromGMT(for: now) == TimeZone.current.secondsFromGMT(for: now) { return nil }
        return zone.localizedName(for: .shortGeneric, locale: L10n.formatLocale)
            ?? zone.localizedName(for: .shortStandard, locale: L10n.formatLocale)
            ?? zone.abbreviation(for: now)
            ?? event.timeZone
    }
}

/// The account avatar at the trailing end of a top bar, opening the account sheet. On iOS 26 and later the avatar is
/// drawn on its own, not inside the toolbar's glass capsule.
struct AccountToolbarItem: ToolbarContent {
    let action: () -> Void
    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }
    private var item: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: action) { AccountAvatar() }
                .accessibilityLabel(tr("home.settings"))
                .accessibilityIdentifier("personal.settings")
        }
    }
}

/// One account entry on each main screen: the person's photo or initials, 30 pt inside a 44 pt target (spec 2.1).
struct AccountAvatar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Avatar(name: model.account?.personalName, url: model.account?.avatarURL, size: 30)
            .frame(width: T.touchMin, height: T.touchMin)
            .contentShape(Rectangle())
    }
}
