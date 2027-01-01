// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

// The assistants on the user's computer, reached through the cloud (dev-board#2588). Shapes and states follow
// docs/specs/2026-12-22-assistants-area.md; every rule here is checked against contract/fixtures/assistants.json.

// MARK: - Shapes

/// Which assistant, on which of the user's computers: ids mean something only on their own computer.
struct AssistantKey: Hashable, Sendable {
    let id: Int64
    var device: String? = nil

    /// The end of the name its last conversation is remembered under.
    var suffix: String {
        guard let device else { return String(id) }
        return "\(id)-" + (device.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }
}

struct Assistant: Codable, Equatable, Identifiable, Sendable {
    let id: Int64
    let name: String
    var avatar: String? = nil
    /// nil = not known, which is not the same as none.
    var pendingCount: Int? = nil
    var recentMatterName: String? = nil
    /// The computer it was listed from.
    var deviceId: String? = nil

    var key: AssistantKey { AssistantKey(id: id, device: deviceId) }
}

/// What every relayed reply says about the computer behind it.
protocol DesktopReply: Codable, Sendable {
    var desktopOnline: Bool? { get }
    var desktopStatus: String? { get }
}

struct AssistantList: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var deviceId: String? = nil
    var assistants: [Assistant]? = nil
    var pendingTotal: Int? = nil

    /// The reply names the computer once; each assistant keeps it for everything asked about it later.
    var located: [Assistant] {
        (assistants ?? []).map { var assistant = $0; assistant.deviceId = deviceId; return assistant }
    }
}

struct AssistantTask: Codable, Equatable, Identifiable, Sendable {
    struct Trigger: Codable, Equatable, Sendable {
        var type: String? = nil
        var frequency: String? = nil
        var dayOfWeek: Int? = nil
        var timeOfDay: String? = nil
        var targetDate: String? = nil
        var leadDays: Int? = nil
        var targetLabel: String? = nil
    }
    struct Run: Codable, Equatable, Sendable { var status: String? = nil }
    struct Spent: Codable, Equatable, Sendable {
        var cents: Int64? = nil
        var currency: String? = nil
        var pending: Bool? = nil
        var estimate: Bool? = nil
        var unknown: Bool? = nil
    }
    enum Group: CaseIterable { case running, waiting, done }

    let id: Int64
    let title: String
    var projectName: String? = nil
    var trigger: Trigger? = nil
    var state: String? = nil
    var pausedReason: String? = nil
    var lastRun: Run? = nil
    var nextFireAt: String? = nil
    var spentMonth: Spent? = nil
    var capCents: Int64? = nil
    var capCurrency: String? = nil

    var group: Group {
        if state == "COMPLETED" { return .done }
        return ["QUEUED", "RUNNING"].contains(lastRun?.status ?? "") ? .running : .waiting
    }

    /// What keeps it from working, shown in place of the month's spending; the first rule that matches wins.
    var problemKey: String? {
        guard group == .waiting else { return nil }
        if state == "PAUSED" {
            switch pausedReason {
            case "CAP": return "assistants.state.pausedCap"
            case "CAP_LOW": return "assistants.state.pausedCapLow"
            case "NO_BALANCE": return "assistants.state.pausedBalance"
            case "NOT_SIGNED_IN": return "assistants.state.pausedSignIn"
            case "COST_UNKNOWN": return "assistants.state.pausedCost"
            case "MODEL_GONE": return "assistants.state.pausedModel"
            case "NO_ACCESS": return "assistants.state.pausedAccess"
            case "ERROR": return "assistants.state.pausedError"
            default: return "assistants.state.paused"
            }
        }
        return lastRun?.status == "FAILED" ? "assistants.state.lastFailed" : nil
    }
}

struct AssistantTasks: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var assignments: [AssistantTask]? = nil
}

