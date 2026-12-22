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

    /// The end of a cache file's name.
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
    struct Waiting: Codable, Equatable, Sendable { var count: Int? = nil }
    enum Group: CaseIterable { case running, waiting, done }

    let id: Int64
    let title: String
    var projectName: String? = nil
    var trigger: Trigger? = nil
    var state: String? = nil
    var pausedReason: String? = nil
    var lastRun: Run? = nil
    var spentMonth: Spent? = nil
    var capCents: Int64? = nil
    var capCurrency: String? = nil
    var waitingFiles: Waiting? = nil

    var group: Group {
        if state == "COMPLETED" { return .done }
        return ["QUEUED", "RUNNING"].contains(lastRun?.status ?? "") ? .running : .waiting
    }

    /// At most one line per row; the first rule that matches wins.
    var stateKey: String? {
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
        if (waitingFiles?.count ?? 0) > 0 { return "assistants.state.startsSoon" }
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
}

struct AssistantChatReceipt: DesktopReply {
    var desktopOnline: Bool? = nil
    var desktopStatus: String? = nil
    var conversationId: String? = nil
    var accepted: Bool? = nil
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
    /// `rejected`: the server answered and said no, as opposed to no usable answer at all.
    case failed(rejected: Bool)

    /// The computer cannot be reached, so nothing can be sent.
    var desktopAway: Bool { [.offline, .noDesktop, .updateDesktop].contains(self) }

    /// The one sentence for this state; `other` is what a failure means for the action at hand.
    func key(_ other: String) -> String {
        switch self {
        case .offline: return "assistants.offline"
        case .noDesktop: return "assistants.noDesktop"
        case .updateDesktop: return "assistants.updateDesktop"
        case .busy: return "assistants.chat.busy"
        case .rateLimited: return "error.rateLimited"
        case .unauthorized: return "error.unauthorized"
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
        guard (200...299).contains(status), let envelope = try? JSONDecoder().decode(Envelope.self, from: body) else {
            return Self(problem: .failed(rejected: false))
        }
        guard envelope.code == 0 else {
            switch envelope.kind {
            case "ASSISTANTS_DISABLED": return Self(problem: .disabled)
            case "ASSISTANT_BUSY": return Self(problem: .busy)
            case "RATE_LIMITED": return Self(problem: .rateLimited)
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
        var pending: Int?
        var id: Int64 { assistant.id }
    }
    var view: View = .list
    var problem: AssistantsProblem? = nil
    var dimmed = false
    var badge: Int? = nil
    var rows: [Row] = []

    /// Rows from the last successful reply, without counts: what was pending then says nothing about now.
    init(cached: [Assistant]) { rows = cached.map { Row(assistant: $0, pending: nil) } }

    init(_ reply: AssistantsReply<AssistantList>, cached: [Assistant]?) {
        problem = reply.problem
        switch reply.problem {
        case nil:
            rows = (reply.data?.located ?? []).map { Row(assistant: $0, pending: Self.shown($0.pendingCount)) }
            badge = Self.shown(reply.data?.pendingTotal)
        case .disabled:
            view = .hidden
        case .offline, .updateDesktop:
            rows = Self(cached: cached ?? []).rows
            dimmed = !rows.isEmpty
        case .noDesktop:
            break
        default:
            rows = Self(cached: cached ?? []).rows
            if rows.isEmpty { view = .error }
        }
    }

    static func shown(_ count: Int?) -> Int? { (count ?? 0) > 0 ? count : nil }
}

// MARK: - Client

/// Replies are tied to the session and host in use when the request started. Everything after the list names the
/// computer the assistant was listed from; without that the cloud would pick one.
struct AssistantsService: Sendable {
    var session: URLSession = .shared
    var baseURL: @Sendable () -> URL = { Backend.baseURL }
    var sessionID: @Sendable () -> String? = { SessionStore.current }
    var cache = AssistantsCache()

    func list() async throws -> AssistantsReply<AssistantList> { try await call("/api/mobile/assistants") }

    func tasks(_ assistant: AssistantKey) async throws -> AssistantsReply<AssistantTasks> {
        try await call("/api/mobile/assistants/\(assistant.id)/assignments", query: ["deviceId": assistant.device])
    }

    func inbox(_ assistant: AssistantKey) async throws -> AssistantsReply<AssistantInbox> {
        try await call("/api/mobile/assignments/inbox",
                       query: ["assistantId": String(assistant.id), "status": "pending", "deviceId": assistant.device])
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
        do { result = try await session.data(for: request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            return AssistantsReply(problem: .failed(rejected: false))
        }
        try Task.checkCancellation()
        guard sessionID() == account, baseURL() == host else { throw CancellationError() }
        return .decode(status: (result.1 as? HTTPURLResponse)?.statusCode ?? 0, body: result.0)
    }
}

// MARK: - Last successful results

/// The last successful list and tabs, kept on this phone so they can be shown while the computer is away.
/// Scoped to the signed-in session, never backed up, removed on sign-out.
struct AssistantsCache: Sendable {
    var scope: @Sendable () -> String? = { PersonalConversationStore.scope }

    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("assistants", isDirectory: true)
    }

    func read<T: Decodable>(_ name: String, as type: T.Type = T.self) -> T? {
        guard let scope = scope(), let data = try? Data(contentsOf: file(name, scope)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// `expected`: the scope when the request started; a reply for an account that has since left is dropped.
    func write<T: Encodable>(_ value: T, _ name: String, scope expected: String?) {
        guard let expected, expected == scope(), let data = try? JSONEncoder().encode(value) else { return }
        let target = file(name, expected)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: target, options: [.atomic, .completeFileProtection])
    }

    private func file(_ name: String, _ scope: String) -> URL {
        Self.root.appendingPathComponent(scope, isDirectory: true).appendingPathComponent(name + ".json")
    }

    static func clear() { try? FileManager.default.removeItem(at: root) }
}
