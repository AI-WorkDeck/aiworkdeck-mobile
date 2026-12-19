// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Pictures of the Assistant (empty, typing, thinking, answer, not sent) and the Account sheet (seeded name, balance,
/// subscription and usage) for the visual upgrade (dev-board#2528). Made-up data from the UI-test seeds only.
///
/// Appearance comes from the simulator (`xcrun simctl ui <udid> appearance light|dark`); pass its name as
/// TEST_RUNNER_AWD_APPEARANCE. Every picture is an attachment; with TEST_RUNNER_AWD_SHOT_DIR set it is also written there
/// as <name>.png. TEST_RUNNER_AWD_SHOT_LANGS picks the languages (comma separated, default "en,zh-Hans").
final class VisualUpgradeShotsTests: AWDUITestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var appearance: String { env["AWD_APPEARANCE"] ?? "light" }
    private var languages: [String] { (env["AWD_SHOT_LANGS"] ?? "en,zh-Hans").split(separator: ",").map(String.init) }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor private func shot(_ name: String, _ language: String, settle: TimeInterval = 1.0) {
        Thread.sleep(forTimeInterval: settle)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(name)-\(language)-\(appearance)"; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = env["AWD_SHOT_DIR"] {
            let folder = URL(fileURLWithPath: dir).appendingPathComponent(language.hasPrefix("zh") ? "zh-\(appearance)" : "\(language)-\(appearance)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    @MainActor private func launch(_ language: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // -AWDNoRecordingRecovery: drafts left by RecordingFlowTests must not put a recovery notice over these shots.
        app.launchArguments = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceDemoNames", "-AWDNoRecordingRecovery", "-AWDUITestLocale", language,
                               "-AppleLanguages", "(\(language))", "-AppleLocale", language.hasPrefix("zh") ? "zh_CN" : "en_US"] + extra
        launchReady(app)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "A shot test must start without an alert over the screen")
        return app
    }

    @MainActor private func openAssistant(_ app: XCUIApplication) -> XCUIElement {
        // Found by icon, not by label, so it works in any interface language.
        let tab = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"])).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
        let input = app.textFields["personal.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 12))
        return input
    }

    private func question(_ language: String) -> String {
        language.hasPrefix("zh") ? "\u{4ECA}\u{5929}\u{6709}\u{5565}\u{4E8B}" : "What's on today?"
    }

    @MainActor func testAssistantEmptyTypingAndAnswer() {
        for language in languages {
            let app = launch(language, ["-AWDAssistantRich"])
            let input = openAssistant(app)
            XCTAssertTrue(app.buttons["personal.suggest.today"].waitForExistence(timeout: 10))
            shot("30-assistant-empty", language, settle: 1.5)
            typeWhenFocused(input, question(language))
            shot("31-assistant-typed-keyboard", language)
            app.buttons["personal.send"].tap()
            XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 10))
            XCTAssertNotEqual(input.value as? String, question(language), "The field clears on send")
            shot("33-assistant-answer", language, settle: 1.5)
            app.terminate()
        }
    }

    @MainActor func testAssistantThinking() {
        for language in languages {
            let app = launch(language, ["-AWDAssistantSlow"])
            _ = openAssistant(app)
            let suggestion = app.buttons["personal.suggest.today"]
            XCTAssertTrue(suggestion.waitForExistence(timeout: 10)); suggestion.tap()
            XCTAssertTrue(app.descendants(matching: .any)["personal.thinking"].waitForExistence(timeout: 5))
            shot("32-assistant-thinking", language, settle: 1.2)
            shot("32b-assistant-thinking-long", language, settle: 8.5)
            app.terminate()
        }
    }

    @MainActor func testAssistantNotSentAndRetry() {
        for language in languages {
            let app = launch(language, ["-AWDAssistantFailOnce"])
            let input = openAssistant(app)
            typeWhenFocused(input, question(language))
            app.buttons["personal.send"].tap()
            let retry = app.buttons["personal.retrySend"]
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["personal.notSent"].exists)
            shot("39-assistant-not-sent", language)
            retry.tap()
            XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts["personal.notSent"].exists)
            shot("39b-assistant-retried", language)
            app.terminate()

            let refused = launch(language, ["-AWDAssistantFailReason"])
            let field = openAssistant(refused)
            typeWhenFocused(field, question(language))
            refused.buttons["personal.send"].tap()
            XCTAssertTrue(refused.buttons["personal.retrySend"].waitForExistence(timeout: 10))
            XCTAssertTrue(refused.staticTexts["personal.notSentReason"].exists)
            shot("39c-assistant-not-sent-reason", language)
            refused.terminate()
        }
    }

    @MainActor func testAssistantGate() {
        for language in languages {
            for (flag, name) in [("-AWDAssistantGate", "38g-assistant-gate-turn-on"), ("-AWDAssistantNoAccess", "38h-assistant-gate-no-access")] {
                let app = launch(language, [flag])
                let tab = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"])).firstMatch
                XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
                XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 10))
                XCTAssertFalse(app.textFields["personal.input"].waitForExistence(timeout: 3), "The gate hides the composer")
                shot(name, language, settle: 1)
                app.terminate()
            }
        }
    }

    @MainActor func testAccountSheet() {
        for language in languages {
            let app = launch(language, ["-AWDAccountSeed"])
            _ = openAssistant(app)
            app.buttons["personal.settings"].tap()
            XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 10))
            shot("50-settings-top", language, settle: 2)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
            shot("51-settings-middle", language)
            for _ in 0..<4 { app.swipeUp() }
            shot("52-settings-bottom", language)
            app.buttons["settings.close"].tap()
            XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 10))
            // The same sheet from Capture's header follows the phone too.
            let capture = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["camera", "camera.fill"])).firstMatch
            capture.tap()
            let settings = app.buttons["capture.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
            XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 10))
            shot("50c-settings-from-capture", language, settle: 2)
            app.terminate()
        }
    }

    /// A long German name and German labels; then the largest accessibility text size on both screens.
    @MainActor func testLongTextAndLargestType() {
        let long = launch("de", ["-AWDAccountSeed", "-AWDAccountName", "Maximiliane Alexandra von Hohenzollern-Sigmaringen"])
        _ = openAssistant(long)
        long.buttons["personal.settings"].tap()
        XCTAssertTrue(long.buttons["settings.close"].waitForExistence(timeout: 10))
        shot("70-settings-long-name", "de", settle: 2)
        long.terminate()

        let zhName = launch("zh-Hans", ["-AWDAccountSeed", "-AWDAccountName", "\u{6B27}\u{9633}\u{5A1C}\u{5A1C}\u{FF08}\u{5317}\u{4EAC}\u{5F8B}\u{5E08}\u{4E8B}\u{52A1}\u{6240}\u{9AD8}\u{7EA7}\u{5408}\u{4F19}\u{4EBA}\u{FF09}"])
        _ = openAssistant(zhName)
        zhName.buttons["personal.settings"].tap()
        XCTAssertTrue(zhName.buttons["settings.close"].waitForExistence(timeout: 10))
        shot("71-settings-long-chinese-name", "zh-Hans", settle: 2)
        zhName.terminate()

        for language in languages {
            let app = launch(language, ["-AWDAccountSeed", "-AWDAssistantRich", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
            let input = openAssistant(app)
            XCTAssertTrue(app.buttons["personal.suggest.today"].waitForExistence(timeout: 10))
            shot("72a-ax-assistant-empty", language, settle: 1.5)
            typeWhenFocused(input, question(language))
            shot("72b-ax-assistant-empty-keyboard", language)
            app.buttons["personal.send"].tap()
            XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 10))
            shot("72-ax-assistant-answer", language, settle: 1.5)
            app.buttons["personal.settings"].tap()
            XCTAssertTrue(app.buttons["settings.close"].waitForExistence(timeout: 10))
            shot("73-ax-settings-top", language, settle: 2)
            app.swipeUp()
            shot("74-ax-settings-scrolled", language)
            app.terminate()
        }
    }
}
