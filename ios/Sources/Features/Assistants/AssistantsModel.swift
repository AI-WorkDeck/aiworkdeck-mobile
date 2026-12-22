// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation

enum AssistantsRoute: Hashable {
    case assistant(AssistantKey)
    case entry(assistant: AssistantKey, entry: Int64)
    /// The cloud assistant that was the whole tab before.
    case personal
}

/// The Assistant tab: the list, its badge, and one model per opened assistant so a page keeps its place.
@MainActor @Observable
final class AssistantsModel {
    /// Whether the tab shows the list. nil until the server has said so once; false = the tab is the cloud assistant, as before.
    private(set) var shown: Bool?
    private(set) var list: AssistantsListState?
    private(set) var loading = false
    /// The tab is on screen and the app is in front.
    private(set) var visible = false
    var path: [AssistantsRoute] = []

    @ObservationIgnored let service: AssistantsService
    @ObservationIgnored private var available: Bool?
    @ObservationIgnored private var cached: [Assistant]?
    @ObservationIgnored private var pages: [AssistantKey: AssistantPageModel] = [:]
    /// Bumped by every decision, so a list requested before it cannot bring the old counts back.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private let off: Bool

    init(service: AssistantsService? = nil) {
        var off = false
        var chosen = service
#if DEBUG
        if chosen == nil {
            if AssistantsUITestSeed.isOn { chosen = AssistantsUITestSeed.service() }
            else if PersonalUITestSeed.isOn || Shot.isOn { off = true }
        }
#endif
        self.service = chosen ?? AssistantsService()
        self.off = off
        if off { shown = false; return }
        available = self.service.cache.read("available")
        shown = available
        cached = self.service.cache.read("list")
        if let cached { list = AssistantsListState(cached: cached) }
    }

    var badge: Int { shown == true ? list?.badge ?? 0 : 0 }

    func setVisible(_ value: Bool) {
        // The tab changes shape only while nobody is looking at it.
        if !visible || !value { settle() }
        visible = value
    }

    private func settle() { if let available { shown = available } }

    func refresh() async {
        guard !off, !loading else { return }
        guard service.sessionID() != nil else { shown = false; return }
        loading = true
        defer { loading = false }
        let scope = service.cache.scope(), started = revision
        guard let reply = try? await service.list() else { return }
        if reply.problem == .disabled { available = false }
        // A server that has answered "not available" stays that way until it says otherwise, not until a request fails.
        else if reply.problem == nil || reply.problem?.desktopAway == true || available == nil { available = true }
        if reply.problem == nil || reply.problem?.desktopAway == true || reply.problem == .disabled {
            service.cache.write(available, "available", scope: scope)
        }
        // On screen, only an empty list may give way.
        if shown == nil || !visible || (shown == true && path.isEmpty && list?.rows.isEmpty != false) { settle() }
        if started == revision, reply.problem != .disabled {
            if reply.problem == nil {
                cached = reply.data?.located
                service.cache.write(cached ?? [], "list", scope: scope)
            }
            var next = AssistantsListState(reply, cached: cached)
            // One failed refresh does not make the counts on screen unknown.
            if case .failed = reply.problem, let list, !list.dimmed { next.rows = list.rows; next.badge = list.badge }
            if next != list { list = next }
        }
    }

    func row(_ key: AssistantKey) -> AssistantsListState.Row? { list?.rows.first { $0.assistant.key == key } }

    func page(_ key: AssistantKey) -> AssistantPageModel {
        if let page = pages[key] { return page }
        let page = AssistantPageModel(key: key, area: self)
        pages[key] = page
        return page
    }

    /// Counts change with the tap; the next refresh brings the computer's own.
    func adjustPending(_ key: AssistantKey, by change: Int) -> AssistantsListState? {
        revision += 1
        let before = list
        // The list may show another computer by now: its counts are not this one's.
        guard var next = list, let index = next.rows.firstIndex(where: { $0.assistant.key == key }) else { return before }
        next.rows[index].pending = AssistantsListState.shown((next.rows[index].pending ?? 0) + change)
        next.badge = AssistantsListState.shown((next.badge ?? 0) + change)
        list = next
        return before
    }

