// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// R1 D1 (aiworkdeck #2211): a capture project deleted on the desktop. Selection is cleared only
/// after a successful catalog load that lacks it; captured and queued items keep their project.
@MainActor
final class ProjectRemovedTests: XCTestCase {
    private let deleted = RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "Matter A", projectUid: "uid-a")
    private let other = RelayProject(deviceId: "mac", deviceName: "Mac", key: "8", name: "Matter B", projectUid: "uid-b")
    private let scratch = RelayProject(deviceId: "cloud", deviceName: nil, key: "41", name: "临时项目",
                                       projectUid: "scratch-uid", isDefault: true, projectType: "SCRATCH")
    private var savedProject: Any?

    private var savedRemoved: Any?

    override func setUp() {
        super.setUp()
        savedProject = UserDefaults.standard.object(forKey: "selectedRelayProject")
        savedRemoved = UserDefaults.standard.object(forKey: "removedProjectName")
    }
    override func tearDown() {
        UserDefaults.standard.set(savedProject, forKey: "selectedRelayProject")
        UserDefaults.standard.set(savedRemoved, forKey: "removedProjectName")
        super.tearDown()
    }

    func testRule() {
        XCTAssertTrue(AppModel.selectionRemoved(deleted, from: [other]))
        XCTAssertTrue(AppModel.selectionRemoved(deleted, from: []), "a good empty catalog means the last project was deleted")
        XCTAssertFalse(AppModel.selectionRemoved(deleted, from: [other, deleted]))
        XCTAssertFalse(AppModel.selectionRemoved(scratch, from: [other]), "the scratch project is never removed")
        XCTAssertFalse(AppModel.selectionRemoved(nil, from: [other]))
    }

    /// The server changes an entry's uid when a desktop project is linked to a cloud project, or when an upgraded
    /// desktop replaces its legacy uid. The same deviceId:key location means the project is still there.
    func testChangedUidWithTheSameLocationIsKept() {
        let relinked = RelayProject(deviceId: "mac", deviceName: "Mac", key: "7", name: "Matter A", projectUid: "cloud-uid")
        XCTAssertFalse(AppModel.selectionRemoved(deleted, from: [other, relinked]))
        let viaLocation = RelayProject(deviceId: "cloud", deviceName: nil, key: "99", name: "Matter A", projectUid: "cloud-uid",
                                       locations: [ProjectLocation(kind: "cloud", deviceId: "cloud", deviceName: nil, key: "99", online: nil),
                                                   ProjectLocation(kind: "desktop", deviceId: "mac", deviceName: "Mac", key: "7", online: true)])
        XCTAssertFalse(AppModel.selectionRemoved(deleted, from: [viaLocation]))
    }

    /// The server keeps only the newest 1000 entries per desktop and sends no truncated flag: at the cap a missing
    /// project may just be cut, so it is not cleared. Below the cap it is.
    func testFullDesktopCatalogNeverClears() {
        func desktop(_ n: Int) -> [RelayProject] {
            (0..<n).map { RelayProject(deviceId: "mac", deviceName: "Mac", key: "k\($0)", name: "P\($0)", projectUid: "u\($0)") }
        }
        XCTAssertFalse(AppModel.selectionRemoved(deleted, from: desktop(AppModel.catalogCapPerDesktop)))
        XCTAssertTrue(AppModel.selectionRemoved(deleted, from: desktop(AppModel.catalogCapPerDesktop - 1)))
        let elsewhere = (0..<AppModel.catalogCapPerDesktop).map {
            RelayProject(deviceId: "pc", deviceName: "PC", key: "k\($0)", name: "P\($0)", projectUid: "w\($0)")
        }
        XCTAssertTrue(AppModel.selectionRemoved(deleted, from: elsewhere), "another full desktop says nothing about this one")
    }

    func testRemovedLineSurvivesRelaunchAndEndsWithTheNextChoice() async {
        let model = AppModel()
        model.selectedProject = deleted
        model.reconcileSelection(with: [other])
        XCTAssertEqual(AppModel().removedProjectName, "Matter A", "a relaunch still says why there is no project")

        model.captureWithoutProject()
        XCTAssertNil(model.removedProjectName, "choosing no project ends the line")
        XCTAssertNil(AppModel().removedProjectName)

        model.selectedProject = deleted
        model.reconcileSelection(with: [other])
        await model.selectProject(other)
        XCTAssertNil(model.removedProjectName, "picking a project ends the line")
        XCTAssertNil(AppModel().removedProjectName)
    }

    func testMissingAfterGoodLoadClearsSelectionAndShowsTheLine() {
        let model = AppModel()
        model.selectedProject = deleted
        model.reconcileSelection(with: [other])
        XCTAssertNil(model.selectedProject)
        XCTAssertEqual(model.project.id, "local")
        XCTAssertEqual(model.removedProjectName, "Matter A")
        XCTAssertNil(UserDefaults.standard.data(forKey: "selectedRelayProject"), "the cleared selection is not restored on relaunch")
        XCTAssertTrue(tr("project.removedOnDesktop", ["name": "Matter A"]).contains("Matter A"))
    }

    func testPresentProjectIsKept() {
        let model = AppModel()
        model.selectedProject = deleted
        model.reconcileSelection(with: [other, deleted])
        XCTAssertEqual(model.selectedProject?.id, deleted.id)
        XCTAssertNil(model.removedProjectName)
    }

    func testCaptureTakenBeforeTheClearStillUploadsToItsProject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = EvidenceStore(root: root)
        let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
        let pending = try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(), location: nil, device: device, project: deleted)

        let model = AppModel()
        model.selectedProject = deleted
        model.reconcileSelection(with: [other])
        XCTAssertNil(model.selectedProject)

        let claimed = try await store.claimNextUpload(scratchWritable: true)
        XCTAssertEqual(claimed?.id, pending.id)
        XCTAssertEqual(claimed?.project?.id, deleted.id, "queued capture is neither dropped nor re-assigned")
    }
}
