// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
#if DEBUG
import Foundation

/// UI tests of the assistants area: a made-up computer that answers with contract/fixtures/assistants.json, which the
/// test passes in the launch environment. No request leaves the phone.
///
/// Arguments: `-AWDAssistantsUITest` turns it on (with `-AWDWorkspaceUITest`); `-AWDAssistantsOffline` the computer is
/// away and the last list is remembered; `-AWDAssistantsQuestion` the first message is answered with a question;
/// `-AWDAssistantsSlow` it keeps working; `-AWDAssistantsRefuse` decisions are not taken; `-AWDAssistantsDisabled` the area is not available.
enum AssistantsUITestSeed {
    static let environmentKey = "AWDAssistantsFixture"
    static var isOn: Bool { has("-AWDAssistantsUITest") }
    static func has(_ argument: String) -> Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    static func service() -> AssistantsService {
        AssistantsCache.clear()
        let cache = AssistantsCache(scope: { "ui-test" })
        if has("-AWDAssistantsOffline") {
            cache.write(true, "available", scope: "ui-test")
            if let list = try? JSONSerialization.data(withJSONObject: AssistantsUITestComputer.shared.data("list", "online-three")),
               let known = try? JSONDecoder().decode(AssistantList.self, from: list).located {
                cache.write(known, "list", scope: "ui-test")
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AssistantsUITestProtocol.self]
        return AssistantsService(session: URLSession(configuration: config), baseURL: { URL(string: "https://assistants.invalid")! },
                                 sessionID: { "synthetic-assistants-account" }, cache: cache)
    }
}

/// The state behind the replies. Requests arrive on URLSession's queues, hence the lock.
private final class AssistantsUITestComputer: @unchecked Sendable {
    typealias Object = [String: Any]
    static let shared = AssistantsUITestComputer()
    private let lock = NSLock()
    private let fixture: Object
    private var decisions: [Int: String] = [:]
    private var messages: [Object] = []
    private var polls = 0
    private var asked = false

    private init() {
        let raw = ProcessInfo.processInfo.environment[AssistantsUITestSeed.environmentKey] ?? "{}"
        fixture = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? Object ?? [:]
    }

    private func reply(_ section: String, _ name: String) -> Object {
        let cases = fixture[section] as? [Object] ?? []
        return cases.first { $0["name"] as? String == name }?["json"] as? Object ?? ["code": 1]
    }

    func data(_ section: String, _ name: String) -> Object { reply(section, name)["data"] as? Object ?? [:] }

    private var entries: [Object] {
        (data("inbox", "pending")["entries"] as? [Object] ?? []).map { entry in
            guard let id = entry["id"] as? Int, let decision = decisions[id] else { return entry }
            return entry.merging(["decision": decision]) { _, new in new }
        }
    }
    private var pending: [Object] { entries.filter { $0["decision"] as? String == "PENDING" } }

    func answer(_ path: [String], method: String, body: Object) -> Object {
        lock.lock(); defer { lock.unlock() }
        let away = AssistantsUITestSeed.has("-AWDAssistantsOffline")
        func ok(_ section: String, _ name: String, _ change: Object = [:]) -> Object {
            ["code": 0, "data": data(section, name).merging(change) { _, new in new }]
        }
        if path.last == "assistants" {
            if AssistantsUITestSeed.has("-AWDAssistantsDisabled") { return reply("list", "disabled") }
            if away { return reply("list", "offline-with-cache") }
            // The fixture's lists and inbox are separate cases; here they describe the same computer.
            var assistants = data("list", "online-three")["assistants"] as? [Object] ?? []
            if !assistants.isEmpty { assistants[0]["pendingCount"] = pending.count }
            let total = assistants.reduce(0) { $0 + ($1["pendingCount"] as? Int ?? 0) }
            return ok("list", "online-three", ["assistants": assistants, "pendingTotal": total])
        }
        if path.last == "assignments" { return reply("tasks", away ? "offline" : "three-groups") }
        if path.last == "inbox" {
            return away ? reply("inbox", "offline") : ok("inbox", "pending", ["entries": pending, "pendingCount": pending.count])
        }
        if path.contains("inbox"), let id = path.compactMap({ Int($0) }).first {
            if path.last == "decision" {
                if AssistantsUITestSeed.has("-AWDAssistantsRefuse") { return reply("decision", "rejected") }
                decisions[id] = body["decision"] as? String
            }
            guard let entry = entries.first(where: { $0["id"] as? Int == id }) else { return ["code": 1] }
            return ok("entry", "success-draft", ["entry": entry, "pendingCount": pending.count + 1])
        }
        return chat(path, method: method, body: body, away: away, ok: ok)
    }

    private func chat(_ path: [String], method: String, body: Object, away: Bool, ok: (String, String, Object) -> Object) -> Object {
        if away { return reply("chat", "offline") }
        switch path.last {
        case "answer":
            asked = false; polls = 0
            return reply("answer", "accepted")
        case "stop":
            polls = 100
            return reply("stop", "stopped")
        case "chat" where method == "POST":
            messages.append(["id": String(messages.count + 1), "role": "user", "text": body["text"] ?? "", "createdAt": "2026-12-22T10:00:00"])
            asked = AssistantsUITestSeed.has("-AWDAssistantsQuestion"); polls = 0
            return reply("send", "accepted")
        default:
            break
        }
        guard !messages.isEmpty else { return reply("chat", "empty") }
        if asked { return ok("chat", "question-confirm", ["messages": messages]) }
        polls += 1
        // `-AWDAssistantsSlow` stays at work, for the picture of that state.
        if polls < 2 || (AssistantsUITestSeed.has("-AWDAssistantsSlow") && polls < 100) {
            return ok("chat", "running-with-activity", ["messages": messages])
        }
        if messages.last?["role"] as? String == "user" {
            let known = data("chat", "finished-multi-turn")["messages"] as? [Object] ?? []
            if polls < 100, let answer = known.first(where: { $0["role"] as? String == "assistant" }) {
                messages.append(answer.merging(["id": String(messages.count + 1)]) { _, new in new })
            }
        }
        return ok("chat", "finished-multi-turn", ["messages": messages])
    }
}

private final class AssistantsUITestProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(buffer, count: count)
            }
        }
        let body = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
        let path = request.url!.path.split(separator: "/").map(String.init)
        let reply = AssistantsUITestComputer.shared.answer(path, method: request.httpMethod ?? "GET", body: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
