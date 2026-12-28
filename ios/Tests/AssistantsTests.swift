// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreText
import XCTest
@testable import Workdeck

/// contract/fixtures/assistants.json: every case is decoded and must give what `expect` says; then the rules that need
/// more than one reply (rollback, resending, polling, the area not being available).
@MainActor
final class AssistantsTests: XCTestCase {
    private typealias Object = [String: Any]

    private let mine = AssistantKey(id: 1, device: "desktop-a")

    override func setUp() async throws { AssistantsStub.reset() }

    private func cases(_ section: String) throws -> [Object] {
        let url = Bundle(for: Self.self).resourceURL!.appendingPathComponent("fixtures/assistants.json")
        let all = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! Object
        let cases = all[section] as! [Object]
        XCTAssertFalse(cases.isEmpty)
        return cases
    }
    private func fixture(_ section: String, _ name: String) throws -> Object {
        try XCTUnwrap(cases(section).first { $0["name"] as? String == name }?["json"] as? Object)
    }
    private func reply<T: DesktopReply>(_ item: Object, as type: T.Type = T.self) throws -> AssistantsReply<T> {
        guard let json = item["json"] as? Object else { return .decode(status: item["httpStatus"] as? Int ?? 200, body: Data()) }
        return .decode(status: item["httpStatus"] as? Int ?? 200, body: try JSONSerialization.data(withJSONObject: json))
    }
    private func name(_ item: Object) -> String { item["name"] as! String }

    // MARK: Fixture

    func testList() throws {
        let all = try cases("list")
        for item in all {
            let expect = item["expect"] as! Object
            var known: [Assistant]?
            if let earlier = item["known"] as? String {
                known = try reply(XCTUnwrap(all.first { name($0) == earlier }), as: AssistantList.self).data?.assistants
            }
            let state = AssistantsListState(try reply(item), known: known)
            let view: AssistantsListState.View = switch expect["view"] as! String { case "hidden": .hidden; case "error": .error; default: .list }
            XCTAssertEqual(state.view, view, name(item))
            XCTAssertEqual(state.view == .hidden ? nil : state.problem?.key("assistants.loadFailed"), expect["notice"] as? String, name(item))
            XCTAssertEqual(state.dimmed, expect["dimmed"] as! Bool, name(item))
            XCTAssertEqual(state.badge, expect["badge"] as? Int, name(item))
            let rows = expect["rows"] as! [Object]
            XCTAssertEqual(state.rows.count, rows.count, name(item))
            for (row, want) in zip(state.rows, rows) {
                XCTAssertEqual(Int(row.id), want["id"] as? Int, name(item))
                XCTAssertEqual(row.pending, want["pending"] as? Int, name(item))
                XCTAssertEqual(AssistantBadge(row.assistant).tone.rawValue, want["tone"] as? String, name(item))
                XCTAssertEqual(AssistantBadge(row.assistant).glyph, want["glyph"] as? String, name(item))
                let matter = row.assistant.recentMatterName, opener = want["opener"] as! Object
                XCTAssertEqual(matter == nil ? "assistants.chat.opener.standing" : "assistants.chat.opener.newFiles", opener["key"] as? String, name(item))
                XCTAssertEqual(matter, (opener["params"] as! Object)["name"] as? String, name(item))
            }
        }
    }

    func testTasks() throws {
        for item in try cases("tasks") {
            let expect = item["expect"] as! Object, reply = try reply(item, as: AssistantTasks.self)
            let tasks = reply.data?.assignments ?? []
            XCTAssertEqual(reply.problem?.key(""), expect["notice"] as? String, name(item))
            XCTAssertEqual(reply.problem == nil && tasks.isEmpty ? "assistants.tasks.empty" : nil, expect["empty"] as? String, name(item))
            let groups = expect["groups"] as! [String: [Int]]
            for (group, key) in [(AssistantTask.Group.running, "running"), (.waiting, "waiting"), (.done, "done")] {
                XCTAssertEqual(tasks.filter { $0.group == group }.map { Int($0.id) }, groups[key], name(item))
            }
            let rows = expect["rows"] as! [Object]
            XCTAssertEqual(tasks.count, rows.count)
            for (task, want) in zip(tasks, rows) {
                XCTAssertEqual(AssistantsText.trigger(task.trigger), line(want["trigger"]), task.title)
                XCTAssertEqual(task.problemKey, want["state"] as? String, task.title)
                XCTAssertEqual(AssistantsText.third(task), line(want["month"]) ?? (want["state"] as? String).map { .init(key: $0) }, task.title)
            }
        }
    }
    private func line(_ value: Any?) -> AssistantsText.Line? {
        guard let value = value as? Object else { return nil }
        return .init(key: value["key"] as! String, params: (value["params"] as! Object).mapValues { "\($0)" })
    }

    private func check(_ entry: AssistantEntry, _ expect: Object, _ name: String) {
        let names: [AssistantEntry.Action: String] = [.accept: "accept", .ignore: "ignore", .undo: "undo"]
        XCTAssertEqual(Int(entry.id), expect["id"] as? Int, name)
        XCTAssertEqual(entry.actions.map { names[$0]! }, expect["actions"] as? [String], name)
        XCTAssertEqual(entry.statusKey, expect["status"] as? String, name)
        XCTAssertEqual(entry.openOnDesktop, expect["openOnDesktop"] as? Bool, name)
        XCTAssertEqual(entry.failureText, expect["failureMessage"] as? String, name)
        XCTAssertEqual(entry.heading, expect["heading"] as? String, name)
        let cost = AssistantsText.cost(entry.cost), want = expect["cost"] as? Object
        XCTAssertEqual(cost == nil, want == nil, name)
        XCTAssertEqual(cost?.key, want?["key"] as? String, name)
        XCTAssertEqual(cost?.amount, want?["amount"] as? String, name)
    }

    func testInboxAndEntries() throws {
        for item in try cases("inbox") {
            let expect = item["expect"] as! Object, reply = try reply(item, as: AssistantInbox.self)
            let entries = reply.data?.entries ?? [], wanted = expect["entries"] as! [Object]
            XCTAssertEqual(AssistantsListState.shown(reply.data?.pendingCount), expect["pending"] as? Int, name(item))
            XCTAssertEqual(reply.problem?.key(""), expect["notice"] as? String, name(item))
            XCTAssertEqual(reply.problem == nil && entries.isEmpty ? "assistants.decisions.empty" : nil, expect["empty"] as? String, name(item))
            XCTAssertEqual(entries.count, wanted.count, name(item))
            for (entry, want) in zip(entries, wanted) { check(entry, want, name(item)) }
        }
        for item in try cases("entry") {
            check(try XCTUnwrap(reply(item, as: AssistantEntryReply.self).data?.entry), item["expect"] as! Object, name(item))
        }
    }

