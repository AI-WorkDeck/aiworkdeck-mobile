// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2949: every capture records its account; only the capture with a problem is held.
final class AccountScopeUploadTests: XCTestCase {
    private let desktop = RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "包晴天")
    private let other = RelayProject(deviceId: "mac", deviceName: "Mac", key: "8", name: "第二项目")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private let a = UploadAccount(binding: "account-a", session: "session-a")
    private let a2 = UploadAccount(binding: "account-a", session: "session-a2")
    private let b = UploadAccount(binding: "account-b", session: "session-b")
    private let unknown = CaptureStamp(accountScope: nil, captureSession: nil)

    private func store() -> (EvidenceStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (EvidenceStore(root: root), root)
    }

    private func stamp(_ account: UploadAccount) -> CaptureStamp {
        CaptureStamp(accountScope: account.binding, captureSession: account.session)
    }

    private func save(_ store: EvidenceStore, _ stamp: CaptureStamp, project: RelayProject? = nil,
                      at date: Date = Date()) async throws -> CaptureItem {
        try await store.save(data: Data([1, 2, 3]), kind: .photo, capturedAt: date, location: nil, device: device,
                             project: project ?? desktop, stamp: stamp)
    }

    private func row(_ store: EvidenceStore, _ id: UUID) async throws -> CaptureItem {
        let rows = try await store.loadAllAccounts()
        return try XCTUnwrap(rows.first { $0.id == id })
    }

    // a. A capture of the signed-in account goes out.
    func testOwnAccountCaptureIsSent() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await save(store, stamp(a))
        let v1 = try await row(store, item.id).accountScope
        XCTAssertEqual(v1, "account-a")
        let claimed = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertEqual(claimed?.id, item.id)
    }

    // b. Another account's capture is neither sent nor deleted, says why, and goes out once that account is back.
    func testOtherAccountCaptureWaitsForItsAccount() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await save(store, stamp(a))
        let none = try await store.claimNextUpload(currentWatchBinding: nil, account: b)
        XCTAssertNil(none)
        let kept = try await row(store, item.id)
        XCTAssertEqual(kept.state, .waiting)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.localURL.path))
        XCTAssertEqual(UploadHold.of(kept, now: stamp(b)), .otherAccount)
        XCTAssertEqual(UploadHold.otherAccount.messageKey, "queue.otherAccount")

        let plan = try await store.retryPlan([item.id], account: b)
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.skippedOtherAccount, 1)
        let v2 = try await store.retry(plan, confirmed: true)
        XCTAssertEqual(v2, 0)
        let v3 = try await row(store, item.id).accountScope
        XCTAssertEqual(v3, "account-a", "a capture never changes hands")

        // Signing back in to A, with a new session.
        let back = try await store.claimNextUpload(currentWatchBinding: nil, account: a2)
        XCTAssertEqual(back?.id, item.id)
    }

    // c. A capture saved before accounts were recorded is not sent until the user confirms account and project.
    func testLegacyCaptureNeedsConfirmation() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await save(store, unknown)
        try await store.updateState(item.id, to: .failed, error: "Upload paused. Retry manually.", cloudResumeRequired: true)
        let none = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertNil(none)
        let failedRow = try await row(store, item.id)
        XCTAssertEqual(UploadHold.of(failedRow, now: stamp(a)), .confirmAccount)

        let plan = try await store.retryPlan([item.id], account: a)
        XCTAssertEqual(plan.needsConfirmation, [item.id])
        XCTAssertTrue(plan.ready.isEmpty)
        XCTAssertEqual(plan.projects.first?.name, "包晴天")
        XCTAssertEqual(plan.projects.first?.count, 1)

        // Cancelled: nothing changes.
        let v4 = try await store.retry(plan, confirmed: false)
        XCTAssertEqual(v4, 0)
        let untouched = try await row(store, item.id)
        XCTAssertNil(untouched.accountScope)
        XCTAssertEqual(untouched.state, .failed)
        XCTAssertTrue(untouched.cloudResumeRequired)

        // Confirmed: the capture now belongs to A, its pause is cleared, and it goes out.
        let v5 = try await store.retry(plan, confirmed: true)
        XCTAssertEqual(v5, 1)
        let confirmed = try await row(store, item.id)
        XCTAssertEqual(confirmed.accountScope, "account-a")
        XCTAssertEqual(confirmed.state, .waiting)
        XCTAssertFalse(confirmed.cloudResumeRequired)
        XCTAssertNil(confirmed.lastError)
        let claimed = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertEqual(claimed?.id, item.id)
    }

    // d. Only the capture with a problem is held: a new capture is not blocked by an old one.
    func testNewCaptureIsNotBlockedByHeldOldOnes() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = try await save(store, unknown, at: Date(timeIntervalSince1970: 100))
        let foreign = try await save(store, stamp(b), at: Date(timeIntervalSince1970: 200))
        let fresh = try await save(store, stamp(a))
        let claimed = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertEqual(claimed?.id, fresh.id)
        let next = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertNil(next)
        let v6 = try await row(store, legacy.id).state
        XCTAssertEqual(v6, .waiting)
        let v7 = try await row(store, foreign.id).state
        XCTAssertEqual(v7, .waiting)
    }

    // e. A single retry clears the cloud pause of its capture (it used to be paused again right away).
    func testSingleRetryClearsCloudPause() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await save(store, stamp(a))
        let paused = try await save(store, stamp(a))
        for id in [item.id, paused.id] {
            try await store.updateState(id, to: .failed, error: "Upload paused. Retry manually.", cloudResumeRequired: true)
        }
        let none = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertNil(none, "paused captures are not sent by themselves")

        let plan = try await store.retryPlan([item.id], account: a)
        XCTAssertEqual(plan.ready, [item.id])
        XCTAssertTrue(plan.needsConfirmation.isEmpty, "the user's own capture needs no confirmation")
        let v8 = try await store.retry(plan, confirmed: false)
        XCTAssertEqual(v8, 1)
        let claimed = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertEqual(claimed?.id, item.id)
        let v9 = try await row(store, paused.id).cloudResumeRequired
        XCTAssertTrue(v9, "only the retried capture is released")
    }

    // Retry all: one confirmation, counted per project; unassigned and other-account captures are skipped and counted.
    func testRetryAllIsOnePlanPerProject() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let own = try await save(store, stamp(a))
        let legacy1 = try await save(store, unknown)
        let legacy2 = try await save(store, unknown, project: other)
        let foreign = try await save(store, stamp(b))
        let loose = try await store.save(data: Data([9]), kind: .photo, capturedAt: Date(), location: nil, device: device,
                                         project: nil, stamp: unknown)
        for id in [own.id, legacy1.id, legacy2.id, foreign.id, loose.id] {
            try await store.updateState(id, to: .failed, error: "Upload paused. Retry manually.", cloudResumeRequired: true)
        }
        let plan = try await store.retryPlan(nil, account: a)
        XCTAssertEqual(Set(plan.ready), [own.id])
        XCTAssertEqual(Set(plan.needsConfirmation), [legacy1.id, legacy2.id])
        XCTAssertEqual(plan.skippedUnassigned, 1)
        XCTAssertEqual(plan.skippedOtherAccount, 1)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: plan.projects.map { ($0.name, $0.count) }), ["包晴天": 2, "第二项目": 1])

        let v10 = try await store.retry(plan, confirmed: true)
        XCTAssertEqual(v10, 3)
        var sent = Set<UUID>()
        while let item = try await store.claimNextUpload(currentWatchBinding: nil, account: a) { sent.insert(item.id) }
        XCTAssertEqual(sent, [own.id, legacy1.id, legacy2.id])
        let v11 = try await row(store, foreign.id).state
        XCTAssertEqual(v11, .failed)
        let v12 = try await row(store, loose.id).state
        XCTAssertEqual(v12, .failed)
    }

    // A legacy capture that is merely waiting (never failed) also appears in the retry-all confirmation.
    func testWaitingLegacyCaptureIsOfferedForConfirmation() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = try await save(store, unknown)
        let own = try await save(store, stamp(a))
        let plan = try await store.retryPlan(nil, account: a)
        XCTAssertEqual(plan.needsConfirmation, [legacy.id])
        XCTAssertFalse(plan.ready.contains(own.id), "a waiting capture of this account is sent anyway")
    }

    // Captured in this session before /auth/me verified it: claimed for the account once verified, without asking.
    func testSameSessionCaptureIsClaimedOnVerification() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await save(store, CaptureStamp(accountScope: nil, captureSession: "session-a"))
        let saved = try await row(store, item.id)
        XCTAssertNil(saved.accountScope)
        XCTAssertEqual(saved.captureSession, "session-a")
        XCTAssertEqual(UploadHold.of(saved, now: CaptureStamp(accountScope: nil, captureSession: "session-a")), .verifyingAccount)

        let none = try await store.claimNextUpload(currentWatchBinding: nil, account: b)
        XCTAssertNil(none, "another session does not claim it")
        let claimed = try await store.claimNextUpload(currentWatchBinding: nil, account: a)
        XCTAssertEqual(claimed?.id, item.id)
        let owned = try await row(store, item.id)
        XCTAssertEqual(owned.accountScope, "account-a")
        XCTAssertNil(owned.captureSession)
    }

    // Moving or copying a capture keeps its account.
    func testMoveAndCopyKeepAccount() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await store.save(data: Data([7]), kind: .photo, capturedAt: Date(), location: nil, device: device,
                                        project: nil, stamp: stamp(a))
        try await store.moveToProject(item.id, desktop, currentWatchBinding: nil)
        let v13 = try await row(store, item.id).accountScope
        XCTAssertEqual(v13, "account-a")
    }

    func testSendableMatchesTheQueueGate() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let own = try await save(store, stamp(a))
        let foreign = try await save(store, stamp(b))
        let legacy = try await save(store, unknown)
        let session = try await save(store, CaptureStamp(accountScope: nil, captureSession: "session-a"))
        XCTAssertTrue(UploadQueue.sendable(own, for: a))
        XCTAssertFalse(UploadQueue.sendable(foreign, for: a))
        XCTAssertFalse(UploadQueue.sendable(legacy, for: a))
        XCTAssertTrue(UploadQueue.sendable(session, for: a))
    }
}

