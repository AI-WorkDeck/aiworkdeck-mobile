// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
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
            var cached: [Assistant]?
            if let known = item["cached"] as? String {
                cached = try reply(XCTUnwrap(all.first { name($0) == known }), as: AssistantList.self).data?.assistants
            }
            let state = AssistantsListState(try reply(item), cached: cached)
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
                XCTAssertEqual(AssistantsText.month(task), line(want["month"]), task.title)
                XCTAssertEqual(task.stateKey, want["state"] as? String, task.title)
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
        XCTAssertEqual(entry.failure?.message, expect["failureMessage"] as? String, name)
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
            AssistantsStub.answer("/inbox", nil)
            AssistantsStub.answer("/inbox/201", nil)
            AssistantsStub.answer("/assistants", nil)
            await page.decide(before, undo ? .undo : wanted == "ACCEPTED" ? .accept : .ignore)

            let sent = try XCTUnwrap(AssistantsStub.requests.first { $0.path.hasSuffix("/decision") })
            XCTAssertEqual(sent.body["decision"] as? String, wanted, name(item))
            XCTAssertEqual(sent.body["deviceId"] as? String, "desktop-a", "Entry ids are per computer")
            let ok = expect["ok"] as! Bool
            XCTAssertEqual(page.failedEntries.contains(201), !ok, name(item))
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
            XCTAssertEqual(chat.messages.map(\.id), expect["messageIds"] as? [String], label)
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
            XCTAssertEqual(chat.actionFailed, !ok, name(item))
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
            XCTAssertEqual(AssistantsStub.requests.last?.body as? [String: String], item["request"] as? [String: String], name(item))
            XCTAssertEqual(chat.actionFailed, !((item["expect"] as! Object)["ok"] as! Bool), name(item))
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
        XCTAssertEqual(chat.pollDelay, .seconds(30))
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

    /// Leaving and coming back asks for the same conversation.
    func testTheConversationIsRemembered() async throws {
        let service = AssistantsStub.service()
        AssistantsStub.answer("GET /chat", try fixture("chat", "finished-multi-turn"))
        let first = AssistantChatModel(key: mine, service: service)
        await first.refresh()
        let second = AssistantChatModel(key: mine, service: service)
        XCTAssertEqual(second.messages, first.messages)
        XCTAssertEqual(second.composer, .disabled, "Not before the computer has answered")
        await second.refresh()
        XCTAssertEqual(AssistantsStub.requests.last?.query["conversationId"], "c1")
        AssistantsCache.clear()
        XCTAssertTrue(AssistantChatModel(key: mine, service: service).messages.isEmpty, "Signing out removes it")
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
            let later = AssistantsModel(service: service)
            XCTAssertEqual(later.shown, false, "Known from last time, before any request")
            await later.refresh()
            XCTAssertEqual(later.shown, false)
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
    nonisolated(unsafe) private static var answers: [String: (Int, Data)] = [:]
    nonisolated(unsafe) private static var log: [Request] = []
    private static let lock = NSLock()

    static var requests: [Request] { lock.withLock { log } }
    static func reset() { lock.withLock { answers = [:]; log = [] }; AssistantsCache.clear() }
    static func answer(_ route: String, _ json: [String: Any]?, status: Int = 200) {
        let data = json.map { try! JSONSerialization.data(withJSONObject: $0) }
        lock.withLock { answers[route] = data == nil && status == 200 ? nil : (status, data ?? Data()) }
    }
    static func service() -> AssistantsService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AssistantsStub.self]
        return AssistantsService(session: URLSession(configuration: config), baseURL: { URL(string: "https://assistants.invalid")! },
                                 sessionID: { "test" }, cache: AssistantsCache(scope: { "test" }))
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
        let answer: (Int, Data)? = Self.lock.withLock {
            Self.log.append(Request(path: url.path, query: Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }),
                                    body: (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]))
            return Self.answers.filter { route, _ in
                let parts = route.split(separator: " ")
                return url.path.hasSuffix(parts.last!) && (parts.count == 1 || call.hasPrefix(parts[0] + " "))
            }.max { $0.key.count < $1.key.count }?.value
        }
        guard let answer else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
