// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import XCTest
@testable import Workdeck

/// dev-board#2949: the user confirms where a client's file goes by the account's name, so there is no confirming without one.
@MainActor final class RetryAccountTests: XCTestCase {
    private let legacy = RetryPlan(account: UploadAccount(binding: "a", session: "s"), ready: [UUID()], needsConfirmation: [UUID()],
                                   projects: [(name: "Matter", count: 2)], skippedUnassigned: 0, skippedOtherAccount: 0)
    private var sent: [Bool] = []
    private var fetches = 0

    private func user(_ displayName: String, _ username: String = "") -> AccountUser {
        AccountUser(id: 7, username: username, displayName: displayName, avatarUrl: "", role: "USER")
    }

    /// A model after a cold start without network: signed in, with the empty placeholder account.
    private func offlineStart(_ plan: RetryPlan? = nil, answer: @escaping @MainActor () async throws -> AccountUser) async -> AppModel {
        let model = AppModel()
        model.currentSession = { "stored" }
        model.accountFetcher = { _, _ in throw URLError(.notConnectedToInternet) }
        await model.restoreSession()?.value
        model.accountFetcher = { [weak self] _, _ in self?.fetches += 1; return try await answer() }
        let plan = plan ?? legacy
        model.planRetry = { _ in plan }
        model.sendRetry = { [weak self] _, confirmed in await self?.record(confirmed) }
        return model
    }
    private func record(_ confirmed: Bool) { sent.append(confirmed) }

    func testTheNameIsFetchedBeforeAsking() async throws {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.retryUploads([UUID()])
        let prompt = try XCTUnwrap(model.retryPrompt)
        XCTAssertEqual(prompt.text, tr("queue.confirmOne.text", ["account": "林嘉禾", "project": "Matter"]))
        XCTAssertEqual(sent, [])
        await model.confirmRetry(prompt)
        XCTAssertEqual(sent, [true])
        XCTAssertNil(model.lastError)
    }

    func testRetryAllNamesTheFetchedAccountToo() async {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.retryUploads(nil)
        XCTAssertEqual(model.retryPrompt?.title, tr("queue.confirmAll.title", ["count": "2", "account": "林嘉禾"]))
    }

    func testWithoutANameThereIsNothingToConfirmAndTheUserIsTold() async {
        let offline = await offlineStart { throw URLError(.notConnectedToInternet) }
        let unnamed = await offlineStart { self.user(" ", " ") }
        for model in [offline, unnamed] {
            await model.retryUploads([UUID()])
            XCTAssertNil(model.retryPrompt)
            XCTAssertEqual(model.lastError, tr("queue.accountUnverified"))
        }
        XCTAssertEqual(sent, [])
    }

    func testAnEmptyDisplayNameFallsBackToTheUsername() async {
        let model = await offlineStart { self.user("") }
        model.account = user("  ", " 13800007301 ")
        await model.retryUploads([UUID()])
        XCTAssertEqual(model.retryPrompt?.account, "13800007301")
        XCTAssertEqual(fetches, 0, "a name that is already here is not asked for again")
    }

    func testConfirmingRefusesAPromptWithoutAName() async {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.confirmRetry(AppModel.RetryPrompt(plan: legacy, account: " ", generation: model.accountGeneration, title: "", text: ""))
        XCTAssertEqual(sent, [])
        XCTAssertEqual(model.lastError, tr("queue.accountUnverified"))
    }

    func testAnotherAccountVoidsTheOpenPrompt() async throws {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.retryUploads([UUID()])
        let old = try XCTUnwrap(model.retryPrompt)
        await model.didLogin(LoginResult(sessionId: "stored", isNewUser: nil, mustBindPhone: nil, user: user("另一人")))
        XCTAssertNil(model.retryPrompt)
        await model.confirmRetry(old)
        XCTAssertEqual(sent, [])
        XCTAssertEqual(model.lastError, tr("queue.retryAccountChanged"))
        await model.retryUploads([UUID()])
        XCTAssertEqual(model.retryPrompt?.account, "另一人")
    }