/// dev-board#2949 round 2: recordings, watch recordings, scratch cleanup and an unverified account.
final class AccountScopeRoundTwoTests: XCTestCase {
    private let desktop = RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "包晴天")
    private let scratch = RelayProject(deviceId: "cloud", deviceName: nil, key: "41", name: "临时项目",
                                       projectUid: "scratch-uid", isDefault: true, projectType: "SCRATCH")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private let a = UploadAccount(binding: "account-a", session: "session-a")
    private let b = UploadAccount(binding: "account-b", session: "session-b")
    private let unknown = CaptureStamp(accountScope: nil, captureSession: nil)

    private func store() -> (EvidenceStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (EvidenceStore(root: root), root)
    }

    private func row(_ store: EvidenceStore, _ id: UUID) async throws -> CaptureItem {
        let rows = try await store.loadAllAccounts()
        return try XCTUnwrap(rows.first { $0.id == id })
    }

    /// Signs in a synthetic session for `body`, then puts back what was there: the session and the remembered
    /// user are global, and the phone's current account is what the old code wrongly stamped.
    private func signedIn(_ session: String, user: Int, _ body: () async throws -> Void) async throws {
        let oldSession = SessionStore.current
        let oldScope = UserDefaults.standard.dictionary(forKey: "watchAccountScope")
        defer {
            if let oldSession { try? SessionStore.save(oldSession) } else { SessionStore.clear() }
            if let oldScope { UserDefaults.standard.set(oldScope, forKey: "watchAccountScope") }
            else { UserDefaults.standard.removeObject(forKey: "watchAccountScope") }
        }
        try SessionStore.save(session)
        WatchAccountScope.rememberVerifiedUser(user, session: session, baseURL: Backend.baseURL)
        try await body()
    }

    // F1. A recording keeps the account it was started under; a draft from before the stamp existed stays unknown.
    func testRecordingKeepsTheAccountItWasStartedUnder() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        try await signedIn("synthetic-recording-b", user: 902) {
            let now = CaptureStamp.current
            XCTAssertNotNil(now.accountScope, "B is the signed-in account when the drafts are saved")
            let started = RecordingDraft(id: UUID(), startedAt: Date(), project: desktop, latitude: nil, longitude: nil,
                                         accuracy: nil, device: device, accountScope: "account-a", captureSession: "session-a")
            let old = RecordingDraft(id: UUID(), startedAt: Date(), project: desktop, latitude: nil, longitude: nil,
                                     accuracy: nil, device: device)
            let legacy = try JSONDecoder.iso.decode(RecordingDraft.self, from: JSONEncoder.iso.encode(old))
            try FileManager.default.createDirectory(at: RecordingDraft.directory, withIntermediateDirectories: true)
            for draft in [started, legacy] { try Data([1, 2, 3]).write(to: draft.audioURL) }
            defer { started.remove(); legacy.remove() }

            let recorded = try await store.saveRecording(started)
            XCTAssertEqual(recorded.accountScope, "account-a", "stamped when recording started, not when saved")
            let recovered = try await store.saveRecording(legacy)
            XCTAssertNil(recovered.accountScope, "a draft without a stamp is unknown, not the restoring account")
            XCTAssertNil(recovered.captureSession)
            XCTAssertEqual(UploadHold.of(recovered, now: now), .confirmAccount)
        }
    }

    // F2. An old watch recording of A, retried while B is signed in: not ready for B, never claimed by B, and it
    // still goes out once A is back.
    func testForeignWatchRecordingIsNeverClaimedByTheRetryingAccount() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let item = try await store.save(data: Data([4]), kind: .audio, capturedAt: Date(), location: nil, device: device,
                                        project: desktop, watchAccountBinding: "watch-a", stamp: unknown)
        try await store.updateState(item.id, to: .failed, error: "network")

        let planB = try await store.retryPlan(nil, account: b, currentWatchBinding: "watch-b")
        XCTAssertTrue(planB.ready.isEmpty)
        XCTAssertTrue(planB.needsConfirmation.isEmpty)
        XCTAssertEqual(planB.skippedOtherAccount, 1)
        let forced = RetryPlan(account: b, ready: [item.id], needsConfirmation: [item.id], projects: [],
                               skippedUnassigned: 0, skippedOtherAccount: 0)
        let sentB = try await store.retry(forced, confirmed: true, currentWatchBinding: "watch-b")
        XCTAssertEqual(sentB, 0)
        try await store.claimAccount([item.id], accountScope: b.binding)
        let afterB = try await row(store, item.id)
        XCTAssertNil(afterB.accountScope, "B never becomes the owner of A's watch recording")
        XCTAssertEqual(afterB.state, .failed)
        let noneB = try await store.claimNextUpload(currentWatchBinding: "watch-b", account: b)
        XCTAssertNil(noneB)

        let planA = try await store.retryPlan(nil, account: a, currentWatchBinding: "watch-a")
        XCTAssertEqual(planA.ready, [item.id])
        let sentA = try await store.retry(planA, confirmed: false, currentWatchBinding: "watch-a")
        XCTAssertEqual(sentA, 1)
        let claimed = try await store.claimNextUpload(currentWatchBinding: "watch-a", account: a)
        XCTAssertEqual(claimed?.id, item.id)
        XCTAssertNil(claimed?.accountScope)
        let sent = try XCTUnwrap(claimed)
        XCTAssertTrue(UploadQueue.sendable(sent, for: a, watchBinding: "watch-a"))
        XCTAssertFalse(UploadQueue.sendable(sent, for: b, watchBinding: "watch-b"))
    }

    // F2. A's watch recording arriving while B is signed in gets no account of B's.
    func testWatchRecordingArrivingUnderAnotherAccountTakesNoPhoneAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await signedIn("synthetic-watch-b", user: 903) {
            XCTAssertNotNil(CaptureStamp.current.accountScope)
            let value = WatchRecording(id: UUID(), startedAt: Date(timeIntervalSince1970: 1_000_000),
                destination: WatchDestination(binding: "watch-a", deviceId: "desktop-a", deviceName: "Mac A",
                    key: "project-a", name: "Original project", projectUid: "cloud-a"),
                deviceModel: "Apple Watch", osVersion: "watchOS", appVersion: "test", complete: true)
            let inbox = WatchRecordingStore(root: root.appendingPathComponent("inbox"))
            try inbox.save(value)
            try Data([1, 2, 3]).write(to: inbox.audioURL(value.id))
            let store = EvidenceStore(root: root.appendingPathComponent("evidence"))
            let item = try await store.saveWatchRecording(value, audioURL: inbox.audioURL(value.id), currentBinding: "watch-b")
            XCTAssertEqual(item.watchAccountBinding, "watch-a")
            XCTAssertNil(item.accountScope)
            XCTAssertNil(item.captureSession)
        }
    }

    // F3. Without cloud storage for B, only B's scratch captures go back to the phone; A's keep their destination.
    func testScratchCleanupLeavesAnotherAccountsCaptures() async throws {
        let (store, root) = store()
        defer { try? FileManager.default.removeItem(at: root) }
        let theirs = try await store.save(data: Data([5]), kind: .photo, capturedAt: Date(), location: nil, device: device,
                                          project: scratch, stamp: CaptureStamp(accountScope: a.binding, captureSession: a.session))
        let mine = try await store.save(data: Data([6]), kind: .photo, capturedAt: Date(), location: nil, device: device,
                                        project: scratch, stamp: CaptureStamp(accountScope: b.binding, captureSession: b.session))
        let none = try await store.claimNextUpload(currentWatchBinding: nil, scratchWritable: .no, account: b)
        XCTAssertNil(none)
        let kept = try await row(store, theirs.id)
        XCTAssertEqual(kept.project?.isScratch, true, "A's scratch capture keeps its destination")
        let returned = try await row(store, mine.id)
        XCTAssertNil(returned.project)
    }

    // F4. While the signed-in account is not verified yet, a capture says so instead of looking like it uploads.
    func testUnverifiedAccountIsItsOwnHold() {
        let fresh = CaptureItem(id: UUID(), kind: .photo, state: .waiting,
            manifest: CaptureManifest(clientMediaId: UUID(), sha256: "x", capturedAt: Date(), serverReceivedAt: nil,
                latitude: nil, longitude: nil, horizontalAccuracy: nil, deviceModel: "t", osVersion: "t", appVersion: "t",
                fromCamera: true, tsaToken: nil),
            localURL: URL(fileURLWithPath: "/dev/null"), progress: 0, lastError: nil, savedToAlbum: false, project: desktop,
            watchAccountBinding: nil, accountScope: nil, captureSession: "session-a")
        let unverified = CaptureStamp(accountScope: nil, captureSession: "session-a")
        XCTAssertEqual(UploadHold.of(fresh, now: unverified), .verifyingAccount)
        XCTAssertEqual(UploadHold.verifyingAccount.messageKey, "queue.accountVerifying")
        var stamped = fresh; stamped.accountScope = "account-a"; stamped.captureSession = nil
        XCTAssertEqual(UploadHold.of(stamped, now: unverified), .verifyingAccount)
        XCTAssertNil(UploadHold.of(fresh, now: CaptureStamp(accountScope: "account-a", captureSession: "session-a")))
    }
}

