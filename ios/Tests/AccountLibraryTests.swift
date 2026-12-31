// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import XCTest
@testable import Workdeck

/// dev-board#3091: after another account signs in on this phone, none of the first account's captures or project names
/// are in what the screens read, only how many are kept; signing back in brings them all back, ready to upload.
@MainActor final class AccountLibraryTests: XCTestCase {
    private let matter = RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "合成项目甲")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private let base = Backend.baseURL
    private var root: URL!
    private var store: EvidenceStore!
    private var model: AppModel!
    private var session: String?
    private var savedDefaults: [String: Any] = [:]
    private var me = 0

    override func setUp() async throws {
        savedDefaults = UserDefaults.standard.dictionaryRepresentation().filter { Self.touched($0.key) }
        UserDefaults.standard.removeObject(forKey: "watchAccountScope")
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = EvidenceStore(root: root)
        model = AppModel()
        model.evidence = store
        model.currentSession = { [weak self] in self?.session }
        model.accountFetcher = { _, _ in throw URLError(.notConnectedToInternet) }
    }

    override func tearDown() async throws {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where Self.touched(key) { UserDefaults.standard.removeObject(forKey: key) }
        for (key, value) in savedDefaults { UserDefaults.standard.set(value, forKey: key) }
        try? FileManager.default.removeItem(at: root)
    }

    private static func touched(_ key: String) -> Bool { key == "watchAccountScope" || key == "saveToPhotoAlbum" || key.hasPrefix("viewedOldCaptures.") }
    private func user(_ id: Int) -> AccountUser { AccountUser(id: id, username: "user\(id)", displayName: "合成律师\(id)", avatarUrl: "", role: "USER") }

    /// Signs in with the network: the account is verified.
    private func signIn(_ id: Int, session name: String? = nil) async {
        me = id
        session = name ?? "session-\(id)-\(UUID().uuidString)"
        WatchAccountScope.rememberVerifiedUser(id, session: session!, baseURL: base)
        await model.didLogin(LoginResult(sessionId: session!, isNewUser: nil, mustBindPhone: nil, user: user(id)))
    }
    private var stamp: CaptureStamp { CaptureStamp.of(session: session, baseURL: base) }
    private var account: UploadAccount { UploadAccount(binding: stamp.accountScope!, session: stamp.captureSession ?? WatchAccountScope.sessionFingerprint(session: session!, baseURL: base)) }
    private let old = CaptureStamp(accountScope: nil, captureSession: nil)

    @discardableResult private func save(_ stamp: CaptureStamp? = nil, kind: MediaKind = .photo, byte: UInt8 = 1) async throws -> CaptureItem {
        try await store.save(data: Data([byte, 2, 3]), kind: kind, capturedAt: Date(), location: nil, device: device, project: matter, stamp: stamp ?? self.stamp)
    }
    private func disk() async throws -> [UUID: Data] {
        Dictionary(uniqueKeysWithValues: try await store.loadAllAccounts().map { ($0.id, try Data(contentsOf: $0.localURL)) })
    }
    private var shown: Set<UUID> { Set(model.items.map(\.id)) }

    /// An empty library on a small phone: the line about the captures not shown is on the screen without scrolling.
    func testTheHiddenLineIsOnTheFirstScreenOfASmallPhone() async throws {
        await signIn(1)
        try await save()
        await signIn(2)
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        let size = CGSize(width: 320, height: 568)
        let host = UIHostingController(rootView: LibraryView(onClose: {}).environment(model).frame(width: size.width, height: size.height))
        // Without a scene the window is never laid out while we wait, and a half-done first layout gets measured.
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        var height: CGFloat = 0, steady = 0
        for _ in 0..<100 where steady < 5 {
            try await Task.sleep(for: .milliseconds(50))
            let now = verticalScroll(in: host.view)?.contentSize.height ?? 0
            steady = now > 100 && now == height ? steady + 1 : 0
            height = now
        }
        XCTAssertEqual(steady, 5, "The page never came to rest")
        let list = try XCTUnwrap(verticalScroll(in: host.view))
        let room = min(list.bounds.height, size.height) - list.adjustedContentInset.top - list.adjustedContentInset.bottom
        XCTAssertGreaterThan(list.contentSize.height, 100, "The empty text and the line must be laid out")
        XCTAssertLessThanOrEqual(list.contentSize.height, room, "The line is below the first screen")
    }
    private func verticalScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.bounds.height > 200 { return scroll }
        return view.subviews.lazy.compactMap { self.verticalScroll(in: $0) }.first
    }

    func testAnotherAccountSeesOnlyANumberAndTheFirstGetsEverythingBack() async throws {
        await signIn(1)
        let photo = try await save(), audio = try await save(kind: .audio, byte: 9)
        await model.refresh()
        XCTAssertEqual(shown, [photo.id, audio.id])
        XCTAssertTrue(model.hiddenCaptures.isEmpty)
        let before = try await disk()

        await signIn(2)
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 2)
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [])
        XCTAssertFalse(LibraryGrouping.items(model.items, in: matter.id, project: matter).contains { _ in true })
        XCTAssertEqual(model.otherPendingCount, 0)
        let mine = try await save(byte: 5)
        await model.refresh()
        XCTAssertEqual(shown, [mine.id])
        // Not even by number can the second account delete what it does not see.
        await model.delete(ids: [photo.id, audio.id])

        await signIn(1)
        XCTAssertEqual(shown, [photo.id, audio.id])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        var after = try await disk()
        after[mine.id] = nil
        XCTAssertEqual(after, before, "the originals are untouched")
        let next = try await store.claimNextUpload(currentWatchBinding: nil, account: account)
        XCTAssertNotNil(next.map { before[$0.id] }, "the first account can still send them")
    }

    /// Saving a copy before the account is deleted: what failed is counted and only that is tried again.
    func testACopyBeforeDeletingLeavesTheOriginalsAndCountsWhatFailed() async throws {
        await signIn(2)
        let theirs = try await save(byte: 7)
        await signIn(1)
        let a = try await save(byte: 1), b = try await save(byte: 2), audio = try await save(kind: .audio, byte: 9)
        await model.refresh()
        let before = try await disk()
        var asked: [URL] = []
        model.albumSave = { url, _ in
            asked.append(url)
            if url == b.localURL { throw AlbumSaver.SaveError.denied }
        }
        let failure = await model.copyPhotosToAlbum()
        XCTAssertEqual(failure, tr("album.denied"))
        XCTAssertEqual(Set(asked), [a.localURL, b.localURL], "neither the recording nor another account's photo")
        XCTAssertEqual(Set(model.uncopied.map(\.id)), [b.id, audio.id])

        asked = []
        model.albumSave = { url, _ in asked.append(url) }
        let second = await model.copyPhotosToAlbum()
        XCTAssertNil(second)
        XCTAssertEqual(asked, [b.localURL], "only what is missing")

        let export = try XCTUnwrap(RecordingExport(model.uncopied))
        XCTAssertEqual(export.files.map(\.capture), [audio.id])
        XCTAssertNotEqual(export.files[0].url, audio.localURL, "Files gets a copy")
        XCTAssertEqual(try Data(contentsOf: export.files[0].url), Data([9, 2, 3]))
        XCTAssertEqual(export.captures(savedAt: []), [], "cancelled is not saved")
        await model.markCopied(export.captures(savedAt: []))
        XCTAssertEqual(model.uncopied.map(\.id), [audio.id])
        await model.markCopied(export.captures(savedAt: [URL(fileURLWithPath: "/elsewhere/renamed.m4a")]))
        XCTAssertEqual(model.uncopied.map(\.id), [])
        XCTAssertNil(RecordingExport(model.uncopied))
        try FileManager.default.removeItem(at: export.folder)

        XCTAssertNotNil(model.account, "saving never deletes the account or signs out")
        let after = try await disk()
        XCTAssertEqual(after, before)
        let other = try await store.loadAllAccounts().first { $0.id == theirs.id }
        XCTAssertEqual(other?.savedToAlbum, false)
    }

    func testCopyingStopsWhenTheAccountChanges() async throws {
        await signIn(1)
        try await save(byte: 1); try await save(byte: 2)
        await model.refresh()
        var asked = 0
        model.albumSave = { [weak self] _, _ in
            asked += 1
            await self?.signIn(2)
        }
        _ = await model.copyPhotosToAlbum()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.uncopied.count, 0)
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 2)
    }

    func testADeletedAccountsCapturesStayOnThePhoneAsANumber() async throws {
        await signIn(1)
        try await save()
        let before = try await disk()
        session = nil
        UserDefaults.standard.removeObject(forKey: "watchAccountScope")
        await model.refresh()
        XCTAssertEqual(shown, [])
        await signIn(3)  // the same person registers again: a new account
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        let after = try await disk()
        XCTAssertEqual(after, before)
    }

    /// Updated while only one account was ever used, then opened without network: the library must say something.
    func testAfterTheUpdateWithoutNetworkTheLibraryIsNotSilentlyEmpty() async throws {
        session = "kept"
        WatchAccountScope.rememberVerifiedUser(1, session: "kept", baseURL: base)
        let a = try await save(old), b = try await save(old)
        await model.restoreSession()?.value  // opening the app
        await model.refresh()
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [a.id, b.id])
        XCTAssertFalse(model.hiddenCaptures.isEmpty)
        await model.viewUnrecorded(model.hiddenCaptures)
        XCTAssertEqual(shown, [a.id, b.id])
        XCTAssertTrue(model.hiddenCaptures.isEmpty)
        let row = try await store.loadAllAccounts().first { $0.id == a.id }
        XCTAssertNil(row?.accountScope, "looking at a capture does not make it anybody's")

        // Never verified, still offline: the other line.
        UserDefaults.standard.removeObject(forKey: "watchAccountScope")
        await model.refresh()
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.verifying, 2)
        await model.verifyAccount()
        XCTAssertEqual(model.lastError, tr("queue.accountUnverified"))
        // Back online: verified without signing in again.
        model.accountFetcher = { _, _ in self.user(1) }
        await model.verifyAccount()
        XCTAssertNil(model.lastError)
        XCTAssertEqual(model.hiddenCaptures.verifying, 0)
        XCTAssertEqual(shown, [a.id, b.id])
    }

    /// The library shows one project: after "view" it goes to one the old captures are in, not to a page without them.
    func testAfterViewingTheLibraryGoesToAProjectTheOldCapturesAreIn() async throws {
        let other = RelayProject(deviceId: "mac", deviceName: "Mac", key: "8", name: "合成旧项目")
        func old(_ project: RelayProject?, at time: TimeInterval) async throws -> UUID {
            try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(timeIntervalSince1970: time), location: nil, device: device, project: project, stamp: self.old).id
        }
        await signIn(1)
        let own = try await save()
        let first = try await old(other, at: 1_000), newest = try await old(nil, at: 2_000), here = try await old(matter, at: 500)
        await model.refresh()
        func showing(_ ids: Set<UUID>) -> String? { LibraryGrouping.projectShowing(ids, of: model.items, viewing: matter.id, current: matter) }
        XCTAssertNil(showing([first, newest, here]), "nothing to go to before the user agreed")
        await model.viewUnrecorded(model.hiddenCaptures)
        XCTAssertEqual(showing([first]), other.id)
        XCTAssertEqual(showing([first, newest]), LibraryProject.unknownID)
        XCTAssertEqual(showing([first, newest, here]), matter.id, "stays where some are already on the page")
        XCTAssertEqual(LibraryGrouping.items(model.items, in: other.id).map(\.id), [first])
        XCTAssertEqual(LibraryGrouping.items(model.items, in: LibraryProject.unknownID).map(\.id), [newest])
        XCTAssertTrue(shown.contains(own.id))
    }

    func testViewingOldCapturesIsForThatBatchAndThatAccountOnly() async throws {
        let a = try await save(old)
        await signIn(1)
        let asked = model.hiddenCaptures
        XCTAssertEqual(asked.unrecorded, [a.id])
        let later = try await save(old)
        await model.viewUnrecorded(asked)
        XCTAssertEqual(shown, [a.id])
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [later.id])
        await signIn(2)
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [a.id, later.id])
        await model.viewUnrecorded(asked)  // the first account's question, answered after the change
        XCTAssertEqual(shown, [])
        await signIn(1)
        XCTAssertEqual(shown, [a.id])
    }

    func testCapturesOfAnUnverifiedSessionAreItsOwnAndGetTheAccountOnceKnown() async throws {
        session = "offline"
        let item = try await save()
        XCTAssertNil(item.accountScope)
        await model.refresh()
        XCTAssertEqual(shown, [item.id])
        WatchAccountScope.rememberVerifiedUser(1, session: "offline", baseURL: base)
        await model.refresh()
        XCTAssertEqual(shown, [item.id])
        await signIn(2)
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        await signIn(1)
        XCTAssertEqual(shown, [item.id])
    }

    private func queue(_ provider: @escaping @Sendable () async -> UploadAccount?, _ status: @escaping @Sendable ([String]) async throws -> [API.MediaStatus]) async -> UploadQueue {
        let queue = UploadQueue(store: store)
        await queue.configure(account: provider)
        await queue.configure(mediaStatus: status)
        return queue
    }
    nonisolated private static func receipt(_ id: String, delivered: Bool = true) -> API.MediaStatus {
        API.MediaStatus(clientMediaId: id, delivered: delivered, waitingSeconds: 0, expiresAt: nil)
    }

    func testOnlyAReceiptOfThisAccountMakesAnOldCaptureItsOwn() async throws {
        await signIn(2)
        let foreign = try await save()
        await signIn(1)
        let own = try await save(), proven = try await save(old), unknown = try await save(old), unsent = try await save(old)
        for id in [foreign.id, own.id, proven.id, unknown.id] { try await store.updateState(id, to: .uploaded, progress: 1) }
        let asked = AskedIDs(), now = account
        let mine = Set([own, proven].map { $0.effectiveClientMediaId.uuidString.lowercased() })
        let queue = await queue({ now }) { ids in await asked.add(ids); return ids.filter(mine.contains).map { Self.receipt($0) } }
        await queue.checkDelivered()
        let sent = await asked.all
        XCTAssertEqual(Set(sent.flatMap { $0 }), Set([own, proven, unknown].map { $0.effectiveClientMediaId.uuidString.lowercased() }),
                       "another account's capture and one that was never sent are not asked about")
        await model.refresh()
        XCTAssertEqual(shown, [own.id, proven.id])
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [unknown.id, unsent.id])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        let rows = try await store.loadAllAccounts()
        XCTAssertEqual(rows.first { $0.id == proven.id }?.state, .arrived)
        XCTAssertEqual(rows.first { $0.id == foreign.id }?.state, .uploaded)
    }

    func testAnAnswerThatArrivesAfterTheAccountChangedChangesNothing() async throws {
        await signIn(1)
        let item = try await save(old)
        try await store.updateState(item.id, to: .uploaded, progress: 1)
        let current = CurrentAccount(account)
        await signIn(2)
        let second = account
        let queue = await queue({ await current.value }) { ids in await current.set(second); return ids.map { Self.receipt($0) } }
        let expiry = await queue.checkDelivered()
        XCTAssertTrue(expiry.isEmpty)
        let row = try await store.loadAllAccounts().first
        XCTAssertNil(row?.accountScope)
        XCTAssertEqual(row?.state, .uploaded)
    }

    /// The phone's photo album is open to whoever holds the phone.
    func testOnlyTheSignedInAccountsOwnCapturesGoToTheAlbum() async throws {
        let foreignOld = try await save(old)
        await signIn(2)
        try await save()
        await signIn(1)
        let own = try await save()
        await model.viewUnrecorded(model.hiddenCaptures)
        XCTAssertEqual(shown, [own.id, foreignOld.id])
        Prefs.saveToAlbum = true
        var saved: [URL] = []
        model.albumSave = { url, _ in saved.append(url) }
        await model.saveToAlbumIfEnabled()
        XCTAssertEqual(saved.map(\.lastPathComponent), [own.localURL.lastPathComponent])
    }

    func testSavingToTheAlbumStopsWhenAnotherAccountSignsIn() async throws {
        await signIn(1)
        try await save(); try await save()
        await model.refresh()
        Prefs.saveToAlbum = true
        var saved = 0
        model.albumSave = { _, _ in saved += 1; await self.signIn(2) }
        await model.saveToAlbumIfEnabled()
        XCTAssertEqual(saved, 1)
    }

    func testAWatchRecordingWithoutAProjectBelongsToItsAccount() async throws {
        await signIn(1)
        let binding = try XCTUnwrap(WatchAccountScope.binding(session: session, baseURL: base))
        let audio = root.appendingPathComponent("watch.m4a")
        try Data([4, 5]).write(to: audio)
        func recording(_ binding: String?) -> WatchRecording {
            WatchRecording(id: UUID(), startedAt: Date(), destination: nil, deviceModel: "Apple Watch", osVersion: "watchOS", appVersion: "test", complete: true, binding: binding)
        }
        let own = try await store.saveWatchRecording(recording(binding), audioURL: audio, currentBinding: binding)
        let fromOldApp = try await store.saveWatchRecording(recording(nil), audioURL: audio, currentBinding: binding)
        await model.refresh()
        XCTAssertEqual(shown, [own.id])
        XCTAssertEqual(model.hiddenCaptures.unrecorded, [fromOldApp.id])
        await signIn(2)
        XCTAssertEqual(shown, [])
        XCTAssertEqual(model.hiddenCaptures.otherAccount, 1)
        // Recorded before the account was verified: the phone's mark was the session's, and is replaced.
        session = "later"
        UserDefaults.standard.removeObject(forKey: "watchAccountScope")
        let early = try await store.saveWatchRecording(recording(WatchAccountScope.binding(session: session, baseURL: base)), audioURL: audio, currentBinding: nil)
        await model.refresh()
        XCTAssertEqual(shown, [early.id])
        WatchAccountScope.rememberVerifiedUser(1, session: "later", baseURL: base)
        await model.refresh()
        XCTAssertEqual(shown, [own.id, early.id])
        await signIn(1)
        XCTAssertEqual(shown, [own.id, early.id])
    }

    func testARunningRecordingDoesNotNameItsProjectToAnotherAccount() async {
        await signIn(1)
        let taken = stamp
        let draft = RecordingDraft(id: UUID(), startedAt: Date(), project: matter, latitude: nil, longitude: nil, accuracy: nil,
                                   device: device, accountScope: taken.accountScope, captureSession: taken.captureSession)
        XCTAssertEqual(model.shownProject(of: draft)?.name, matter.name)
        await signIn(2)
        XCTAssertNil(model.shownProject(of: draft))
    }

    /// "All" is what the account can see: the question names projects.
    func testRetryAllDoesNotAskAboutHiddenCaptures() async throws {
        let hidden = try await save(old)
        await signIn(1)
        let own = try await save()
        await model.refresh()
        var asked: Set<UUID>?
        model.planRetry = { ids in
            await MainActor.run { asked = ids }
            return RetryPlan(account: nil, ready: [], needsConfirmation: [], projects: [], skippedUnassigned: 0, skippedOtherAccount: 0)
        }
        await model.retryUploads(nil)
        XCTAssertEqual(asked, [own.id])
        XCTAssertFalse(asked?.contains(hidden.id) ?? true)
    }
}

private actor AskedIDs {
    private(set) var all: [[String]] = []
    func add(_ ids: [String]) { all.append(ids) }
}
private actor CurrentAccount {
    private(set) var value: UploadAccount
    init(_ value: UploadAccount) { self.value = value }
    func set(_ value: UploadAccount) { self.value = value }
}
