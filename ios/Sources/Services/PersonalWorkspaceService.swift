// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct AssistantStatus: Decodable {
    let enabled: Bool
    let subscriptionActive: Bool
    var cloudAccess: CloudAccess? = nil
    var billing: CloudBilling? = nil
    var canUseCloud: Bool { cloudAccess?.canUse ?? subscriptionActive }
    var canReadCloud: Bool { cloudAccess?.canRead ?? subscriptionActive }
    var canWriteCloud: Bool { cloudAccess?.canWrite ?? subscriptionActive }
    let backupEnabled: Bool
    let summaryCount: Int
    let reason: String?
    let consentEnabled: Bool?
    var reconfirmRequired: Bool? = nil
    let notice: String?
}
struct AssistantSource: Codable, Hashable {
    let deviceId: String
    let projectKey: String
    let projectName: String
    let sourceUpdatedAt: String?
    var project: RelayProject { RelayProject(deviceId: deviceId, deviceName: nil, key: projectKey, name: projectName) }
}
struct AssistantReply: Decodable {
    let status: String?
    let conversationId: String
    let requestId: String
    let answer: String
    let sources: [AssistantSource]
}
struct PersonalMessage: Codable, Identifiable {
    let role: String
    let content: String
    let createdAt: String?
    var displayedContent: String { role == "assistant" ? ReplyText.stripEmoji(content) : content }
    var copyText: String {
        guard role == "assistant" else { return content }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let plain = (try? AttributedString(markdown: displayedContent, options: options))
            .map { String($0.characters) } ?? displayedContent
        return tr("personal.aiGenerated") + "\n" + plain
    }
    var id: String { role + ":" + (createdAt ?? "") + ":" + content }
}
struct ConversationProjectCopy: Decodable {
    let mode: String
    let sourcePreserved: Bool
    let sourceConversationId: String
    let conversationId: String
    let targetProjectId: Int64
    let messageCount: Int
    let filesCopied: Bool
}

enum ConversationCopyTarget {
    static func projectID(_ project: RelayProject) -> Int64? {
        guard project.isDefault != true, project.projectType != "SCRATCH", project.projectType != "LOOSE_FILES",
              let location = project.locations?.first(where: { $0.kind == "cloud" && $0.archiveOnly != true }),
              let id = Int64(location.key), id > 0 else { return nil }
        return id
    }
}

struct PersonalConversation: Decodable {
    let conversationId: String
    let messages: [PersonalMessage]
}
struct CalendarFile: Codable, Hashable {
    let fileId: String
    let fileName: String
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? c.decode(String.self, forKey: .fileId) { fileId = value } else { fileId = String(try c.decode(Int.self, forKey: .fileId)) }
        fileName = try c.decode(String.self, forKey: .fileName)
    }
    enum CodingKeys: String, CodingKey { case fileId, fileName }
}
struct PersonalCalendarEvent: Codable, Identifiable {
    let id: String
    let deviceId: String
    let projectKey: String
    let projectUid: String?
    let projectName: String
    let title: String
    let dueDate: String
    let dueTime: String?
    let timeZone: String
    let remindAt: String?
    let status: String
    let updatedAt: String?
    let files: [CalendarFile]
    var project: RelayProject { RelayProject(deviceId: deviceId, deviceName: nil, key: projectKey, name: projectName, projectUid: projectUid) }
    var projectIdentity: String { projectUid ?? (deviceId + ":" + projectKey) }
    var reminderDate: Date? { PersonalDates.instant(remindAt) }
    func isWithin(days: Int, now: Date = Date()) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: dueDate), let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return false }
        return status == "OPEN" && date >= calendar.startOfDay(for: now) && date < end
    }
}
enum PersonalDates {
    static func instant(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value)
    }
    static func display(_ value: String?) -> String? {
        instant(value)?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.formatLocale))
    }
    static func dateOnly(_ value: String?) -> String? {
        instant(value)?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.formatLocale))
    }
}
struct PersonalCalendar: Decodable {
    let enabled: Bool
    let subscriptionActive: Bool
    var cloudAccess: CloudAccess? = nil
    var billing: CloudBilling? = nil
    var canUseCloud: Bool { cloudAccess?.canUse ?? subscriptionActive }
    var canReadCloud: Bool { cloudAccess?.canRead ?? subscriptionActive }
    var canWriteCloud: Bool { cloudAccess?.canWrite ?? subscriptionActive }
    let events: [PersonalCalendarEvent]
    let syncedAt: String?
    /// Over 5,000 tasks on a desktop the server syncs 5,000 of them and says so (R1 D8); never show it as the full list.
    /// Lenient: a flag of the wrong type reads as false instead of failing the whole calendar.
    var truncated: LenientFlag? = nil
    var isTruncated: Bool { truncated?.value == true }
}
/// A boolean that decodes anything that is not a JSON boolean as false.
struct LenientFlag: Decodable {
    let value: Bool
    init(from decoder: Decoder) throws { value = (try? decoder.singleValueContainer().decode(Bool.self)) ?? false }
}
struct PersonalSettings: Decodable { let enabled: Bool; let subscriptionActive: Bool }
struct PendingPersonalQuestion: Codable, Equatable {
    let conversationId: String?
    let message: String
    let requestId: String
    init(conversationId: String?, message: String, requestId: String = UUID().uuidString.lowercased()) {
        self.conversationId = conversationId; self.message = message; self.requestId = requestId
    }
}

