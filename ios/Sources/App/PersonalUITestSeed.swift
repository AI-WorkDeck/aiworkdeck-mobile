// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
#if DEBUG
import Foundation

/// Explicit UI-test transport. Synthetic requests cannot reach a real account or host.
enum PersonalUITestSeed {
    static let isOn = ["-AWDPersonalUITest", "-AWDWorkspaceUITest", "-AWDRecordingUITest"].contains { ProcessInfo.processInfo.arguments.contains($0) }
    @MainActor private static var captureSeeded = false
    @MainActor static func startCaptureFixture() {
        guard !captureSeeded else { return }; captureSeeded = true
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-AWDSilenceReminderUITest") { AudioRecorderService.shared.beginFakeRecording(seconds: 300) }
        if args.contains("-AWDPauseRecordingUITest") { AudioRecorderService.shared.beginFakeRecording(seconds: 35, paused: true) }
        if args.contains("-AWDPausedVideoUITest") { CameraService.shared.beginFakePausedVideo() }
    }
    /// A made-up answer with paragraphs, a list and inline Markdown, in the interface language.
    static var richAnswer: String {
        if L10n.locale.hasPrefix("zh") {
            return "\u{4ECA}\u{5929}\u{6709}\u{4E24}\u{4EF6}\u{4E8B}\u{FF1A}\n\n1. **14:30** \u{6838}\u{5BF9}\u{8BC1}\u{636E}\u{6E05}\u{5355}\u{FF08}Alpha project\u{FF09}\n2. \u{4E0B}\u{5348}\u{4E94}\u{70B9}\u{524D}\u{63D0}\u{9192}\u{5BA2}\u{6237}\u{8865}\u{9F50}\u{7F3A}\u{5931}\u{6750}\u{6599}\n\n\u{5982}\u{9700}\u{67E5}\u{770B}\u{539F}\u{4EF6}\u{FF0C}\u{6253}\u{5F00} *evidence.pdf*\u{3002}"
        }
        return "Two things today:\n\n1. **14:30** review the evidence checklist (Alpha project)\n2. Remind the client about missing exhibits before 5 pm\n\nThe source file is *evidence.pdf*."
    }
    static func service() -> PersonalWorkspaceService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PersonalUITestProtocol.self]
        return PersonalWorkspaceService(session: URLSession(configuration: config), baseURL: { URL(string: "https://personal.invalid")! }, sessionID: { "synthetic-personal-account" })
    }
}
private final class PersonalUITestProtocol: URLProtocol {
    nonisolated(unsafe) private static var desktopReceipt: [String: Any] = [:]
    nonisolated(unsafe) private static var reportAttempts = 0
    nonisolated(unsafe) private static var reportRefreshes = 0
    nonisolated(unsafe) private static var failedOnce = false
    nonisolated(unsafe) private static var settingsAttempts = 0
    nonisolated(unsafe) private static var assistantTurnedOn = false
    nonisolated(unsafe) private static var assistantTurnedOff = false
    nonisolated(unsafe) private static var assistantReconfirmed = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        var value: Any = [:]
        if path == "/api/feedback" {
            Self.reportAttempts += 1
            if ProcessInfo.processInfo.arguments.contains("-AWDReportRetryUITest") && Self.reportAttempts == 1 {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return
            }
            value = ["id": 1778]
        } else if path == "/api/feedback/mine" {
            Self.reportRefreshes += 1
            if ProcessInfo.processInfo.arguments.contains("-AWDReportRetryUITest") && Self.reportRefreshes == 1 {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return
            }
            value = ["items": [["id": 1778, "status": "RESOLVED", "aiContentReport": true, "reporterResponse": "Synthetic human review response", "responsePublishedAt": "2026-11-17T01:00:00Z"]]]
        } else if path.hasSuffix("assistant/status") {
            // -AWDAssistantGate: not turned on yet; -AWDAssistantNoAccess: no cloud subscription (the two gate states).
            value = assistantStatus()
        } else if path.hasSuffix("assistant/settings") {
            // -AWDAssistantSettingsFail n: the nth attempt to turn the assistant on fails, the others are saved.
            Self.settingsAttempts += 1
            if Self.settingsAttempts == UserDefaults.standard.integer(forKey: "AWDAssistantSettingsFail") {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return
            }
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 1024); while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; data.append(bytes, count: n) } }
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            Self.assistantTurnedOn = body["enabled"] as? Bool ?? true
            Self.assistantTurnedOff = !Self.assistantTurnedOn
            if Self.assistantTurnedOn && body["consentVersion"] as? String == ContractCapabilities.assistantConsentVersion {
                Self.assistantReconfirmed = true
            }
            value = assistantStatus()
        } else if path.hasSuffix("calendar/events") {
            let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"; formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            let args = ProcessInfo.processInfo.arguments
            let day = { (offset: Double) in formatter.string(from: Date().addingTimeInterval(offset * 86_400)) }
            var events: [[String: Any]] = [
                ["id": "synthetic-event", "deviceId": "synthetic-desktop", "projectKey": "alpha", "projectName": "Alpha project", "title": "Review evidence checklist", "dueDate": day(0), "dueTime": "14:30", "timeZone": "Asia/Shanghai", "remindAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)), "status": "OPEN", "files": [["fileId": 7, "fileName": "evidence.pdf"]]]]
            // Visual upgrade pictures: -AWDCalendarRich adds events over the next days, -AWDCalendarEmpty leaves today
            // empty with one event next week, -AWDCalendarGate is not turned on yet.
            if args.contains("-AWDCalendarRich") {
                events += [
                    ["id": "synthetic-event-2", "deviceId": "synthetic-desktop", "projectKey": "beta", "projectName": "Beta project", "title": "Call the client about the missing exhibits", "dueDate": day(0), "dueTime": "17:00", "timeZone": "Asia/Shanghai", "status": "OPEN", "files": [] as [Any]],
                    ["id": "synthetic-event-3", "deviceId": "synthetic-desktop", "projectKey": "alpha", "projectName": "Alpha project", "title": "File the reply brief", "dueDate": day(1), "dueTime": "09:00", "timeZone": "Asia/Shanghai", "status": "OPEN", "files": [] as [Any]],
                    ["id": "synthetic-event-4", "deviceId": "synthetic-desktop", "projectKey": "beta", "projectName": "Beta project", "title": "Hearing preparation", "dueDate": day(2), "timeZone": "Europe/London", "status": "OPEN", "files": [] as [Any]]]
            }
            if args.contains("-AWDCalendarEmpty") {
                events = [["id": "synthetic-event-later", "deviceId": "synthetic-desktop", "projectKey": "alpha", "projectName": "Alpha project", "title": "Review evidence checklist", "dueDate": day(6), "dueTime": "10:00", "timeZone": "Asia/Shanghai", "status": "OPEN", "files": [] as [Any]]]
            }
            value = ["enabled": !args.contains("-AWDCalendarGate"), "subscriptionActive": true, "events": args.contains("-AWDCalendarGate") ? [] : events]
        } else if path.hasSuffix("/copy-to-desktop") {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 1024); while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; data.append(bytes, count: n) } }
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            Self.desktopReceipt = body.merging(["status": "QUEUED", "sourcePreserved": true, "filesCopied": false, "sourceConversationId": "00000000-0000-4000-8000-000000001778", "conversationId": "desktop-conversation", "messageCount": 2, "expiresAt": "2026-11-10T00:00:00Z"]) { _, new in new }
            value = Self.desktopReceipt
        } else if path.contains("/assistant/desktop-copies/") {
            value = Self.desktopReceipt.merging(["status": "DELIVERED"]) { _, new in new }
        } else if path.hasSuffix("/desktop-copies") {
            value = [] as [String]
        } else if path.hasSuffix("/copy-to-project") {
            value = ["mode": "copy", "sourcePreserved": true, "sourceConversationId": "00000000-0000-4000-8000-000000001778", "conversationId": "copied-conversation", "targetProjectId": 12, "messageCount": 2, "filesCopied": false]
        } else if path.hasSuffix("assistant/chat") {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 1024); while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; data.append(bytes, count: n) } }
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let args = ProcessInfo.processInfo.arguments
            // Visual upgrade pictures: -AWDAssistantFailOnce fails the first question (then Retry works),
            // -AWDAssistantFailReason refuses the first one with a server message, -AWDAssistantSlow answers after 60 s (the thinking line), -AWDAssistantRich answers with Markdown.
            if args.contains("-AWDAssistantFailReason") && !Self.failedOnce {
                Self.failedOnce = true
                let refusal = try! JSONSerialization.data(withJSONObject: ["code": 1, "message": tr("error.rateLimited")])
                finish(refusal); return
            }
            if args.contains("-AWDAssistantFailOnce") && !Self.failedOnce {
                Self.failedOnce = true
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return
            }
            let answer = args.contains("-AWDAssistantRich") ? PersonalUITestSeed.richAnswer : "Review the evidence checklist today. The source is Alpha project."
            value = ["status": "completed", "conversationId": "00000000-0000-4000-8000-000000001778", "requestId": body["requestId"] ?? "", "answer": answer, "sources": [["deviceId": "synthetic-desktop", "projectKey": "alpha", "projectName": "Alpha project", "sourceUpdatedAt": "2026-10-27T00:00:00Z"]]]
            if args.contains("-AWDAssistantSlow") {
                let data = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": value])
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in self?.finish(data) }
                return
            }
        }
        let data = try! JSONSerialization.data(withJSONObject: ["code": 0, "data": value])
        finish(data)
    }
    private func assistantStatus() -> [String: Any] {
        let args = ProcessInfo.processInfo.arguments
        let reconfirm = args.contains("-AWDAssistantReconfirm") && !Self.assistantReconfirmed && !Self.assistantTurnedOff
        let latestOnlyBlock = reconfirm && args.contains("-AWDAssistantLatestOnly")
        let consent = !Self.assistantTurnedOff && (Self.assistantTurnedOn || !args.contains("-AWDAssistantGate"))
        return ["enabled": consent && !latestOnlyBlock && !args.contains("-AWDAssistantNoAccess"),
                "consentEnabled": consent && !latestOnlyBlock,
                "consentVersion": latestOnlyBlock ? ContractCapabilities.assistantConsentVersion : "2026-10-27",
                "reconfirmRequired": reconfirm,
                "subscriptionActive": !args.contains("-AWDAssistantNoAccess"), "backupEnabled": true, "summaryCount": 2]
    }
    private func finish(_ data: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