    func testAnAccountChangeWhileTheNameIsFetchedShowsNothing() async {
        let gate = AsyncGate(), asked = expectation(description: "asked")
        let model = await offlineStart { asked.fulfill(); await gate.wait(); return self.user("林嘉禾") }
        let asking = Task { await model.retryUploads([UUID()]) }
        await fulfillment(of: [asked], timeout: 3)
        await model.didLogin(LoginResult(sessionId: "stored", isNewUser: nil, mustBindPhone: nil, user: user("另一人")))
        await gate.open()
        await asking.value
        XCTAssertNil(model.retryPrompt)
        XCTAssertNil(model.lastError)
        XCTAssertEqual(sent, [])
    }

    /// Everything after the wait for the plan, or for the name, is void once the account, the page or the question changed.
    func testAPlanThatArrivesTooLateSaysAndSendsNothing() async {
        let own = RetryPlan(account: legacy.account, ready: [UUID()], needsConfirmation: [], projects: legacy.projects,
                            skippedUnassigned: 0, skippedOtherAccount: 1)
        let other = LoginResult(sessionId: "stored", isNewUser: nil, mustBindPhone: nil, user: user("另一人"))
        let changes: [(AppModel) async -> Void] = [{ await $0.didLogin(other) }, { await self.leave($0) }]
        for change in changes {
            for answer in [Result<RetryPlan, Error>.success(own), .failure(URLError(.timedOut))] {
                let gate = AsyncGate(), asked = expectation(description: "asked")
                let model = await offlineStart(own) { self.user("林嘉禾") }
                model.planRetry = { _ in asked.fulfill(); await gate.wait(); return try answer.get() }
                let asking = Task { await model.retryUploads([UUID()]) }
                await fulfillment(of: [asked], timeout: 3)
                await change(model)
                await gate.open()
                await asking.value
                XCTAssertNil(model.lastError)
                XCTAssertNil(model.retryPrompt)
                XCTAssertEqual(sent, [])
            }
        }
    }

    /// What closing the queue page does.
    private func leave(_ model: AppModel) async {
        let (window, host) = show(model)
        await settle(host)
        window.isHidden = true
        window.rootViewController = nil
        await settle(host)
    }

    func testLeavingTheQueueWhileTheNameIsFetchedAsksNothing() async {
        let gate = AsyncGate(), asked = expectation(description: "asked")
        let model = await offlineStart { asked.fulfill(); await gate.wait(); return self.user("林嘉禾") }
        let (window, host) = show(model)
        await settle(host)
        let asking = Task { await model.retryUploads([UUID()]) }
        await fulfillment(of: [asked], timeout: 3)
        window.rootViewController = nil
        window.isHidden = true
        await settle(host)
        await gate.open()
        await asking.value
        XCTAssertNil(model.retryPrompt)
        XCTAssertNil(model.lastError)
    }

    func testOnlyTheLastOfTwoTapsAsks() async {
        let gate = AsyncGate(), first = expectation(description: "first")
        let model = await offlineStart { self.user("林嘉禾") }
        let late = RetryPlan(account: legacy.account, ready: [], needsConfirmation: [UUID()], projects: [(name: "Late", count: 1)],
                             skippedUnassigned: 0, skippedOtherAccount: 0)
        let quick = legacy
        model.planRetry = { ids in
            guard ids?.count == 1 else { return quick }
            first.fulfill(); await gate.wait(); return late
        }
        let asking = Task { await model.retryUploads([UUID()]) }
        await fulfillment(of: [first], timeout: 3)
        await model.retryUploads(nil)
        let shown = model.retryPrompt?.id
        await gate.open()
        await asking.value
        XCTAssertNotNil(shown)
        XCTAssertEqual(model.retryPrompt?.id, shown, "the earlier tap must not replace the question on screen")
    }

    func testConfirmingClosesTheQuestion() async throws {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.retryUploads([UUID()])
        await model.confirmRetry(try XCTUnwrap(model.retryPrompt))
        XCTAssertNil(model.retryPrompt)
    }