    func restore(_ before: AssistantsListState?) {
        revision += 1
        list = before
    }

    func setTotal(_ total: Int?, for key: AssistantKey) {
        guard let total, row(key) != nil else { return }
        list?.badge = AssistantsListState.shown(total)
    }
}

/// One assistant: its instructions, what waits for a decision, and the conversation.
@MainActor @Observable
final class AssistantPageModel {
    let key: AssistantKey
    let chat: AssistantChatModel
    private(set) var tasks: [AssistantTask]?
    private(set) var tasksProblem: AssistantsProblem?
    private(set) var inbox: [AssistantEntry]?
    private(set) var inboxProblem: AssistantsProblem?
    /// Decisions that did not go through, by entry.
    private(set) var failedEntries: Set<Int64> = []
    private(set) var deciding: Set<Int64> = []
    private var details: [Int64: AssistantEntry] = [:]

    @ObservationIgnored private weak var area: AssistantsModel?
    @ObservationIgnored private let service: AssistantsService
    @ObservationIgnored private let opened: Assistant?
    @ObservationIgnored private var revision = 0

    init(key: AssistantKey, area: AssistantsModel) {
        self.key = key
        self.area = area
        service = area.service
        opened = area.row(key)?.assistant
        chat = AssistantChatModel(key: key, service: area.service)
        tasks = area.service.cache.read("tasks-" + key.suffix)
        inbox = area.service.cache.read("inbox-" + key.suffix)
    }

    /// As listed now, or as it was when the page was opened.
    private var assistant: Assistant? { area?.row(key)?.assistant ?? opened }
    var name: String { assistant?.name ?? "" }

    /// Shown on the tab; nil when none or not known.
    var pending: Int? {
        if inboxProblem?.desktopAway == true { return nil }
        return area?.row(key)?.pending
    }

    /// The matter this assistant worked on last, for the second opening line.
    var recentMatter: String? { assistant?.recentMatterName.flatMap { $0.isEmpty ? nil : $0 } }

    func refreshTasks() async {
        let scope = service.cache.scope()
        guard let reply = try? await service.tasks(key) else { return }
        tasksProblem = reply.problem
        guard reply.problem == nil, let fresh = reply.data?.assignments else { return }
        if fresh != tasks { tasks = fresh }
        service.cache.write(fresh, "tasks-" + key.suffix, scope: scope)
    }

    func refreshInbox() async {
        let scope = service.cache.scope(), started = revision
        guard let reply = try? await service.inbox(key), started == revision else { return }
        inboxProblem = reply.problem
        guard reply.problem == nil, let data = reply.data else { return }
        let fresh = (data.entries ?? []).filter { $0.decision == "PENDING" && ($0.assistantId ?? key.id) == key.id }
        if fresh != inbox { inbox = fresh }
        for entry in fresh { details[entry.id] = entry }
        service.cache.write(fresh, "inbox-" + key.suffix, scope: scope)
    }

    func entry(_ id: Int64) -> AssistantEntry? { details[id] ?? inbox?.first { $0.id == id } }

    func refreshEntry(_ entry: Int64) async {
        let started = revision
        guard let reply = try? await service.entry(entry, device: key.device), started == revision else { return }
        if reply.problem?.desktopAway == true || reply.problem == nil { inboxProblem = reply.problem }
        guard reply.problem == nil, let fresh = reply.data?.entry else { return }
        details[entry] = fresh
        if fresh.decision != "PENDING" { inbox?.removeAll { $0.id == entry } }
    }

