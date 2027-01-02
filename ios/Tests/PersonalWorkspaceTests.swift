// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

final class PersonalWorkspaceTests: XCTestCase {
    private var session: URLSession!
    override func setUp() {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [PersonalTestProtocol.self]
        session = URLSession(configuration: config)
    }
    override func tearDown() { session.invalidateAndCancel(); PersonalTestProtocol.handler = nil }
    private func service(_ account: @escaping () -> String? = { "synthetic" }) -> PersonalWorkspaceService {
        PersonalWorkspaceService(session: session, baseURL: { URL(string: "https://synthetic.invalid")! }, sessionID: account)
    }
    /// R1 D8: over 5,000 tasks on a desktop the server sends truncated:true; older servers omit it; a wrong type must not
    /// fail the calendar.
    func testCalendarTruncatedFlag() throws {
        func decode(_ tail: String) throws -> PersonalCalendar {
            try JSONDecoder().decode(PersonalCalendar.self, from: Data((#"{"enabled":true,"subscriptionActive":true,"events":[],"syncedAt":null"# + tail + "}").utf8))
        }
        XCTAssertTrue(try decode(#","truncated":true"#).isTruncated)
        XCTAssertFalse(try decode(#","truncated":false"#).isTruncated)
        XCTAssertFalse(try decode("").isTruncated)
        XCTAssertFalse(try decode(#","truncated":null"#).isTruncated)
        XCTAssertFalse(try decode(#","truncated":"true""#).isTruncated)
        XCTAssertFalse(try decode(#","truncated":1"#).isTruncated)
    }

    func testCalendarTruncatedWording() {
        let table = ContractStrings.table["personal.calendarTruncated"]!
        XCTAssertEqual(table["zh-Hans"], "电脑端事项超过 5000 条，只同步了其中 5000 条（有提醒和未完成的优先），这里可能缺少部分事项。")
        XCTAssertEqual(table["en"], "Your desktop has more than 5,000 tasks; only 5,000 were synced (reminders and open tasks first), so some may be missing here.")
        XCTAssertEqual(table.count, 20)
    }

    func testAssistantCopyAlwaysIncludesLocalizedLabelAndDisplayedText() {
        let assistant = PersonalMessage(role: "assistant", content: "Answer ✅", createdAt: nil)
        XCTAssertEqual(assistant.copyText, tr("personal.aiGenerated") + "\n" + ReplyText.stripEmoji("Answer ✅"))
        XCTAssertEqual(PersonalMessage(role: "user", content: "My words ✅", createdAt: nil).copyText, "My words ✅")
    }

    func testAssistantReportUploadsOnlyDescriptionAndConversationReferenceAsMultipart() async throws {
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/feedback")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Session-Id"), "synthetic")
            let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
            XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary=awd-"))
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; body.append(bytes, count: n) }
            }
            let multipart = try XCTUnwrap(String(data: body, encoding: .utf8))
            let parts = multipart.components(separatedBy: "\r\n")
            XCTAssertEqual(parts[1], "Content-Disposition: form-data; name=\"payload\"")
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(parts[3].utf8)) as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["kind", "text", "page", "clientContext"])
            XCTAssertEqual(payload["text"] as? String, "Synthetic issue")
            XCTAssertEqual(payload["kind"] as? String, "BUG")
            XCTAssertEqual(payload["page"] as? String, "mobile/personal/assistant")
            let context = try XCTUnwrap(payload["clientContext"] as? [String: String])
            XCTAssertEqual(context, ["type": "ai-content-report", "platform": "ios", "conversationId": "00000000-0000-4000-8000-000000001778"])
            return Data(#"{"code":0,"data":{"id":1778}}"#.utf8)
        }
        let id = try await service().reportAssistant("00000000-0000-4000-8000-000000001778", description: " Synthetic issue \n")
        XCTAssertEqual(id, 1778)
    }

    func testAssistantReportRejectsInvalidInputAndInvalidReceipt() async throws {
        PersonalTestProtocol.handler = { _ in XCTFail("Invalid input cannot send a request"); return Data() }
        for (id, text) in [("invalid", "Issue"), ("00000000-0000-4000-8000-000000001778", "  "), ("00000000-0000-4000-8000-000000001778", String(repeating: "a", count: 2001))] {
            do { _ = try await service().reportAssistant(id, description: text); XCTFail("Expected rejection") } catch {}
        }
        PersonalTestProtocol.handler = { _ in Data(#"{"code":0,"data":{"id":0}}"#.utf8) }
        do { _ = try await service().reportAssistant("00000000-0000-4000-8000-000000001778", description: "Issue"); XCTFail("Expected invalid receipt") } catch {}
    }

    func testReportProgressFiltersOtherReportsAndReadsPublishedResponse() async throws {
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/feedback/mine")
            return Data(#"{"code":0,"data":{"items":[{"id":1,"status":"RESOLVED","aiContentReport":true},{"id":1778,"status":"RESOLVED","aiContentReport":true,"reporterResponse":"Reviewed","responsePublishedAt":"2026-11-17T00:00:00Z"},{"id":2,"status":"OPEN"}]}}"#.utf8)
        }
        let report = try await service().assistantReport(1778)
        XCTAssertEqual(report?.reporterResponse, "Reviewed")
        XCTAssertEqual(report?.responsePublishedAt, "2026-11-17T00:00:00Z")
        let unrelated = try await service().assistantReport(2)
        XCTAssertNil(unrelated)
    }

    @MainActor func testReportSubmissionAndRefreshRetryWithoutSubmittingTwice() async throws {
        var posts = 0; var reads = 0
        PersonalTestProtocol.handler = { request in
            if request.httpMethod == "POST" {
                posts += 1
                if posts == 1 { throw URLError(.networkConnectionLost) }
                return Data(#"{"code":0,"data":{"id":1778}}"#.utf8)
            }
            reads += 1
            if reads == 1 { throw URLError(.networkConnectionLost) }
            return Data(#"{"code":0,"data":{"items":[{"id":1778,"status":"RESOLVED","aiContentReport":true,"reporterResponse":"Reviewed"}]}}"#.utf8)
        }
        let model = PersonalAssistantReportModel(conversationID: "00000000-0000-4000-8000-000000001778", service: service())
        model.description = "Synthetic issue"
        await model.submit()
        XCTAssertNil(model.reportID); XCTAssertNotNil(model.error); XCTAssertEqual(model.description, "Synthetic issue")
        await model.submit()
        XCTAssertEqual(model.reportID, 1778); XCTAssertNotNil(model.error); XCTAssertNil(model.progress)
        await model.refresh()
        XCTAssertNil(model.error); XCTAssertEqual(model.progress?.reporterResponse, "Reviewed")
        await model.submit()
        XCTAssertEqual(posts, 2); XCTAssertEqual(reads, 2)
    }

    @MainActor func testReportDoesNotAcceptLateAccountResponseOrSubmitFromStaleSheet() async throws {
        var account: String? = "first"
        let model = PersonalAssistantReportModel(conversationID: "00000000-0000-4000-8000-000000001778", service: service { account })
        model.description = "Synthetic issue"
        var calls = 0
        PersonalTestProtocol.handler = { _ in
            calls += 1; account = "second"
            return Data(#"{"code":0,"data":{"id":1778}}"#.utf8)
        }
        await model.submit()
        XCTAssertNil(model.reportID); XCTAssertNil(model.error)
        await model.submit()
        XCTAssertEqual(calls, 1)
    }

    @MainActor func testReportProgressDiscardsLateAccountResponse() async throws {
        var account: String? = "first"
        var calls = 0
        PersonalTestProtocol.handler = { request in
            calls += 1
            if request.httpMethod == "POST" { return Data(#"{"code":0,"data":{"id":1778}}"#.utf8) }
            account = "second"
            return Data(#"{"code":0,"data":{"items":[{"id":1778,"status":"RESOLVED","aiContentReport":true,"reporterResponse":"Private response"}]}}"#.utf8)
        }
        let model = PersonalAssistantReportModel(conversationID: "00000000-0000-4000-8000-000000001778", service: service { account })
        model.description = "Synthetic issue"
        await model.submit()
        XCTAssertEqual(model.reportID, 1778); XCTAssertNil(model.progress); XCTAssertNil(model.error)
        await model.refresh()
        XCTAssertEqual(calls, 2)
    }

    @MainActor func testReportDiscardsLateHostResponsesAndDoesNotRetryOnAnotherHost() async throws {
        for switchDuringSubmit in [true, false] {
            var host = URL(string: "https://first.invalid")!
            var calls = 0
            let scopedService = PersonalWorkspaceService(session: session, baseURL: { host }, sessionID: { "synthetic" })
            PersonalTestProtocol.handler = { request in
                calls += 1
                if request.httpMethod == "POST" {
                    if switchDuringSubmit { host = URL(string: "https://second.invalid")! }
                    return Data(#"{"code":0,"data":{"id":1778}}"#.utf8)
                }
                host = URL(string: "https://second.invalid")!
                return Data(#"{"code":0,"data":{"items":[{"id":1778,"status":"RESOLVED","aiContentReport":true,"reporterResponse":"Private response"}]}}"#.utf8)
            }
            let model = PersonalAssistantReportModel(conversationID: "00000000-0000-4000-8000-000000001778", service: scopedService)
            model.description = "Synthetic issue"
            await model.submit()
            XCTAssertEqual(model.reportID, switchDuringSubmit ? nil : 1778)
            XCTAssertNil(model.progress); XCTAssertNil(model.error)
            await model.submit(); await model.refresh()
            XCTAssertEqual(calls, switchDuringSubmit ? 1 : 2)
        }
    }

    private func event(_ id: String = "event", date: String = "2026-10-28", status: String = "OPEN", remind: String = "2026-10-28T00:00:00Z") throws -> PersonalCalendarEvent {
        try JSONDecoder().decode(PersonalCalendarEvent.self, from: Data("""
        {"id":"\(id)","deviceId":"desktop","projectKey":"alpha","projectName":"Synthetic","title":"Event","dueDate":"\(date)","timeZone":"Asia/Shanghai","status":"\(status)","remindAt":"\(remind)","files":[{"fileId":7,"fileName":"synthetic.pdf"}]}
        """.utf8))
    }
    func testConversationCopyOnlyUsesFormalCloudLocation() throws {
        let desktop = RelayProject(deviceId: "desktop", deviceName: nil, key: "41", name: "Matter")
        XCTAssertNil(ConversationCopyTarget.projectID(desktop))
        let cloud = ProjectLocation(kind: "cloud", deviceId: "cloud", deviceName: nil, key: "12", online: true)
        let project = RelayProject(deviceId: "desktop", deviceName: nil, key: "999", name: "Matter", locations: [cloud])
        XCTAssertEqual(ConversationCopyTarget.projectID(project), 12)
        var temporary = project; temporary.isDefault = true
        XCTAssertNil(ConversationCopyTarget.projectID(temporary))
        var scratch = project; scratch.projectType = "SCRATCH"
        XCTAssertNil(ConversationCopyTarget.projectID(scratch))
        scratch.projectType = "LOOSE_FILES"
        XCTAssertNil(ConversationCopyTarget.projectID(scratch))
        let archive = ProjectLocation(kind: "cloud", deviceId: "cloud", deviceName: nil, key: "12", online: true, archiveOnly: true)
        XCTAssertNil(ConversationCopyTarget.projectID(RelayProject(deviceId: "desktop", deviceName: nil, key: "999", name: "Matter", locations: [archive])))
    }

    func testConversationCopyPreservesSourceAndChecksReceipt() async throws {
        let cloud = ProjectLocation(kind: "cloud", deviceId: "cloud", deviceName: nil, key: "12", online: true)
        let target = RelayProject(deviceId: "desktop", deviceName: nil, key: "999", name: "Matter", locations: [cloud])
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/mobile/assistant/conversations/source/copy-to-project")
            return Data(#"{"code":0,"data":{"mode":"copy","sourcePreserved":true,"sourceConversationId":"source","conversationId":"destination","targetProjectId":12,"messageCount":2,"filesCopied":false}}"#.utf8)
        }
        let copied = try await service().copyConversation("source", to: target)
        XCTAssertEqual(copied.conversationId, "destination")
        XCTAssertTrue(copied.sourcePreserved)
        PersonalTestProtocol.handler = { _ in
            Data(#"{"code":0,"data":{"mode":"copy","sourcePreserved":false,"sourceConversationId":"source","conversationId":"destination","targetProjectId":12,"messageCount":2,"filesCopied":false}}"#.utf8)
        }
        do { _ = try await service().copyConversation("source", to: target); XCTFail("Invalid receipt must fail") } catch {}
    }

    func testDesktopCopyFixturesAndPerLocationProof() throws {
        let root = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "fixtures", withExtension: nil))
        struct Fixtures: Decodable { let receipts: [DesktopCopyReceipt] }
        let fixtures = try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: root.appendingPathComponent("desktop-copy.json")))
        XCTAssertEqual(fixtures.receipts.map(\.status), ["QUEUED", "DELIVERED", "EXPIRED", "FAILED"])
        for receipt in fixtures.receipts { try receipt.validate(receipt.request) }
        XCTAssertFalse(fixtures.receipts[0].terminal)
        XCTAssertEqual(PersonalDesktopCopy(request: fixtures.receipts[0].request, receipt: fixtures.receipts[0]).statusKey, "personal.copy.queued")
        let desktop = ProjectLocation(kind: "desktop", deviceId: "computer", deviceName: "Mac", key: "local-key", online: false, projectUid: "device-uid", projectType: "LOCAL_DIR", owned: true)
        let cloud = ProjectLocation(kind: "cloud", deviceId: "cloud", deviceName: nil, key: "12", online: true)
        let project = RelayProject(deviceId: "cloud", deviceName: nil, key: "12", name: "Matter", projectUid: "cloud-uid", locations: [cloud, desktop])
        let targets = PersonalCopyDestination.targets([project])
        XCTAssertEqual(targets.count, 2)
        XCTAssertEqual(targets[1].desktop?.projectUid, "device-uid")
        var old = desktop; old.owned = nil
        XCTAssertFalse(PersonalCopyDestination.eligible(old))
        XCTAssertTrue(PersonalCopyDestination.needsUpgrade([RelayProject(deviceId: "computer", deviceName: nil, key: "local-key", name: "Old", locations: [old])]))
        var scratch = desktop; scratch.projectType = "SCRATCH"
        XCTAssertFalse(PersonalCopyDestination.eligible(scratch))
    }

    @MainActor func testDesktopCopyRecoveryFailureDoesNotCreateAnotherRequest() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.conversationID = "source"; model.desktopCopy = nil
        let location = ProjectLocation(kind: "desktop", deviceId: "device", deviceName: nil, key: "local", online: false, projectUid: "uid", projectType: "LOCAL_DIR", owned: true)
        let target = PersonalCopyDestination(project: RelayProject(deviceId: "device", deviceName: nil, key: "local", name: "Matter"), desktop: location)
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            throw URLError(.networkConnectionLost)
        }
        do { try await model.queueDesktopCopy(target); XCTFail("Recovery must complete before creating a new request") } catch {}
        XCTAssertNil(model.desktopCopy)
    }

    @MainActor func testDesktopCopyLostResponseRetriesSameUUIDAndDoesNotChangeConversation() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.conversationID = "source"
        model.desktopCopy = nil
        let location = ProjectLocation(kind: "desktop", deviceId: "device", deviceName: nil, key: "local", online: false, projectUid: "device-uid", projectType: "LOCAL_DIR", owned: true)
        let target = PersonalCopyDestination(project: RelayProject(deviceId: "cloud", deviceName: nil, key: "71", name: "Matter", projectUid: "cloud-uid", locations: [location]), desktop: location)
        var ids: [String] = []
        PersonalTestProtocol.handler = { request in
            if request.httpMethod == "GET" { return Data(#"{"code":0,"data":[]}"#.utf8) }
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 1024); while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; body.append(bytes, count: n) } }
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            ids.append(try XCTUnwrap(value["requestId"]))
            XCTAssertEqual(value["targetProjectUid"], "device-uid")
            XCTAssertEqual(value["targetProjectKey"], "local")
            XCTAssertNil(value["sourceConversationId"])
            if ids.count == 1 { throw URLError(.networkConnectionLost) }
            return try JSONSerialization.data(withJSONObject: ["code": 0, "data": ["requestId": ids.last!, "status": "QUEUED", "sourcePreserved": true, "filesCopied": false, "sourceConversationId": "source", "conversationId": "copy", "targetProjectUid": "device-uid", "targetDeviceId": "device", "targetProjectKey": "local", "messageCount": 2, "expiresAt": "2026-11-10T00:00:00Z"]])
        }
        do { try await model.queueDesktopCopy(target); XCTFail("Expected lost response") } catch {}
        XCTAssertNotNil(model.desktopCopy)
        let stored = try JSONDecoder().decode(PersonalDesktopCopy.self, from: JSONEncoder().encode(model.desktopCopy!))
        model.desktopCopy = stored
        try await model.queueDesktopCopy(target)
        XCTAssertEqual(ids.count, 2); XCTAssertEqual(ids[0], ids[1])
        XCTAssertEqual(model.desktopCopy?.statusKey, "personal.copy.queued")
        XCTAssertEqual(model.conversationID, "source")
        model.newConversation(); XCTAssertNil(model.desktopCopy)
    }

    @MainActor func testLosingFirmAccessLeavesTheReviewsTab() {
        let model = PersonalWorkspaceModel()
        model.selectTab("firm", cameraBusy: false)
        model.firmTabAvailable(true)
        XCTAssertEqual(model.selectedTab, "firm")
        model.firmTabAvailable(false)
        XCTAssertEqual(model.selectedTab, "capture", "a removed tab must not stay selected")
        model.selectTab("assistant", cameraBusy: false)
        model.firmTabAvailable(false)
        XCTAssertEqual(model.selectedTab, "assistant", "other tabs are untouched")
    }

    @MainActor func testReminderNotificationNamesTheEventProjectAndDueTime() throws {
        func event(title: String, dueTime: String?) throws -> PersonalCalendarEvent {
            let time = dueTime.map { #""dueTime":"\#($0)","# } ?? ""
            let json = #"{"id":"1","deviceId":"d","projectKey":"k","projectName":"Acme diligence","title":"\#(title)","dueDate":"2026-11-28",\#(time)"timeZone":"Asia/Shanghai","status":"OPEN","files":[]}"#
            return try JSONDecoder().decode(PersonalCalendarEvent.self, from: Data(json.utf8))
        }
        let full = CalendarReminders.text(for: try event(title: "File the reply", dueTime: "14:00"))
        XCTAssertEqual(full.title, "File the reply")
        XCTAssertEqual(full.body, "Acme diligence · 2026-11-28 14:00")
        XCTAssertEqual(CalendarReminders.text(for: try event(title: "File the reply", dueTime: nil)).body, "Acme diligence · 2026-11-28")
        XCTAssertEqual(CalendarReminders.text(for: try event(title: " ", dueTime: nil)).title, tr("personal.reminders"))
    }

    @MainActor func testManualTabsAndReminderNavigationShareCameraBusyGuard() throws {
        let model = PersonalWorkspaceModel()
        // Photo capture, recording startup, and video recording all feed the
        // same cameraBusy value; audio recording is deliberately outside it.
        for tab in ["calendar", "assistant"] {
            model.selectTab(tab, cameraBusy: true)
            XCTAssertEqual(model.selectedTab, "capture")
        }
        model.requestCalendarEvent("event", cameraBusy: true)
        XCTAssertEqual(model.selectedTab, "capture")
        XCTAssertEqual(model.pendingCalendarEventID, "event")
        model.resumeCalendarNavigation(cameraBusy: true)
        XCTAssertEqual(model.selectedTab, "capture")
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "calendar")
        XCTAssertEqual(model.pendingCalendarEventID, "event")
        model.selectTab("assistant", cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "assistant", "Audio recording does not lock tabs")
        model.requestCalendarEvent("audio-reminder", cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "calendar")
        XCTAssertEqual(model.pendingCalendarEventID, "audio-reminder")
    }

    @MainActor func testReminderRemainsPendingUntilCaptureEndsAndCalendarSyncProvidesEvent() throws {
        let model = PersonalWorkspaceModel()
        model.requestCalendarEvent("event", cameraBusy: true)
        XCTAssertNil(model.consumeReminder(cameraBusy: true))
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "calendar")
        XCTAssertNil(model.consumeReminder(cameraBusy: false), "An unfinished calendar sync must not discard the ID")
        XCTAssertEqual(model.pendingCalendarEventID, "event")
        model.calendar = PersonalCalendar(enabled: true, subscriptionActive: true, events: [try event()], syncedAt: nil)
        XCTAssertEqual(model.reminderEvent(cameraBusy: false)?.id, "event")
        XCTAssertEqual(model.consumeReminder(cameraBusy: false)?.id, "event")
        XCTAssertNil(model.pendingCalendarEventID)
        XCTAssertNil(model.consumeReminder(cameraBusy: false), "Present the notification once")
    }

    @MainActor func testSyncedReminderCannotBeConsumedByHiddenCalendarDuringCapture() throws {
        let model = PersonalWorkspaceModel()
        model.calendar = PersonalCalendar(enabled: true, subscriptionActive: true,
            events: [try event("first"), try event("latest")], syncedAt: nil)
        model.requestCalendarEvent("first", cameraBusy: true)
        model.requestCalendarEvent("latest", cameraBusy: true)
        XCTAssertNil(model.consumeReminder(cameraBusy: true))
        XCTAssertNil(model.consumeReminder(cameraBusy: false), "The calendar is still hidden")
        XCTAssertEqual(model.pendingCalendarEventID, "latest")
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.consumeReminder(cameraBusy: false)?.id, "latest")
        model.selectTab("capture", cameraBusy: false)
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "capture", "Consumed reminders must not pull the user back")
        model.requestCalendarEvent("first", cameraBusy: true)
        model.requestCalendarEvent(nil, cameraBusy: true)
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "capture", "Clearing reminders cancels deferred navigation")
    }

    @MainActor func testMissingReminderClearsOnlyAfterSuccessfulCalendarSync() async throws {
        let model = PersonalWorkspaceModel(); model.service = service()
        model.requestCalendarEvent("deleted-event", cameraBusy: true)
        var failCalendar = true
        PersonalTestProtocol.handler = { request in
            if request.url!.path.hasSuffix("status") {
                return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"backupEnabled":false,"summaryCount":0}}"#.utf8)
            }
            if failCalendar { throw URLError(.networkConnectionLost) }
            return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8)
        }
        await model.load()
        XCTAssertEqual(model.pendingCalendarEventID, "deleted-event", "A failed sync cannot discard a notification")
        XCTAssertNotNil(model.calendarError)
        failCalendar = false
        await model.load()
        XCTAssertNil(model.pendingCalendarEventID)
        XCTAssertNil(model.calendarError)
        model.resumeCalendarNavigation(cameraBusy: false)
        XCTAssertEqual(model.selectedTab, "capture", "A deleted event cannot pull later captures back to Calendar")
    }

    /// dev-board#2911: a balance that cannot be read must not undo a BQT account that was recognised.
    @MainActor func testFailedBalanceReadKeepsRecognisedBqtAccount() async throws {
        PersonalTestProtocol.handler = { request in
            let rest = request.url!.path.hasSuffix("status") ? #""backupEnabled":false,"summaryCount":0"# : #""events":[]"#
            return Data((#"{"code":0,"data":{"enabled":false,"subscriptionActive":false,"billing":{"accepted":false,"acceptEnabled":true,"egressPrice":{"cashCentsPerGiB":60,"cashCurrency":"CNY","gibBytes":1073741824}},"# + rest + "}}").utf8)
        }
        let cases: [(name: String, answers: [PostpaidEntry], loads: Int)] = [
            ("BQT, then failed", [.bqt, .unknown], 1),
            ("failed, then BQT", [.unknown, .bqt], 1),
            ("BQT, then a second load that fails", [.bqt, .unknown, .unknown, .unknown], 2),
        ]
        for (name, answers, loads) in cases {
            let model = PersonalWorkspaceModel(); model.service = service()
            var left = answers
            model.readPostpaidEntry = { left.isEmpty ? .unknown : left.removeFirst() }
            for _ in 0..<loads { await model.load() }
            let status = try XCTUnwrap(model.status), calendar = try XCTUnwrap(model.calendar)
            for (tab, access, billing) in [("assistant", status.cloudAccess, status.billing), ("calendar", calendar.cloudAccess, calendar.billing)] {
                XCTAssertEqual(cloudNoticeKey("personal.subscription", access: access, billing: billing, entry: model.postpaidEntry, region: .cn),
                               "personal.subscription.intl", "\(name): \(tab)")
                XCTAssertFalse(offersPro(access: access, entry: model.postpaidEntry, region: .cn), "\(name): Pro button, \(tab)")
            }
        }
        XCTAssertEqual(PersonalWorkspaceModel().postpaidEntry, .unknown, "another account starts over")
        XCTAssertTrue(offersPro(access: nil, entry: .open, region: .cn)); XCTAssertTrue(offersPro(access: nil, entry: .unknown, region: .cn))
        XCTAssertFalse(offersPro(access: nil, entry: .open, region: .intl))
    }

    @MainActor func testLocalReminderPlanFiltersStatusDateAndNext50AndCalendarUsesEventTimezone() throws {
        let now = ISO8601DateFormatter().date(from: "2026-10-27T20:00:00Z")!
        let item = try event()
        XCTAssertTrue(item.isWithin(days: 1, now: now))
        XCTAssertEqual(item.files[0].fileId, "7")
        let entries = try (0..<60).map { try event(String($0), remind: ISO8601DateFormatter().string(from: now.addingTimeInterval(Double($0 + 1)))) }
        let plan = CalendarReminders.upcoming(entries.reversed() + [try event(status: "DONE"), try event(remind: "invalid")], now: now)
        XCTAssertEqual(plan.count, 50); XCTAssertEqual(plan.first?.id, "0"); XCTAssertEqual(plan.last?.id, "49")
    }
    func testFailureRetainsQuestionAndRetryPollsSameIdUntilCompleted() async throws {
        let question = PendingPersonalQuestion(conversationId: nil, message: "Synthetic question")
        var calls: [URLRequest] = []; var failFirst = true
        PersonalTestProtocol.handler = { request in
            calls.append(request)
            if failFirst { failFirst = false; throw URLError(.networkConnectionLost) }
            let running = request.httpMethod == "POST"
            return Data("""
            {"code":0,"data":{"status":"\(running ? "running" : "completed")","conversationId":"conversation","requestId":"\(question.requestId)","answer":"\(running ? "" : "Answer")","sources":[]}}
            """.utf8)
        }
        do { _ = try await service().ask(question); XCTFail("Expected transport failure") } catch {}
        let reply = try await service().ask(question)
        XCTAssertEqual(reply.answer, "Answer")
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[2].url?.path, "/api/mobile/assistant/requests/" + question.requestId)
        XCTAssertEqual(calls[2].value(forHTTPHeaderField: "X-Session-Id"), "synthetic")
    }
    @MainActor func testRestoredQuestionQueriesOriginalRequestAndHistoryWithoutPostingAgain() async throws {
        let question = PendingPersonalQuestion(conversationId: nil, message: "Pending question", requestId: "original-id")
        let saved = try JSONDecoder().decode(SavedPersonalConversation.self, from: JSONEncoder().encode(SavedPersonalConversation(conversationId: nil, pending: question)))
        let model = PersonalWorkspaceModel(); model.service = service(); model.pending = saved.pending; model.draft = "Typed while waiting"
        var paths: [String] = []
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let path = request.url!.path; paths.append(path)
            if path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8) }
            if path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            if path.contains("requests/") { return Data(#"{"code":0,"data":{"status":"completed","conversationId":"conversation","requestId":"original-id","answer":"Recovered","sources":[]}}"#.utf8) }
            return Data(#"{"code":0,"data":{"conversationId":"conversation","messages":[{"role":"user","content":"Pending question"},{"role":"assistant","content":"Recovered"}]}}"#.utf8)
        }
        await model.load()
        XCTAssertTrue(paths.contains("/api/mobile/assistant/requests/original-id"))
        XCTAssertTrue(paths.contains("/api/mobile/assistant/conversations/conversation"))
        XCTAssertEqual(model.messages.last?.content, "Recovered"); XCTAssertNil(model.pending)
        XCTAssertEqual(model.draft, "Typed while waiting", "Recovery shows the question as its bubble and leaves the field alone")
        XCTAssertNil(model.failedRequestID)
    }
    @MainActor func testRemoteConsentRevocationClearsPendingWithoutResubmitting() async throws {
        let model = PersonalWorkspaceModel(); model.service = service()
        model.pending = PendingPersonalQuestion(conversationId: nil, message: "Private pending")
        model.draft = "Private pending"; model.messages = [PersonalMessage(role: "assistant", content: "Previous answer", createdAt: nil)]
        PersonalTestProtocol.handler = { request in
            if request.url!.path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"backupEnabled":true,"summaryCount":0,"consentEnabled":false}}"#.utf8) }
            XCTAssertTrue(request.url!.path.hasSuffix("events"))
            return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8)
        }
        await model.load()
        XCTAssertNil(model.pending); XCTAssertTrue(model.messages.isEmpty); XCTAssertEqual(model.draft, "")
    }
    func testChangedAccountDiscardsLateResponse() async throws {
        var account: String? = "first"
        PersonalTestProtocol.handler = { _ in
            account = "second"
            return Data(#"{"code":0,"data":{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8)
        }
        do { _ = try await service({ account }).status(); XCTFail("Old response must be discarded") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }
    @MainActor func testDisabledAssistantCannotSendAndSuccessfulRevocationClearsConversation() async throws {
        let model = PersonalWorkspaceModel(); model.service = service()
        model.draft = "Private draft"
        PersonalTestProtocol.handler = { request in
            if request.url!.path.hasSuffix("settings") { return Self.assistant(on: false) }
            if request.url!.path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"backupEnabled":true,"summaryCount":0}}"#.utf8) }
            if request.url!.path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            XCTFail("Disabled assistant must not send chat"); throw URLError(.badURL)
        }
        await model.send(); XCTAssertEqual(model.draft, "Private draft")
        model.messages = [PersonalMessage(role: "user", content: "Private", createdAt: nil)]
        model.pending = PendingPersonalQuestion(conversationId: nil, message: "Private draft")
        await model.configure("assistant", enabled: false)
        XCTAssertTrue(model.messages.isEmpty); XCTAssertNil(model.pending); XCTAssertEqual(model.draft, "")
    }

    // MARK: Consent before the Assistant is turned on (dev-board#3076)

    func testConsentHasFourPartsAndNamesTheProcessorOfTheAccountSite() {
        let key = "personal.assistantConsent"
        for region in [AccountRegion.cn, .intl] {
            let sections = AssistantConsentView.sections(region)
            XCTAssertEqual(sections.map(\.text), [key + ".content", key + ".processor." + region.rawValue, key + ".billing", key + ".off"])
            for name in sections.flatMap({ [$0.title, $0.text] }) { XCTAssertNotEqual(tr(name), name, "No text for \(name)") }
        }
        XCTAssertTrue(tr(key + ".processor.intl").contains("OpenRouter")); XCTAssertFalse(tr(key + ".processor.cn").contains("OpenRouter"))
    }

    private func assistantStatus(_ tail: String = "") throws -> AssistantStatus {
        try JSONDecoder().decode(AssistantStatus.self, from: Data((#"{"enabled":true,"consentEnabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1"# + tail + "}").utf8))
    }

    func testReconfirmRequiredDecodesTrueFalseAndMissing() throws {
        XCTAssertEqual(try assistantStatus().reconfirmRequired, nil)
        XCTAssertEqual(try assistantStatus(#","reconfirmRequired":false"#).reconfirmRequired, false)
        XCTAssertEqual(try assistantStatus(#","reconfirmRequired":true"#).reconfirmRequired, true)
    }

    @MainActor func testReconfirmationPresentationUsesOnlyTheServerFlagAndOneDismissalPerVisit() throws {
        let old = try assistantStatus(#","reconfirmRequired":true"#)
        XCTAssertTrue(AssistantView.shouldPresentReconfirmation(status: old, dismissed: false, consentOpen: false, loading: false))
        XCTAssertFalse(AssistantView.shouldPresentReconfirmation(status: old, dismissed: true, consentOpen: false, loading: false))
        XCTAssertFalse(AssistantView.shouldPresentReconfirmation(status: old, dismissed: false, consentOpen: true, loading: false))
        XCTAssertFalse(AssistantView.shouldPresentReconfirmation(status: old, dismissed: false, consentOpen: false, loading: true))
        XCTAssertFalse(AssistantView.shouldPresentReconfirmation(status: try assistantStatus(), dismissed: false, consentOpen: false, loading: false))
        XCTAssertFalse(AssistantView.shouldPresentReconfirmation(status: try assistantStatus(#","reconfirmRequired":false"#), dismissed: false, consentOpen: false, loading: false))
    }

    func testAssistantAndCalendarUseSeparateVersionsAndShutdownNeedsNone() async throws {
        nonisolated(unsafe) var bodies: [[String: Any]] = []
        PersonalTestProtocol.handler = { request in
            bodies.append(Self.requestBody(request))
            if request.url!.path.hasSuffix("assistant/settings") { return Self.assistant(on: true) }
            return Data(#"{"code":0,"data":{"enabled":true,"subscriptionActive":true}}"#.utf8)
        }
        _ = try await service().configureAssistant(enabled: true)
        _ = try await service().configureAssistant(enabled: false)
        _ = try await service().configureCalendar(enabled: true)
        _ = try await service().configureCalendar(enabled: false)
        XCTAssertEqual(bodies[0]["enabled"] as? Bool, true)
        XCTAssertEqual(bodies[0]["consentVersion"] as? String, "2026-12-29")
        XCTAssertEqual(bodies[1]["enabled"] as? Bool, false)
        XCTAssertNil(bodies[1]["consentVersion"])
        for body in bodies.dropFirst(2) {
            XCTAssertEqual(body["consentVersion"] as? String, "2026-10-27")
            XCTAssertEqual(Set(body.keys), ["enabled", "consentVersion"])
        }
    }

    @MainActor func testReconfirmationFailureKeepsOldStateAndSuccessStopsThePrompt() async throws {
        let model = PersonalWorkspaceModel(service: service())
        PersonalTestProtocol.handler = { request in
            let path = request.url!.path
            if path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":true,"consentEnabled":true,"reconfirmRequired":true,"consentVersion":"2026-10-27","subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8) }
            if path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            throw URLError(.networkConnectionLost)
        }
        await model.load()
        XCTAssertEqual(model.status?.reconfirmRequired, true)
        await model.configure("assistant", enabled: true)
        XCTAssertEqual(model.status?.reconfirmRequired, true)
        XCTAssertNotNil(model.error)

        PersonalTestProtocol.handler = { request in
            let path = request.url!.path
            if path.hasSuffix("settings") {
                XCTAssertEqual(Self.requestBody(request)["consentVersion"] as? String, "2026-12-29")
                return Data(#"{"code":0,"data":{"enabled":true,"consentEnabled":true,"reconfirmRequired":false,"consentVersion":"2026-12-29","subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8)
            }
            if path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":true,"consentEnabled":true,"reconfirmRequired":false,"consentVersion":"2026-12-29","subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8) }
            if path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            throw URLError(.badURL)
        }
        await model.configure("assistant", enabled: true)
        XCTAssertEqual(model.status?.reconfirmRequired, false)
        XCTAssertNil(model.error)
    }

    @MainActor func testLatestOnlyReconfirmationDoesNotClearLocalRecovery() async throws {
        let model = PersonalWorkspaceModel(service: service())
        model.pending = PendingPersonalQuestion(conversationId: "conversation", message: "Keep pending")
        model.conversationID = "conversation"
        PersonalTestProtocol.handler = { request in
            if request.url!.path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":false,"consentEnabled":false,"reconfirmRequired":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8) }
            return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8)
        }
        await model.load()
        XCTAssertEqual(model.pending?.message, "Keep pending")
        XCTAssertEqual(model.conversationID, "conversation")
    }

    @MainActor func testNothingIsSentBeforeTheUserAgrees() async throws {
        nonisolated(unsafe) var writes: [String] = []
        PersonalTestProtocol.handler = { request in
            let path = request.url!.path
            if request.httpMethod != "GET" { writes.append("\(request.httpMethod ?? "") \(path)") }
            if path.hasSuffix("settings") { return Self.assistant(on: true) }
            if path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":false,"consentEnabled":false,"subscriptionActive":true,"backupEnabled":true,"summaryCount":0}}"#.utf8) }
            if path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            throw URLError(.badURL)
        }
        let model = PersonalWorkspaceModel(); model.service = service()
        await model.load()
        XCTAssertEqual(model.status?.enabled, false)
        model.draft = "Private question"
        await model.send()
        XCTAssertEqual(writes, [], "Loading the page or asking before the consent must not send anything")
        await model.configure("assistant", enabled: true)
        XCTAssertEqual(writes, ["PUT /api/mobile/assistant/settings"])
    }

    private static func assistant(on: Bool) -> Data {
        Data(#"{"code":0,"data":{"enabled":\#(on),"consentEnabled":\#(on),"subscriptionActive":true,"backupEnabled":true,"summaryCount":\#(on ? 5 : 0)}}"#.utf8)
    }

    @MainActor func testAssistantStaysOffAndSaysWhyWhenTurningItOnFails() async {
        let model = PersonalWorkspaceModel(service: service())
        PersonalTestProtocol.handler = { request in
            if request.url!.path.hasSuffix("status") { return Self.assistant(on: false) }
            throw URLError(.networkConnectionLost)
        }
        await model.load()
        XCTAssertNil(model.error)
        await model.configure("assistant", enabled: true)
        XCTAssertEqual(model.status?.enabled, false)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.loading)
    }

    /// The server answers a saved setting with the whole state, so a failed refresh cannot leave the old one on screen.
    @MainActor func testAssistantShowsWhatWasSavedWhenTheRefreshFails() async {
        for on in [true, false] {
            let model = PersonalWorkspaceModel(service: service())
            PersonalTestProtocol.handler = { request in
                if request.url!.path.hasSuffix("status") { return Self.assistant(on: !on) }
                throw URLError(.networkConnectionLost)
            }
            await model.load()
            XCTAssertEqual(model.status?.enabled, !on)
            PersonalTestProtocol.handler = { request in
                if request.httpMethod == "PUT" { return Self.assistant(on: on) }
                throw URLError(.networkConnectionLost)
            }
            await model.configure("assistant", enabled: on)
            XCTAssertEqual(model.status?.enabled, on)
            XCTAssertEqual(model.status?.summaryCount, on ? 5 : 0)
            XCTAssertNotNil(model.error)
        }
    }

    /// An answer given for one account is never saved for the account or the site that replaced it.
    @MainActor func testAnAnswerIsNotSentAfterTheAccountOrSiteChanged() async {
        for change in ["account", "site"] {
            nonisolated(unsafe) var account = "first"
            nonisolated(unsafe) var site = "https://synthetic.invalid"
            nonisolated(unsafe) var writes = 0
            PersonalTestProtocol.handler = { request in
                if request.httpMethod == "PUT" { writes += 1; return Self.assistant(on: true) }
                if request.url!.path.hasSuffix("status") { return Self.assistant(on: false) }
                throw URLError(.networkConnectionLost)
            }
            let model = PersonalWorkspaceModel(service: PersonalWorkspaceService(session: session, baseURL: { URL(string: site)! }, sessionID: { account }))
            await model.load()
            XCTAssertEqual(model.status?.enabled, false)
            if change == "account" { account = "second" } else { site = "https://other.invalid" }
            await model.configure("assistant", enabled: true)
            XCTAssertEqual(writes, 0, change)
            XCTAssertEqual(model.status?.enabled, false, change)
            XCTAssertNil(model.error, change)
        }
    }

    // MARK: Optimistic send (visual upgrade spec 3, C7)

    private static let enabledStatus = AssistantStatus(enabled: true, subscriptionActive: true, backupEnabled: true, summaryCount: 1, reason: nil, consentEnabled: true, notice: nil)
    private static func requestBody(_ request: URLRequest) -> [String: Any] {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 1024); while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; body.append(bytes, count: n) } }
        return (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }
    private static func requestID(_ request: URLRequest) -> String? { requestBody(request)["requestId"] as? String }
    private static func answer(_ id: String, _ text: String = "Answer") -> Data {
        Data(#"{"code":0,"data":{"status":"completed","conversationId":"conversation","requestId":"\#(id)","answer":"\#(text)","sources":[]}}"#.utf8)
    }

    @MainActor func testSendShowsTheQuestionAndClearsTheFieldBeforeTheAnswerArrives() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.status = Self.enabledStatus
        model.draft = "  What is due today?  "
        let gate = DispatchSemaphore(value: 0)
        PersonalTestProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/mobile/assistant/chat")
            gate.wait()
            return Self.answer(Self.requestID(request) ?? "")
        }
        let sending = Task { await model.send() }
        for _ in 0..<200 where !model.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.thinking)
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.messages.map(\.role), ["user"])
        XCTAssertEqual(model.messages.first?.content, "What is due today?")
        XCTAssertEqual(model.messages.first?.createdAt, model.pending?.requestId)
        gate.signal()
        await sending.value
        XCTAssertEqual(model.messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(model.messages.last?.content, "Answer")
        XCTAssertNil(model.pending); XCTAssertNil(model.failedRequestID); XCTAssertFalse(model.thinking)
        XCTAssertEqual(model.conversationID, "conversation")
    }

    @MainActor func testFailedSendKeepsTheBubbleAndRetrySendsTheSameRequestID() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.status = Self.enabledStatus
        model.draft = "Synthetic question"
        var ids: [String] = []
        PersonalTestProtocol.handler = { request in
            let id = Self.requestID(request) ?? ""
            ids.append(id)
            if ids.count == 1 { throw URLError(.networkConnectionLost) }
            return Self.answer(id)
        }
        await model.send()
        let pending = try XCTUnwrap(model.pending)
        XCTAssertEqual(model.failedRequestID, pending.requestId)
        XCTAssertEqual(model.messages.map(\.content), ["Synthetic question"])
        XCTAssertEqual(model.draft, "", "The text is not put back in the field")
        XCTAssertNil(model.error, "The failure shows under the bubble, not as a separate error line")
        XCTAssertFalse(model.thinking)
        await model.retry()
        XCTAssertEqual(ids.count, 2); XCTAssertEqual(ids[0], ids[1]); XCTAssertEqual(ids[0], pending.requestId)
        XCTAssertEqual(model.messages.map(\.role), ["user", "assistant"], "Retry does not add a second bubble")
        XCTAssertNil(model.failedRequestID); XCTAssertNil(model.pending)
    }

    @MainActor func testFailedSendKeepsTheServerReasonButNotANetworkError() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.status = Self.enabledStatus
        PersonalTestProtocol.handler = { _ in Data(#"{"code":1,"message":"Monthly assistant limit reached."}"#.utf8) }
        model.draft = "First"; await model.send()
        XCTAssertNotNil(model.failedRequestID)
        XCTAssertEqual(model.failedReason, "Monthly assistant limit reached.")
        PersonalTestProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await model.retry()
        XCTAssertNotNil(model.failedRequestID)
        XCTAssertNil(model.failedReason, "A network failure adds nothing under Not sent")
        PersonalTestProtocol.handler = { request in Self.answer(Self.requestID(request) ?? "") }
        await model.retry()
        XCTAssertNil(model.failedRequestID); XCTAssertNil(model.failedReason)
    }

    @MainActor func testFailureReasonKeepsOnlyMessagesTheUserCanActOn() {
        XCTAssertEqual(PersonalWorkspaceModel.failureReason(APIError(message: " Quota used up ")), "Quota used up")
        XCTAssertEqual(PersonalWorkspaceModel.failureReason(APIError(message: tr("error.rateLimited"))), tr("error.rateLimited"))
        for key in ["error.network", "error.unreachable", "error.badResponse", "error.generic"] {
            XCTAssertNil(PersonalWorkspaceModel.failureReason(APIError(message: tr(key))), key)
        }
        XCTAssertNil(PersonalWorkspaceModel.failureReason(APIError(message: "  ")))
        XCTAssertNil(PersonalWorkspaceModel.failureReason(URLError(.timedOut)))
        XCTAssertNil(PersonalWorkspaceModel.failureReason(CancellationError()))
        XCTAssertNil(PersonalWorkspaceModel.failureReason(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))))
    }

    @MainActor func testANewQuestionReplacesOneThatWasNotSent() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.status = Self.enabledStatus
        var ids: [String] = []
        PersonalTestProtocol.handler = { request in
            let id = Self.requestID(request) ?? ""
            ids.append(id)
            if ids.count == 1 { throw URLError(.networkConnectionLost) }
            return Self.answer(id)
        }
        model.draft = "First"; await model.send()
        model.draft = "Second"; await model.send()
        XCTAssertNotEqual(ids[0], ids[1])
        XCTAssertEqual(model.messages.map(\.content), ["Second", "Answer"])
    }

    @MainActor func testSuggestionSendsItsTextAndLeavesTheFieldAlone() async throws {
        let model = PersonalWorkspaceModel(); model.service = service(); model.status = Self.enabledStatus
        model.draft = "half typed"
        PersonalTestProtocol.handler = { request in Self.answer(Self.requestID(request) ?? "") }
        await model.send(tr("personal.suggest.today"))
        XCTAssertEqual(model.messages.first?.content, tr("personal.suggest.today"))
        XCTAssertEqual(model.draft, "half typed")
    }

    @MainActor func testRelaunchWithAPendingQuestionShowsItAsUnsentWhenRecoveryFails() async throws {
        let question = PendingPersonalQuestion(conversationId: "conversation", message: "Pending question", requestId: "original-id")
        let model = PersonalWorkspaceModel(); model.service = service(); model.pending = question; model.conversationID = "conversation"
        PersonalTestProtocol.handler = { request in
            let path = request.url!.path
            XCTAssertEqual(request.httpMethod, "GET", "Recovery never posts the question again")
            if path.hasSuffix("status") { return Data(#"{"code":0,"data":{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}}"#.utf8) }
            if path.hasSuffix("events") { return Data(#"{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"#.utf8) }
            if path.contains("requests/") { throw URLError(.networkConnectionLost) }
            return Data(#"{"code":0,"data":{"conversationId":"conversation","messages":[{"role":"user","content":"Earlier"},{"role":"assistant","content":"Earlier answer"}]}}"#.utf8)
        }
        await model.load()
        XCTAssertEqual(model.messages.map(\.content), ["Earlier", "Earlier answer", "Pending question"])
        XCTAssertEqual(model.failedRequestID, "original-id")
        XCTAssertEqual(model.pending, question)
        XCTAssertEqual(model.draft, "")
        var posted: [String] = []
        PersonalTestProtocol.handler = { request in
            posted.append(Self.requestID(request) ?? "")
            return Self.answer("original-id", "Recovered")
        }
        await model.retry()
        XCTAssertEqual(posted, ["original-id"])
        XCTAssertEqual(model.messages.last?.content, "Recovered")
        XCTAssertNil(model.pending)
    }
}
private final class PersonalTestProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> Data)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let data = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
