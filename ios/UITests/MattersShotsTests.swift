// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Pictures of the projects list in English, Chinese and German (long button labels), in the system appearance of the run (dev-board#2342). Made-up names only.
final class MattersShotsTests: AWDUITestCase {
    /// The run sets the system appearance (`simctl ui <device> appearance`) and passes it as AWD_APPEARANCE,
    /// as in FirmFixtureShotsTests.
    @MainActor
    func testProjectListLooks() {
        continueAfterFailure = false
        let appearance = ProcessInfo.processInfo.environment["AWD_APPEARANCE"] ?? "light"
        for language in ["en", "zh-Hans", "de"] {
            let app = XCUIApplication()
            app.launchArguments = ["-AWDWorkspaceUITest", "-AWDWorkspaceDemoNames", "-AWDUITestLocale", language]
            launchReady(app)
            openProjects(app, first: "workspace.project.hc-a")
            XCTAssertTrue(app.buttons["workspace.quickCapture"].waitForExistence(timeout: 15))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "matters-\(language)-\(appearance)"; shot.lifetime = .keepAlways; add(shot)
            // Dark used to be impossible here: the screen was pinned light over Capture.
            XCTAssertEqual(meanBrightness(shotImage: XCUIScreen.main.screenshot().image) < 0.5, appearance == "dark", "screen does not follow the phone's appearance")
            app.buttons["workspace.project.hc-a"].tap()
            XCTAssertTrue(app.textFields["workspace.fileSearch"].waitForExistence(timeout: 15))
            let files = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            files.name = "files-\(language)-\(appearance)"; files.lifetime = .keepAlways; add(files)
            app.terminate()
        }
    }

    /// Opens the projects list in any interface language: tabs are found by icon, not by their English label.
    @MainActor private func openProjects(_ app: XCUIApplication, first: String) {
        let capture = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["camera", "camera.fill"])).firstMatch
        let project = app.buttons["capture.project"]
        XCTAssertTrue(capture.waitForExistence(timeout: 20))
        if !project.exists { capture.tap() }
        XCTAssertTrue(project.waitForExistence(timeout: 15)); project.tap()
        let browse = app.buttons["projectPicker.none"]
        XCTAssertTrue(browse.waitForExistence(timeout: 15)); browse.tap()
        XCTAssertTrue(app.buttons["workspace.close"].waitForExistence(timeout: 15))
        if !app.buttons[first].isHittable {
            let back = app.buttons["BackButton"]
            if back.exists { back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            else { app.navigationBars.buttons.firstMatch.tap() }
        }
        XCTAssertTrue(app.buttons[first].waitForExistence(timeout: 15))
    }

    private func meanBrightness(shotImage: UIImage) -> CGFloat {
        var px = [UInt8](repeating: 0, count: 4)
        guard let cg = shotImage.cgImage, let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(px[0]) + CGFloat(px[1]) + CGFloat(px[2])) / 765
    }
}