    /// The request that is sent, and what the page holds afterwards.
    func testDecisions() async throws {
        for item in try cases("decision") {
            AssistantsStub.reset()
            let expect = item["expect"] as! Object, wanted = (item["request"] as! Object)["decision"] as! String
            let undo = wanted == "PENDING"
            AssistantsStub.answer("/inbox/201", try fixture("entry", undo ? "ignored" : "success-draft"))
            AssistantsStub.answer("/inbox", try fixture("inbox", "pending"))
            AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
            let area = AssistantsModel(service: AssistantsStub.service())
            await area.refresh()
            let page = area.page(mine)
            await page.refreshInbox()
            await page.refreshEntry(201)
            let before = try XCTUnwrap(page.entry(201))
            AssistantsStub.answer("/decision", item["json"] as? Object)
            // After the decision the computer cannot be asked again, so what is left is what the reply said.
            let away = expect["messageKey"] as? String == "assistants.offline"
            AssistantsStub.answer("/inbox", away ? try fixture("inbox", "offline") : nil)
            AssistantsStub.answer("/inbox/201", nil)
            AssistantsStub.answer("/assistants", nil)
            await page.decide(before, undo ? .undo : wanted == "ACCEPTED" ? .accept : .ignore)

            let sent = try XCTUnwrap(AssistantsStub.requests.first { $0.path.hasSuffix("/decision") })
            XCTAssertEqual(sent.body["decision"] as? String, wanted, name(item))
            XCTAssertEqual(sent.body["deviceId"] as? String, "desktop-a", "Entry ids are per computer")
            let ok = expect["ok"] as! Bool
            let said = page.failedEntries[201] ?? (page.inboxProblem?.desktopAway == true ? page.inboxProblem?.key("") : nil)
            XCTAssertEqual(said, expect["messageKey"] as? String, name(item))
            XCTAssertEqual(page.entry(201)?.decision, ok ? expect["decision"] as? String : before.decision, name(item))
            XCTAssertEqual(area.list?.badge, ok ? expect["pending"] as? Int : 3, name(item))
            if expect["rollback"] as! Bool { XCTAssertEqual(page.inbox?.map(\.id), [201, 202, 203, 204]) }
        }
    }

    func testChat() async throws {
        for item in try cases("chat") {
            let expect = item["expect"] as! Object, reply = try reply(item, as: AssistantChat.self), label = name(item)
            let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
            chat.apply(reply, after: item["after"] as? String)
            XCTAssertEqual(chat.shown.map(\.id), expect["messageIds"] as? [String], label)
            if let text = expect["lastText"] as? String { XCTAssertEqual(chat.shown.last?.text, text, label) }
            let ended = (expect["ended"] as? [Object] ?? []).map { "\($0["id"]!) \($0["key"]!)" }
            XCTAssertEqual(chat.shown.filter { $0.end != nil }.map { "\($0.id) \($0.end!)" }, ended, label)
            XCTAssertEqual(chat.earlier, expect["earlier"] as? Bool, label)
            XCTAssertEqual(chat.busy, expect["poll"] as? Bool, label)
            let composer: AssistantChatModel.Composer = switch expect["composer"] as! String { case "busy": .busy; case "disabled": .disabled; default: .enabled }
            XCTAssertEqual(chat.composer, composer, label)
            let working = expect["working"] as? Object
            XCTAssertEqual(chat.working, working.map { $0["text"] as? String ?? tr($0["key"] as! String) }, label)
            XCTAssertEqual(chat.showOpeners, expect["showOpeners"] as? Bool, label)
            let question = expect["question"] as? Object
            XCTAssertEqual(chat.question?.id, question?["id"] as? String, label)
            XCTAssertEqual(chat.question?.options.map(\.id), question?["optionIds"] as? [String], label)
            XCTAssertEqual(chat.messages.filter { $0.truncated == true }.map(\.id), expect["truncatedIds"] as? [String], label)
            XCTAssertEqual(chat.problem?.key("assistants.loadFailed"), expect["notice"] as? String, label)
            let failure = AssistantsText.failure(chat.failed), wanted = expect["failure"] as? Object
            XCTAssertEqual(failure == nil, wanted == nil, label)
            XCTAssertEqual(failure?.key, wanted?["key"] as? String, label)
            XCTAssertEqual(failure?.text, wanted?["text"] as? String, label)
        }
    }

    func testSend() async throws {
        for item in try cases("send") {
            AssistantsStub.reset()
            let expect = item["expect"] as! Object, label = name(item), text = (item["request"] as! Object)["text"] as! String
            AssistantsStub.answer("GET /chat", try fixture("chat", "empty"))
            let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
            await chat.refresh()
            AssistantsStub.answer("POST /chat", item["json"] as? Object)
            await chat.send(text)
            let first = try XCTUnwrap(AssistantsStub.requests.last)
            XCTAssertEqual(first.body["text"] as? String, text, label)
            XCTAssertEqual(first.body["deviceId"] as? String, "desktop-a", label)
            XCTAssertNil(first.body["conversationId"], "\(label): no conversation yet, so the computer starts one")
            XCTAssertEqual(chat.outgoing?.failure, expect["messageKey"] as? String, label)
            XCTAssertEqual(chat.conversationID, expect["conversationId"] as? String, label)
            guard expect["keepRequestId"] as! Bool else { continue }
            // The computer is back and free; the resend must carry the same id.
            chat.apply(.decode(status: 200, body: try JSONSerialization.data(withJSONObject: fixture("chat", "empty"))), after: nil)
            AssistantsStub.answer("POST /chat", try fixture("send", "accepted"))
            await chat.resend()
            let second = try XCTUnwrap(AssistantsStub.requests.last)
            XCTAssertEqual(second.body["requestId"] as? String, first.body["requestId"] as? String, label)
            XCTAssertNil(chat.outgoing?.failure, label)
        }
    }