/// All responses are scoped to the session and host captured before the request.
struct PersonalWorkspaceService {
    var session: URLSession = .shared
    var baseURL: () -> URL = { Backend.baseURL }
    var sessionID: () -> String? = { SessionStore.current }
    /// False once the account or site a service was bound to is no longer the current one.
    private var current: () -> Bool = { true }
    init(session: URLSession = .shared, baseURL: @escaping () -> URL = { Backend.baseURL }, sessionID: @escaping () -> String? = { SessionStore.current }) {
        self.session = session; self.baseURL = baseURL; self.sessionID = sessionID
    }
    /// The same service for the account and site of this moment only: after either changes it sends nothing more and
    /// gives no late answer.
    func bound() -> PersonalWorkspaceService {
        let host = baseURL(), account = sessionID()
        var bound = PersonalWorkspaceService(session: session, baseURL: { host }, sessionID: { account })
        bound.current = { [baseURL, sessionID] in baseURL() == host && sessionID() == account }
        return bound
    }
    private struct Response<T: Decodable>: Decodable { let code: Int; let message: String?; let data: T? }

    func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json") async throws -> T {
        guard current() else { throw CancellationError() }
        let host = baseURL()
        guard let account = sessionID() else { throw APIError(message: tr("error.signInRequired")) }
        var req = API.request(host.appendingPathComponent(path))
        req.setValue(account, forHTTPHeaderField: "X-Session-Id")
        req.httpMethod = method; req.httpBody = body
        req.timeoutInterval = 240
        if body != nil { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        req = try await CloudEpoch.shared.authorize(req, session: session)
        guard current(), sessionID() == account, baseURL() == host else { throw CancellationError() }
        let (data, response) = try await session.data(for: req, delegate: path.hasPrefix("/api/feedback") ? PersonalFeedbackNoRedirect() : nil)
        try Task.checkCancellation()
        guard current(), sessionID() == account, baseURL() == host else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw APIError(message: tr("error.network")) }
        let envelope = try JSONDecoder().decode(Response<T>.self, from: data)
        guard envelope.code == 0, let value = envelope.data else { throw APIError(message: envelope.message ?? tr("error.badResponse")) }
        return value
    }
    func reportAssistant(_ conversationID: String, description: String) async throws -> Int64 {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = UUID(uuidString: conversationID), !text.isEmpty, text.count <= 2000 else {
            throw APIError(message: tr("error.badResponse"))
        }
        let payload = try JSONSerialization.data(withJSONObject: [
            "kind": "BUG", "text": text, "page": "mobile/personal/assistant",
            "clientContext": ["type": "ai-content-report", "platform": "ios", "conversationId": id.uuidString.lowercased()]
        ])
        let boundary = "awd-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"payload\"\r\n\r\n".utf8)
        body.append(payload)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        struct Receipt: Decodable { let id: Int64 }
        let receipt: Receipt = try await request("/api/feedback", method: "POST", body: body, contentType: "multipart/form-data; boundary=" + boundary)
        guard receipt.id > 0 else { throw APIError(message: tr("error.badResponse")) }
        return receipt.id
    }
    func assistantReport(_ id: Int64) async throws -> PersonalAssistantReport? {
        guard id > 0 else { throw APIError(message: tr("error.badResponse")) }
        struct Reports: Decodable { let items: [PersonalAssistantReport] }
        let reports: Reports = try await request("/api/feedback/mine")
        return reports.items.first { $0.id == id && $0.aiContentReport == true }
    }
    func status() async throws -> AssistantStatus { try await request("/api/mobile/assistant/status") }
    func calendar() async throws -> PersonalCalendar { try await request("/api/mobile/calendar/events") }
    /// The server replies with the same state as `status()`.
    func configureAssistant(enabled: Bool) async throws -> AssistantStatus {
        try await configure("assistant", enabled: enabled, consentVersion: enabled ? ContractCapabilities.assistantConsentVersion : nil)
    }
    func configureCalendar(enabled: Bool) async throws -> PersonalSettings {
        try await configure("calendar", enabled: enabled, consentVersion: ContractCapabilities.calendarConsentVersion)
    }
    private func configure<T: Decodable>(_ feature: String, enabled: Bool, consentVersion: String?) async throws -> T {
        var payload: [String: Any] = ["enabled": enabled]
        if let consentVersion { payload["consentVersion"] = consentVersion }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await request("/api/mobile/\(feature)/settings", method: "PUT", body: body)
    }
    func copyConversation(_ id: String, to project: RelayProject) async throws -> ConversationProjectCopy {
        guard let target = ConversationCopyTarget.projectID(project), !id.isEmpty,
              let escaped = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw APIError(message: tr("error.badResponse"))
        }
        let body = try JSONSerialization.data(withJSONObject: ["targetProjectId": target])
        let result: ConversationProjectCopy = try await request("/api/mobile/assistant/conversations/\(escaped)/copy-to-project", method: "POST", body: body)
        guard result.mode == "copy", result.sourcePreserved, !result.filesCopied,
              result.sourceConversationId == id, result.targetProjectId == target,
              !result.conversationId.isEmpty else { throw APIError(message: tr("error.badResponse")) }
        return result
    }
    func history(_ id: String) async throws -> PersonalConversation { try await request("/api/mobile/assistant/conversations/" + id) }
    func ask(_ question: PendingPersonalQuestion) async throws -> AssistantReply {
        let account = sessionID(); let host = baseURL()
        let reply: AssistantReply = try await request("/api/mobile/assistant/chat", method: "POST", body: JSONEncoder().encode(question))
        return try await completed(reply, question: question, account: account, host: host)
    }
    func recover(_ question: PendingPersonalQuestion) async throws -> AssistantReply {
        let account = sessionID(); let host = baseURL()
        let reply: AssistantReply = try await request("/api/mobile/assistant/requests/" + question.requestId)
        return try await completed(reply, question: question, account: account, host: host)
    }
    private func completed(_ initial: AssistantReply, question: PendingPersonalQuestion, account: String?, host: URL) async throws -> AssistantReply {
        var reply = initial
        for _ in 0..<120 {
            if reply.status != "running" { break }
            try await Task.sleep(for: .seconds(2))
            guard sessionID() == account, baseURL() == host else { throw CancellationError() }
            reply = try await request("/api/mobile/assistant/requests/" + question.requestId)
        }
        guard reply.status == "completed", reply.requestId == question.requestId else { throw APIError(message: tr("error.network")) }
        return reply
    }
}

private final class PersonalFeedbackNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
