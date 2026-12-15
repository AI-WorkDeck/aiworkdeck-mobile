// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Pictures of Capture's audio mode (R2 Record restyle, dev-board#2342): recording, paused and idle after saving,
/// in English and Chinese, in the system appearance of the run. Found by identifier so it works in any language.
final class RecordShotsTests: AWDUITestCase {
    @MainActor
    func testRecordLooks() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let appearance = ProcessInfo.processInfo.environment["AWD_APPEARANCE"] ?? "light"
        for language in ["en", "zh-Hans"] {
            let app = XCUIApplication()
            app.launchArguments = ["-AWDRecordingUITest", "-AWDUITestLocale", language]
            launchReady(app)
            // Capture is the launch tab; the shared helper finds tabs by their English label, so it is used only for English.
            if language == "en" { openPersonalCapture(app) }
            let start = app.buttons["capture.recordAudio"]
            XCTAssertTrue(start.waitForExistence(timeout: 15)); start.tap()
            let pause = app.buttons["capture.pause"]
            XCTAssertTrue(pause.waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["recording.elapsed"].exists)
            XCTAssertTrue(app.staticTexts["recording.destination"].exists)
            sleep(2)
            shoot("record-\(language)-\(appearance)-recording")
            pause.tap()
            XCTAssertTrue(app.staticTexts["recording.paused"].waitForExistence(timeout: 10))
            shoot("record-\(language)-\(appearance)-paused")
            app.buttons["capture.stopPaused"].tap()
            XCTAssertTrue(start.waitForExistence(timeout: 15))
            XCTAssertTrue(app.staticTexts["recording.destination"].waitForExistence(timeout: 5), "Idle audio mode keeps the clock and destination")
            shoot("record-\(language)-\(appearance)-idle")
            app.terminate()
        }
    }

    @MainActor private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
}