    func testAnswerAndStop() async throws {
        for item in try cases("answer") {
            AssistantsStub.reset()
            let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
            AssistantsStub.answer("GET /chat", try fixture("chat", "question-confirm"))
            await chat.refresh()
            AssistantsStub.answer("/chat/answer", item["json"] as? Object)
            await chat.answer(try XCTUnwrap(chat.question?.options.first))
            let ok = (item["expect"] as! Object)["ok"] as! Bool
            XCTAssertEqual(AssistantsStub.requests.last?.body as? [String: String], item["request"] as? [String: String], name(item))
            XCTAssertEqual(chat.question == nil, ok, name(item))
            XCTAssertEqual(chat.actionFailed, ok ? nil : "personal.notSent", name(item))
            await chat.refresh()
            XCTAssertEqual(chat.question == nil, ok, "An answered question does not come back while the computer catches up")
        }
        AssistantsStub.reset()
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "running-with-activity"))
        await chat.refresh()
        for item in try cases("stop") {
            AssistantsStub.answer("/chat/stop", item["json"] as? Object)
            await chat.stop()
            let sent = AssistantsStub.requests.last { $0.path.hasSuffix("/chat/stop") }
            XCTAssertEqual(sent?.body as? [String: String], item["request"] as? [String: String], name(item))
            // The computer still says it is working, so not stopping it is a failure.
            XCTAssertEqual(chat.actionFailed == nil, (item["expect"] as! Object)["ok"] as? Bool, name(item))
        }
    }

    // MARK: More than one reply

    /// While an answer is being written its message keeps its id and grows; the user's own bubble is not doubled.
    func testAnAnswerGrowsInPlaceAndPollingStops() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", chatReply([("m1", "user", "a"), ("m2", "assistant", "b")], running: false))
        await chat.refresh()
        AssistantsStub.answer("POST /chat", try fixture("send", "accepted"))
        await chat.send("c")
        XCTAssertTrue(chat.busy)
        // The computer has not started yet: the message stays and the phone keeps asking.
        AssistantsStub.answer("GET /chat", chatReply([], running: false))
        await chat.refresh()
        XCTAssertEqual(chat.outgoing?.text, "c")
        XCTAssertEqual(chat.pollDelay, .seconds(2))
        AssistantsStub.answer("GET /chat", chatReply([("m3", "user", "c"), ("m4", "assistant", "d")], running: true))
        await chat.refresh()
        XCTAssertNil(chat.outgoing)
        AssistantsStub.answer("GET /chat", chatReply([("m3", "user", "c"), ("m4", "assistant", "d and more")], running: false))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "m2")
        XCTAssertEqual(chat.messages.map(\.text), ["a", "b", "c", "d and more"])
        XCTAssertFalse(chat.busy)
        XCTAssertEqual(chat.pollDelay, .seconds(15))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "m4")
    }
    private func chatReply(_ messages: [(String, String, String)], running: Bool) -> [String: Any] {
        ["code": 0, "data": ["desktopOnline": true, "desktopStatus": "ONLINE", "conversationId": "c1", "running": running,
                             "messages": messages.map { ["id": $0.0, "role": $0.1, "text": $0.2] }] as [String: Any]]
    }

    /// While a question waits its text is only on the card. Once it is answered the message that asked it carries the text.
    func testAnAnsweredQuestionStaysInTheConversation() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "question-options"))
        await chat.refresh()
        XCTAssertFalse(chat.busy)
        XCTAssertEqual(chat.composer, .enabled)
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        await chat.answer(try XCTUnwrap(chat.question?.options.last))
        XCTAssertEqual(AssistantsStub.requests.last?.body["optionId"] as? String, "o2")
        AssistantsStub.answer("GET /chat", chatReply([("1009", "assistant", "b\n\nq?"), ("1010", "user", "a")], running: true))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "1008")
        XCTAssertEqual(chat.messages.map(\.id), ["1008", "1009", "1010"])
        XCTAssertEqual(chat.messages[1].text, "b\n\nq?")
        XCTAssertTrue(chat.busy)
    }

    /// Everything asked about an assistant goes to the computer it was listed from.
    func testEveryRequestNamesTheComputer() async throws {
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        AssistantsStub.answer("/inbox", try fixture("inbox", "pending"))
        AssistantsStub.answer("/inbox/201", try fixture("entry", "success-draft"))
        AssistantsStub.answer("/decision", try fixture("decision", "ignore"))
        AssistantsStub.answer("/assignments", try fixture("tasks", "three-groups"))
        AssistantsStub.answer("GET /chat", try fixture("chat", "question-options"))
        AssistantsStub.answer("POST /chat", try fixture("send", "accepted"))
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        AssistantsStub.answer("/chat/stop", try fixture("stop", "stopped"))
        let area = AssistantsModel(service: AssistantsStub.service())
        await area.refresh()
        XCTAssertNil(AssistantsStub.requests.first?.query["deviceId"], "The list is what says which computer it is")
        await area.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["deviceId"], "desktop-a", "The computer that answered is asked again")
        let key = try XCTUnwrap(area.list?.rows.first?.assistant.key)
        XCTAssertEqual(key, mine)
        let page = area.page(key)
        await page.refreshTasks()
        await page.refreshInbox()
        await page.refreshEntry(201)
        await page.decide(try XCTUnwrap(page.entry(201)), .ignore)
        await page.chat.refresh()
        await page.chat.answer(try XCTUnwrap(page.chat.question?.options.first))
        await page.chat.send("x")
        AssistantsStub.answer("GET /chat", try fixture("chat", "running-with-activity"))
        await page.chat.refresh()
        await page.chat.stop()
        let about = AssistantsStub.requests.filter { !$0.path.hasSuffix("/mobile/assistants") }
        for end in ["/assignments", "/inbox", "/inbox/201", "/decision", "/chat", "/chat/answer", "/chat/stop"] {
            XCTAssertTrue(about.contains { $0.path.hasSuffix(end) }, end)
        }
        for request in about {
            XCTAssertEqual(request.query["deviceId"] ?? request.body["deviceId"] as? String, "desktop-a", request.path)
        }
    }

    /// Ids are only unique on one computer: another computer's assistant 1 is another page with its own memory.
    func testTwoComputersAreKeptApart() async throws {
        let service = AssistantsStub.service()
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
        let area = AssistantsModel(service: service)
        await area.refresh()
        let page = area.page(mine)
        await page.chat.refresh()
        var other = try fixture("list", "online-pending-unknown"), data = other["data"] as! Object
        data["deviceId"] = "desktop-b"
        data["assistants"] = (data["assistants"] as! [Object]).map { $0.merging(["name": "B", "pendingCount": 5]) { _, new in new } }
        data["pendingTotal"] = 5
        other["data"] = data
        AssistantsStub.answer("/assistants", other)
        await area.refresh()
        let second = try XCTUnwrap(area.list?.rows.first?.assistant.key)
        XCTAssertEqual(second, AssistantKey(id: 1, device: "desktop-b"))
        XCTAssertFalse(area.page(second) === page)
        XCTAssertTrue(area.page(second).chat.messages.isEmpty)
        XCTAssertEqual(page.name, "我的助理", "The open page keeps its own name")
        // A decision on the first computer leaves the second one's counts alone.
        AssistantsStub.answer("/decision", try fixture("decision", "accept"))
        AssistantsStub.answer("/assistants", nil)
        let entry = try XCTUnwrap(reply(["json": fixture("entry", "success-draft")], as: AssistantEntryReply.self).data?.entry)
        await page.decide(entry, .accept)
        XCTAssertEqual(area.badge, 5)
        XCTAssertEqual(area.list?.rows.first?.pending, 5)
    }

    /// With two computers on, the one that worked is asked again; when it is away, whichever the cloud finds.
    func testTheListFallsBackToAnotherComputer() async throws {
        func from(_ device: String, _ status: String) throws -> Object {
            var json = try fixture("list", status == "ONLINE" ? "minimal" : "offline-known"), data = json["data"] as! Object
            data["deviceId"] = device; data["desktopStatus"] = status; json["data"] = data
            return json
        }
        func asked() -> [String?] { AssistantsStub.requests.map { $0.query["deviceId"] } }
        let area = AssistantsModel(service: AssistantsStub.service())
        AssistantsStub.answer("/assistants", try from("desktop-a", "ONLINE"))
        await area.refresh()
        // Neither answers: what is said is about the computer on screen, which stays, dimmed.
        AssistantsStub.answer("/assistants", try from("desktop-a", "OFFLINE"), then: try from("desktop-b", "UPDATE_REQUIRED"))
        await area.refresh()
        XCTAssertEqual(asked(), [nil, "desktop-a", nil])
        XCTAssertEqual(area.list?.problem, .offline)
        XCTAssertEqual(area.list?.dimmed, true)
        AssistantsStub.answer("/assistants", try from("desktop-a", "OFFLINE"), then: try from("desktop-b", "ONLINE"))
        await area.refresh()
        XCTAssertNil(area.list?.problem)
        XCTAssertEqual(area.list?.rows.first?.assistant.key.device, "desktop-b")
        // The account no longer has that computer.
        AssistantsStub.answer("/assistants", try from("desktop-b", "NO_DESKTOP"), then: try from("desktop-a", "OFFLINE"))
        await area.refresh()
        XCTAssertEqual(Array(asked().suffix(2)), ["desktop-b", nil])
        XCTAssertEqual(area.list?.problem, .offline)
    }

    /// Only a proposed revision keeps Accept off; the instruction's mode alone does not.
    func testOnlyAProposedRevisionNeedsTheComputer() throws {
        func entry(_ change: Object) throws -> AssistantEntry {
            var json = try fixture("entry", "success-draft"), data = json["data"] as! Object
            data["entry"] = (data["entry"] as! Object).merging(change) { _, new in new }
            json["data"] = data
            return try XCTUnwrap(reply(["json": json], as: AssistantEntryReply.self).data?.entry)
        }
        let draft = try entry(["outputMode": "PROPOSE_REVISION"])
        XCTAssertEqual(draft.actions, [.accept, .ignore])
        XCTAssertFalse(draft.openOnDesktop)
        let revision = try entry(["outputMode": "NEW_DRAFT", "revisionProposal": ["editCount": 1, "fileName": NSNull()] as Object])
        XCTAssertEqual(revision.actions, [.ignore])
        XCTAssertTrue(revision.openOnDesktop)
    }

    /// A refusal has no `data`; a null one reads the same.
    func testARefusalWithOrWithoutData() {
        for body in [#"{"code":1,"message":"x"}"#, #"{"code":1,"message":"x","data":null}"#, #"{"code":1}"#] {
            let reply = AssistantsReply<AssistantEntryReply>.decode(status: 200, body: Data(body.utf8))
            XCTAssertEqual(reply.problem, .failed(rejected: true), body)
            XCTAssertNil(reply.data)
        }
    }

    /// Names, reports and messages stay in memory. After a relaunch the phone knows which conversation to ask for, and nothing it said.
    func testOnlyTheConversationIDIsRemembered() async throws {
        func written() -> [String: String] {
            UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("assistants.") }.mapValues { "\($0)" }
        }
        let service = AssistantsStub.service()
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        AssistantsStub.answer("/assignments", try fixture("tasks", "three-groups"))
        AssistantsStub.answer("/inbox", try fixture("inbox", "pending"))
        AssistantsStub.answer("/inbox/201", try fixture("entry", "success-draft"))
        AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
        let area = AssistantsModel(service: service)
        await area.refresh()
        let page = area.page(mine)
        await page.refreshTasks(); await page.refreshInbox(); await page.refreshEntry(201); await page.chat.refresh()
        page.chat.draft = "draft"
        AssistantsStub.answer("POST /chat", nil)
        await page.chat.send()
        XCTAssertEqual(page.chat.outgoing?.failure, "personal.notSent")
        XCTAssertTrue(area.page(mine) === page, "Going back and in again finds the same page")
        XCTAssertEqual(written(), ["assistants.conversation.test.1-desktop%2Da": "c1"])
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        XCTAssertFalse(FileManager.default.fileExists(atPath: caches.appendingPathComponent("assistants").path))
        XCTAssertNil(AssistantsService().session.configuration.urlCache, "Replies are not kept by the network layer either")

        let later = AssistantsModel(service: service)
        XCTAssertNil(later.list)
        let chat = later.page(mine).chat
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNil(chat.outgoing)
        XCTAssertEqual(chat.composer, .disabled, "Not before the computer has answered")
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["conversationId"], "c1")
        AssistantsMemo.clear()
        XCTAssertTrue(written().isEmpty, "Signing out removes it")
    }

    // MARK: Decisions that meet something else

    private func decisionPage() async throws -> (AssistantsModel, AssistantPageModel) {
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        AssistantsStub.answer("/inbox", try fixture("inbox", "pending"))
        let area = AssistantsModel(service: AssistantsStub.service())
        await area.refresh()
        let page = area.page(mine)
        await page.refreshInbox()
        // From here on only what a test answers.
        AssistantsStub.answer("/assistants", nil)
        AssistantsStub.answer("/inbox", nil)
        return (area, page)
    }

    /// The answer was lost, but the computer took the decision: nothing failed.
    func testALostAnswerIsNotAFailureWhenTheComputerTookIt() async throws {
        let (area, page) = try await decisionPage()
        let before = try XCTUnwrap(area.badge)
        AssistantsStub.answer("/inbox/201", try fixture("entry", "accepted"))
        await page.decide(try XCTUnwrap(page.entry(201)), .accept)
        XCTAssertTrue(page.failedEntries.isEmpty)
        XCTAssertEqual(page.entry(201)?.decision, "ACCEPTED")
        XCTAssertEqual(page.inbox?.contains { $0.id == 201 }, false)
        XCTAssertEqual(area.badge, before - 1)
    }

    /// Two at once: the one that fails comes back, the one that went through stays decided.
    func testAFailedDecisionLeavesTheOtherAlone() async throws {
        let (area, page) = try await decisionPage()
        let before = area.badge
        var done = try fixture("entry", "failed"), data = done["data"] as! Object
        data["entry"] = (data["entry"] as! Object).merging(["decision": "IGNORED"]) { _, new in new }
        data["pendingCount"] = before - 1
        done["data"] = data
        AssistantsStub.answer("/inbox/202/decision", done, after: 0.1)
        AssistantsStub.answer("/inbox/201/decision", ["code": 1, "message": "x"], after: 0.4)
        let first = try XCTUnwrap(page.entry(201)), second = try XCTUnwrap(page.entry(202))
        async let one: Void = page.decide(first, .accept)
        async let two: Void = page.decide(second, .ignore)
        _ = await (one, two)
        XCTAssertEqual(page.inbox?.map(\.id), [201, 203, 204])
        XCTAssertEqual(page.entry(201)?.decision, "PENDING")
        XCTAssertEqual(page.entry(202)?.decision, "IGNORED")
        XCTAssertEqual(page.failedEntries, [201: "assistants.saveFailed"])
        XCTAssertEqual(area.badge, before - 1)
    }

    // MARK: Conversation

    /// The answer finished while Stop was on its way: there was nothing to stop, and nothing failed.
    func testStoppingWhatJustFinishedIsNotAFailure() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        for lost in [false, true] {
            AssistantsStub.answer("GET /chat", try fixture("chat", "running-with-activity"))
            await chat.refresh()
            XCTAssertTrue(chat.canStop)
            AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
            AssistantsStub.answer("/chat/stop", lost ? nil : try fixture("stop", "nothing-to-stop"))
            await chat.stop()
            await chat.refresh()
            XCTAssertFalse(chat.busy)
            XCTAssertNil(chat.actionFailed)
        }
    }

    /// Once taken, the next message of the user's is this one even when the computer tidied its text.
    func testATakenMessageIsNotShownTwice() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", chatReply([("1", "user", "ok"), ("2", "assistant", "b")], running: false))
        await chat.refresh()
        AssistantsStub.answer("POST /chat", try fixture("send", "accepted"))
        await chat.send("a  b")
        AssistantsStub.answer("GET /chat", chatReply([("3", "user", "a b")], running: true))
        await chat.refresh()
        XCTAssertNil(chat.outgoing)
        XCTAssertEqual(chat.messages.map(\.id), ["1", "2", "3"])
    }

    /// The reason the last turn failed goes away with the next message.
    func testANewMessageClearsTheLastFailure() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "failed-no-balance"))
        await chat.refresh()
        XCTAssertEqual(AssistantsText.failure(chat.failed, region: .cn)?.key, "assistants.chat.noBalance")
        // Settings shows no balance to accounts of the international site, so they are not told to look there.
        XCTAssertEqual(AssistantsText.failure(chat.failed, region: .intl)?.key, "assistants.chat.noBalance.intl")
        XCTAssertEqual(AssistantsProblem.noBalance.key("x", region: .cn), "assistants.chat.noBalance")
        XCTAssertEqual(AssistantsProblem.noBalance.key("x", region: .intl), "assistants.chat.noBalance.intl")
        AssistantsStub.answer("POST /chat", try fixture("send", "accepted"))
        await chat.send("x")
        XCTAssertNil(chat.failed)
        await chat.refresh()
        XCTAssertNil(chat.failed, "The computer may still report the turn before")
    }

    /// The computer knows the id from another text: sent once more under a new one, and not a third time.
    func testAReusedRequestIDIsSentAgainUnderANewOne() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "empty"))
        await chat.refresh()
        AssistantsStub.answer("POST /chat", try fixture("send", "request-reused"), then: try fixture("send", "accepted"))
        await chat.send("x")
        let sent = AssistantsStub.requests.filter { $0.body["text"] != nil }
        XCTAssertEqual(sent.map { $0.body["text"] as? String }, ["x", "x"])
        XCTAssertNotEqual(sent.first?.body["requestId"] as? String, sent.last?.body["requestId"] as? String)
        XCTAssertNil(chat.outgoing?.failure)
        XCTAssertEqual(chat.outgoing?.requestId, sent.last?.body["requestId"] as? String)

        AssistantsStub.reset()
        AssistantsStub.answer("GET /chat", try fixture("chat", "empty"))
        AssistantsStub.answer("POST /chat", try fixture("send", "request-reused"))
        let other = AssistantChatModel(key: mine, service: AssistantsStub.service())
        await other.refresh()
        await other.send("x")
        XCTAssertEqual(AssistantsStub.requests.filter { $0.body["text"] != nil }.count, 2)
        XCTAssertEqual(other.outgoing?.failure, "personal.notSent")
    }

    /// Whether earlier messages were left out is known from a full reading; a partial one does not take it back.
    func testEarlierMessagesLeftOut() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "earlier-left-out"))
        await chat.refresh()
        XCTAssertTrue(chat.earlier)
        AssistantsStub.answer("GET /chat", chatReply([], running: false))
        await chat.refresh()
        XCTAssertNotNil(AssistantsStub.requests.last?.query["after"])
        XCTAssertTrue(chat.earlier)
        chat.newConversation()
        XCTAssertFalse(chat.earlier)
    }

    /// contract/fixtures/markdown.json, every case: the blocks an answer becomes, and what is copied. Android runs the same file.
    func testMarkdown() throws {
        let url = Bundle(for: Self.self).resourceURL!.appendingPathComponent("fixtures/markdown.json")
        let cases = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! Object)["cases"] as! [Object]
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let blocks = AnswerMarkdown.blocks(item["text"] as! String)
            XCTAssertEqual(blocks.map(json) as NSArray, item["expect"] as! NSArray, name(item))
            XCTAssertEqual(AnswerMarkdown.plain(blocks), item["plain"] as? String, name(item))
        }
    }
    /// What no assistant writes on purpose: it must not crash or hang, and falls back to plain text. On a thread with the
    /// small stack every thread but the first one has.
    func testMarkdownUnderStress() throws {
        let url = Bundle(for: Self.self).resourceURL!.appendingPathComponent("fixtures/markdown.json")
        let cases = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! Object)["stress"] as! [Object]
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let text = (item["parts"] as! [[Any]]).map { String(repeating: $0[0] as! String, count: $0[1] as! Int) }.joined()
            let started = Date(), result = Parsed(), done = DispatchSemaphore(value: 0)
            let thread = Thread { result.blocks = AnswerMarkdown.blocks(text); done.signal() }
            thread.stackSize = 512 * 1024
            thread.start()
            done.wait()
            XCTAssertLessThan(Date().timeIntervalSince(started), 2, name(item))
            XCTAssertEqual(shape(result.blocks), item["shape"] as? String, name(item))
            XCTAssertEqual(AnswerMarkdown.plain(result.blocks).utf16.count, item["plainLength"] as? Int, name(item))
        }
    }
    private final class Parsed: @unchecked Sendable { var blocks: [MarkdownBlock] = [] }
    /// `item*400,text`, `quote[text]`
    private func shape(_ blocks: [MarkdownBlock]) -> String {
        var out: [(String, Int)] = []
        for block in blocks {
            let name = if case .quote(let inner) = block { "quote[\(shape(inner))]" } else { json(block)["type"] as! String }
            if out.last?.0 == name { out[out.count - 1].1 += 1 } else { out.append((name, 1)) }
        }
        return out.map { $0.1 == 1 ? $0.0 : "\($0.0)*\($0.1)" }.joined(separator: ",")
    }

    /// Every key typed draws the page again; an answer that has not changed is not read again.
    func testAnAnswerIsReadOnce() {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        let answer = AssistantChatMessage(id: "1", role: "assistant", text: "**a**\n\nb")
        func storage(_ blocks: [MarkdownBlock]) -> UnsafePointer<MarkdownBlock>? { blocks.withUnsafeBufferPointer(\.baseAddress) }
        let first = chat.blocks(answer)
        XCTAssertEqual(first.count, 2)
        XCTAssertTrue(storage(first) == storage(chat.blocks(answer)))
        XCTAssertEqual(chat.blocks(.init(id: "1", role: "assistant", text: "x")), [.paragraph([MarkdownRun(text: "x")])])
    }

    private func json(_ block: MarkdownBlock) -> Object {
        switch block {
        case .paragraph(let runs): return ["type": "text", "runs": json(runs)]
        case .heading(let runs): return ["type": "heading", "runs": json(runs)]
        case .item(let depth, let marker, let runs): return ["type": "item", "depth": depth, "marker": marker, "runs": json(runs)]
        case .quote(let blocks): return ["type": "quote", "blocks": blocks.map(json)]
        case .code(let text): return ["type": "code", "text": text]
        case .table(let rows): return ["type": "table", "rows": rows.map { $0.map { ["label": json($0.label), "value": json($0.value)] } }]
        case .rule: return ["type": "rule"]
        }
    }
    private func json(_ runs: [MarkdownRun]) -> [Object] {
        runs.map { run in
            var out: Object = ["text": run.text]
            if run.bold { out["bold"] = true }
            if run.italic { out["italic"] = true }
            if run.code { out["code"] = true }
            if let link = run.link { out["link"] = link }
            return out
        }
    }

    private func asking(_ messages: [(String, String, String)], _ text: String, _ options: [String]) -> Object {
        var reply = chatReply(messages, running: false), data = reply["data"] as! Object
        data["question"] = ["id": "k1", "text": text, "options": options.map { ["id": $0, "label": "label " + $0] }] as Object
        reply["data"] = data
        return reply
    }

    /// The card stays where it is, with what was chosen; the message that asked it slides in behind it without a repeat.
    func testAnAnsweredCardStaysInPlace() async throws {
        let text = "Every Monday.\nUp to $5.00 a month.", chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", asking([("5", "user", "from now on")], text, ["approve", "cancel"]))
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        await chat.refresh()
        let option = try XCTUnwrap(chat.question?.options.first), question = try XCTUnwrap(chat.question)
        XCTAssertEqual(chat.rows.map(\.id), ["5", "q-k1"])
        XCTAssertEqual(chat.rows.last, .question(question, chosen: nil))
        await chat.answer(option)
        XCTAssertEqual(chat.rows.map(\.id), ["5", "q-k1"])
        XCTAssertEqual(chat.rows.last, .question(question, chosen: option))
        // The computer has not written anything yet.
        AssistantsStub.answer("GET /chat", chatReply([], running: true))
        await chat.refresh()
        XCTAssertEqual(chat.rows.map(\.id), ["5", "q-k1"])
        // As the walk showed it: the question comes back as a message of its own, then the result.
        AssistantsStub.answer("GET /chat", chatReply([("6", "assistant", text), ("7", "assistant", "Set up.")], running: false))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "5")
        XCTAssertEqual(chat.rows.map(\.id), ["5", "q-k1", "7"])
        AssistantsStub.answer("GET /chat", chatReply([("8", "user", "ok")], running: false))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "7")
        XCTAssertEqual(chat.rows.map(\.id), ["5", "q-k1", "7", "8"])
        chat.newConversation()
        XCTAssertTrue(chat.rows.isEmpty)
        let language = L10n.locale
        defer { L10n.locale = language }
        L10n.locale = "zh-Hans"
        XCTAssertEqual(["approve", "cancel", "o2"].map { AssistantsText.chosen(.init(id: $0, label: "B")) }, ["已确认", "已取消", "B"])
    }

    func testAQuestionAfterSomeTextKeepsTheText() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        AssistantsStub.answer("GET /chat", asking([("5", "user", "compare"), ("6", "assistant", "There are three.")], "Which two?", ["o1", "o2"]))
        await chat.refresh()
        await chat.answer(try XCTUnwrap(chat.question?.options.last))
        // Not at work yet: the message that asked is still to come, so the next look starts before it.
        AssistantsStub.answer("GET /chat", chatReply([("6", "assistant", "There are three.")], running: false))
        await chat.refresh()
        AssistantsStub.answer("GET /chat", chatReply([("6", "assistant", "There are three.\n\n\nWhich two?"), ("7", "user", "B")], running: true))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "5")
        XCTAssertEqual(chat.rows.map(\.id), ["5", "6", "q-k1", "7"])
        guard case .message(let message) = chat.rows[1] else { return XCTFail() }
        XCTAssertEqual(message.text, "There are three.")
    }

    /// The computer tells it differently: its own words stand, and the card goes.
    func testACardTheHistoryDoesNotKnowGoesAway() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        AssistantsStub.answer("GET /chat", asking([("5", "user", "x")], "Sure?", ["approve"]))
        await chat.refresh()
        await chat.answer(try XCTUnwrap(chat.question?.options.first))
        AssistantsStub.answer("GET /chat", chatReply([("6", "assistant", "Something else.")], running: false))
        await chat.refresh()
        XCTAssertEqual(chat.rows.map(\.id), ["5", "6"])
    }

    /// What was said on the computer or another phone shows up while this page is only being looked at.
    func testMessagesFromElsewhereAreFound() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", chatReply([("1", "user", "q0"), ("2", "assistant", "a0")], running: false))
        await chat.refresh()
        XCTAssertEqual(chat.pollDelay, .seconds(15))
        AssistantsStub.answer("GET /chat", chatReply([("3", "user", "from the computer")], running: true))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "2")
        XCTAssertEqual(chat.messages.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(chat.pollDelay, .seconds(2))
    }

    /// The computer goes on with an answer that broke off: the same message, longer.
    func testAnAnswerThatGoesOnIsReadAgain() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", chatReply([("1", "user", "q0"), ("2", "assistant", "half")], running: false))
        await chat.refresh()
        AssistantsStub.answer("GET /chat", chatReply([], running: true))
        await chat.refresh()
        AssistantsStub.answer("GET /chat", chatReply([("2", "assistant", "half and the rest")], running: false))
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["after"], "1")
        XCTAssertEqual(chat.messages.map(\.text), ["q0", "half and the rest"])
    }

    /// Confirming in the conversation: the instruction is there when the other tab is read.
    func testAConfirmedInstructionIsListed() async throws {
        let page = AssistantsModel(service: AssistantsStub.service()).page(mine)
        AssistantsStub.answer("/assignments", try fixture("tasks", "empty"))
        AssistantsStub.answer("GET /chat", try fixture("chat", "question-confirm"))
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        await page.refreshTasks(); await page.chat.refresh()
        XCTAssertEqual(page.tasks, [])
        await page.chat.answer(try XCTUnwrap(page.chat.question?.options.first))
        XCTAssertEqual(AssistantsStub.requests.last?.body["optionId"] as? String, "approve")
        AssistantsStub.answer("/assignments", try fixture("tasks", "three-groups"))
        await page.refreshTasks()
        XCTAssertEqual(page.tasks?.isEmpty, false)
    }

    // MARK: Requests

    /// No room at the relay: the same request once more by itself, then the sentence. What was read stays.
    func testABusyRelayIsAskedOnceMore() async throws {
        let busy = try fixture("send", "relay-busy")
        AssistantsStub.answer("/assistants", busy, then: try fixture("list", "online-three"))
        let area = AssistantsModel(service: AssistantsStub.service())
        await area.refresh()
        XCTAssertNil(area.list?.problem)
        XCTAssertEqual(area.badge, 3)
        XCTAssertEqual(AssistantsStub.requests.count, 2)
        AssistantsStub.answer("/assistants", busy)
        await area.refresh()
        XCTAssertEqual(AssistantsStub.requests.count, 4)
        XCTAssertEqual(area.list?.problem?.key(""), "assistants.relayBusy")
        XCTAssertEqual(area.badge, 3, "Nothing is known to have changed")

        area.service.memo.remember("c1", for: mine)
        let page = area.page(mine)
        AssistantsStub.answer("GET /chat", busy)
        await page.chat.refresh()
        XCTAssertEqual(page.chat.conversationID, "c1", "It was not refused, only not asked")
        AssistantsStub.answer("GET /chat", try fixture("chat", "question-confirm"))
        await page.chat.refresh()
        AssistantsStub.answer("/chat/answer", busy)
        await page.chat.answer(try XCTUnwrap(page.chat.question?.options.first))
        XCTAssertEqual(page.chat.actionFailed, "assistants.relayBusy")
        AssistantsStub.answer("POST /chat", busy, then: try fixture("send", "accepted"))
        await page.chat.send("x")
        XCTAssertNil(page.chat.outgoing?.failure)
        let ids = AssistantsStub.requests.filter { $0.body["text"] != nil }.map { $0.body["requestId"] as? String }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 1)
    }

    /// Whoever asks while the same thing is on its way waits for it.
    func testOneRequestAtATime() async throws {
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"), after: 0.2)
        AssistantsStub.answer("/assignments", try fixture("tasks", "three-groups"), after: 0.2)
        AssistantsStub.answer("/inbox", try fixture("inbox", "pending"), after: 0.2)
        AssistantsStub.answer("GET /chat", try fixture("chat", "running-with-activity"), after: 0.2)
        let area = AssistantsModel(service: AssistantsStub.service())
        let page = area.page(mine)
        for ask in [{ await area.refresh() }, { await page.refreshTasks() }, { await page.refreshInbox() }, { await page.chat.refresh() }] as [@MainActor () async -> Void] {
            async let one: Void = ask()
            async let two: Void = ask()
            _ = await (one, two)
        }
        XCTAssertEqual(AssistantsStub.requests.map { $0.path.split(separator: "/").last ?? "" }, ["assistants", "assignments", "inbox", "chat"])
        XCTAssertEqual(AssistantsStub.requests[2].query["limit"], "100")
        await page.chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.count, 5, "The next one asks again")
    }

    /// A session that is over ends like everywhere else in the app, whichever request finds out.
    func testAnExpiredSessionSignsOut() async throws {
        for status in [200, 401] {
            AssistantsStub.reset()
            let expired: Object = ["code": 4010, "message": "x"]
            AssistantsStub.answer("/assistants", expired, status: status)
            AssistantsStub.answer("/assignments", expired, status: status)
            AssistantsStub.answer("/inbox", expired, status: status)
            AssistantsStub.answer("/chat", expired, status: status)
            let area = AssistantsModel(service: AssistantsStub.service())
            var out = 0
            area.signedOut = { out += 1 }
            let page = area.page(mine)
            await area.refresh()
            await page.refreshTasks()
            await page.refreshInbox()
            await page.chat.refresh()
            XCTAssertEqual(out, 4, "\(status)")
            XCTAssertNil(area.list?.problem)
            XCTAssertNil(page.chat.problem)
        }
    }

    /// Deleted on the computer: back to the list, without it, and one line that says so.
    func testADeletedAssistantReturnsToTheList() async throws {
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        let area = AssistantsModel(service: AssistantsStub.service())
        await area.refresh()
        area.path = [.assistant(mine)]
        let page = area.page(mine)
        AssistantsStub.answer("/assistants", nil)
        AssistantsStub.answer("GET /chat", try fixture("chat", "assistant-gone"))
        await page.chat.refresh()
        XCTAssertTrue(area.path.isEmpty)
        XCTAssertTrue(area.gone)
        XCTAssertEqual(area.list?.rows.map(\.id), [2, 3])
        await area.refresh()
        XCTAssertTrue(AssistantsStub.requests.filter { $0.path.hasSuffix("/mobile/assistants") }.count >= 2)
        area.path = [.personal]
        XCTAssertFalse(area.gone)
    }

    /// A computer that is too old, or none at all, leaves only its sentence; one that is merely away leaves what was read.
    func testWhatStaysWhenTheComputerCannotBeAsked() async throws {
        let page = AssistantsModel(service: AssistantsStub.service()).page(mine)
        for (status, stays) in [("OFFLINE", true), ("UPDATE_REQUIRED", false), ("NO_DESKTOP", false)] {
            AssistantsStub.answer("/assignments", try fixture("tasks", "three-groups"))
            AssistantsStub.answer("/inbox", try fixture("inbox", "pending"))
            await page.refreshTasks(); await page.refreshInbox()
            for (route, section) in [("/assignments", "tasks"), ("/inbox", "inbox")] {
                var away = try fixture(section, "offline"), data = away["data"] as! Object
                data["desktopStatus"] = status; away["data"] = data
                AssistantsStub.answer(route, away)
            }
            await page.refreshTasks(); await page.refreshInbox()
            XCTAssertEqual(page.tasks != nil, stays, status)
            XCTAssertEqual(page.inbox != nil, stays, status)
        }
    }

    func testAmountsKeepTheirOrderInArabic() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        L10n.locale = "ar"
        XCTAssertEqual(AssistantsText.costText(.init(state: "SETTLED", cents: 21, currency: "CNY")), "\u{2066}¥0.21\u{2069}")
        XCTAssertTrue(AssistantsText.costText(.init(state: "ESTIMATE", cents: 48, currency: "CNY"))?.contains("\u{2066}¥0.48\u{2069}") == true)
        let task = try XCTUnwrap(reply(["json": fixture("tasks", "three-groups")], as: AssistantTasks.self).data?.assignments?.first)
        let month = AssistantsText.text(try XCTUnwrap(AssistantsText.third(task)))
        XCTAssertTrue(month.contains("\u{2066}¥0.86\u{2069}") && month.contains("\u{2066}¥20.00\u{2069}"), month)
    }

    /// The first conversation may be started on the computer: this phone finds it, unless "New chat" was chosen here.
    func testAConversationStartedOnTheComputerIsFound() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "empty"))
        await chat.refresh()
        XCTAssertTrue(chat.showOpeners)
        XCTAssertNil(chat.conversationID)
        AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
        await chat.refresh()
        XCTAssertEqual(chat.conversationID, "c1")
        XCTAssertFalse(chat.messages.isEmpty)
        chat.newConversation()
        let asked = AssistantsStub.requests.count
        await chat.refresh()
        XCTAssertEqual(AssistantsStub.requests.count, asked)
        XCTAssertTrue(chat.showOpeners)
    }

    /// From the tap on: the computer is at work, and stays so when it needs a moment to say it itself.
    func testAnAnsweredQuestionIsWorkedOnAtOnce() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", asking([("5", "user", "from now on")], "Ok?", ["approve", "cancel"]))
        AssistantsStub.answer("/chat/answer", try fixture("answer", "accepted"))
        await chat.refresh()
        XCTAssertEqual(chat.composer, .enabled)
        await chat.answer(try XCTUnwrap(chat.question?.options.first))
        XCTAssertEqual(chat.composer, .busy)
        XCTAssertNotNil(chat.working)
        AssistantsStub.answer("GET /chat", chatReply([], running: false))
        await chat.refresh()
        XCTAssertEqual(chat.composer, .busy)
        AssistantsStub.answer("GET /chat", chatReply([("6", "assistant", "Done.")], running: false))
        await chat.refresh()
        XCTAssertEqual(chat.composer, .enabled)
    }

    /// A new conversation while the computer is away must notice when it comes back.
    func testANewConversationRecoversFromOffline() async throws {
        let chat = AssistantChatModel(key: mine, service: AssistantsStub.service())
        AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
        await chat.refresh()
        chat.newConversation()
        XCTAssertTrue(chat.showOpeners)
        AssistantsStub.answer("POST /chat", try fixture("send", "desktop-offline"))
        await chat.send("x")
        XCTAssertEqual(chat.composer, .disabled)
        XCTAssertNil(AssistantsStub.requests.last?.body["conversationId"], "None named: the computer starts a new one")
        await chat.refresh()
        XCTAssertEqual(chat.composer, .enabled)
        XCTAssertTrue(chat.messages.isEmpty, "The earlier conversation does not come back")
    }

    /// Not available: the tab is the cloud assistant, and stays it when a later request merely fails.
    func testNotAvailable() async throws {
        let service = AssistantsStub.service()
        for name in ["disabled", "route-missing"] {
            AssistantsStub.reset()
            let item = try XCTUnwrap(cases("list").first { $0["name"] as? String == name })
            AssistantsStub.answer("/assistants", item["json"] as? Object, status: item["httpStatus"] as! Int)
            let area = AssistantsModel(service: service)
            await area.refresh()
            XCTAssertEqual(area.shown, false, name)
            XCTAssertEqual(area.badge, 0)
            AssistantsStub.answer("/assistants", nil)
            await area.refresh()
            XCTAssertEqual(area.shown, false, "A failure says nothing about the area")
        }
    }

    /// The tab does not change shape while someone is using it.
    func testTheTabSwitchesOnlyOutOfSight() async throws {
        let service = AssistantsStub.service()
        AssistantsStub.answer("/assistants", try fixture("list", "disabled"))
        let area = AssistantsModel(service: service)
        await area.refresh()
        area.setVisible(true)
        AssistantsStub.answer("/assistants", try fixture("list", "online-three"))
        await area.refresh()
        XCTAssertEqual(area.shown, false)
        area.setVisible(false)
        XCTAssertEqual(area.shown, true)
        XCTAssertEqual(area.badge, 3)
    }

    func testAcceptedCannotBeUndone() async throws {
        let entry = try XCTUnwrap(reply(["json": fixture("entry", "accepted")], as: AssistantEntryReply.self).data?.entry)
        let area = AssistantsModel(service: AssistantsStub.service())
        await area.page(mine).decide(entry, .undo)
        XCTAssertTrue(AssistantsStub.requests.isEmpty)
    }

    /// The computer leaves out seconds when they are zero and adds a fraction when it has one.
    func testFinishedTimes() throws {
        let plain = try XCTUnwrap(AssistantsText.moment("2026-12-22T09:32:10"))
        for raw in ["2026-12-22T09:32", "2026-12-22T09:32:10.482913"] { XCTAssertEqual(AssistantsText.moment(raw), plain, raw) }
        // With an offset it is the phone's time; without one it is shown as it is written.
        for item in try cases("times") {
            let zone = try XCTUnwrap(TimeZone(identifier: item["phoneZone"] as! String)), shown = DateFormatter()
            shown.locale = Locale(identifier: "en_US_POSIX"); shown.timeZone = zone; shown.dateFormat = "yyyy-MM-dd'T'HH:mm"
            XCTAssertEqual(AssistantsText.instant(item["raw"] as? String, zone: zone).map(shown.string), item["expect"] as? String, name(item))
            // What is drawn is that same clock time.
            let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
            XCTAssertEqual(AssistantsText.moment(item["raw"] as? String, zone: zone), AssistantsText.moment((item["expect"] as? String).map { $0 + "Z" }, zone: utc), name(item))
        }
        XCTAssertNotEqual(AssistantsText.moment("2026-12-22T09:32:10+08:00"), AssistantsText.moment("2026-12-22T09:32:10-03:30"))
    }

    /// The day on the phone, not the day in UTC.
    func testFinishedTimeIsDrawnInThePhonesZone() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        L10n.locale = "en"
        for (zone, day, time) in [("Asia/Shanghai", "Dec 18", "9:00"), ("America/Los_Angeles", "Dec 17", "5:00"), ("Asia/Kolkata", "Dec 18", "6:30")] {
            let drawn = AssistantsText.moment("2026-12-18T01:00:00Z", zone: try XCTUnwrap(TimeZone(identifier: zone))) ?? ""
            XCTAssertTrue(drawn.contains(day) && drawn.contains(time), "\(zone): \(drawn)")
        }
    }

    /// A date without a time is the same day everywhere, also where that day has no midnight (Cairo, 30 April 2027).
    func testDatesDoNotMoveWithTheZone() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        L10n.locale = "en"
        for id in ["Asia/Shanghai", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Kiritimati", "Pacific/Pago_Pago", "Africa/Cairo"] {
            let zone = try XCTUnwrap(TimeZone(identifier: id))
            for (raw, day) in [("2027-01-15", "Jan 15"), ("2027-04-30", "Apr 30")] {
                let drawn = AssistantsText.day(raw, zone: zone)
                XCTAssertTrue(drawn.hasPrefix(day), "\(id): \(drawn)")
            }
        }
    }

    /// The computer's clock is named only where the phone's will say something else.
    func testTriggerClock() throws {
        for item in try cases("triggerClock") {
            let json: Object = ["id": 1, "title": "", "trigger": item["trigger"]!, "nextFireAt": item["nextFireAt"]!]
            let task = try JSONDecoder().decode(AssistantTask.self, from: JSONSerialization.data(withJSONObject: json))
            let zone = try XCTUnwrap(TimeZone(identifier: item["phoneZone"] as! String))
            XCTAssertEqual(AssistantsText.isComputerTime(task, zone: zone), item["expect"] as? Bool, name(item))
        }
    }

    /// The rule as set, then whose clock it is; no second time and no zone.
    func testATriggerSaysWhenItsTimeIsTheComputers() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")), tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let tasks = try reply(["json": fixture("tasks", "three-groups")], as: AssistantTasks.self).data?.assignments ?? []
        for (locale, note) in [("zh-Hans", "（电脑上的时间）"), ("en", " (time on your computer)"), ("ar", " (الوقت على الكمبيوتر)")] {
            L10n.locale = locale
            for (id, says) in [(12, false), (13, true), (14, false), (16, false)] {
                let task = try XCTUnwrap(tasks.first { $0.id == id }), plain = AssistantsText.text(try XCTUnwrap(AssistantsText.trigger(task.trigger)))
                XCTAssertEqual(AssistantsText.trigger(of: task, zone: shanghai), plain, "\(locale) \(id)")
                let said = AssistantsText.trigger(of: task, zone: tokyo)?.replacingOccurrences(of: "\u{2060}", with: "").replacingOccurrences(of: "\u{A0}", with: " ")
                XCTAssertEqual(said, (says ? plain + note : plain).replacingOccurrences(of: "\u{A0}", with: " "), "\(locale) \(id)")
            }
        }
    }

    /// However narrow the row, a line ends before the note or after it, in every language.
    func testTheNoteIsNotBrokenAcrossLines() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo")), font = CTFontCreateUIFontForLanguage(.system, 17, nil)!
        let task = try XCTUnwrap(reply(["json": fixture("tasks", "three-groups")], as: AssistantTasks.self).data?.assignments?.first { $0.id == 13 })
        func width(_ text: NSAttributedString) -> Double { CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil) }
        for locale in L10n.supportedLocales {
            L10n.locale = locale.code
            let plain = AssistantsText.text(try XCTUnwrap(AssistantsText.trigger(task.trigger))), said = try XCTUnwrap(AssistantsText.trigger(of: task, zone: tokyo))
            guard said != plain else { XCTFail(locale.code); continue }
            let row = NSAttributedString(string: "星河置业租赁合同审查 · " + said, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            var start = row.length - (said as NSString).length + (plain as NSString).length
            if (row.string as NSString).character(at: start) == 32 { start += 1 }
            // Without a space before it, the note may take the time along.
            let from = (row.string as NSString).range(of: " ", options: .backwards, range: NSRange(location: 0, length: start)).upperBound
            let note = width(row.attributedSubstring(from: NSRange(location: from, length: row.length - from)))
            let setter = CTTypesetterCreateWithAttributedString(row)
            var wrapped = false
            for room in stride(from: note + 24, to: width(row), by: 3) {
                var at = 0
                while at < row.length {
                    at += CTTypesetterSuggestLineBreak(setter, at, room)
                    XCTAssertFalse(at > start && at < row.length, "\(locale.code) \(room): broken at \(at), the note starts at \(start)")
                    wrapped = wrapped || at < row.length
                }
            }
            XCTAssertTrue(wrapped, locale.code)
        }
    }

    /// The parts of a sentence are put together in the interface language, with no placeholder left.
    func testTriggerSentences() throws {
        let previous = L10n.locale
        defer { L10n.locale = previous }
        let tasks = try reply(["json": fixture("tasks", "three-groups")], as: AssistantTasks.self).data?.assignments ?? []
        for locale in L10n.supportedLocales {
            L10n.locale = locale.code
            for task in tasks {
                let sentence = AssistantsText.text(try XCTUnwrap(AssistantsText.trigger(task.trigger)))
                XCTAssertFalse(sentence.contains("{") || sentence.contains("2027-"), "\(locale.code): \(sentence)")
            }
        }
    }
}