    /// The screen changes with the tap; when the computer does not take it, everything goes back and says so.
    func decide(_ entry: AssistantEntry, _ action: AssistantEntry.Action) async {
        guard entry.actions.contains(action), !deciding.contains(entry.id) else { return }
        let decision = action == .accept ? "ACCEPTED" : action == .ignore ? "IGNORED" : "PENDING"
        let before = inbox, change = action == .undo ? 1 : -1
        revision += 1
        deciding.insert(entry.id)
        failedEntries.remove(entry.id)
        var next = entry
        next.decision = decision
        details[entry.id] = next
        if action == .undo { if inbox?.contains(where: { $0.id == entry.id }) == false { inbox?.insert(next, at: 0) } }
        else { inbox?.removeAll { $0.id == entry.id } }
        let counts = area?.adjustPending(key, by: change)

        let reply = try? await service.decide(entry.id, decision, device: key.device)
        revision += 1
        deciding.remove(entry.id)
        if let reply, reply.problem == nil, let saved = reply.data?.entry {
            details[entry.id] = saved
            area?.setTotal(reply.data?.pendingCount, for: key)
            await refreshInbox()
        } else {
            details[entry.id] = entry
            inbox = before
            area?.restore(counts)
            failedEntries.insert(entry.id)
            if reply?.problem?.desktopAway == true { inboxProblem = reply?.problem }
            // A request that timed out may still have reached the computer.
            await refreshEntry(entry.id)
        }
        await area?.refresh()
    }
}

/// One conversation with one assistant. The computer does the work; this asks how far it is.
@MainActor @Observable
final class AssistantChatModel {
    enum Composer { case enabled, busy, disabled }
    private struct Saved: Codable, Equatable {
        var conversationID: String?
        var messages: [AssistantChatMessage]
        var outgoing: AssistantOutgoing?
    }

    private(set) var conversationID: String?
    private(set) var messages: [AssistantChatMessage] = []
    private(set) var outgoing: AssistantOutgoing?
    private(set) var activity: String?
    private(set) var question: AssistantQuestion?
    private(set) var problem: AssistantsProblem?
    /// The option that was tapped, until the computer has it.
    private(set) var answering: String?
    private(set) var stopping = false
    /// An answer or a stop did not go through.
    private(set) var actionFailed = false
    /// Bumped to ask again at once instead of at the next turn of the loop.
    private(set) var wake = 0
    private(set) var loaded = false
    var draft = ""

    private var running = false
    private var sending = false
    @ObservationIgnored private let key: AssistantKey
    @ObservationIgnored private let service: AssistantsService
    /// Everything after this message is replaced by each reply, because an answer still being written keeps its id.
    @ObservationIgnored private var anchor: String?
    @ObservationIgnored private var answered: String?
    @ObservationIgnored private var acceptedAt: Date?
    @ObservationIgnored private var fastUntil = Date.distantPast
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var saved: Saved?

    init(key: AssistantKey, service: AssistantsService) {
        self.key = key
        self.service = service
        guard let saved: Saved = service.cache.read("chat-" + key.suffix) else { return }
        self.saved = saved
        conversationID = saved.conversationID
        messages = saved.messages
        outgoing = saved.outgoing
        // Whether it arrived is not known; sending it again with the same id is safe either way.
        if outgoing != nil, outgoing?.failure == nil { outgoing?.failure = "personal.notSent" }
    }

    /// Being answered, or on its way to be.
    var busy: Bool { running || sending || (outgoing != nil && outgoing?.failure == nil) }
    var composer: Composer {
        if problem?.desktopAway == true || !loaded { return .disabled }
        return busy ? .busy : .enabled
    }
    /// The line at the place of the coming answer; nil while a question waits for the user.
    var working: String? { busy && question == nil && problem?.desktopAway != true ? activity ?? tr("assistants.chat.working") : nil }
    var showOpeners: Bool { loaded && problem == nil && messages.isEmpty && outgoing == nil && question == nil && !busy }
    var canStop: Bool { running && conversationID != nil && !stopping }
    var pollDelay: Duration {
        guard busy || Date() < fastUntil else { return .seconds(30) }
        return .seconds(problem == nil ? 2 : 10)
    }

