// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation

enum AssistantsRoute: Hashable {
    case assistant(AssistantKey)
    case entry(assistant: AssistantKey, entry: Int64)
    /// The cloud assistant that was the whole tab before.
    case personal

    var assistant: AssistantKey? {
        switch self {
        case .assistant(let key), .entry(let key, _): key
        case .personal: nil
        }
    }
}

/// One request at a time: whoever asks while one is on its way waits for that one instead of sending another.
@MainActor
final class SingleFlight {
    private var flight: Task<Void, Never>?

    func run(_ work: @escaping @MainActor () async -> Void) async {
        if let flight { return await flight.value }
        let task = Task { await work(); flight = nil }
        flight = task
        await task.value
    }
}

/// The Assistant tab: the list, its badge, and one model per opened assistant so a page keeps its place and its draft.
/// Everything lives in memory for as long as the session does (AppModel holds it).
@MainActor @Observable
final class AssistantsModel {
    /// Whether the tab shows the list. nil until the server has said so once; false = the tab is the cloud assistant, as before.
    private(set) var shown: Bool?
    private(set) var list: AssistantsListState?
    private(set) var loading = false
    /// The assistant that was open is no longer on the computer. Said once, until something else is opened.
    private(set) var gone = false
    /// The tab is on screen and the app is in front.
    private(set) var visible = false
    var path: [AssistantsRoute] = [] { didSet { if !path.isEmpty { gone = false } } }

