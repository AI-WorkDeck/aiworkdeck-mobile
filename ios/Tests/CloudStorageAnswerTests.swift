// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2949: "no cloud storage" is only what the server said; no answer changes nothing.
final class CloudStorageAnswerTests: XCTestCase {
    private let desk = RelayProject(deviceId: "dev-1", deviceName: nil, key: "p1", name: "Matter")
    private let scratch = RelayProject(deviceId: "cloud", deviceName: nil, key: "41", name: "scratch",
                                       projectUid: "scratch", isDefault: true, projectType: "SCRATCH")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private var root: URL!

    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private actor Cloud {
        var answer: CloudWritable
        var sent: [UUID] = []
        init(_ answer: CloudWritable) { self.answer = answer }
        func set(_ value: CloudWritable) { answer = value }
        func record(_ id: UUID) { sent.append(id) }
    }
    private let account = UploadAccount(binding: "account-a", session: "session-a")

    private func queue(_ store: EvidenceStore, _ cloud: Cloud) async -> UploadQueue {
        let queue = UploadQueue(store: store, send: { item, _, _, _ in await cloud.record(item.id) })
        let account = account
        await queue.configure(account: { account })
        await queue.configure(scratchWritable: { await cloud.answer })
        return queue
    }
    private func photo(_ store: EvidenceStore, _ project: RelayProject) async throws -> CaptureItem {
        try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(), location: nil, device: device, project: project,
                             stamp: CaptureStamp(accountScope: account.binding, captureSession: account.session))
    }

    @MainActor private func withModel(_ body: @MainActor (AppModel) async -> Void) async {
        let defaults = UserDefaults.standard
        let keys = ["selectedRelayProject", "removedProjectName"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let model = AppModel()
        model.currentSession = { "synthetic" }
        await body(model)
        for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
    }

    @MainActor func testUnknownKeepsTheChosenScratchProjectAndNoClearsIt() async {
        await withModel { model in
            await model.restoreCaptureProject(self.scratch, cloudWritable: { .unknown })?.value
            XCTAssertEqual(model.selectedProject?.id, self.scratch.id)
            await model.restoreCaptureProject(self.scratch, cloudWritable: { .no })?.value
            XCTAssertNil(model.selectedProject)
        }
    }

    @MainActor func testColdStartHasItsProjectBeforeAnyRequestReturns() async {
        await withModel { model in
            let check = model.restoreCaptureProject(self.scratch, cloudWritable: {
                XCTAssertEqual(model.selectedProject?.id, self.scratch.id, "a photo taken while the request runs keeps its project")
                return .yes
            })
            XCTAssertEqual(model.selectedProject?.id, self.scratch.id)
            await check?.value
            model.captureWithoutProject()
            model.restoreCaptureProject(self.desk, cloudWritable: { .no })
            XCTAssertEqual(model.selectedProject?.id, self.desk.id)
        }
        XCTAssertEqual(startupProject(scratch, signedIn: true)?.id, scratch.id)
        XCTAssertNil(startupProject(scratch, signedIn: false))
        XCTAssertEqual(startupProject(desk, signedIn: false)?.id, desk.id)
    }

    func testUnknownLeavesScratchPhotosWaitingAndSendsDesktopOnes() async throws {
        let store = EvidenceStore(root: root)
        let mine = try await photo(store, scratch), desktop = try await photo(store, desk)
        let cloud = Cloud(.unknown), queue = await queue(store, cloud)
        await queue.kick()
        var sent = await cloud.sent
        XCTAssertEqual(sent, [desktop.id])
        let all = try await store.loadAllAccounts()
        let kept = try XCTUnwrap(all.first { $0.id == mine.id })
        XCTAssertEqual(kept.project?.id, scratch.id)
        XCTAssertFalse(kept.scratchReleased)
        XCTAssertNil(kept.unassignedHint)
        XCTAssertEqual(kept.state, .waiting)
        await cloud.set(.yes)
        await queue.kick()
        sent = await cloud.sent
        XCTAssertEqual(sent, [desktop.id, mine.id])
    }

    func testARefusalIsReportedOnceSoTheCameraStopsUsingScratch() async throws {
        let store = EvidenceStore(root: root)
        _ = try await photo(store, scratch)
        let cloud = Cloud(.unknown), queue = await queue(store, cloud)
        await queue.kick()
        let unknown = await queue.consumeScratchRefused()
        XCTAssertFalse(unknown)
        await cloud.set(.no)
        await queue.kick()
        let refused = await queue.consumeScratchRefused(), again = await queue.consumeScratchRefused()
        XCTAssertTrue(refused)
        XCTAssertFalse(again)
    }

    func testCameraAndWatermarkSayUnassignedWithoutAProject() {
        XCTAssertEqual(captureProjectName(nil), tr("library.unknownProject"))
        XCTAssertEqual(captureProjectName(desk), "Matter")
    }

    func testScratchIsOfferedOnlyWithCloudStorageAndNeverForFiling() {
        for cloud in CloudWritable.allCases {
            for current in [nil, desk, scratch] { XCTAssertNil(pickerFirstRow(.assign, cloud: cloud, current: current)) }
        }
        XCTAssertEqual(pickerFirstRow(.capture, cloud: .yes, current: nil), .scratch)
        XCTAssertEqual(pickerFirstRow(.capture, cloud: .no, current: scratch), .unassigned)
        XCTAssertEqual(pickerFirstRow(.capture, cloud: .unknown, current: nil), .unassigned)
        XCTAssertEqual(pickerFirstRow(.capture, cloud: .unknown, current: scratch), .scratch)
        XCTAssertEqual(pickerFirstRow(.relocate, cloud: .yes, current: nil), .scratch)
        XCTAssertNil(pickerFirstRow(.relocate, cloud: .no, current: scratch))
        XCTAssertNil(pickerFirstRow(.relocate, cloud: .unknown, current: nil))
    }

    func testAnAccountWithOnlyTheScratchProjectHasNoProjectYet() {
        XCTAssertEqual(pickerContent([scratch], matches: []), .empty)
        XCTAssertEqual(pickerContent([], matches: []), .empty)
        XCTAssertEqual(pickerContent([scratch, desk], matches: []), .noMatch)
        XCTAssertEqual(pickerContent([scratch, desk], matches: [desk]), .projects)
    }

    func testOpensCloudStorageOnlyWhereThisAccountCanTurnItOnNow() throws {
        func consent(accepted: Bool = false, open: Bool = true, write: Bool = false, frozen: Bool = false) throws -> BackupConsent {
            try JSONDecoder().decode(BackupConsent.self, from: Data("""
            {"enabled":false,"decided":false,"subscriptionActive":false,
             "cloudAccess":{"canUse":\(write),"canWrite":\(write),"canRead":\(write),"reason":"policy_required","frozen":\(frozen)},
             "billing":{"accepted":\(accepted),"acceptEnabled":\(open),"egressPrice":{"cashCentsPerGiB":60,"cashCurrency":"CNY","gibBytes":1073741824}}}
            """.utf8))
        }
        XCTAssertEqual(cloudOpening(try consent(), entry: .open, region: .cn), .postpaid)
        XCTAssertEqual(cloudOpening(try consent(open: false), entry: .open, region: .cn), .pro)
        XCTAssertNil(cloudOpening(try consent(write: true), entry: .open, region: .cn), "already open")
        XCTAssertNil(cloudOpening(try consent(open: false, frozen: true), entry: .open, region: .cn), "frozen")
        XCTAssertNil(cloudOpening(try consent(accepted: true), entry: .open, region: .cn), "restricted")
        XCTAssertNil(cloudOpening(nil, entry: .open, region: .cn), "not read yet")
        XCTAssertNil(cloudOpening(try consent(), entry: .bqt, region: .cn))
        XCTAssertNil(cloudOpening(try consent(), entry: .unknown, region: .cn))
        XCTAssertNil(cloudOpening(try consent(open: false), entry: .open, region: .intl))
    }
}
