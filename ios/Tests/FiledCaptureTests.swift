// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2949: an already attempted original that was filed as a copy remembers it, and the copy is made once.
final class FiledCaptureTests: XCTestCase {
    private let matter = RelayProject(deviceId: "dev-1", deviceName: nil, key: "p1", name: "Matter")
    private let other = RelayProject(deviceId: "dev-1", deviceName: nil, key: "p2", name: "Other")
    private let scratch = RelayProject(deviceId: "cloud", deviceName: nil, key: "41", name: "scratch",
                                       projectUid: "scratch", isDefault: true, projectType: "SCRATCH")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private var root: URL!

    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func item(_ store: EvidenceStore, _ id: UUID) async throws -> CaptureItem {
        let all = try await store.loadAllAccounts()
        return try XCTUnwrap(all.first { $0.id == id })
    }
    private func copies(_ store: EvidenceStore, of id: UUID) async throws -> [CaptureItem] {
        try await store.loadAllAccounts().filter { $0.id != id }
    }

    /// A scratch photo that was attempted, refused and handed back to the phone.
    private func attempted(_ store: EvidenceStore) async throws -> CaptureItem {
        let saved = try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(), location: nil, device: device, project: scratch)
        _ = try await store.claimNextUpload()
        try await store.updateState(saved.id, to: .failed, error: "refused")
        _ = try await store.claimNextUpload(scratchWritable: .no)
        let returned = try await item(store, saved.id)
        XCTAssertTrue(returned.isUnassignedWaiting && returned.uploadAttempted)
        return returned
    }

    func testFiledOriginalLeavesUnassignedAndFilingAgainMakesNoSecondCopy() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        try await store.assignToProject(original.id, matter)
        try await store.assignToProject(original.id, matter)
        let made = try await copies(store, of: original.id)
        XCTAssertEqual(made.count, 1)
        let kept = try await item(EvidenceStore(root: root), original.id)
        XCTAssertEqual(kept.filedTo, FiledCopy(project: matter, copyId: try XCTUnwrap(made.first).id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.localURL.path))
        XCTAssertFalse(kept.isUnassignedWaiting)
        XCTAssertFalse(offersFiling(kept))
        XCTAssertTrue(kept.restsOnPhone)
        XCTAssertEqual(kept.queueCaption, tr("queue.filedTo", ["project": "Matter"]))
        XCTAssertNil(kept.unassignedHint)
    }

    func testFilingReturnsTheCaptureThatGoesToTheProject() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        let carrier = try await store.assignToProject(original.id, matter)
        XCTAssertNotEqual(carrier.id, original.id)
        XCTAssertEqual(carrier.project, matter)
        let again = try await store.assignToProject(original.id, matter)
        XCTAssertEqual(again.id, carrier.id, "filed twice")
        let fresh = try await store.save(data: Data([3]), kind: .photo, capturedAt: Date(), location: nil, device: device, project: nil)
        let moved = try await store.assignToProject(fresh.id, matter)
        XCTAssertEqual(moved.id, fresh.id)
        XCTAssertEqual(moved.project, matter)
    }

    func testFiledOriginalOffersNoSecondCopy() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        XCTAssertTrue(offersCopy(original))
        try await store.assignToProject(original.id, matter)
        let kept = try await item(store, original.id)
        XCTAssertFalse(offersCopy(kept))
        let made = try await copies(store, of: original.id)
        XCTAssertTrue(made.allSatisfy(offersCopy))
    }

    func testTheOpenPageFollowsTheFiledCaptureAndTheListStaysTheList() {
        let original = UUID(), copy = UUID(), another = UUID()
        XCTAssertEqual(queueSelection(original, after: original, carrier: copy, copied: false), copy)
        XCTAssertNil(queueSelection(nil, after: original, carrier: copy, copied: false))
        XCTAssertEqual(queueSelection(another, after: original, carrier: copy, copied: false), another)
        XCTAssertEqual(queueSelection(nil, after: original, carrier: copy, copied: true), copy)
    }

    func testConcurrentFilingMakesOneCopy() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store), target = matter
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { try await store.assignToProject(original.id, target) } }
            try await group.waitForAll()
        }
        let count = try await store.loadAllAccounts().count
        XCTAssertEqual(count, 2)
    }

    func testCopyMadeByAnOlderVersionIsRecognised() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        let old = try await store.copyToProject(original.id, matter)
        try await store.assignToProject(original.id, matter)
        let made = try await copies(store, of: original.id)
        XCTAssertEqual(made.map(\.id), [old.id])
        let kept = try await item(store, original.id)
        XCTAssertEqual(kept.filedTo?.copyId, old.id)
    }

    func testRowWrittenByAnOlderVersionStaysAttempted() async throws {
        let store = EvidenceStore(root: root)
        let saved = try await store.save(data: Data([2]), kind: .photo, capturedAt: Date(), location: nil, device: device, project: scratch)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let row = try XCTUnwrap(files.first { $0.pathExtension == "json" && $0.lastPathComponent.contains(saved.id.uuidString) })
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: row)) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "uploadAttempted"))
        try JSONSerialization.data(withJSONObject: json).write(to: row)

        let upgraded = EvidenceStore(root: root)
        _ = try await upgraded.claimNextUpload(scratchWritable: .no)
        let returned = try await item(upgraded, saved.id)
        XCTAssertTrue(returned.isUnassignedWaiting && returned.uploadAttempted)
        try await upgraded.assignToProject(saved.id, matter)
        try await upgraded.assignToProject(saved.id, matter)
        let count = try await upgraded.loadAllAccounts().count
        XCTAssertEqual(count, 2)
    }

    func testDeletingAnUnsentCopyMakesTheOriginalUnassignedAgain() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        try await store.assignToProject(original.id, matter)
        let first = try await copies(store, of: original.id)
        _ = try await store.delete(ids: first.map(\.id))
        let returned = try await item(store, original.id)
        XCTAssertTrue(returned.isUnassignedWaiting)

        try await store.assignToProject(original.id, matter)
        let second = try await copies(store, of: original.id)
        for copy in second {
            try await store.updateState(copy.id, to: .uploading)
            try await store.updateState(copy.id, to: .uploaded, progress: 1)
        }
        _ = try await store.delete(ids: second.map(\.id))
        let kept = try await item(store, original.id)
        XCTAssertNotNil(kept.filedTo, "the cloud already has it")
    }

    func testMovingTheCopyChangesWhereTheOriginalWasFiled() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        try await store.assignToProject(original.id, matter)
        let made = try await copies(store, of: original.id)
        try await store.moveToProject(try XCTUnwrap(made.first).id, other)
        let kept = try await item(store, original.id)
        XCTAssertEqual(kept.filedTo?.project.id, other.id)
    }

    func testFiledOriginalIsOutsideTheQueueAndShownUnderItsProject() async throws {
        let store = EvidenceStore(root: root)
        let original = try await attempted(store)
        try await store.assignToProject(original.id, matter)
        try await UploadQueue(store: store).pauseCloudUploads()
        let kept = try await item(store, original.id)
        XCTAssertEqual(kept.state, .waiting)
        let s = QueueSections.of([kept])
        XCTAssertTrue((s.failed + s.unassigned + s.active + s.staged + s.landed).isEmpty)
        XCTAssertEqual(TransferTally.of([kept]).total, 0)
        XCTAssertFalse(hasActiveUploads([kept]))
        XCTAssertEqual(kept.shownProject?.id, matter.id)
        XCTAssertEqual(kept.projectID, matter.id)
    }

    func testUnassignedIsNotUploadingAndItsDetailSaysItOnce() async throws {
        let item = try await attempted(EvidenceStore(root: root))
        XCTAssertEqual(TransferTally.of([item]).uploading, 0)
        XCTAssertFalse(hasActiveUploads([item]))
        XCTAssertEqual(queueDetailLines(item), [tr("queue.unassigned"), tr("queue.scratchUnavailable")])
        XCTAssertTrue(offersFiling(item))
        let filed = TestItems.make(.waiting, project: matter)
        XCTAssertFalse(offersFiling(filed))
        XCTAssertTrue(hasActiveUploads([filed]))
        XCTAssertEqual(TransferTally.of([filed]).uploading, 1)
    }
}