struct AssistantEntry: Codable, Equatable, Identifiable, Sendable {
    struct File: Codable, Equatable, Sendable { let name: String }
    struct Cost: Codable, Equatable, Sendable {
        var state: String? = nil
        var cents: Int64? = nil
        var currency: String? = nil
    }
    struct Failure: Codable, Equatable, Sendable { var message: String? = nil }
    struct Revision: Codable, Equatable, Sendable {
        var editCount: Int? = nil
        var fileName: String? = nil
    }
    enum Action { case accept, ignore, undo }

    let id: Int64
    var assistantId: Int64? = nil
    var projectName: String? = nil
    let title: String
    let status: String
    var decision: String
    var did: String? = nil
    var needs: String? = nil
    var remarks: String? = nil
    var outputFile: File? = nil
    var cost: Cost? = nil
    var failure: Failure? = nil
    var revisionProposal: Revision? = nil
    var finishedAt: String? = nil

    var failed: Bool { status == "FAILED" }
    /// Suggested edits are gone through one by one, which only the computer can do.
    private var isRevision: Bool { revisionProposal != nil }
    var openOnDesktop: Bool { decision == "PENDING" && !failed && isRevision }
    var actions: [Action] {
        switch decision {
        case "PENDING": return failed || isRevision ? [.ignore] : [.accept, .ignore]
        case "IGNORED": return failed || isRevision ? [] : [.undo]
        default: return []
        }
    }
    var statusKey: String? {
        switch decision {
        case "ACCEPTED": return "assistants.entry.accepted"
        case "IGNORED": return "assistants.entry.ignored"
        default: return failed ? "assistants.entry.failed" : nil
        }
    }

    /// The reason often opens with the title's own words: then the reason is the heading and is not said again below it.
    private var reason: String { failed ? failure?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : "" }
    var heading: String { !title.isEmpty && reason.hasPrefix(title) ? reason : title }
    var failureText: String? { reason.isEmpty || heading.hasPrefix(reason) ? nil : reason }
}

struct AssistantInbox: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var pendingCount: Int? = nil
    var entries: [AssistantEntry]? = nil
}

struct AssistantEntryReply: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var entry: AssistantEntry? = nil
    /// Everything still pending on that computer, for all assistants together.
    var pendingCount: Int? = nil
}

