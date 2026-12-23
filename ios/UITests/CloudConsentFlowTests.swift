// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// The separate consent for AI in the cloud (dev-board#2650), from the question to the withdrawal.
/// With AWD_CONSENT_SHOTS set (a folder on the Mac) every step waits until the Mac has taken its picture.
final class CloudConsentFlowTests: AWDUITestCase {
    private let texts = (agree: "同意", decline: "暂不同意", view: "查看告知", withdraw: "撤回同意", yes: "已同意", no: "未同意",
                         title: "内容可能传到境外处理，是否同意？", needed: "此功能需要你同意云端使用 AI 后才能继续。")

    @MainActor private func start(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // No album: its permission prompt would come first after a photo. As a property list, so that it is read as a Bool.
        app.launchArguments = ["-AWDWorkspaceUITest", "-AWDCloudConsentUITest", "-AWDUITestLocale", "zh-Hans", "-saveToPhotoAlbum", "<false/>"] + extra
        launchReady(app)
        // By icon: the tab's name is in the app's language.
        let icon = PersonalTab.capture.icon
        let capture = app.buttons.containing(NSPredicate(format: "identifier IN %@", [icon, icon + ".fill"])).firstMatch
        XCTAssertTrue(capture.waitForExistence(timeout: 15))
        capture.tap()
        return app
    }

    @MainActor private func shot(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["AWD_CONSENT_SHOTS"] else { return }
        Thread.sleep(forTimeInterval: 0.8)
        let wanted = URL(fileURLWithPath: folder).appendingPathComponent(name + ".want")
        FileManager.default.createFile(atPath: wanted.path, contents: nil)
        for _ in 0..<60 where FileManager.default.fileExists(atPath: wanted.path) { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: wanted.path), "no picture of " + name)
    }

    /// Nobody may be able to agree without having seen what to: the whole title is in view above the answer, at every text size.
    @MainActor private func titleIsAboveAgree(_ alert: XCUIElement) {
        let title = alert.staticTexts[texts.title].frame, agree = alert.buttons[texts.agree].frame
        XCTAssertGreaterThanOrEqual(title.minY, alert.frame.minY)
        XCTAssertLessThanOrEqual(title.maxY, agree.minY)
    }

    @MainActor private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable)
    }

    /// The app opens on Capture: with sorting on it must not ask there, but once the first capture is finished.
    @MainActor private func askedAfter(_ kind: String, _ capture: (XCUIApplication) -> Void) {
        let app = start(["-AWDCloudConsentSorting"])
        XCTAssertFalse(app.alerts[texts.title].waitForExistence(timeout: 4), "not at app start")
        shot("0-opened-without-question-" + kind)
        capture(app)
        let question = app.alerts[texts.title]
        XCTAssertTrue(question.waitForExistence(timeout: 15))
        for button in [texts.agree, texts.decline, texts.view] { XCTAssertTrue(question.buttons[button].exists, button) }
        titleIsAboveAgree(question)
        shot("1-question-after-" + kind)
        question.buttons[texts.decline].tap()
        app.buttons["capture.settings"].tap()
        let toggle = app.switches["settings.organizeCaptures"]
        reach(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    @MainActor func testFirstPhotoAsksAndNoSwitchesSortingOff() {
        askedAfter("photo") { $0.buttons["capture.shutter"].tap() }
    }

    @MainActor func testFirstVideoAsksWhenItIsFinished() {
        askedAfter("video") { app in
            app.buttons["capture.mode.video"].tap()
            app.buttons["capture.shutter"].tap()
            XCTAssertFalse(app.alerts[texts.title].waitForExistence(timeout: 3), "not during a recording")
            app.buttons["capture.shutter"].tap()
        }
    }

    @MainActor func testFirstRecordingAsksWhenItIsFinished() {
        askedAfter("recording") { app in
            app.buttons["capture.recordAudio"].tap()
            let elapsed = app.staticTexts["recording.elapsed"]
            for _ in 0..<30 where !elapsed.exists { if !allowVisibleRecordingPermission() { Thread.sleep(forTimeInterval: 0.5) } }
            XCTAssertTrue(elapsed.exists)
            XCTAssertFalse(app.alerts[texts.title].waitForExistence(timeout: 3), "not during a recording")
            app.buttons["capture.shutter"].tap()
        }
    }

    @MainActor func testSwitchYesWithdrawAndAskAgain() {
        let app = start()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "sorting is off: nothing to ask")
        app.buttons["capture.settings"].tap()
        let toggle = app.switches["settings.organizeCaptures"], row = app.buttons["settings.cloudConsent"]
        reach(toggle, in: app)
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        let first = app.alerts[texts.title]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        shot("2-question-settings")
        first.buttons[texts.agree].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        reach(row, in: app)
        shot("3-answer-yes")
        row.tap()
        let agreed = app.alerts[texts.yes]
        XCTAssertTrue(agreed.waitForExistence(timeout: 5))
        shot("4-withdraw")
        agreed.buttons[texts.withdraw].tap()
        XCTAssertTrue(app.staticTexts[texts.no].waitForExistence(timeout: 5) || row.label.contains(texts.no))
        XCTAssertEqual(toggle.value as? String, "0")
        shot("5-answer-no")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        let again = app.alerts[texts.title]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertTrue(again.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", texts.needed)).firstMatch.exists)
        titleIsAboveAgree(again)
        shot("6-asked-again-after-no")
        again.buttons[texts.decline].tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }
}
