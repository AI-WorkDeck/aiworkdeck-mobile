// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2597: the capture page said 「桌面端离线」 for every project, because nothing outside screenshot mode
/// ever wrote `AppModel.link`. The status now comes from the catalog's `locations.online`, as on Android.
@MainActor
final class DesktopOnlineTests: XCTestCase {
    private var savedProject: Any?

    override func setUp() {
        super.setUp()
        savedProject = UserDefaults.standard.object(forKey: "selectedRelayProject")
    }
    override func tearDown() {
        UserDefaults.standard.set(savedProject, forKey: "selectedRelayProject")
        super.tearDown()
    }

    private func matter(online: Bool?, device: String = "mac") -> RelayProject {
        RelayProject(deviceId: device, deviceName: "Mac", key: "7", name: "Matter A", projectUid: "uid-a",
                     locations: [ProjectLocation(kind: "desktop", deviceId: device, deviceName: "Mac", key: "7", online: online)])
    }

    func testPickingAMatterWhoseDesktopIsOnlineShowsOnline() async {
        let model = AppModel()
        await model.selectProject(matter(online: true))
        XCTAssertTrue(model.link.isOnline, "the catalog said this desktop is online")
        XCTAssertNotNil(model.link.lastSyncedAt)

        await model.selectProject(matter(online: false, device: "pc"))
        XCTAssertFalse(model.link.isOnline)
        XCTAssertNil(model.link.lastSyncedAt, "an offline desktop does not inherit the last one's time")
    }

    func testClearingTheMatterGoesOffline() async {
        let model = AppModel()
        await model.selectProject(matter(online: true))
        model.captureWithoutProject()
        XCTAssertFalse(model.link.isOnline)
        XCTAssertNil(model.link.lastSyncedAt)
    }
}