/// dev-board#2949: the cloud generation fence keeps pausing a real change, and no longer pauses the rest.
final class AccountScopeEpochTests: XCTestCase {
    private func harness() -> (URLSession, UserDefaults, String, EvidenceStore, URL) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScopeEpochProtocol.self]
        let suite = "scope-epoch-" + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (URLSession(configuration: config), UserDefaults(suiteName: suite)!, suite, EvidenceStore(root: root), root)
    }

    private func write(_ token: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://addin.aiworkdeck.com/api/mobile/media")!)
        request.httpMethod = "POST"; request.setValue(token, forHTTPHeaderField: "X-Session-Id")
        return request
    }

    // The reported case: no generation recorded yet, a capture from before this launch in the queue.
    func testNoRecordedGenerationWithOldCapturesRecordsItAndGoesOn() async throws {
        let (session, defaults, suite, store, root) = harness()
        defer { session.invalidateAndCancel(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let item = try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(timeIntervalSince1970: 100), location: nil,
            device: DeviceFacts(model: "fixture", osVersion: "fixture", appVersion: "fixture"),
            project: RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "包晴天"),
            stamp: CaptureStamp(accountScope: nil, captureSession: nil))
        ScopeEpochProtocol.epoch = 3
        let gate = CloudEpoch(defaults: defaults, store: store)
        let authorized = try await gate.authorize(write("synthetic-a"), session: session)
        XCTAssertEqual(authorized.value(forHTTPHeaderField: "X-Cloud-Epoch"), "3")
        XCTAssertEqual(defaults.string(forKey: "cloudEpoch.v1.https://addin.aiworkdeck.com:41"), "3")
        let v14 = try await store.loadAllAccounts().first { $0.id == item.id }
        let row = try XCTUnwrap(v14)
        XCTAssertFalse(row.cloudResumeRequired)
        XCTAssertEqual(row.state, .waiting)
    }

    // A changed generation still pauses the queue, whatever the account of the captures.
    func testChangedGenerationStillPauses() async throws {
        let (session, defaults, suite, store, root) = harness()
        defer { session.invalidateAndCancel(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        ScopeEpochProtocol.epoch = 3
        _ = try await CloudEpoch(defaults: defaults, store: store).authorize(write("synthetic-a"), session: session)
        let item = try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(), location: nil,
            device: DeviceFacts(model: "fixture", osVersion: "fixture", appVersion: "fixture"),
            project: RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "包晴天"),
            stamp: CaptureStamp(accountScope: "account-a", captureSession: "session-a"))
        ScopeEpochProtocol.epoch = 7
        do { _ = try await CloudEpoch(defaults: defaults, store: store).authorize(write("synthetic-a"), session: session); XCTFail("changed generation") } catch {}
        let v15 = try await store.loadAllAccounts().first { $0.id == item.id }
        let row = try XCTUnwrap(v15)
        XCTAssertTrue(row.cloudResumeRequired)
        XCTAssertEqual(row.state, .failed)
    }

    // Signing in again (same or other account) no longer pauses everything; prepared uploads still stop.
    func testSignInDoesNotPauseTheQueue() async throws {
        let (session, defaults, suite, store, root) = harness()
        defer { session.invalidateAndCancel(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let item = try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(), location: nil,
            device: DeviceFacts(model: "fixture", osVersion: "fixture", appVersion: "fixture"),
            project: RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "包晴天"),
            stamp: CaptureStamp(accountScope: "account-a", captureSession: "session-a"))
        let gate = CloudEpoch(defaults: defaults, store: store)
        let before = await gate.revision()
        try await gate.accountChanged()
        let v16 = try await store.loadAllAccounts().first { $0.id == item.id }
        let row = try XCTUnwrap(v16)
        XCTAssertFalse(row.cloudResumeRequired)
        XCTAssertEqual(row.state, .waiting)
        ScopeEpochProtocol.epoch = 3
        do { _ = try await gate.authorize(write("synthetic-a"), session: session, expectedGeneration: before); XCTFail("prepared upload") } catch {}
    }
}

private final class ScopeEpochProtocol: URLProtocol {
    nonisolated(unsafe) static var epoch = 3
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = request.url!.path.hasSuffix("/auth/me") ? #"{"code":0,"data":{"id":41,"username":"test","displayName":"test","avatarUrl":"","role":"USER"}}"# : "{\"cloudAccess\":{\"epoch\":\(Self.epoch)}}"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
