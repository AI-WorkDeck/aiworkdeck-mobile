// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#3198: the maintenance answer, its sentence, the one probe and what keeps waiting meanwhile.
final class MaintenanceTests: XCTestCase {
    private let host = URL(string: "https://maintenance.invalid")!
    private let china = TimeZone(identifier: "Asia/Shanghai")!
    private let start = ISO8601DateFormatter().date(from: "2027-01-02T15:00:00Z")!   // 23:00 on 2 January in China
    private var language = ""
    private var session: String?

    override func setUp() async throws {
        language = L10n.locale; session = SessionStore.current
        L10n.locale = "zh-Hans"
        MaintenanceStub.reset()
        endShared()
        try SessionStore.save("synthetic-3198")
    }

    override func tearDown() async throws {
        endShared()
        L10n.locale = language
        if let session { try SessionStore.save(session) } else { SessionStore.clear() }
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("cloudEpoch.v1.") && key.hasSuffix(":993198") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        await CloudEpoch.shared.invalidate()
    }

    private func endShared() {
        for url in [Backend.baseURL, URL(string: "https://assistants.invalid")!] { _ = hit(.shared, 200, "{}", url: url) }
    }

    private static func body(_ until: String?) -> String {
        #"{"code":503,"maintenance":{"until":\#(until.map { "\"\($0)\"" } ?? "null")},"message":"synthetic"}"#
    }
    private func down(_ until: String? = nil) -> String { Self.body(until) }
    private var later: String { tr("maintenance.later") }

    /// One answer read as every request reads it; the error it ends in, or nil.
    @discardableResult
    private func hit(_ m: Maintenance, _ status: Int, _ body: String, retryAfter: String? = "60", url: URL? = nil) -> Error? {
        let response = HTTPURLResponse(url: (url ?? host).appendingPathComponent("x"), statusCode: status, httpVersion: nil,
                                       headerFields: retryAfter.map { ["Retry-After": $0] })!
        do { try m.check(response, body: Data(body.utf8), session: .shared); return nil } catch { return error }
    }

    // MARK: the answer

