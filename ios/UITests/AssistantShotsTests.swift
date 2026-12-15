// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Pictures of the Assistant tab with one question and its answer, in English and Chinese, in the system appearance of the run (dev-board#2342).
/// Uses the personal UI-test seed: the answer is made up.
final class AssistantShotsTests: AWDUITestCase {
    @MainActor
    func testAssistantLooks() {
        continueAfterFailure = false
        let appearance = ProcessInfo.processInfo.environment["AWD_APPEARANCE"] ?? "light"
        for language in ["en", "zh-Hans"] {
            let app = XCUIApplication()
            app.launchArguments = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDUITestLocale", language]
            launchReady(app)
            // Found by icon, not by label, so it works in any interface language.
            let tab = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"])).firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
            let input = app.textFields["personal.input"]
            XCTAssertTrue(input.waitForExistence(timeout: 12))
            typeWhenFocused(input, language == "en" ? "What needs attention today?" : "今天有什么要处理的？")
            app.buttons["personal.send"].tap()
            XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 10))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "assistant-\(language)-\(appearance)"; shot.lifetime = .keepAlways; add(shot)
            app.terminate()
        }
    }
}
