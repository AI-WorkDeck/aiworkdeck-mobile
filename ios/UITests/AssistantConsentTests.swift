// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// The page the user reads before the Assistant is turned on (dev-board#3076). Made-up data from the UI-test seeds only.
/// No explicit terminate between launches (dev-board#2343, see PersonalWorkspaceFlowTests): the next launch replaces the running app.
/// With TEST_RUNNER_AWD_SHOT_DIR set, `testShots` also writes its pictures there; TEST_RUNNER_AWD_SHOT_LANGS picks the languages.
final class AssistantConsentTests: AWDUITestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private static let largest = "UICTContentSizeCategoryAccessibilityXXXL"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor private func openConsent(_ language: String, region: String, type: String? = nil, failing attempt: Int = 0) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceDemoNames", "-AWDNoRecordingRecovery", "-AWDAssistantGate",
                               "-AWDAssistantSettingsFail", String(attempt), "-accountRegion", region, "-AWDUITestLocale", language, "-AppleLanguages", "(\(language))"]
            + (type.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        launchReady(app)
        openAssistant(app)
        turnOn(app)
        return app
    }

    @MainActor private func openAssistant(_ app: XCUIApplication) {
        let tab = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"])).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
    }

    @MainActor private func openReconfirmation(failing attempt: Int = 0, latestOnly: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceDemoNames", "-AWDNoRecordingRecovery", "-AWDAssistantReconfirm",
                               "-AWDAssistantSettingsFail", String(attempt), "-accountRegion", "cn", "-AWDUITestLocale", "zh-Hans", "-AppleLanguages", "(zh-Hans)"]
            + (latestOnly ? ["-AWDAssistantLatestOnly"] : [])
        launchReady(app)
        openAssistant(app)
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForExistence(timeout: 12))
        return app
    }

    @MainActor private func turnOn(_ app: XCUIApplication) {
        let button = app.buttons["personal.turnOn"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        for _ in 0..<4 where !button.isHittable { app.swipeUp() }
        button.tap()
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForExistence(timeout: 8))
    }

    @MainActor private func scrollToPolicy(_ app: XCUIApplication) {
        let policy = app.buttons["assistantConsent.privacy"]
        let agree = app.buttons["assistantConsent.agree"]
        for _ in 0..<12 where !policy.exists || policy.frame.maxY > agree.frame.minY { app.swipeUp() }
        XCTAssertTrue(policy.isHittable); XCTAssertLessThanOrEqual(policy.frame.maxY, agree.frame.minY)
    }

    @MainActor func testEachSiteNamesItsProcessorAndBothAnswersCloseThePage() {
        for (region, other) in [("cn", "intl"), ("intl", "cn")] {
            let app = openConsent("en", region: region)
            for part in ["content", "processor." + region, "billing", "off"] {
                XCTAssertTrue(app.staticTexts["personal.assistantConsent." + part].exists, part)
            }
            XCTAssertFalse(app.staticTexts["personal.assistantConsent.processor." + other].exists)
            app.buttons["assistantConsent.decline"].tap()
            XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForNonExistence(timeout: 8))
            turnOn(app)
            app.buttons["assistantConsent.agree"].tap()
            XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForNonExistence(timeout: 8))
        }
    }

    @MainActor func testButtonsStayInReachAtTheLargestTextSize() {
        let app = openConsent("de", region: "intl", type: Self.largest)
        XCTAssertTrue(app.buttons["assistantConsent.agree"].isHittable)
        XCTAssertTrue(app.buttons["assistantConsent.decline"].isHittable)
        scrollToPolicy(app)
        XCTAssertTrue(app.buttons["assistantConsent.agree"].isHittable)
    }

    @MainActor func testAFailureIsShownWhereTheAssistantIsTurnedOnAndCanBeTriedAgain() {
        let app = openConsent("en", region: "intl", failing: 1)
        app.buttons["assistantConsent.agree"].tap()
        XCTAssertTrue(app.buttons["personal.gateRetry"].waitForExistence(timeout: 8))
        if let folder = env["AWD_SHOT_DIR"] { shot("gate-error", folder) }
        app.buttons["personal.gateRetry"].tap()
        XCTAssertTrue(app.buttons["personal.gateRetry"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.textFields["personal.input"].exists || app.textViews["personal.input"].exists, "Retry reads the state, it never agrees for the user")
        turnOn(app)
        app.buttons["assistantConsent.agree"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["personal.input"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testTappingAgreeTwiceSendsOneAnswer() {
        // A second answer would fail and leave its error on the page.
        let app = openConsent("en", region: "intl", failing: 2)
        app.buttons["assistantConsent.agree"].doubleTap()
        XCTAssertTrue(app.descendants(matching: .any)["personal.input"].firstMatch.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["Retry"].exists)
    }

    @MainActor func testOldConsentCanWaitFailConfirmAndThenStaysConfirmed() {
        let app = openReconfirmation(failing: 1)
        app.buttons["assistantConsent.decline"].tap()
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["personal.input"].firstMatch.waitForExistence(timeout: 8), "Before latest-only mode, declining keeps the assistant usable")

        app.buttons["camera"].tap(); openAssistant(app)
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForExistence(timeout: 8), "The next visit asks again")
        app.buttons["assistantConsent.agree"].tap()
        XCTAssertTrue(app.buttons["personal.gateRetry"].waitForExistence(timeout: 8), "A failed confirmation is shown without changing the old consent")
        XCTAssertTrue(app.descendants(matching: .any)["personal.input"].firstMatch.exists)

        app.buttons["camera"].tap(); openAssistant(app)
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForExistence(timeout: 8))
        if let folder = env["AWD_SHOT_DIR"] { shot("reconfirm-before-success", folder) }
        app.buttons["assistantConsent.agree"].tap()
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["personal.gateRetry"].waitForNonExistence(timeout: 8))

        app.buttons["camera"].tap(); openAssistant(app)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.buttons["assistantConsent.agree"].exists, "A successful confirmation does not prompt on later visits")
        XCTAssertTrue(app.descendants(matching: .any)["personal.input"].firstMatch.exists)
    }

    @MainActor func testOldConsentCanStillTurnOffInLatestOnlyMode() {
        let app = openReconfirmation(latestOnly: true)
        app.buttons["assistantConsent.decline"].tap()
        XCTAssertTrue(app.buttons["assistantConsent.agree"].waitForNonExistence(timeout: 8))
        app.buttons["personal.actions"].tap()
        let off = app.buttons["personal.turnOffAssistant"]
        XCTAssertTrue(off.waitForExistence(timeout: 8)); off.tap()
        XCTAssertTrue(app.buttons["personal.turnOn"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["assistantConsent.agree"].exists)
    }

    @MainActor func testShots() throws {
        guard let folder = env["AWD_SHOT_DIR"] else { throw XCTSkip("Only with AWD_SHOT_DIR") }
        for language in (env["AWD_SHOT_LANGS"] ?? "en,zh-Hans").split(separator: ",").map(String.init) {
            for (size, type) in [("normal", nil), ("largest", Self.largest)] as [(String, String?)] {
                let app = openConsent(language, region: language == "zh-Hans" ? "cn" : "intl", type: type)
                shot("\(language)-\(size)-1", folder)
                scrollToPolicy(app)
                shot("\(language)-\(size)-2", folder)
            }
        }
    }

    @MainActor private func shot(_ name: String, _ folder: String) {
        Thread.sleep(forTimeInterval: 1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