struct AssistantChatMessage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let role: String
    let text: String
    var createdAt: String? = nil
    var truncated: Bool? = nil
    /// The user stopped this answer. nil: a computer that does not say, and marks it in the text instead.
    var stopped: Bool? = nil
    /// Set here, not by the server: an answer that broke off, and why (a dictionary key).
    var end: String? = nil

    /// What a computer writes at the end of an answer that broke off, in each language it knows.
    private static let stopMarks = ["[已中断]", "[已中斷]", "[Interrupted]"]
    private static let brokenMarks = ["[生成出错，已中断]", "[生成出錯，已中斷]", "[Generation error, interrupted]"]

    /// As it is drawn: without such a mark, and with `end` in its place.
    var shown: Self {
        guard role == "assistant" else { return self }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Such a mark has the last line to itself. Anywhere else it is something the answer quotes.
        let last = trimmed.lastIndex(of: "\n").map { trimmed.index(after: $0) } ?? trimmed.startIndex
        func without(_ marks: [String]) -> String? {
            marks.contains(trimmed[last...].trimmingCharacters(in: .whitespaces)) ? trimmed[..<last].trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
        if let rest = without(Self.brokenMarks) { return ended(rest, "assistants.entry.failed") }
        let rest = stopped == false ? nil : without(Self.stopMarks)
        return stopped == true || rest != nil ? ended(rest ?? text, "assistants.chat.stopped") : self
    }

    func ended(_ text: String, _ end: String?) -> Self {
        Self(id: id, role: role, text: text, createdAt: createdAt, truncated: truncated, stopped: stopped, end: end)
    }

    /// The text without the question it ends with; nil when it does not end with it.
    func without(question: String) -> String? {
        func even(_ s: String) -> String {
            s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let text = even(text), asked = even(question)
        guard !asked.isEmpty, text.hasSuffix(asked) else { return nil }
        return text.dropLast(asked.count).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AssistantQuestion: Codable, Equatable, Identifiable, Sendable {
    struct Option: Codable, Equatable, Identifiable, Sendable { let id: String; let label: String }
    let id: String
    let text: String
    let options: [Option]
}

struct AssistantChat: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var conversationId: String? = nil
    var messages: [AssistantChatMessage]? = nil
    var running: Bool? = nil
    var activity: String? = nil
    var question: AssistantQuestion? = nil
    var failure: Failure? = nil
    /// Set when the cloud left out earlier messages.
    var truncated: Bool? = nil

    /// Why the last turn came to nothing.
    struct Failure: Codable, Equatable, Sendable {
        var kind: String? = nil
        var message: String? = nil
    }
}

struct AssistantChatReceipt: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var conversationId: String? = nil
    var accepted: Bool? = nil
    /// Why it was not accepted, where the phone can do something about it.
    var kind: String? = nil
    var stopped: Bool? = nil
}

/// A message on its way to the computer. A resend keeps the request id, so it can never be asked twice.
struct AssistantOutgoing: Codable, Equatable, Sendable {
    var requestId = UUID().uuidString.lowercased()
    let text: String
    /// Dictionary key of what went wrong; nil while it is on its way or already taken.
    var failure: String? = nil
}

// MARK: - Outcome

enum AssistantsProblem: Equatable, Sendable {
    case offline, noDesktop, updateDesktop
    case disabled, busy, rateLimited, unauthorized
    /// Too many requests are waiting for the computer; this one never reached it.
    case relayBusy
    /// The computer's account cannot pay for an answer, or is signed out.
    case noBalance, signedOut
    /// The assistant was deleted on the computer.
    case gone
    /// The server is in maintenance (dev-board#3198).
    case maintenance
    /// The request may have been carried out all the same.
    case maybeProcessed
    /// `rejected`: the server answered and said no, as opposed to no usable answer at all.
    case failed(rejected: Bool)

    /// The computer cannot be reached, so nothing can be sent.
    var desktopAway: Bool { [.offline, .noDesktop, .updateDesktop].contains(self) }
    /// Not a computer that is away for now: the sentence stands alone, without what was read before.
    var nothingToShow: Bool { self == .noDesktop || self == .updateDesktop }

    /// The one sentence for this state; `other` is what a failure means for the action at hand.
    /// Settings shows no balance to accounts of the international site, so `.intl` does not send them there.
    func key(_ other: String, region: AccountRegion = .current) -> String {
        switch self {
        case .offline: return "assistants.offline"
        case .noDesktop: return "assistants.noDesktop"
        case .updateDesktop: return "assistants.updateDesktop"
        case .busy: return "assistants.chat.busy"
        case .rateLimited: return "error.rateLimited"
        case .relayBusy: return "assistants.relayBusy"
        case .noBalance: return "assistants.chat.noBalance" + (region.billingEnabled ? "" : ".intl")
        case .signedOut: return "assistants.chat.signedOut"
        case .unauthorized: return "error.unauthorized"
        case .gone: return "assistants.gone"
        case .maintenance: return "maintenance.later"
        case .maybeProcessed: return "error.maybeProcessed"
        case .disabled, .failed: return other
        }
    }
}

struct AssistantsReply<T: DesktopReply>: Sendable {
    var data: T? = nil
    var problem: AssistantsProblem? = nil

    private struct Envelope: Decodable { let code: Int; let kind: String?; let data: T? }

    /// Branches on `kind` and `desktopStatus` only, never on the wording of `message`.
    static func decode(status: Int, body: Data) -> Self {
        if status == 404 { return Self(problem: .disabled) }
        if status == 401 { return Self(problem: .unauthorized) }
        guard (200...299).contains(status), let envelope = try? JSONDecoder().decode(Envelope.self, from: body) else {
            return Self(problem: .failed(rejected: false))
        }
        guard envelope.code == 0 else {
            switch envelope.kind {
            case "ASSISTANTS_DISABLED": return Self(problem: .disabled)
            case "ASSISTANT_BUSY": return Self(problem: .busy)
            case "RATE_LIMITED": return Self(problem: .rateLimited)
            case "ASSISTANT_GONE": return Self(problem: .gone)
            case "RELAY_BUSY": return Self(problem: .relayBusy)
            case "NO_BALANCE": return Self(problem: .noBalance)
            case "NOT_SIGNED_IN": return Self(problem: .signedOut)
            default: return Self(problem: envelope.code == 4010 ? .unauthorized : .failed(rejected: true))
            }
        }
        guard let data = envelope.data else { return Self(problem: .failed(rejected: false)) }
        switch data.desktopStatus {
        case "NO_DESKTOP": return Self(data: data, problem: .noDesktop)
        case "UPDATE_REQUIRED": return Self(data: data, problem: .updateDesktop)
        case "OFFLINE", "TIMEOUT": return Self(data: data, problem: .offline)
        default: return Self(data: data, problem: data.desktopOnline == false ? .offline : nil)
        }
    }
}

/// What the Assistant tab shows for one reply.
struct AssistantsListState: Equatable, Sendable {
    enum View { case hidden, list, error }
    struct Row: Equatable, Identifiable, Sendable {
        let assistant: Assistant
        /// nil = not known, 0 = none; neither is shown.
        var count: Int?
        var id: Int64 { assistant.id }
        var pending: Int? { AssistantsListState.shown(count) }
    }
    var view: View = .list
    var problem: AssistantsProblem? = nil
    var dimmed = false
    var total: Int? = nil
    var rows: [Row] = []
    var badge: Int? { Self.shown(total) }

    /// Rows from the last successful reply, without counts: what was pending then says nothing about now.
    init(known: [Assistant]) { rows = known.map { Row(assistant: $0, count: nil) } }

    /// `known`: what this process listed before.
    init(_ reply: AssistantsReply<AssistantList>, known: [Assistant]?) {
        problem = reply.problem
        switch reply.problem {
        case nil:
            rows = (reply.data?.located ?? []).map { Row(assistant: $0, count: $0.pendingCount) }
            total = reply.data?.pendingTotal
        case .disabled:
            view = .hidden
        case .offline:
            rows = Self(known: known ?? []).rows
            dimmed = !rows.isEmpty
        case .noDesktop, .updateDesktop:
            break
        default:
            rows = Self(known: known ?? []).rows
            if rows.isEmpty { view = .error }
        }
    }

    static func shown(_ count: Int?) -> Int? { (count ?? 0) > 0 ? count : nil }
}

// MARK: - Client

/// Replies are tied to the session and host in use when the request started. Everything after the list names the
/// computer the assistant was listed from; without that the cloud would pick one.
struct AssistantsService: Sendable {
    var session: URLSession = Self.uncached
    var baseURL: @Sendable () -> URL = { Backend.baseURL }
    var sessionID: @Sendable () -> String? = { SessionStore.current }
    var memo = AssistantsMemo()
    /// Before a request the relay had no room for is asked again.
    var pause: Duration = .seconds(2)

    /// What the computer answers stays in memory: no response is written to this phone.
    private static let uncached: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Without a device the cloud picks one.
    func list(device: String?) async throws -> AssistantsReply<AssistantList> { try await call("/api/mobile/assistants", query: ["deviceId": device]) }

    func tasks(_ assistant: AssistantKey) async throws -> AssistantsReply<AssistantTasks> {
        try await call("/api/mobile/assistants/\(assistant.id)/assignments", query: ["deviceId": assistant.device])
    }

    func inbox(_ assistant: AssistantKey) async throws -> AssistantsReply<AssistantInbox> {
        try await call("/api/mobile/assignments/inbox",
                       query: ["assistantId": String(assistant.id), "status": "pending", "limit": "100", "deviceId": assistant.device])
    }

    func entry(_ id: Int64, device: String?) async throws -> AssistantsReply<AssistantEntryReply> {
        try await call("/api/mobile/assignments/inbox/\(id)", query: ["deviceId": device])
    }

    func decide(_ id: Int64, _ decision: String, device: String?) async throws -> AssistantsReply<AssistantEntryReply> {
        try await call("/api/mobile/assignments/inbox/\(id)/decision", body: ["decision": decision, "deviceId": device])
    }

    func chat(_ assistant: AssistantKey, conversation: String?, after: String?) async throws -> AssistantsReply<AssistantChat> {
        try await call("/api/mobile/assistants/\(assistant.id)/chat",
                       query: ["conversationId": conversation, "after": after, "deviceId": assistant.device])
    }

    /// Without a conversation the computer starts a new one.
    func send(_ assistant: AssistantKey, _ message: AssistantOutgoing, conversation: String?) async throws -> AssistantsReply<AssistantChatReceipt> {
        try await call("/api/mobile/assistants/\(assistant.id)/chat",
                       body: ["requestId": message.requestId, "conversationId": conversation, "text": message.text, "deviceId": assistant.device])
    }

    func answer(_ assistant: AssistantKey, conversation: String, question: String, option: String) async throws -> AssistantsReply<AssistantChatReceipt> {
        try await call("/api/mobile/assistants/\(assistant.id)/chat/answer",
                       body: ["conversationId": conversation, "questionId": question, "optionId": option, "deviceId": assistant.device])
    }

    func stop(_ assistant: AssistantKey, conversation: String) async throws -> AssistantsReply<AssistantChatReceipt> {
        try await call("/api/mobile/assistants/\(assistant.id)/chat/stop", body: ["conversationId": conversation, "deviceId": assistant.device])
    }

    /// Throws only `CancellationError`: a page that went away, or an account that changed meanwhile.
    private func call<T: DesktopReply>(_ path: String, query: [String: String?] = [:], body: [String: String?]? = nil) async throws -> AssistantsReply<T> {
        let reply: AssistantsReply<T> = try await once(path, query: query, body: body)
        guard reply.problem == .relayBusy else { return reply }
        try await Task.sleep(for: pause)
        return try await once(path, query: query, body: body)
    }

    private func once<T: DesktopReply>(_ path: String, query: [String: String?], body: [String: String?]?) async throws -> AssistantsReply<T> {
        let host = baseURL()
        guard let account = sessionID() else { return AssistantsReply(problem: .unauthorized) }
        var parts = URLComponents(url: host.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if !items.isEmpty { parts.queryItems = items.sorted { $0.name < $1.name } }
        var request = API.request(parts.url!)
        request.setValue(account, forHTTPHeaderField: "X-Session-Id")
        // The cloud waits up to 30 s for the computer.
        request.timeoutInterval = 40
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try? JSONEncoder().encode(body.compactMapValues { $0 })
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let result: (Data, URLResponse)
        do { result = try await session.answered(for: request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            return AssistantsReply(problem: error is MaintenanceError ? .maintenance : error is MaybeProcessedError ? .maybeProcessed : .failed(rejected: false))
        }
        try Task.checkCancellation()
        guard sessionID() == account, baseURL() == host else { throw CancellationError() }
        return .decode(status: (result.1 as? HTTPURLResponse)?.statusCode ?? 0, body: result.0)
    }
}

// MARK: - What this phone remembers

/// Which conversation was open last, per assistant: its id and nothing else. Names, reports and messages stay in memory,
/// because the computer is the only place that keeps them. Scoped to the signed-in session, removed on sign-out.
struct AssistantsMemo: Sendable {
    private static let prefix = "assistants.conversation."
    var scope: @Sendable () -> String? = { PersonalConversationStore.scope }

    func conversation(_ key: AssistantKey) -> String? { name(key).flatMap { UserDefaults.standard.string(forKey: $0) } }

    func remember(_ id: String?, for key: AssistantKey) {
        guard let name = name(key) else { return }
        UserDefaults.standard.set(id, forKey: name)
    }

    private func name(_ key: AssistantKey) -> String? { scope().map { Self.prefix + $0 + "." + key.suffix } }

    static func clear() {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) { UserDefaults.standard.removeObject(forKey: key) }
    }
}