    /// The queue page covers the pages that used to show this alert, and the workspace has none (M1).
    func testTheQueuePageShowsItsOwnRetryError() async throws {
        let model = await offlineStart { throw URLError(.notConnectedToInternet) }
        let (window, host) = show(model)
        defer { window.isHidden = true; window.rootViewController = nil }
        await settle(host)
        let before = picture(host)
        XCTAssertEqual(before, picture(host), "the page must be still, or the comparison means nothing")
        await model.retryUploads(nil)
        XCTAssertEqual(model.lastError, tr("queue.accountUnverified"))
        await settle(host)
        XCTAssertNotEqual(picture(host), before, "the failed retry changed nothing on the page")
        model.lastError = nil
        await settle(host)
        XCTAssertEqual(picture(host), before)
    }

    func testTheErrorIsGoneAfterLeavingTheQueue() async {
        let model = await offlineStart { throw URLError(.notConnectedToInternet) }
        let (window, host) = show(model)
        await settle(host)
        await model.retryUploads(nil)
        XCTAssertNotNil(model.lastError)
        window.rootViewController = nil
        window.isHidden = true
        await settle(host)
        XCTAssertNil(model.lastError, "it would pop up on the camera page")
    }

    private func show(_ model: AppModel) -> (UIWindow, UIViewController) {
        let host = UIHostingController(rootView: QueueView(onClose: {}).environment(model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (window, host)
    }
    private func settle(_ host: UIViewController) async {
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(700))
        host.view.layoutIfNeeded()
    }
    private func picture(_ host: UIViewController) -> Data? {
        UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }.pngData()
    }

    func testOwnCapturesGoOutWithoutAsking() async {
        let own = RetryPlan(account: legacy.account, ready: [UUID()], needsConfirmation: [], projects: legacy.projects,
                            skippedUnassigned: 0, skippedOtherAccount: 0)
        let model = await offlineStart(own) { self.user("林嘉禾") }
        await model.retryUploads([UUID()])
        XCTAssertEqual(sent, [false])
        XCTAssertEqual(fetches, 0)
        XCTAssertNil(model.retryPrompt)
    }

    /// A cold start without network leaves the account empty; the heartbeat fetches it once the network is back.
    func testTheHeartbeatFetchesAMissingAccountOnce() async {
        let model = await offlineStart { self.user("林嘉禾") }
        await model.refreshMissingAccount()
        XCTAssertEqual(model.account?.displayName, "林嘉禾")
        await model.refreshMissingAccount()
        XCTAssertEqual(fetches, 1, "a known account is not asked for every minute")
    }

    /// The detail page and the row said "uploading" about a capture that was not being sent.
    func testAHeldCaptureIsNotTitledUploading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await EvidenceStore(root: root).save(
            data: Data([1]), kind: .photo, capturedAt: Date(), location: nil,
            device: DeviceFacts(model: "test", osVersion: "test", appVersion: "test"),
            project: RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "Matter"), stamp: CaptureStamp(accountScope: nil, captureSession: nil))
        for hold in [UploadHold.confirmAccount, .verifyingAccount, .otherAccount] {
            XCTAssertEqual(queueDetailLines(item, hold: hold), [tr("where.waiting")])
            XCTAssertEqual(queueTitle(item, hold: hold), tr("where.waiting"))
        }
        XCTAssertEqual(queueDetailLines(item), [TransferState.waiting.detail, TransferState.waiting.whereItIs])
        XCTAssertEqual(queueTitle(item, hold: nil), item.queueCaption)
        for hold in [UploadHold.confirmAccount, .verifyingAccount, .otherAccount] {
            let sections = QueueSections.of([item], hold: { _ in hold })
            XCTAssertEqual([sections.held.count, sections.active.count], [1, 0])
            let tally = TransferTally.of([item], hold: { _ in hold })
            XCTAssertEqual([tally.held, tally.uploading, tally.total], [1, 0, 1])
            XCTAssertEqual(viewerStatus(item, hold: hold), tr("where.waiting"))
        }
        let free = QueueSections.of([item], hold: { _ in nil })
        XCTAssertEqual([free.held.count, free.active.count], [0, 1])
        XCTAssertEqual(TransferTally.of([item], hold: { _ in nil }).uploading, 1)
        var failed = item
        failed.state = .failed
        XCTAssertEqual(queueDetailLines(failed, hold: .confirmAccount).first, TransferState.failed.detail)
    }
}