    @ObservationIgnored let service: AssistantsService
    /// The session is no longer valid.
    @ObservationIgnored var signedOut: (() -> Void)?
    @ObservationIgnored private var available: Bool?
    @ObservationIgnored private var known: [Assistant]?
    /// The computer that answered last. Asked for by name: left to choose, the cloud may pick one that is too old.
    @ObservationIgnored private var device: String?
    @ObservationIgnored private var pages: [AssistantKey: AssistantPageModel] = [:]
    @ObservationIgnored private let flight = SingleFlight()
    /// Bumped by every decision, so a list requested before it cannot bring the old counts back.
    @ObservationIgnored private var revision = 0
    /// Decisions the computer has not answered yet; until then its counts are not the ones to show.
    @ObservationIgnored private var undecided = 0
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
        if off { shown = false }
    }

    var badge: Int { shown == true ? list?.badge ?? 0 : 0 }

    func setVisible(_ value: Bool) {
        // The tab changes shape only while nobody is looking at it.
        if !visible || !value { settle() }
        if !value { gone = false }
        visible = value
    }

    private func settle() { if let available { shown = available } }

    func refresh() async {
        guard !off, service.sessionID() != nil else { return }
        await flight.run { [self] in
            loading = true
            defer { loading = false }
            var started: Int, reply: AssistantsReply<AssistantList>?
            repeat { started = revision; reply = await fetch() } while started != revision
            if let reply { take(reply) }
        }
    }

    private func fetch() async -> AssistantsReply<AssistantList>? {
        let asked = device
        var reply = try? await service.list(device: asked)
        // Away: whichever other computer the cloud finds, if that one answers.
        if asked != nil, let first = reply?.problem, first.desktopAway, let other = try? await service.list(device: nil),
           other.problem == nil || (first == .noDesktop && other.problem?.desktopAway == true) { reply = other }
        if reply?.problem == nil, let found = reply?.data?.deviceId { device = found }
        return reply
    }

    private func take(_ reply: AssistantsReply<AssistantList>) {
        if handled(reply.problem) { return }
        if reply.problem == .disabled { available = false }
        // A server that has answered "not available" stays that way until it says otherwise, not until a request fails.
        else if reply.problem == nil || reply.problem?.desktopAway == true || available == nil { available = true }
        // On screen, only an empty list may give way.
        if shown == nil || !visible || (shown == true && path.isEmpty && list?.rows.isEmpty != false) { settle() }
        guard undecided == 0, reply.problem != .disabled else { return }
        if reply.problem == nil { known = reply.data?.located }
        var next = AssistantsListState(reply, known: known)
        // One failed refresh does not make the counts on screen unknown.
        let failed = if case .failed = reply.problem { true } else { reply.problem == .relayBusy || reply.problem == .maintenance }
        if failed, let list, !list.dimmed, !list.rows.isEmpty { next.rows = list.rows; next.total = list.total }
        if next != list { list = next }
    }

    /// What concerns more than the request it came back to: the session is over, or the assistant `key` is.
    func handled(_ problem: AssistantsProblem?, _ key: AssistantKey? = nil) -> Bool {
        if problem == .unauthorized, let signedOut { signedOut(); return true }
        guard problem == .gone, let key else { return false }
        guard pages.removeValue(forKey: key) != nil else { return true }
        service.memo.remember(nil, for: key)
        revision += 1
        known?.removeAll { $0.key == key }
        list?.rows.removeAll { $0.assistant.key == key }
        if path.contains(where: { $0.assistant == key }) { path = []; gone = true }
        Task { await refresh() }
        return true
    }

    func row(_ key: AssistantKey) -> AssistantsListState.Row? { list?.rows.first { $0.assistant.key == key } }

    func page(_ key: AssistantKey) -> AssistantPageModel {
        if let page = pages[key] { return page }
        let page = AssistantPageModel(key: key, area: self)
        pages[key] = page
        return page
    }

    // MARK: Counts change with the tap; the next refresh brings the computer's own.

    func decisionBegan(_ key: AssistantKey, change: Int) { undecided += 1; adjust(key, by: change) }

    /// `change` takes back what did not go through; `total` is the computer's own count after a decision.
    func decisionEnded(_ key: AssistantKey, change: Int = 0, total: Int? = nil) {
        undecided -= 1
        adjust(key, by: change)
        if let total, undecided == 0, row(key) != nil { list?.total = total }
    }

    func adjust(_ key: AssistantKey, by change: Int) {
        revision += 1
        // The list may show another computer by now: its counts are not this one's.
        guard change != 0, var next = list, let index = next.rows.firstIndex(where: { $0.assistant.key == key }) else { return }
        next.rows[index].count = next.rows[index].count.map { max(0, $0 + change) }
        next.total = next.total.map { max(0, $0 + change) }
        list = next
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
    /// Decisions that did not go through: what to say, by entry (a dictionary key).
    private(set) var failedEntries: [Int64: String] = [:]
    private(set) var deciding: Set<Int64> = []
    private var details: [Int64: AssistantEntry] = [:]

    @ObservationIgnored private weak var area: AssistantsModel?
    @ObservationIgnored private let service: AssistantsService
    @ObservationIgnored private let opened: Assistant?
    @ObservationIgnored private let tasksFlight = SingleFlight()
    @ObservationIgnored private let inboxFlight = SingleFlight()
    /// The inbox as the computer orders it: where an entry goes back to.
    @ObservationIgnored private var order: [Int64] = []
    @ObservationIgnored private var revision = 0

    init(key: AssistantKey, area: AssistantsModel) {
        self.key = key
        self.area = area
        service = area.service
        opened = area.row(key)?.assistant
        chat = AssistantChatModel(key: key, service: area.service)
        chat.handled = { [weak area] in area?.handled($0, key) == true }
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
        await tasksFlight.run { [self] in
            guard let reply = try? await service.tasks(key), area?.handled(reply.problem, key) != true else { return }
            tasksProblem = reply.problem
            if reply.problem?.nothingToShow == true { tasks = nil }
            guard reply.problem == nil, let fresh = reply.data?.assignments else { return }
            if fresh != tasks { tasks = fresh }
        }
    }

    /// Not while a decision is on its way: the computer would still list the entry undecided.
    func refreshInbox() async {
        guard deciding.isEmpty else { return }
        await inboxFlight.run { [self] in
            var started: Int, reply: AssistantsReply<AssistantInbox>?
            repeat { started = revision; reply = try? await service.inbox(key) } while started != revision && deciding.isEmpty
            guard let reply, deciding.isEmpty, area?.handled(reply.problem, key) != true else { return }
            inboxProblem = reply.problem
            if reply.problem?.nothingToShow == true { inbox = nil }
            guard reply.problem == nil, let data = reply.data else { return }
            let fresh = (data.entries ?? []).filter { $0.decision == "PENDING" && ($0.assistantId ?? key.id) == key.id }
            order = fresh.map(\.id)
            if fresh != inbox { inbox = fresh }
            for entry in fresh { details[entry.id] = entry }
        }
    }

    func entry(_ id: Int64) -> AssistantEntry? { details[id] ?? inbox?.first { $0.id == id } }

    func refreshEntry(_ entry: Int64) async {
        let started = revision
        guard let reply = try? await service.entry(entry, device: key.device), started == revision,
              area?.handled(reply.problem, key) != true else { return }
        if reply.problem?.desktopAway == true || reply.problem == nil { inboxProblem = reply.problem }
        guard reply.problem == nil, let fresh = reply.data?.entry else { return }
        details[entry] = fresh
        if fresh.decision != "PENDING" { inbox?.removeAll { $0.id == entry } }
    }

    /// `entry` as it is now, in the list exactly when it is still pending. Other entries are left alone.
    private func put(_ entry: AssistantEntry) {
        revision += 1
        details[entry.id] = entry
        inbox?.removeAll { $0.id == entry.id }
        guard entry.decision == "PENDING", let rows = inbox else { return }
        let place = order.firstIndex(of: entry.id) ?? -1
        inbox?.insert(entry, at: rows.firstIndex { (order.firstIndex(of: $0.id) ?? -1) > place } ?? (place < 0 ? 0 : rows.count))
    }

    /// The screen changes with the tap; when the computer does not take it, this entry goes back and says so.
    func decide(_ entry: AssistantEntry, _ action: AssistantEntry.Action) async {
        guard entry.actions.contains(action), !deciding.contains(entry.id) else { return }
        let decision = action == .accept ? "ACCEPTED" : action == .ignore ? "IGNORED" : "PENDING"
        let change = action == .undo ? 1 : -1
        deciding.insert(entry.id)
        failedEntries[entry.id] = nil
        var next = entry
        next.decision = decision
        put(next)
        area?.decisionBegan(key, change: change)

        let reply = try? await service.decide(entry.id, decision, device: key.device)
        deciding.remove(entry.id)
        if let saved = reply?.data?.entry, reply?.problem == nil, saved.decision == decision {
            put(saved)
            area?.decisionEnded(key, total: reply?.data?.pendingCount)
        } else {
            put(entry)
            area?.decisionEnded(key, change: -change)
            if area?.handled(reply?.problem, key) == true { return }
            // With the computer away that is what there is to say; anything else did not go through.
            if reply?.problem?.desktopAway == true { inboxProblem = reply?.problem } else {
                failedEntries[entry.id] = reply?.problem?.key("assistants.saveFailed") ?? "assistants.saveFailed"
            }
            // A request whose answer was lost may still have reached the computer: ask what stands.
            let truth = (try? await service.entry(entry.id, device: key.device))?.data?.entry
            if let truth, truth.decision == decision, !deciding.contains(entry.id), self.entry(entry.id)?.decision == entry.decision {
                put(truth)
                area?.adjust(key, by: change)
                failedEntries[entry.id] = nil
            }
        }
        await refreshInbox()
        await area?.refresh()
    }
}