    func refresh() async {
        // A new conversation has nothing to ask about until its first message is sent, except whether the computer is back.
        let blank = loaded && conversationID == nil
        guard !sending, answering == nil, !blank || problem != nil else { return }
        let started = revision, scope = service.cache.scope()
        let after = conversationID == nil ? nil : anchor
        guard let reply = try? await service.chat(key, conversation: conversationID, after: after), started == revision else { return }
        // The conversation this phone remembers is gone from the computer: show the latest one instead.
        if reply.problem == .failed(rejected: true), !loaded, conversationID != nil {
            conversationID = nil; messages = []
            return await refresh()
        }
        if blank { problem = reply.problem; return }
        apply(reply, after: after)
        save(scope)
    }

    func apply(_ reply: AssistantsReply<AssistantChat>, after: String?) {
        problem = reply.problem
        guard reply.problem == nil, let data = reply.data else { return }
        loaded = true
        conversationID = data.conversationId ?? conversationID
        let fresh = data.messages ?? []
        var next = fresh
        if let after, let index = messages.firstIndex(where: { $0.id == after }) { next = messages[...index] + fresh }
        if next != messages { messages = next }
        question = data.question?.id == answered ? nil : data.question
        // With a question open it is the user's turn.
        running = question == nil && data.running == true
        activity = running ? data.activity : nil
        if let waiting = outgoing, fresh.last(where: { $0.role == "user" })?.text == waiting.text {
            outgoing = nil
        } else if let acceptedAt, outgoing?.failure == nil, Date().timeIntervalSince(acceptedAt) > 60 {
            // Taken a minute ago and still not in the conversation.
            outgoing?.failure = "personal.notSent"
        }
        // Once a question is answered, the message that asked it is sent again with the question in its text.
        if question != nil { anchor = messages.last { $0.role == "user" }?.id }
        else if !busy { anchor = messages.last?.id }
        else if anchor == nil, outgoing == nil { anchor = messages.last { $0.role == "user" }?.id }
    }

    /// `text` sends an opening line; nil sends the draft.
    func send(_ text: String? = nil) async {
        let message = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard composer == .enabled, !message.isEmpty else { return }
        if text == nil { draft = "" }
        await deliver(AssistantOutgoing(text: message))
    }

    func resend() async {
        guard composer == .enabled, var message = outgoing else { return }
        message.failure = nil
        await deliver(message)
    }

    private func deliver(_ message: AssistantOutgoing) async {
        revision += 1
        let scope = service.cache.scope()
        outgoing = message; sending = true; actionFailed = false; acceptedAt = nil
        save(scope)
        let reply = try? await service.send(key, message, conversation: conversationID)
        sending = false
        if let reply, reply.problem == nil, reply.data?.accepted == true {
            conversationID = reply.data?.conversationId ?? conversationID
            acceptedAt = Date()
        } else {
            let reason = reply?.problem
            outgoing?.failure = reason?.key("personal.notSent") ?? "personal.notSent"
            if reason == .busy { running = true }
            if reason?.desktopAway == true { problem = reason }
        }
        save(scope)
        wake += 1
    }

    func answer(_ option: AssistantQuestion.Option) async {
        guard let question, let conversationID, answering == nil else { return }
        revision += 1
        answering = option.id; actionFailed = false
        let reply = try? await service.answer(key, conversation: conversationID, question: question.id, option: option.id)
        answering = nil
        if reply?.problem == nil, reply?.data?.accepted == true {
            answered = question.id
            self.question = nil
            // The computer may need a moment before it says it is working again.
            fastUntil = Date().addingTimeInterval(10)
        } else {
            actionFailed = true
        }
        wake += 1
    }

    func stop() async {
        guard canStop, let conversationID else { return }
        stopping = true; actionFailed = false
        let reply = try? await service.stop(key, conversation: conversationID)
        stopping = false
        if reply?.problem != nil || reply?.data?.stopped != true { actionFailed = true }
        wake += 1
    }

    func newConversation() {
        guard loaded, !busy else { return }
        revision += 1
        conversationID = nil; messages = []; outgoing = nil; question = nil; anchor = nil; actionFailed = false
        save(service.cache.scope())
    }

    private func save(_ scope: String?) {
        let now = Saved(conversationID: conversationID, messages: messages, outgoing: outgoing)
        guard now != saved else { return }
        saved = now
        service.cache.write(now, "chat-" + key.suffix, scope: scope)
    }
}
