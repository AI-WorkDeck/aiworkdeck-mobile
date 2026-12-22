// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// The assistants area (dev-board#2588) against a made-up computer that answers with the contract fixture.
/// AWD_LANGUAGE and AWD_APPEARANCE (as in AssistantShotsTests) choose what the attached pictures show.
final class AssistantsAreaTests: AWDUITestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    @MainActor private func open(_ extra: [String] = [], language: String? = nil) throws -> XCUIApplication {
        continueAfterFailure = false
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "assistants", withExtension: "json"))
        let json = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(contentsOf: url)))
        let app = XCUIApplication()
        app.launchArguments = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDAssistantsUITest",
                               "-AWDUITestLocale", language ?? environment["AWD_LANGUAGE"] ?? "zh-Hans"] + extra
        app.launchEnvironment["AWDAssistantsFixture"] = String(decoding: json, as: UTF8.self)
        launchReady(app)
        let tab = app.buttons.containing(NSPredicate(format: "identifier IN %@", ["bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"])).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
        return app
    }

    @MainActor private func picture(_ name: String) {
        // Whatever is still arriving or leaving comes to rest first.
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = [name, environment["AWD_LANGUAGE"] ?? "zh-Hans", environment["AWD_APPEARANCE"] ?? "light"].joined(separator: "-")
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func tap(_ element: XCUIElement, timeout: TimeInterval = 12) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout)); element.tap()
    }

    @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// On the foldable the system puts the back button beside the page instead of in a navigation bar.
    @MainActor private func back(_ app: XCUIApplication) {
        let side = app.buttons["BackButton"]
        tap(side.waitForExistence(timeout: 3) ? side : app.navigationBars.buttons.firstMatch)
    }

    /// 0 chat, 1 instructions, 2 decisions; by position, so it works in every language.
    @MainActor private func select(_ app: XCUIApplication, tab: Int) { tap(app.segmentedControls.firstMatch.buttons.element(boundBy: tab)) }

    @MainActor func testAcceptADecision() throws {
        let app = try open()
        XCTAssertTrue(element(app, "assistants.row.1").waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "assistants.personal").exists)
        picture("list")
        tap(element(app, "assistants.row.1"))
        select(app, tab: 1)
        XCTAssertTrue(element(app, "assistants.tasks").waitForExistence(timeout: 12))
        picture("tasks")
        select(app, tab: 2)
        XCTAssertTrue(element(app, "assistants.entry.201").waitForExistence(timeout: 12))
        picture("decisions")
        tap(element(app, "assistants.entry.201"))
        XCTAssertTrue(app.buttons["assistants.accept"].waitForExistence(timeout: 12))
        picture("decision")
        app.buttons["assistants.accept"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        picture("accept")
        // The confirming button, not Cancel, in either order.
        let cancel = ["取消", "Cancel", "إلغاء"]
        tap(alert.buttons.matching(NSPredicate(format: "NOT (label IN %@)", cancel)).firstMatch)
        XCTAssertTrue(element(app, "assistants.decided").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["assistants.undo"].exists, "An accepted entry cannot be taken back")
        picture("decided")
        back(app)
        XCTAssertTrue(element(app, "assistants.entry.203").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "assistants.entry.201").exists)
    }

    /// Right to left on a phone set to another language: the pages and the confirmation read from the right.
    @MainActor func testArabicReadsFromTheRight() throws {
        let app = try open(language: "ar")
        let row = element(app, "assistants.row.1")
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        picture("rtl-list")
        row.tap()
        XCTAssertTrue(app.buttons["assistants.opener.1"].waitForExistence(timeout: 12))
        picture("rtl-openers")
        select(app, tab: 2)
        tap(element(app, "assistants.entry.201"))
        tap(app.buttons["assistants.accept"])
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 8))
        picture("rtl-accept")
    }

    @MainActor func testIgnoreCanBeUndoneAndRevisionsNeedTheComputer() throws {
        let app = try open()
        tap(element(app, "assistants.row.1"))
        select(app, tab: 2)
        tap(element(app, "assistants.entry.203"))
        XCTAssertTrue(app.buttons["assistants.accept"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["assistants.accept"].isEnabled)
        picture("revision")
        back(app)
        tap(element(app, "assistants.entry.202"))
        XCTAssertTrue(app.buttons["assistants.ignore"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["assistants.accept"].exists)
        picture("failed")
        back(app)
        tap(element(app, "assistants.entry.201"))
        tap(app.buttons["assistants.ignore"])
        tap(app.buttons["assistants.undo"])
        XCTAssertTrue(app.buttons["assistants.accept"].waitForExistence(timeout: 8))
    }

    @MainActor func testARefusedDecisionGoesBack() throws {
        let app = try open(["-AWDAssistantsRefuse"])
        tap(element(app, "assistants.row.1"))
        select(app, tab: 2)
        tap(element(app, "assistants.entry.201"))
        tap(app.buttons["assistants.ignore"])
        XCTAssertTrue(element(app, "assistants.saveFailed").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["assistants.accept"].isEnabled)
    }

    @MainActor func testAMessageIsAnswered() throws {
        let app = try open()
        tap(element(app, "assistants.row.1"))
        XCTAssertTrue(app.buttons["assistants.opener.1"].waitForExistence(timeout: 12))
        picture("openers")
        app.buttons["assistants.opener.1"].tap()
        XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 15))
        XCTAssertFalse(element(app, "assistants.working").exists)
        picture("answer")
    }

    /// A turn that failed: the reason once, on its own line, and the line above for what only the computer still has.
    @MainActor func testAFailedTurnSaysWhyOnce() throws {
        let app = try open(["-AWDAssistantsFailed"])
        tap(element(app, "assistants.row.1"))
        XCTAssertTrue(element(app, "assistants.chat.failure").waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "assistants.chat.earlier").exists)
        XCTAssertEqual(app.buttons.matching(identifier: "personal.copyMessage").count, 1, "The reason is not an answer")
        picture("no-balance")
    }

    @MainActor func testWorkingCanBeStopped() throws {
        let app = try open(["-AWDAssistantsSlow"])
        tap(element(app, "assistants.row.1"))
        tap(app.buttons["assistants.opener.1"])
        XCTAssertTrue(element(app, "assistants.working").waitForExistence(timeout: 12))
        picture("working")
        tap(app.buttons["assistants.stop"])
        XCTAssertTrue(element(app, "assistants.working").waitForNonExistence(timeout: 12))
    }

    @MainActor func testAQuestionIsAnsweredWithATap() throws {
        let app = try open(["-AWDAssistantsQuestion"])
        tap(element(app, "assistants.row.1"))
        tap(app.buttons["assistants.opener.2"])
        XCTAssertTrue(app.buttons["assistants.option.approve"].waitForExistence(timeout: 12))
        picture("question")
        app.buttons["assistants.option.approve"].tap()
        XCTAssertTrue(app.buttons["personal.copyMessage"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["assistants.option.approve"].exists)
    }

    @MainActor func testTheComputerIsAway() throws {
        let app = try open(["-AWDAssistantsOffline"])
        XCTAssertTrue(element(app, "assistants.notice").waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "assistants.row.1").exists, "The last list stays")
        picture("offline")
        tap(element(app, "assistants.row.1"))
        XCTAssertTrue(element(app, "assistants.notice").waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["assistants.send"].isEnabled)
        picture("offline-chat")
        back(app)
        tap(element(app, "assistants.personal"))
        XCTAssertTrue(app.textFields["personal.input"].waitForExistence(timeout: 12))
        picture("personal")
    }

    @MainActor func testNotAvailableIsTheCloudAssistant() throws {
        let app = try open(["-AWDAssistantsDisabled"])
        XCTAssertTrue(app.textFields["personal.input"].waitForExistence(timeout: 12))
        XCTAssertFalse(element(app, "assistants.personal").exists)
    }
}