/// One line of the conversation. A question keeps its place, and its id, from the moment it is asked to long after.
enum AssistantChatRow: Equatable, Identifiable {
    case message(AssistantChatMessage)
    /// `chosen` nil: waiting for the user.
    case question(AssistantQuestion, chosen: AssistantQuestion.Option?)

    var id: String {
        switch self {
        case .message(let message): message.id
        case .question(let question, _): "q-" + question.id
        }
    }
    var isFromUser: Bool { if case .message(let message) = self { message.role == "user" } else { false } }
}

/// One conversation with one assistant. The computer does the work; this asks how far it is.
@MainActor @Observable
final class AssistantChatModel {
    enum Composer { case enabled, busy, disabled }
    /// A question the user answered here. `message`: the one that asked it, once it is in the conversation.
    private struct Answered { let question: AssistantQuestion; let chosen: AssistantQuestion.Option; var message: String? = nil }

    private(set) var conversationID: String?
    private(set) var messages: [AssistantChatMessage] = []
    private(set) var outgoing: AssistantOutgoing?
    private(set) var activity: String?
    private(set) var question: AssistantQuestion?
    private(set) var problem: AssistantsProblem?
    /// The option that was tapped, until the computer has it.
    private(set) var answering: String?
    private(set) var stopping = false
    /// An answer or a stop did not go through: what to say (a dictionary key).
    private(set) var actionFailed: String?
    /// The computer has more of this conversation than it sent.
    private(set) var earlier = false
    /// Bumped to ask again at once instead of at the next turn of the loop.
    private(set) var wake = 0
    private(set) var loaded = false
    var draft = ""

    private var running = false
    /// "New chat" was chosen and nothing sent yet: without an id the computer would bring back the last conversation.
    private var fresh = false
    private var sending = false
    private var failure: AssistantChat.Failure?
    private var answered: [Answered] = []
    /// Set by the page: true when a reply was not about this conversation alone (signed out, assistant deleted).
    @ObservationIgnored var handled: (AssistantsProblem?) -> Bool = { _ in false }
    @ObservationIgnored private let key: AssistantKey
    @ObservationIgnored private let service: AssistantsService
    @ObservationIgnored private let flight = SingleFlight()
    /// Everything after this message is replaced by each reply, because an answer still being written keeps its id.
    @ObservationIgnored private var anchor: String?
    @ObservationIgnored private var answeredID: String?
    @ObservationIgnored private var acceptedAt: Date?
    /// An answer to a question was taken: until then the computer may not say yet that it is working again.
    @ObservationIgnored private var resumesBy = Date.distantPast
    @ObservationIgnored private var parsed: [String: (text: String, blocks: [MarkdownBlock])] = [:]
    @ObservationIgnored private var revision = 0