    func testOnlyA503WithAMaintenanceObjectCounts() {
        func read(_ status: Int, _ body: String) -> MaintenanceAnswer? { maintenanceOf(status: status, body: Data(body.utf8)) }
        XCTAssertEqual(read(503, down("2027-01-03T01:40:00+08:00")), MaintenanceAnswer(until: "2027-01-03T01:40:00+08:00"))
        XCTAssertEqual(read(503, down()), MaintenanceAnswer(until: nil))
        XCTAssertEqual(read(503, #"{"maintenance":{}}"#), MaintenanceAnswer(until: nil))
        for other in ["", "<html>", "[]", #"{"code":503,"message":"正在维护"}"#, #"{"maintenance":true}"#, #"{"maintenance":null}"#, #"{"maintenance":[]}"#] {
            XCTAssertNil(read(503, other), other)
        }
        XCTAssertNil(read(200, down()))
        XCTAssertNil(read(502, down()))
    }

    // MARK: the sentence

    func testSentenceNamesTheTimeOnlyWhenItIsAhead() {
        func line(_ until: String?, _ language: String = "zh-Hans", _ zone: TimeZone? = nil) -> String {
            L10n.locale = language
            return maintenanceLine(until: until, now: start, zone: zone ?? china)
        }
        XCTAssertEqual(line("2027-01-02T23:40:00+08:00"), "正在维护，预计 23:40 恢复")
        XCTAssertEqual(line("2027-01-02T23:40:00+08:00", "en"), "Under maintenance. Expected back at 23:40.")
        XCTAssertEqual(line("2027-01-03T01:40:00+08:00"), "正在维护，预计 1月3日 01:40 恢复")
        XCTAssertEqual(line("2027-01-03T01:40:00+08:00", "en"), "Under maintenance. Expected back Jan 3, 01:40.")
        // The phone's own zone, not the server's
        XCTAssertEqual(line("2027-01-03T01:40:00+08:00", "zh-Hans", TimeZone(identifier: "UTC")), "正在维护，预计 17:40 恢复")
        for none in [nil, "", "soon", "2027-01-03T01:40:00", "2027-01-03", "2027-01-02T22:59:00+08:00", "2027-01-02T23:00:00+08:00"] {
            XCTAssertEqual(line(none), "正在维护，稍后恢复", none ?? "nil")
        }
        XCTAssertEqual(line(nil, "en"), "Under maintenance. Please try again later.")
    }

    // MARK: the state and its one probe

    /// A clock moved by hand: a pause ends when the clock has been moved past it.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time: Date
        private var waiting: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]
        init(_ start: Date) { time = start }
        var now: Date { lock.withLock { time } }
        var pauses: Int { lock.withLock { waiting.count } }
        func pause(_ seconds: TimeInterval) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let cancelled = lock.withLock {
                        if Task.isCancelled { return true }
                        waiting[id] = (time.addingTimeInterval(seconds), continuation); return false
                    }
                    if cancelled { continuation.resume(throwing: CancellationError()) }
                }
            } onCancel: {
                lock.withLock { waiting.removeValue(forKey: id) }?.1.resume(throwing: CancellationError())
            }
        }
        func move(_ seconds: TimeInterval) {
            let due = lock.withLock {
                time = time.addingTimeInterval(seconds)
                let due = waiting.filter { $0.value.0 <= time }
                for id in due.keys { waiting[id] = nil }
                return due
            }
            for (_, continuation) in due.values { continuation.resume() }
        }
    }

    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var reply: Maintenance.Answer?
        init(_ answer: Maintenance.Answer? = nil) { reply = answer }
        var asked: Int { lock.withLock { count } }
        var answer: Maintenance.Answer? { get { lock.withLock { reply } } set { lock.withLock { reply = newValue } } }
        func ask() -> Maintenance.Answer? { lock.withLock { count += 1; return reply } }
    }

    private func answer(_ status: Int, _ body: String, _ retryAfter: String? = nil) -> Maintenance.Answer {
        Maintenance.Answer(status: status, body: Data(body.utf8), retryAfter: retryAfter)
    }
    private func maintenance(_ clock: Clock, _ probe: Probe = Probe()) -> Maintenance {
        Maintenance(clock: { clock.now }, random: { 0.5 }, pause: { try await clock.pause($0) }, ask: { _, _ in probe.ask() })
    }
    private func eventually(_ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        XCTFail("never: " + message, file: file, line: line)
    }
    /// Time for work that must not happen to happen.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }

    func testOneProbeHoweverManyRequestsAreRefused() async throws {
        let clock = Clock(start), probe = Probe(answer(503, down(), "90")), m = maintenance(clock, probe)
        for _ in 0..<3 { XCTAssertTrue(hit(m, 503, down()) is MaintenanceError) }
        XCTAssertEqual(m.line(host), later)
        try await eventually("timer") { clock.pauses == 1 }
        clock.move(59); hit(m, 503, down())   // must not put the probe off
        try await settle(); XCTAssertEqual(probe.asked, 0)
        clock.move(1.001); try await eventually("first probe") { probe.asked == 1 && clock.pauses == 1 }
        clock.move(89); try await settle(); XCTAssertEqual(probe.asked, 1)
        clock.move(1.001); try await eventually("Retry-After of the probe's own answer") { probe.asked == 2 }
    }

    func testRetryAndForegroundAskAtOnceAndNeverTwice() async throws {
        let clock = Clock(start), probe = Probe(answer(503, down(), "60")), m = maintenance(clock, probe)
        XCTAssertNil(m.probeNow(host), "not in maintenance: nothing to ask")
        hit(m, 503, down())
        try await eventually("timer") { clock.pauses == 1 }
        await m.probeNow(host)?.value
        XCTAssertEqual(probe.asked, 1)
        try await eventually("a new timer, the old one gone") { clock.pauses == 1 }
        clock.move(59); try await settle(); XCTAssertEqual(probe.asked, 1)
        clock.move(1.001); try await eventually("next probe") { probe.asked == 2 }
    }

    func testOneProbeAtATime() async throws {
        let clock = Clock(start), gate = Clock(start), probe = Probe(answer(200, "{}"))
        let m = Maintenance(clock: { clock.now }, random: { 0.5 }, pause: { try await clock.pause($0) },
                            ask: { _, _ in try? await gate.pause(1); return probe.ask() })
        hit(m, 503, down())
        let first = m.probeNow(host), second = m.probeNow(host)
        XCTAssertEqual(first, second)
        try await eventually("asking") { gate.pauses == 1 }
        gate.move(2); await first?.value; await second?.value
        XCTAssertEqual(probe.asked, 1)
        XCTAssertNil(m.line(host))
    }

    func testGatewayErrorsAndNoNetworkAreNotTheEnd() async throws {
        let clock = Clock(start), probe = Probe(), m = maintenance(clock, probe)
        hit(m, 503, down())
        await m.probeNow(host)?.value; XCTAssertNotNil(m.line(host), "no answer")
        for status in [502, 504] {
            probe.answer = answer(status, "")
            await m.probeNow(host)?.value; XCTAssertNotNil(m.line(host), "\(status)")
            XCTAssertNil(hit(m, status, "")); XCTAssertNotNil(m.line(host), "\(status)")
        }
        probe.answer = answer(200, "{}")
        await m.probeNow(host)?.value; XCTAssertNil(m.line(host))
        let asked = probe.asked
        try await eventually("no timer left") { clock.pauses == 0 }
        clock.move(600); try await settle(); XCTAssertEqual(probe.asked, asked, "over: nobody keeps asking")
    }

    func testAnyOrdinaryAnswerEndsIt() {
        for status in [200, 401, 404, 500, 503] {
            let m = maintenance(Clock(start))
            hit(m, 503, down()); XCTAssertNotNil(m.line(host))
            XCTAssertNil(hit(m, status, "{}")); XCTAssertNil(m.line(host), "\(status)")
        }
    }

    func testAddressesAreKeptApart() {
        let m = maintenance(Clock(start))
        hit(m, 503, down())
        XCTAssertNil(m.line(URL(string: "https://other.invalid")))
        XCTAssertNotNil(m.line(URL(string: "https://maintenance.invalid:443/api")), "the same address")
    }

    func testSentenceChangesByItselfOnceTheTimeHasPassed() async throws {
        let clock = Clock(start), m = maintenance(clock)
        let error = hit(m, 503, down("2027-01-02T15:00:20Z"))
        XCTAssertNotEqual(m.line(host), later)
        XCTAssertEqual(error.map { userFacingMessage(for: $0) }, m.line(host))
        try await eventually("both timers") { clock.pauses == 2 }
        clock.move(20.001)
        try await eventually("later") { m.line(host) == later }
        XCTAssertTrue(m.isLine((error as? MaintenanceError)?.message)); XCTAssertTrue(m.isLine(later))
        XCTAssertFalse(m.isLine(tr("error.network"))); XCTAssertFalse(m.isLine(nil))
    }

    func testTheProbeCarriesNoSession() async throws {
        MaintenanceStub.answer = { _ in (200, "{}") }
        let answer = await Maintenance.askReady(MaintenanceStub.session(), Maintenance.origin(host))
        XCTAssertEqual(answer?.status, 200)
        let asked = try XCTUnwrap(MaintenanceStub.requests.first)
        XCTAssertEqual(MaintenanceStub.requests.count, 1)
        XCTAssertEqual(asked.httpMethod, "GET"); XCTAssertEqual(asked.url?.absoluteString, "https://maintenance.invalid:443/api/health/ready")
        for header in ["X-Session-Id", "Authorization", "Cookie"] { XCTAssertNil(asked.value(forHTTPHeaderField: header), header) }
    }

    // MARK: every request of the account's server

    private let project = RelayProject(deviceId: "dev-1", deviceName: nil, key: "proj-1", name: "现场勘验")
    private func store() -> EvidenceStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return EvidenceStore(root: root)
    }
    private func photo(_ store: EvidenceStore, _ byte: UInt8 = 1) async throws -> CaptureItem {
        try await store.save(data: Data([byte]), kind: .photo, capturedAt: Date(), location: nil,
                             device: DeviceFacts(model: "test", osVersion: "test", appVersion: "test"), project: project,
                             stamp: CaptureStamp(accountScope: nil, captureSession: account.session))
    }
    private let account = UploadAccount(binding: "account-a", session: "session-a")
    /// The account the synthetic session belongs to: the real upload refuses a capture of any other.
    private func signedInAccount() throws -> UploadAccount {
        let old = UserDefaults.standard.dictionary(forKey: "watchAccountScope")
        addTeardownBlock {
            if let old { UserDefaults.standard.set(old, forKey: "watchAccountScope") } else { UserDefaults.standard.removeObject(forKey: "watchAccountScope") }
        }
        WatchAccountScope.rememberVerifiedUser(993198, session: "synthetic-3198", baseURL: Backend.baseURL)
        return UploadAccount(binding: try XCTUnwrap(WatchAccountScope.stableBinding(session: "synthetic-3198", baseURL: Backend.baseURL)), session: account.session)
    }
    private func error(_ call: () async throws -> Void) async -> Error? { do { try await call(); return nil } catch { return error } }
    private func personal() -> PersonalWorkspaceService {
        PersonalWorkspaceService(session: MaintenanceStub.session(), baseURL: { Backend.baseURL }, sessionID: { "synthetic-3198" })
    }
    private func assistants() -> AssistantsService {
        AssistantsService(session: MaintenanceStub.session(), baseURL: { URL(string: "https://assistants.invalid")! }, sessionID: { "test" }, pause: .zero)
    }

    func testEveryRequestSaysMaintenanceAndKeepsTheSession() async throws {
        MaintenanceStub.answer = { _ in (503, Self.body(nil)) }
        let api = API(session: MaintenanceStub.session()), personal = personal(), item = try await photo(store())
        let project = project
        let calls: [(String, () async throws -> Void)] = [
            ("list", { _ = try await api.myProjects() }), ("post", { try await api.deleteAccount() }),
            ("me", { _ = try await api.verifiedAccount(sessionID: "synthetic-3198", baseURL: Backend.baseURL) }),
            ("status", { _ = try await api.mediaStatus(clientMediaIds: ["a"]) }), ("usage", { _ = try await api.mediaUsage() }),
            ("consent", { _ = try await api.cloudConsent() }), ("billing", { _ = try await api.cloudBillingState() }),
            ("balance", { _ = try await api.billingBalance() }),
            ("recharge", { _ = try await api.billingRecharge(channel: "appleiap", productId: "p", amountCents: 100, idempotencyKey: "k") }),
            ("upload", { try await api.upload(item: item, project: project, fileName: "f") { _ in } }),
            ("calendar", { _ = try await personal.calendar() }), ("personal status", { _ = try await personal.status() }),
        ]
        for (name, call) in calls {
            let error = await error(call)
            XCTAssertTrue(error is MaintenanceError, "\(name): \(String(describing: error))")
            XCTAssertEqual(error.map { userFacingMessage(for: $0) }, later, name)
        }
        XCTAssertEqual(SessionStore.current, "synthetic-3198")
        XCTAssertEqual(Maintenance.shared.line(Backend.baseURL), later)
    }

    func testOrdinary503And401StayAsTheyWere() async throws {
        let api = API(session: MaintenanceStub.session())
        MaintenanceStub.answer = { _ in (503, #"{"code":503,"message":"正在维护"}"#) }
        let busy = await error { try await api.deleteAccount() }
        XCTAssertFalse(busy is MaintenanceError)
        XCTAssertEqual(busy.map { userFacingMessage(for: $0) }, tr("error.server", ["code": "503"]))
        XCTAssertNil(Maintenance.shared.line(Backend.baseURL))
        for (status, body) in [(401, "{}"), (200, #"{"code":4010,"message":"x"}"#)] {
            MaintenanceStub.answer = { _ in (status, body) }
            let out = await error { _ = try await api.verifiedAccount(sessionID: "synthetic-3198", baseURL: Backend.baseURL) }
            XCTAssertEqual(out.map { userFacingMessage(for: $0) }, tr("error.unauthorized"), "\(status)")
        }
    }

    func testAssistantsSayMaintenanceNotAFailure() async throws {
        MaintenanceStub.answer = { _ in (503, Self.body(nil)) }
        let reply = try await assistants().list(device: nil)
        XCTAssertEqual(reply.problem, .maintenance)
        XCTAssertEqual(reply.problem?.key("x"), "maintenance.later")
    }

    // MARK: 502 — the server may have taken the request

    /// Not maintenance, an ordinary error, and what asks, pays or deletes goes out once.
    func test502IsNotMaintenanceAndNothingIsSentTwice() async throws {
        let refused = #"{"code":502,"message":"请求可能已经处理，请先刷新确认，再决定要不要重试"}"#
        MaintenanceStub.answer = { request in
            switch request.url!.path {
            case "/api/auth/me": (200, #"{"code":0,"data":{"id":993198}}"#)
            case "/api/mobile/billing/cloud-state": (404, "{}")
            default: (502, refused)
            }
        }
        let api = API(session: MaintenanceStub.session()), personal = personal(), assistants = assistants()
        let calls: [(String, () async throws -> Void)] = [
            ("ask", { _ = try await personal.ask(PendingPersonalQuestion(conversationId: nil, message: "synthetic")) }),
            ("pay", { _ = try await api.billingRecharge(channel: "appleiap", productId: "p", amountCents: 100, idempotencyKey: "k") }),
            ("delete", { try await api.deleteAccount() }),
        ]
        func writes() -> [String] { MaintenanceStub.requests.filter { $0.httpMethod != "GET" }.map { $0.url!.path } }
        for (name, call) in calls {
            let before = writes().count
            let error = await error(call)
            XCTAssertNotNil(error, name); XCTAssertFalse(error is MaintenanceError, name)
            XCTAssertEqual(writes().count, before + 1, name)
        }
        let reply = try await assistants.send(AssistantKey(id: 1, device: "d"), AssistantOutgoing(text: "synthetic"), conversation: nil)
        XCTAssertNotNil(reply.problem); XCTAssertNotEqual(reply.problem, .maintenance)
        XCTAssertEqual(writes().filter { $0.contains("/assistants/") }.count, 1)
        XCTAssertNil(Maintenance.shared.line(Backend.baseURL)); XCTAssertNil(Maintenance.shared.line(URL(string: "https://assistants.invalid")))
        XCTAssertEqual(SessionStore.current, "synthetic-3198")
        // The server is well again: still nothing goes out by itself.
        let sent = writes().count
        MaintenanceStub.answer = { _ in (200, #"{"code":0}"#) }
        _ = Maintenance.shared.probeNow(Backend.baseURL)
        try await settle(); XCTAssertEqual(writes().count, sent)
    }

    /// A capture carries clientMediaId, so sending it again cannot make a second one.
    func test502UploadIsAFailedUploadSentAgainUnderTheSameID() async throws {
        let store = store(), log = Sent(), account = try signedInAccount(), api = API(session: MaintenanceStub.session())
        MaintenanceStub.answer = { request in
            switch request.url!.path {
            case "/api/auth/me": (200, #"{"code":0,"data":{"id":993198}}"#)
            case "/api/mobile/billing/cloud-state": (404, "{}")
            default: log.ids.count == 1 ? (502, "{}") : (200, #"{"code":0}"#)
            }
        }
        let queue = UploadQueue(store: store, send: { item, project, name, _ in
            _ = log.add(item.effectiveClientMediaId)
            try await api.upload(item: item, project: project, fileName: name) { _ in }
        })
        await queue.configure(account: { account })
        let item = try await photo(store)
        await queue.kick()
        var row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .failed); XCTAssertEqual(row?.lastError, tr("error.uploadFailed", ["code": "502"]))
        await queue.autoKick(); XCTAssertEqual(log.ids.count, 1, "not before the pause is over")
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .uploaded)
        XCTAssertEqual(log.ids, [item.id, item.id])
    }

    // Three bodies of a 502: only the one with the reason says "may already be done"; an upload treats them alike.

    func test502WithTheReasonSaysItMayAlreadyBeDone() async throws {
        try await check502(#"{"code":502,"message":"server text","reason":"maybe_processed"}"#, says: true)
    }
    func test502WithoutAReasonIsAnOrdinaryError() async throws { try await check502(#"{"code":502,"message":"server text"}"#, says: false) }
    func test502ThatIsNotJSONIsAnOrdinaryError() async throws { try await check502("<html>maybe_processed</html>", says: false) }

    private func check502(_ body: String, says: Bool) async throws {
        MaintenanceStub.answer = { request in
            switch request.url!.path {
            case "/api/auth/me": (200, #"{"code":0,"data":{"id":993198}}"#)
            case "/api/mobile/billing/cloud-state": (404, "{}")
            default: (502, body)
            }
        }
        let api = API(session: MaintenanceStub.session()), personal = personal(), account = try signedInAccount()
        let sentence = "请求可能已经处理，请先刷新确认，再决定要不要重试。"
        let calls: [(String, () async throws -> Void)] = [
            ("ask", { _ = try await personal.ask(PendingPersonalQuestion(conversationId: nil, message: "synthetic")) }),
            ("pay", { _ = try await api.billingRecharge(channel: "appleiap", productId: "p", amountCents: 100, idempotencyKey: "k") }),
            ("delete", { try await api.deleteAccount() }),
        ]
        func writes() -> Int { MaintenanceStub.requests.filter { $0.httpMethod != "GET" }.count }
        for (name, call) in calls {
            let before = writes(), failed = await error(call), error = try XCTUnwrap(failed, name)
            XCTAssertFalse(error is MaintenanceError, name)
            if says { XCTAssertEqual(userFacingMessage(for: error), sentence, name) } else { XCTAssertNotEqual(userFacingMessage(for: error), sentence, name) }
            XCTAssertEqual(maintenanceOr(error, "backup.error"), says ? sentence : tr("backup.error"), name)
            XCTAssertEqual(writes(), before + 1, name)
        }
        let reply = try await assistants().send(AssistantKey(id: 1, device: "d"), AssistantOutgoing(text: "synthetic"), conversation: nil)
        XCTAssertEqual(reply.problem, says ? .maybeProcessed : .failed(rejected: false))
        // Nothing was asked to be done by a request that only reads.
        let read = await error { _ = try await personal.status() }
        XCTAssertNotEqual(userFacingMessage(for: try XCTUnwrap(read)), sentence)

        let store = store()
        let queue = UploadQueue(store: store, send: { item, project, name, _ in
            try await api.upload(item: item, project: project, fileName: name) { _ in }
        })
        await queue.configure(account: { account })
        _ = try await photo(store)
        await queue.kick()
        let rows = try await store.loadAllAccounts(), row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.state, .failed); XCTAssertEqual(row.gatewayFailures, 1); XCTAssertNotEqual(row.lastError, sentence)
        // A move keeps its own sentence and its status, so it is counted like an upload.
        let moving = self.store(), item = try await photo(moving)
        _ = try await moving.claimNextUpload(); try await moving.updateState(item.id, to: .uploaded, progress: 1)
        let move = try await moving.beginArchiveMove(item.id, target: RelayProject(deviceId: "dev-2", deviceName: nil, key: "p-2", name: "乙案"), accountBinding: "acct-1")
        let owner = ArchiveMoveAccount(binding: "acct-1", baseURL: Backend.baseURL, sessionID: "synthetic-3198")
        for call in [{ _ = try await api.registerMove(move, account: owner) }, { _ = try await api.retryMove(move, account: owner) }] as [() async throws -> Void] {
            let before = writes(), refused = await error(call) as? APIError
            XCTAssertEqual(refused?.status, 502); XCTAssertNotEqual(refused?.message, sentence)
            if says { XCTAssertEqual(refused?.message, tr("queue.moveUnavailable")) }
            XCTAssertEqual(writes(), before + 1)
        }
        XCTAssertNil(Maintenance.shared.line(Backend.baseURL)); XCTAssertEqual(SessionStore.current, "synthetic-3198")
    }

    /// Every round opens the app again, so nothing held in memory can be what stops it.
    func test502IsSentAgainThreeTimesThenStopsAndTheCountOutlivesTheApp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let account = account, log = Sent(), failure = Failure()
        func opened() async -> (EvidenceStore, UploadQueue) {
            let store = EvidenceStore(root: root)
            let queue = UploadQueue(store: store, send: { item, _, _, _ in _ = log.add(item.effectiveClientMediaId); try failure.check() }, maintenance: { nil })
            await queue.configure(account: { account })
            return (store, queue)
        }
        func round(_ error: Error) async throws -> CaptureItem {
            failure.error = error
            let (store, queue) = await opened()
            await queue.autoKick()
            let rows = try await store.loadAllAccounts()
            return try XCTUnwrap(rows.first)
        }
        let gateway = APIError(message: "synthetic 502", status: 502)
        let item = try await photo(EvidenceStore(root: root))
        for n in 1...3 {
            let row = try await round(gateway)
            XCTAssertEqual(row.gatewayFailures, n); XCTAssertEqual(row.lastError, "synthetic 502")
            // No network and maintenance take none of the three.
            let offline = try await round(URLError(.notConnectedToInternet)); XCTAssertEqual(offline.gatewayFailures, n)
            let down = try await round(MaintenanceError(message: "synthetic")); XCTAssertEqual(down.gatewayFailures, n)
        }
        let stopped = try await round(gateway)
        XCTAssertEqual(stopped.state, .failed); XCTAssertEqual(stopped.lastError, "没有传上，可以手动重试。")
        let sent = log.ids.count
        for _ in 0..<3 { _ = try await round(gateway) }
        XCTAssertEqual(log.ids.count, sent, "nothing goes out by itself any more")
        // By hand: the same capture, and three more of its own.
        let (store, queue) = await opened()
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        XCTAssertEqual(log.ids.count, sent + 1)
        var row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.gatewayFailures, 1)
        failure.error = nil
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .uploaded)
        XCTAssertEqual(Set(log.ids), [item.id])
    }

    /// The switch is off: a registration or a retry answered 502 is never sent again by itself.
    func test502OnAMoveRequestStopsAtOnceAndGoesAgainOnlyByHand() async throws {
        XCTAssertFalse(ArchiveMoveQueue.autoResend, "off by default")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let account = ArchiveMoveAccount(binding: "acct-1", baseURL: host, sessionID: "s-1"), moves = Moves()
        func queue() -> ArchiveMoveQueue { ArchiveMoveQueue(store: EvidenceStore(root: root), service: moves, currentAccount: { account }) }
        let store = EvidenceStore(root: root), item = try await photo(store)
        _ = try await store.claimNextUpload(); try await store.updateState(item.id, to: .uploaded, progress: 1)
        func round() async throws -> ArchiveMove {
            await queue().kick()
            let row = try await EvidenceStore(root: root).archiveMoveItem(item.id)
            return try XCTUnwrap(row?.archiveMove)
        }
        func stops(at asked: Int, line: UInt = #line) async throws {
            for _ in 0..<3 {
                let move = try await round()
                XCTAssertEqual(move.status, .failed, line: line); XCTAssertFalse(move.retryRequested, line: line)
                XCTAssertEqual(move.lastError, "synthetic 502", line: line); XCTAssertEqual(moves.asked.count, asked, line: line)
            }
        }
        let gateway = APIError(message: "synthetic 502", status: 502)
        moves.set("register", gateway); moves.set("retry", gateway)
        try await queue().begin(item.id, target: RelayProject(deviceId: "dev-2", deviceName: nil, key: "p-2", name: "乙案"))
        try await stops(at: 1)
        try await queue().retry(item.id); try await stops(at: 2)
        // Registered now, and the capture itself is sent again as often as any upload.
        moves.set("register", nil); moves.set("upload", gateway)
        try await queue().retry(item.id)
        for _ in 0..<3 { let move = try await round(); XCTAssertEqual(move.status, .waitingTarget) }
        let last = try await round(); XCTAssertEqual(last.status, .failed)
        let sent = moves.asked.count
        try await queue().retry(item.id); try await stops(at: sent + 1)
        moves.set("retry", nil); moves.set("upload", nil)
        try await queue().retry(item.id)
        let done = try await round(); XCTAssertTrue(done.targetUploaded)
        XCTAssertEqual(Set(moves.asked.map { $0.split(separator: " ").dropFirst().joined(separator: " ") }).count, 1, "one request number and one capture number throughout")
    }

    func testWithTheSwitchOnA502OnAMoveIsSentAgainThreeTimesInAllThenWaitsForTheUser() async throws {
        ArchiveMoveQueue.autoResend = true
        defer { ArchiveMoveQueue.autoResend = false }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let account = ArchiveMoveAccount(binding: "acct-1", baseURL: host, sessionID: "s-1"), moves = Moves()
        func queue() -> ArchiveMoveQueue { ArchiveMoveQueue(store: EvidenceStore(root: root), service: moves, currentAccount: { account }) }
        let store = EvidenceStore(root: root), item = try await photo(store)
        _ = try await store.claimNextUpload(); try await store.updateState(item.id, to: .uploaded, progress: 1)
        func round() async throws -> ArchiveMove {
            await queue().kick()
            let row = try await EvidenceStore(root: root).archiveMoveItem(item.id)
            return try XCTUnwrap(row?.archiveMove)
        }
        func count() async throws -> Int { try await round().gatewayFailures ?? 0 }
        func expect(_ expected: Int, _ message: String = "", line: UInt = #line) async throws {
            let n = try await count(); XCTAssertEqual(n, expected, message, line: line)
        }
        let gateway = APIError(message: "synthetic 502", status: 502)
        try await queue().begin(item.id, target: RelayProject(deviceId: "dev-2", deviceName: nil, key: "p-2", name: "乙案"))
        // One count for the whole move: two at the registration, two at the capture.
        moves.set("register", gateway); try await expect(1)
        moves.set("register", URLError(.notConnectedToInternet)); try await expect(1)
        moves.set("register", MaintenanceError(message: "synthetic")); try await expect(1)
        moves.set("register", gateway); try await expect(2)
        moves.set("register", nil); moves.set("upload", gateway); try await expect(3)
        moves.set("status", gateway); try await expect(3, "only asking is not counted")
        moves.set("status", nil)
        let stopped = try await round()
        XCTAssertEqual(stopped.status, .failed); XCTAssertEqual(stopped.lastError, "synthetic 502"); XCTAssertTrue(stopped.registered)
        let sent = moves.asked.count
        for _ in 0..<3 { _ = try await round() }
        XCTAssertEqual(moves.asked.count, sent, "nothing goes out by itself any more")
        // By hand, four times 502 again.
        moves.set("retry", gateway)
        try await queue().retry(item.id)
        for n in 1...3 { try await expect(n) }
        let again = try await round(); XCTAssertEqual(again.status, .failed)
        _ = try await round(); XCTAssertEqual(moves.asked.count, sent + 4)
        moves.set("retry", nil); moves.set("upload", nil)
        try await queue().retry(item.id)
        let done = try await round(); XCTAssertTrue(done.targetUploaded)
        XCTAssertEqual(Set(moves.asked.map { $0.split(separator: " ").dropFirst().joined(separator: " ") }).count, 1, "one request number and one capture number throughout")
    }

    func testAMoveAnswerSaysItWasA502() async {
        for registration in [true, false] {
            for body in ["<html>", #"{"code":502,"message":"x"}"#] {
                let error = await error { _ = try API.decodeMoveResponse(Data(body.utf8), statusCode: 502, registration: registration) }
                XCTAssertEqual((error as? APIError)?.status, 502)
            }
        }
    }

    private final class Failure: @unchecked Sendable {
        private let lock = NSLock()
        private var next: Error?
        var error: Error? { get { lock.withLock { next } } set { lock.withLock { next = newValue } } }
        func check() throws { if let error { throw error } }
    }

    // MARK: still being organized

    private static let organizing = #"{"code":1,"reason":"CAPTURE_ORGANIZING","message":"server text"}"#
    private func upload(_ body: String) {
        MaintenanceStub.answer = { request in
            switch request.url!.path {
            case "/api/auth/me": (200, #"{"code":0,"data":{"id":993198}}"#)
            case "/api/mobile/billing/cloud-state": (404, "{}")
            default: (200, body)
            }
        }
    }
    /// Uploads through the real `API`, noting which capture went out.
    private func sending(_ store: EvidenceStore, _ log: Sent, _ clock: Clock, _ account: UploadAccount) async -> UploadQueue {
        let api = API(session: MaintenanceStub.session())
        let queue = UploadQueue(store: store, send: { item, project, name, _ in
            _ = log.add(item.effectiveClientMediaId)
            try await api.upload(item: item, project: project, fileName: name) { _ in }
        }, maintenance: { nil }, now: { clock.now })
        await queue.configure(account: { account })
        return queue
    }
    private func hold(_ item: CaptureItem, _ account: UploadAccount, _ clock: Clock) -> UploadHold? {
        UploadHold.of(item, now: CaptureStamp(accountScope: account.binding, captureSession: account.session), at: clock.now)
    }

    func testAnUploadStillBeingOrganizedIsNotAFailureAndGoesAgainOnlyByHand() async throws {
        XCTAssertFalse(Organizing.autoResend, "off by default")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let account = try signedInAccount(), log = Sent(), clock = Clock(start)
        func opened() async -> UploadQueue { await sending(EvidenceStore(root: root), log, clock, account) }
        func rows() async throws -> [CaptureItem] { try await EvidenceStore(root: root).loadAllAccounts() }
        let store = EvidenceStore(root: root)
        let ids = Set([try await photo(store, 1).id, try await photo(store, 2).id])
        upload(Self.organizing)
        await opened().kick()
        XCTAssertEqual(Set(log.ids), ids, "one does not hold up the other"); XCTAssertEqual(log.ids.count, 2)
        for item in try await rows() {
            XCTAssertEqual(item.state, .waiting); XCTAssertEqual(item.gatewayFailures, 0); XCTAssertNil(item.lastError)
            XCTAssertEqual(hold(item, account, clock), .organizing)
            XCTAssertTrue(FileManager.default.fileExists(atPath: item.localURL.path))
        }
        XCTAssertEqual(tr(UploadHold.organizing.messageKey), "还在整理，稍后再看。")
        for _ in 0..<4 { clock.move(3600); let queue = await opened(); await queue.autoKick(); await queue.kick() }
        XCTAssertEqual(log.ids.count, 2, "nothing goes out by itself, not even after reopening")
        // By hand, and again while it is still being organized: the same id every time.
        var queue = await opened()
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        XCTAssertEqual(log.ids.count, 4)
        for item in try await rows() { XCTAssertEqual(hold(item, account, clock), .organizing) }
        upload(#"{"code":0}"#)
        queue = await opened()
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        for item in try await rows() { XCTAssertEqual(item.state, .uploaded); XCTAssertNil(item.organizingSince) }
        XCTAssertEqual(log.ids.count, 6); XCTAssertEqual(Set(log.ids), ids)
    }

    func testSentAgainAndNotOrganizedItSaysTheOriginalIsSavedAndNeverGoesOutAgain() async throws {
        let store = store(), account = try signedInAccount(), log = Sent(), clock = Clock(start)
        let queue = await sending(store, log, clock, account)
        let id = try await photo(store).effectiveClientMediaId
        addTeardownBlock { CaptureOrganizationStore.removeResults(ids: [id]) }
        upload(Self.organizing); await queue.kick()
        // What the server answers once an organizing that ran out of time is sent again.
        upload(#"{"code":0,"id":1,"organization":{"state":"failed","originalName":"a.jpg","fileName":"a.jpg","tags":[]}}"#)
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        let rows = try await store.loadAllAccounts(), row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(row.state, .uploaded); XCTAssertNil(row.lastError); XCTAssertNil(row.organizingSince)
        XCTAssertNil(hold(row, account, clock))
        XCTAssertEqual(CaptureOrganizationStore.result(id: id)?.caption, "原件已按原名保存，未自动整理")
        for _ in 0..<3 { clock.move(3600); await queue.autoKick(); await queue.kick() }
        XCTAssertEqual(log.ids, [id, id])
    }

    func testWithTheSwitchOnItGoesAgainFurtherAndFurtherApartAndStopsAfterTenMinutes() async throws {
        Organizing.autoResend = true
        defer { Organizing.autoResend = false }
        let store = store(), account = try signedInAccount(), log = Sent(), clock = Clock(start)
        let queue = await sending(store, log, clock, account)
        let item = try await photo(store)
        upload(Self.organizing); await queue.autoKick()
        var sentAt = [0]
        for s in stride(from: 5, through: 1800, by: 5) {
            clock.move(5)
            let before = log.ids.count
            await queue.autoKick()
            if log.ids.count > before { sentAt.append(s) }
            let loaded = try await store.loadAllAccounts().first, row = try XCTUnwrap(loaded)
            XCTAssertEqual(hold(row, account, clock), s >= 600 ? .organizing : nil, "\(s)")
        }
        XCTAssertEqual(sentAt, [0, 30, 60, 120, 240, 360, 480])
        // By hand it starts over; then it is found finished.
        try await queue.retry(try await queue.retryPlan(nil), confirmed: false)
        upload(#"{"code":0}"#); clock.move(30); await queue.autoKick()
        let row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .uploaded); XCTAssertEqual(row?.gatewayFailures, 0)
        XCTAssertEqual(Set(log.ids), [item.id])
    }

    func testTheSameWordsWithoutTheReasonStayAnOrdinaryFailure() async throws {
        let store = store(), log = Sent()
        let queue = await sending(store, log, Clock(start), try signedInAccount())
        _ = try await photo(store)
        upload(#"{"code":1,"message":"这份采集正在整理，请稍后使用同一采集重试"}"#)
        await queue.kick()
        let row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .failed); XCTAssertNil(row?.organizingSince)
    }

    /// Answers a move as the server would, one step 502 at a time.
    private final class Moves: ArchiveMoveServing, @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [String: Error] = [:]
        private var log: [String] = []
        var asked: [String] { lock.withLock { log } }
        func set(_ step: String, _ error: Error?) { lock.withLock { errors[step] = error } }
        private func answer(_ step: String, _ move: ArchiveMove) throws -> ArchiveMoveReply {
            let error = lock.withLock { log.append("\(step) \(move.requestID) \(move.targetClientMediaID)"); return errors[step] }
            if let error { throw error }
            return ArchiveMoveReply(requestId: move.requestID, status: .waitingTarget, targetClientMediaId: move.targetClientMediaID, error: nil)
        }
        func registerMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply { try answer("register", move) }
        func moveStatus(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply { try answer("status", move) }
        func retryMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply { try answer("retry", move) }
        func uploadMoveTarget(_ item: CaptureItem, move: ArchiveMove, account: ArchiveMoveAccount) async throws { _ = try answer("upload", move) }
    }

    // MARK: uploads

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [UUID] = []
        var ids: [UUID] { lock.withLock { all } }
        func add(_ id: UUID) -> Int { lock.withLock { all.append(id); return all.count } }
    }

    func testUploadWaitsWithoutCountingAndGoesOutAfterwards() async throws {
        let store = store(), m = maintenance(Clock(start)), log = Sent(), host = host, account = account
        let queue = UploadQueue(store: store, send: { item, _, _, _ in
            if log.add(item.id) == 1 {
                try m.check(HTTPURLResponse(url: host, statusCode: 503, httpVersion: nil, headerFields: nil)!, body: Data(Self.body(nil).utf8), session: .shared)
            }
        }, maintenance: { m.line(host) })
        await queue.configure(account: { account })
        for byte in 1...2 { _ = try await photo(store, UInt8(byte)) }
        await queue.kick()
        let held = try await store.loadAllAccounts()
        XCTAssertEqual(held.map(\.state), [.waiting, .waiting]); XCTAssertTrue(held.allSatisfy { $0.lastError == nil })
        for _ in 0..<3 { await queue.autoKick(); await queue.kick() }
        XCTAssertEqual(log.ids.count, 1, "nothing is sent meanwhile")
        // Over: goes out at once, no pause was started.
        hit(m, 200, "{}")
        await queue.autoKick()
        let sent = try await store.loadAllAccounts()
        XCTAssertEqual(sent.map(\.state), [.uploaded, .uploaded])
    }

    func testOrdinary503StillCountsAsAFailedUpload() async throws {
        let store = store(), account = account
        let queue = UploadQueue(store: store, send: { _, _, _, _ in throw APIError(message: "503") }, maintenance: { nil })
        await queue.configure(account: { account })
        _ = try await photo(store)
        await queue.kick()
        let row = try await store.loadAllAccounts().first
        XCTAssertEqual(row?.state, .failed); XCTAssertEqual(row?.lastError, "503")
    }

    func testRetryDuringMaintenanceNamesItInsteadOfTheAccount() async throws {
        let queue = UploadQueue(store: store(), send: { _, _, _, _ in }, maintenance: { "synthetic" })
        await queue.configure(account: { nil })
        let error = await error { _ = try await queue.retryPlan(nil) }
        XCTAssertEqual((error as? MaintenanceError)?.message, "synthetic")
    }

    func testMoveWaitsWithoutAnError() async throws {
        let store = store(), log = Sent()
        let account = ArchiveMoveAccount(binding: "acct-1", baseURL: host, sessionID: "s-1")
        let queue = ArchiveMoveQueue(store: store, service: RefusingMoves(log: log), currentAccount: { account })
        let target = RelayProject(deviceId: "dev-2", deviceName: nil, key: "p-2", name: "乙案")
        for byte in 1...2 {
            let item = try await photo(store, UInt8(byte))
            _ = try await store.claimNextUpload(); try await store.updateState(item.id, to: .uploaded, progress: 1)
            _ = try await store.beginArchiveMove(item.id, target: target, accountBinding: account.binding)
        }
        await queue.kick()
        XCTAssertEqual(log.ids.count, 1, "the round stops at the first")
        let rows = try await store.loadAllAccounts()
        XCTAssertTrue(rows.allSatisfy { $0.archiveMove?.lastError == nil && $0.archiveMove?.registered == false })
    }

    private struct RefusingMoves: ArchiveMoveServing {
        let log: Sent
        func registerMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply {
            _ = log.add(UUID()); throw MaintenanceError(message: "synthetic")
        }
        func moveStatus(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply { throw URLError(.badURL) }
        func retryMove(_ move: ArchiveMove, account: ArchiveMoveAccount) async throws -> ArchiveMoveReply { throw URLError(.badURL) }
        func uploadMoveTarget(_ item: CaptureItem, move: ArchiveMove, account: ArchiveMoveAccount) async throws { throw URLError(.badURL) }
    }

    /// The server finished the question and the connection broke before its answer: the model says so, sends nothing
    /// again, and the next refresh finds the one that was done.
    @MainActor func testAQuestionDoneBeforeTheConnectionBrokeIsFoundByARefresh() async throws {
        let model = PersonalWorkspaceModel(service: PersonalWorkspaceService(session: MaintenanceStub.session(), baseURL: { URL(string: "https://synthetic.invalid")! }, sessionID: { "synthetic" }))
        model.conversationID = nil; model.pending = nil; model.messages = []
        func posted(_ request: URLRequest) -> [String: String] {
            guard let stream = request.httpBodyStream else { return [:] }
            stream.open(); defer { stream.close() }
            return (try? JSONSerialization.jsonObject(with: stream) as? [String: String]) ?? [:]
        }
        let lock = NSLock()
        nonisolated(unsafe) var done: [(id: String, text: String)] = []
        MaintenanceStub.answer = { request in
            let path = request.url!.path
            lock.lock(); defer { lock.unlock() }
            if path.hasSuffix("/assistant/chat") {
                let body = posted(request); done.append((body["requestId"] ?? "", body["message"] ?? ""))
                return (502, #"{"code":502,"reason":"maybe_processed","message":"server text"}"#)
            }
            if path.hasSuffix("/assistant/status") { return (200, #"{"code":0,"data":{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#) }
            if path.hasSuffix("/calendar/events") { return (200, #"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#) }
            if path.contains("/requests/"), let one = done.first(where: { path.hasSuffix($0.id) }) {
                return (200, #"{"code":0,"data":{"status":"completed","conversationId":"conversation","requestId":"\#(one.id)","answer":"Answer","sources":[]}}"#)
            }
            if path.hasSuffix("/conversations/conversation") {
                let turns = done.map { #"{"role":"user","content":"\#($0.text)"},{"role":"assistant","content":"Answer"}"# }.joined(separator: ",")
                return (200, #"{"code":0,"data":{"conversationId":"conversation","messages":[\#(turns)]}}"#)
            }
            return (404, "{}")
        }
        func posts() -> Int { MaintenanceStub.requests.filter { $0.httpMethod == "POST" }.count }
        await model.load() // an ordinary visit: nothing is waiting, and the model counts as restored
        model.draft = "Synthetic question"
        await model.send()
        XCTAssertEqual(model.failedReason, tr("error.maybeProcessed"))
        XCTAssertEqual(model.messages.map(\.content), ["Synthetic question"])
        XCTAssertEqual(model.pending?.requestId, done.first?.id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(posts(), 1, "nothing is sent again by itself")
        await model.load()
        XCTAssertEqual(model.messages.map(\.content), ["Synthetic question", "Answer"])
        XCTAssertNil(model.pending); XCTAssertNil(model.failedRequestID); XCTAssertNil(model.failedReason)
        XCTAssertEqual(posts(), 1); XCTAssertEqual(done.count, 1)
        PersonalConversationStore.clear()
    }

    /// Refresh beside Retry: it only reads; anything but the answer leaves everything as it was; one read per tap.
    @MainActor func testRefreshAfterA502OnlyReadsAndKeepsEverythingUntilTheAnswerIsThere() async throws {
        let model = PersonalWorkspaceModel(service: PersonalWorkspaceService(session: MaintenanceStub.session(), baseURL: { URL(string: "https://synthetic.invalid")! }, sessionID: { "synthetic" }))
        model.conversationID = nil; model.pending = nil; model.messages = []
        nonisolated(unsafe) var answer = "missing"
        MaintenanceStub.answer = { request in
            let path = request.url!.path
            if path.hasSuffix("/assistant/chat") { return (502, #"{"code":502,"reason":"maybe_processed","message":"server text"}"#) }
            if path.hasSuffix("/assistant/status") { return (200, #"{"code":0,"data":{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#) }
            if path.hasSuffix("/calendar/events") { return (200, #"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#) }
            if path.hasSuffix("/conversations/conversation") {
                return (200, #"{"code":0,"data":{"conversationId":"conversation","messages":[{"role":"user","content":"Synthetic question"},{"role":"assistant","content":"Answer"}]}}"#)
            }
            let id = request.url!.lastPathComponent
            switch answer {
            case "done", "failed": return (200, #"{"code":0,"data":{"status":"\#(answer == "done" ? "completed" : "failed")","conversationId":"conversation","requestId":"\#(id)","answer":"Answer","sources":[]}}"#)
            case "down": return (503, "{}")
            default: return (404, "{}")
            }
        }
        func posts() -> Int { MaintenanceStub.requests.filter { $0.httpMethod == "POST" }.count }
        func reads() -> [String] { MaintenanceStub.requests.filter { $0.url!.path.contains("/requests/") }.map { $0.url!.lastPathComponent } }
        await model.load()
        model.draft = "Synthetic question"
        await model.send()
        XCTAssertEqual(model.failedReason, tr("error.maybeProcessed"))
        let id = try XCTUnwrap(model.pending?.requestId), sent = posts()
        model.draft = "Something typed since"
        for next in ["missing", "failed", "down"] {
            answer = next
            let before = reads().count
            async let first: Void = model.checkAgain()
            async let second: Void = model.checkAgain()
            async let third: Void = model.checkAgain()
            _ = await (first, second, third)
            XCTAssertEqual(Array(reads().dropFirst(before)), [id], next)
            XCTAssertEqual(model.messages.map(\.content), ["Synthetic question"], next)
            XCTAssertEqual(model.failedReason, tr("error.maybeProcessed"), next); XCTAssertEqual(model.failedRequestID, id, next)
            XCTAssertEqual(model.pending?.requestId, id, next); XCTAssertEqual(model.draft, "Something typed since", next); XCTAssertFalse(model.busy, next)
        }
        answer = "done"
        await model.checkAgain()
        XCTAssertEqual(model.messages.map(\.content), ["Synthetic question", "Answer"])
        XCTAssertNil(model.pending); XCTAssertNil(model.failedRequestID); XCTAssertNil(model.failedReason)
        XCTAssertEqual(model.draft, "Something typed since")
        XCTAssertEqual(posts() - sent, 0, "refresh sends no question")
        PersonalConversationStore.clear()
    }
}

/// Answers every request from `answer`; nothing leaves the machine.
private final class MaintenanceStub: URLProtocol {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, String) = { _ in (200, "{}") }
    nonisolated(unsafe) private static var log: [URLRequest] = []
    private static let lock = NSLock()
    static var requests: [URLRequest] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] }; answer = { _ in (200, "{}") } }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MaintenanceStub.self]
        return URLSession(configuration: config)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.log.append(request) }
        let (status, body) = Self.answer(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "60"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