/// Answers by the end of the path, optionally with the method before it; the longest match wins. No answer = no connection.
private final class AssistantsStub: URLProtocol {
    struct Request { let path: String; let query: [String: String]; let body: [String: Any] }
    nonisolated(unsafe) private static var answers: [String: (Int, Data, Double)] = [:]
    nonisolated(unsafe) private static var next: [String: (Int, Data, Double)] = [:]
    nonisolated(unsafe) private static var log: [Request] = []
    private static let lock = NSLock()

    static var requests: [Request] { lock.withLock { log } }
    static func reset() { lock.withLock { answers = [:]; next = [:]; log = [] }; AssistantsMemo.clear() }
    static func answer(_ route: String, _ json: [String: Any]?, status: Int = 200, after seconds: Double = 0, then second: [String: Any]? = nil) {
        let data = json.map { try! JSONSerialization.data(withJSONObject: $0) }
        let later = second.map { try! JSONSerialization.data(withJSONObject: $0) }
        lock.withLock { answers[route] = data == nil && status == 200 ? nil : (status, data ?? Data(), seconds)
            next[route] = later.map { (200, $0, seconds) }
        }
    }
    static func service() -> AssistantsService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AssistantsStub.self]
        return AssistantsService(session: URLSession(configuration: config), baseURL: { URL(string: "https://assistants.invalid")! },
                                 sessionID: { "test" }, memo: AssistantsMemo(scope: { "test" }), pause: .zero)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: 1024); if count <= 0 { break }; bytes.append(buffer, count: count) }
        }
        let url = request.url!, items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let call = (request.httpMethod ?? "GET") + " " + url.path
        let answer: (Int, Data, Double)? = Self.lock.withLock {
            Self.log.append(Request(path: url.path, query: Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }),
                                    body: (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]))
            let match = Self.answers.filter { route, _ in
                let parts = route.split(separator: " ")
                return url.path.hasSuffix(parts.last!) && (parts.count == 1 || call.hasPrefix(parts[0] + " "))
            }.max { $0.key.count < $1.key.count }
            // From the second time on, the answer given as `then`.
            if let match, let next = Self.next.removeValue(forKey: match.key) { Self.answers[match.key] = next }
            return match?.value
        }
        guard let answer else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        guard answer.2 > 0 else { return finish(answer.0, answer.1) }
        // On the loader's own thread, without holding up other requests.
        perform(#selector(finishLater), with: nil, afterDelay: answer.2)
        late = (answer.0, answer.1)
    }
    private var late: (Int, Data) = (200, Data())
    @objc private func finishLater() { finish(late.0, late.1) }
    private func finish(_ status: Int, _ body: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