    init(key: AssistantKey, service: AssistantsService) {
        self.key = key
        self.service = service
        conversationID = service.memo.conversation(key)
    }

    /// Being answered, or on its way to be.
    var busy: Bool { running || sending || (outgoing != nil && outgoing?.failure == nil) }
    var composer: Composer {
        if problem?.desktopAway == true || !loaded { return .disabled }
        return busy ? .busy : .enabled
    }
    /// The line at the place of the coming answer; nil while a question waits for the user.
    var working: String? { busy && question == nil && problem?.desktopAway != true ? activity ?? tr("assistants.chat.working") : nil }
    /// Why the last turn came to nothing. Said until the next message is sent.
    var failed: AssistantChat.Failure? { busy || outgoing != nil || question != nil ? nil : failure }
    /// The messages as they are drawn. The computer also ends its last message with the reason of a failure: that is said
    /// once, on the line for it, and not as an answer.
    var shown: [AssistantChatMessage] {
        let messages = messages.map(\.shown)
        guard let failed, let last = messages.last, last.role == "assistant" else { return messages }
        let reason = (failed.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty, text.hasSuffix(reason) { text = text.dropLast(reason.count).trimmingCharacters(in: .whitespacesAndNewlines) }
        return messages.dropLast() + (text.isEmpty ? [] : [last.ended(text, nil)])
    }
    /// The messages with the questions in their places: an answered one stays where it was asked.
    var rows: [AssistantChatRow] {
        var rows: [AssistantChatRow] = []
        for message in shown {
            let asked = answered.first { $0.message == message.id }
            let rest = asked.flatMap { message.without(question: $0.question.text) }
            if rest != "" { rows.append(.message(rest.map { message.ended($0, message.end) } ?? message)) }
            if let asked { rows.append(.question(asked.question, chosen: asked.chosen)) }
        }
        rows += answered.filter { $0.message == nil }.map { .question($0.question, chosen: $0.chosen) }
        if let question { rows.append(.question(question, chosen: nil)) }
        return rows
    }
    var showOpeners: Bool { loaded && problem == nil && messages.isEmpty && outgoing == nil && question == nil && failed == nil && !busy }
    var canStop: Bool { running && conversationID != nil && !stopping }
    var pollDelay: Duration {
        guard busy else { return .seconds(15) }
        return .seconds(problem == nil ? 2 : 10)
    }

    func refresh() async { await flight.run { [self] in await ask() } }

    private func ask() async {
        // A new conversation has nothing to ask about until its first message is sent, except whether the computer is back.
        let blank = fresh
        guard !sending, answering == nil, !blank || problem != nil else { return }
        let started = revision
        let after = conversationID == nil ? nil : anchor
        guard let reply = try? await service.chat(key, conversation: conversationID, after: after), started == revision, !handled(reply.problem) else { return }
        // The conversation this phone remembers is gone from the computer: show the latest one instead.
        if reply.problem == .failed(rejected: true), !loaded, conversationID != nil {
            name(nil)
            return await ask()
        }
        if blank { problem = reply.problem; return }
        apply(reply, after: after)
    }

    func apply(_ reply: AssistantsReply<AssistantChat>, after: String?) {
        problem = reply.problem
        guard reply.problem == nil, let data = reply.data else { return }
        loaded = true
        name(data.conversationId ?? conversationID)
        let sent = data.messages ?? [], known = Set(messages.map(\.id))
        var next = sent
        if let after, let index = messages.firstIndex(where: { $0.id == after }) { next = messages[...index] + sent }
        if next != messages { messages = next; resumesBy = .distantPast; place(sent, known) }
        if data.truncated == true { earlier = true } else if after == nil { earlier = false }
        question = data.question?.id == answeredID ? nil : data.question
        // With a question open it is the user's turn.
        if data.running == true || question != nil { resumesBy = .distantPast }
        running = question == nil && (data.running == true || Date() < resumesBy)
        activity = running ? data.activity : nil
        failure = data.failure
        // Nothing is left to stop or to answer.
        if !running, question == nil { actionFailed = nil }
        // Once a message was taken, the next one of the user's to arrive is it, whatever the computer made of its text.
        if let waiting = outgoing, sent.contains(where: { $0.role == "user" && !known.contains($0.id) && (acceptedAt != nil || $0.text == waiting.text) }) {
            outgoing = nil
        } else if let acceptedAt, outgoing?.failure == nil, Date().timeIntervalSince(acceptedAt) > 60 {
            // Taken a minute ago and still not in the conversation.
            outgoing?.failure = "personal.notSent"
        }
        // Once a question is answered, the message that asked it is sent again with the question in its text.
        if question != nil || answered.contains(where: { $0.message == nil }) { anchor = messages.last { $0.role == "user" }?.id }
        else if !busy { anchor = messages.last?.id }
        // Nothing new and yet at work: it is going on with its last answer.
        else if anchor == nil || sent.isEmpty, outgoing == nil { anchor = messages.last { $0.role == "user" }?.id }
    }

    /// Finds the message that asked what was answered here.
    private func place(_ fresh: [AssistantChatMessage], _ known: Set<String>) {
        answered = answered.compactMap { item in
            guard item.message == nil else { return item }
            if let message = fresh.last(where: { $0.role == "assistant" && $0.without(question: item.question.text) != nil }) {
                var item = item
                item.message = message.id
                return item
            }
            // The conversation went on without it: what the computer has is what is shown.
            return fresh.allSatisfy { known.contains($0.id) } ? item : nil
        }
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
        outgoing = message; sending = true; actionFailed = nil; acceptedAt = nil
        var reply = try? await service.send(key, message, conversation: conversationID)
        if reply?.data?.kind == "REQUEST_REUSED" {
            // The computer knows this id from another text: the same message once more, under a new one.
            let renamed = AssistantOutgoing(text: message.text)
            outgoing = renamed
            reply = try? await service.send(key, renamed, conversation: conversationID)
        }
        sending = false
        if handled(reply?.problem) { return }
        if let reply, reply.problem == nil, reply.data?.accepted == true {
            name(reply.data?.conversationId ?? conversationID)
            acceptedAt = Date(); fresh = false
        } else {
            let reason = reply?.problem
            outgoing?.failure = reason?.key("personal.notSent") ?? "personal.notSent"
            if reason == .busy, !fresh { running = true }
            if reason?.desktopAway == true { problem = reason }
        }
        wake += 1
    }

    func answer(_ option: AssistantQuestion.Option) async {
        guard let question, let conversationID, answering == nil else { return }
        revision += 1
        answering = option.id; actionFailed = nil
        let reply = try? await service.answer(key, conversation: conversationID, question: question.id, option: option.id)
        answering = nil
        if handled(reply?.problem) { return }
        if reply?.problem == nil, reply?.data?.accepted == true {
            answeredID = question.id
            answered.append(Answered(question: question, chosen: option))
            self.question = nil
            failure = nil
            running = true; activity = nil
            resumesBy = Date().addingTimeInterval(10)
        } else {
            actionFailed = reply?.problem?.key("personal.notSent") ?? "personal.notSent"
        }
        wake += 1
    }

    func stop() async {
        guard canStop, let conversationID else { return }
        stopping = true; actionFailed = nil
        let reply = try? await service.stop(key, conversation: conversationID)
        stopping = false
        if handled(reply?.problem) { return }
        if reply?.problem != nil || reply?.data?.stopped != true {
            // Nothing to stop: the answer may just have finished.
            if reply?.problem == nil { await refresh() }
            actionFailed = running ? reply?.problem?.key("personal.notSent") ?? "personal.notSent" : nil
        }
        wake += 1
    }

    func newConversation() {
        guard loaded, !busy else { return }
        revision += 1
        name(nil)
        fresh = true; parsed = [:]; resumesBy = .distantPast
        messages = []; outgoing = nil; question = nil; answered = []; anchor = nil; actionFailed = nil; failure = nil; earlier = false
    }

    /// The text of an answer as it is drawn. Kept until it changes: the page is drawn again with every key typed.
    func blocks(_ message: AssistantChatMessage) -> [MarkdownBlock] {
        if let known = parsed[message.id], known.text == message.text { return known.blocks }
        let blocks = AnswerMarkdown.blocks(ReplyText.stripEmoji(message.text))
        parsed[message.id] = (message.text, blocks)
        return blocks
    }

    /// The id is all that outlives the process.
    private func name(_ conversation: String?) {
        guard conversation != conversationID else { return }
        conversationID = conversation
        service.memo.remember(conversation, for: key)
    }
}
