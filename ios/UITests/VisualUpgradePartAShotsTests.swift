// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
import StoreKitTest

/// Pictures of the account-side and review screens for the visual upgrade, round 2 part A (dev-board#2528): privacy
/// notice, login, backup consent, subscription, top-up, pay-as-you-go, firm join / inbox / matter / sheets, calendar and
/// its event, the Assistant's report and copy sheets. Made-up data from the UI-test seeds and fixtures only.
///
/// Appearance comes from the simulator (`xcrun simctl ui <udid> appearance light|dark`); pass its name as
/// TEST_RUNNER_AWD_APPEARANCE. Every picture is an attachment named `<name>-<lang>-<appearance>`; with
/// TEST_RUNNER_AWD_SHOT_DIR set it is also written there. TEST_RUNNER_AWD_SHOT_LANGS picks the languages (default "en,zh-Hans").
final class VisualUpgradePartAShotsTests: AWDUITestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var appearance: String { env["AWD_APPEARANCE"] ?? "light" }
    private var languages: [String] { (env["AWD_SHOT_LANGS"] ?? "en,zh-Hans").split(separator: ",").map(String.init) }
    /// The language of the section being shot.
    private var lang = "en"
    private var zh: Bool { lang.hasPrefix("zh") }
    private var extra: [String] = []

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor private func shot(_ name: String, settle: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: settle)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(name)-\(lang)-\(appearance)"; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = env["AWD_SHOT_DIR"] {
            let folder = URL(fileURLWithPath: dir).appendingPathComponent(zh ? "zh-\(appearance)" : "\(lang)-\(appearance)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    /// A missing control is a failure (so CI shows it) but the section goes on to the next picture.
    @MainActor @discardableResult private func wait(_ e: XCUIElement, _ what: String, _ t: TimeInterval = 15) -> Bool {
        if e.waitForExistence(timeout: t) { return true }
        XCTFail("Missing \(what) (\(lang), \(appearance))"); return false
    }

    @MainActor @discardableResult private func tap(_ e: XCUIElement, _ what: String, _ t: TimeInterval = 15) -> Bool {
        guard wait(e, what, t) else { return false }
        for _ in 0..<6 where !e.isHittable { XCUIApplication().swipeUp(); Thread.sleep(forTimeInterval: 0.4) }
        if !e.isHittable { e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return true }
        e.tap(); return true
    }

    @MainActor private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        // -AWDNoRecordingRecovery: drafts left by RecordingFlowTests must not put a recovery alert over these shots
        // (and on first-run BackupConsentView a simultaneous alert causes UIKit to drop the sheet presentation).
        app.launchArguments = args + ["-AWDNoRecordingRecovery"] + extra + ["-AWDUITestLocale", lang, "-AppleLanguages", "(\(lang))", "-AppleLocale", zh ? "zh_CN" : (lang == "de" ? "de_DE" : "en_US")]
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        return app
    }

    /// Runs one section in every language of the run.
    @MainActor private func eachLanguage(_ section: () throws -> Void) rethrows {
        for language in languages { lang = language; try section() }
    }

    @MainActor private func tab(_ app: XCUIApplication, _ icons: [String]) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "identifier IN %@", icons + icons.map { $0 + ".fill" })).firstMatch
    }

    @MainActor private func hideKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        for label in ["Done", "完成", "Return", "return", "换行", "Fertig"] where app.keyboards.buttons[label].exists {
            app.keyboards.buttons[label].tap(); if !app.keyboards.firstMatch.exists { return }
        }
        app.swipeDown(velocity: .slow)
    }

    private let tsBase = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceDemoNames"]

    // MARK: 01-05 privacy notice and login

    @MainActor func test01LoginAndPrivacy() { eachLanguage {
        let app = launch(["-AWDLoginUITest", "-AWDPrivacyConsentUITest", "-appLocale", "system"])
        if wait(app.buttons["privacy.accept"], "privacy.accept") { shot("01-privacy-notice") }
        tap(app.buttons["privacy.accept"], "privacy.accept")
        guard wait(app.textFields["login.identity"], "login.identity") else { return }
        shot("02-login")
        if tap(app.buttons["login.language"], "login.language", 5) {
            shot("03-login-language-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.95)).tap()
        }
        typeWhenFocused(app.textFields["login.identity"], "13800007301")
        let password = app.secureTextFields["login.password"]
        password.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { password.tap() }
        password.typeText("synthetic-password")
        shot("04-login-filled")
        hideKeyboard(app)
        let submit = app.buttons["login.submit"]
        for _ in 0..<3 where !submit.isHittable { app.swipeUp() }
        submit.tap()
        if wait(app.staticTexts["login.error"], "login.error", 5) { shot("05-login-agreement-error") }
        tap(app.buttons["login.agree"], "login.agree", 3)
        shot("05b-login-agreed")
    }}

    // MARK: 35-37 assistant menu, report and copy sheets

    @MainActor func test02AssistantSheets() { eachLanguage {
        let app = launch(tsBase)
        guard tap(tab(app, ["bubble.left.and.bubble.right"]), "assistant tab", 20) else { return }
        let input = app.textFields["personal.input"]
        guard wait(input, "personal.input") else { return }
        typeWhenFocused(input, zh ? "今天有什么要处理的？" : "What needs attention today?")
        app.buttons["personal.send"].tap()
        guard wait(app.buttons["personal.copyMessage"], "personal.copyMessage") else { return }
        hideKeyboard(app)
        if tap(app.buttons["personal.actions"], "personal.actions") {
            shot("35-assistant-actions-menu")
            if tap(app.buttons["personal.reportConversation"], "reportConversation", 5) {
                let reason = app.descendants(matching: .any).matching(identifier: "personal.reportReason").firstMatch
                if wait(reason, "reportReason") {
                    shot("36-assistant-report-sheet")
                    reason.tap(); reason.typeText(zh ? "回答里的日期不对" : "The date in the answer is wrong")
                    shot("36b-assistant-report-typed")
                    tap(app.buttons["personal.reportSend"], "reportSend", 5)
                    if wait(app.staticTexts["personal.reportResponse"], "reportResponse", 10) { shot("36c-assistant-report-sent", settle: 1.5) }
                }
                tap(app.buttons["personal.reportClose"], "reportClose", 5)
            }
        }
        if tap(app.buttons["personal.actions"], "personal.actions") {
            if tap(app.buttons["personal.copyToProject"], "copyToProject", 5) {
                shot("37-assistant-copy-to-project", settle: 2.5)
                tap(app.buttons["personal.copy.close"], "copy close", 5)
            }
        }
    }}

    // MARK: 40-41 calendar

    @MainActor func test03Calendar() { eachLanguage {
        let app = launch(tsBase + ["-AWDCalendarRich"])
        guard tap(tab(app, ["calendar"]), "calendar tab", 20) else { return }
        let event = app.staticTexts["Review evidence checklist"]
        if wait(event, "calendar event") { shot("40-calendar", settle: 2) }
        if tap(app.buttons["calendar.actions"], "calendar.actions", 5) { shot("40e-calendar-menu"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap() }
        event.tap()
        if wait(app.staticTexts["evidence.pdf"], "event detail", 8) { shot("41-calendar-event-detail") }
        app.terminate()

        let empty = launch(tsBase + ["-AWDCalendarEmpty"])
        if tap(tab(empty, ["calendar"]), "calendar tab", 20) { shot("40c-calendar-empty", settle: 3) }
        empty.terminate()
        let gate = launch(tsBase + ["-AWDCalendarGate"])
        if tap(tab(gate, ["calendar"]), "calendar tab", 20) { shot("40d-calendar-gate", settle: 3) }
    }}

    // MARK: 54-58 sheets opened from the account sheet

    @MainActor func test04FromSettings() { eachLanguage {
        let app = launch(tsBase + ["-AWDAccountSeed", "-AWDPostpaidSeed"])
        guard tap(tab(app, ["bubble.left.and.bubble.right"]), "assistant tab", 20) else { return }
        guard tap(app.buttons["personal.settings"], "personal.settings") else { return }
        guard wait(app.buttons["settings.close"], "settings.close") else { return }
        if tap(app.buttons["settings.postpaid"], "settings.postpaid", 5) { shot("57b-postpaid-detail", settle: 2); tap(app.buttons["postpaid.close"], "postpaid.close", 5) }
        if tap(app.buttons["settings.subscription"], "settings.subscription", 5) { shot("56-subscription-from-settings", settle: 4); tap(app.buttons["subscription.close"], "subscription.close", 5) }
        let recharge = app.buttons[zh ? "充值" : "Top up"].firstMatch
        if tap(recharge, "recharge", 5) { shot("57-recharge-from-settings", settle: 3); tap(app.buttons["recharge.close"], "recharge.close", 5) }
        if tap(app.buttons["settings.backup"], "settings.backup", 5) { shot("55-backup-consent-from-settings", settle: 2); tap(app.buttons["backup.close"], "backup.close", 5) }
        if tap(app.buttons["settings.firm"], "settings.firm", 5) {
            shot("58-firm-join-from-settings", settle: 2)
            tap(app.buttons["firm.join.close"], "firm.join.close", 5)
        }
        let language = app.buttons["settings.language"]
        for _ in 0..<6 where !(language.exists && language.isHittable) { app.swipeUp() }
        if tap(language, "settings.language", 5) {
            shot("54-settings-language-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.08)).tap()
        }
        app.terminate()

        // The same sheets over Capture (its window is dark by function): they follow the phone.
        let capture = launch(tsBase + ["-AWDAccountSeed"])
        if tap(capture.buttons["capture.settings"], "capture.settings", 20), wait(capture.buttons["settings.close"], "settings.close") {
            if tap(capture.buttons["settings.subscription"], "settings.subscription", 5) { shot("56c-subscription-from-capture", settle: 4) }
        }
    }}

    // MARK: 60-68 firm reviews (fixture)

    @MainActor func test05Firm() { eachLanguage {
        let app = launch(["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDFirmUITest", "-AWDFirmFixture"])
        guard tap(app.buttons["capture.settings"], "capture.settings", 20) else { return }
        guard tap(app.buttons["settings.firm"], "settings.firm") else { return }
        while app.buttons["firm.leave"].waitForExistence(timeout: 3) { app.buttons["firm.leave"].firstMatch.tap() }
        let link = app.textFields["firm.join.link"]
        guard wait(link, "firm.join.link") else { return }
        typeWhenFocused(link, "https://aifirm.aiworkdeck.com/all")
        app.buttons["firm.join.connect"].tap()
        if wait(app.staticTexts["firm.join.status"], "firm.join.status") { hideKeyboard(app); shot("60-firm-join-connected") }
        tap(app.buttons["firm.join.close"], "firm.join.close")
        tap(app.buttons["settings.close"], "settings.close", 5)
        guard tap(tab(app, ["doc.text", "text.document"]), "reviews tab") else { return }
        let review = app.buttons["firm.row.mtr-review"]
        guard wait(review, "firm.row.mtr-review") else { return }
        shot("61-firm-inbox", settle: 2)
        review.tap()
        shot("62-firm-matter", settle: 2.5)
        app.swipeUp(); shot("63-firm-matter-scrolled")
        if tap(app.buttons["firm.reply"], "firm.reply", 5) {
            shot("64-firm-reply-sheet", settle: 2)
            tap(app.buttons["firm.reply.close"], "firm.reply.close", 5)
        }
        if tap(app.buttons["firm.signoff"], "firm.signoff", 5) {
            shot("65-firm-signoff-sheet", settle: 2)
            for id in ["firm.signoff.conflicts", "firm.signoff.engagement", "firm.signoff.reviewed"] { tap(app.buttons[id], id, 3) }
            shot("65b-firm-signoff-ready")
            tap(app.buttons["firm.signoff.close"], "firm.signoff.close", 5)
        }
        if tap(app.buttons["firm.more"], "firm.more", 5) {
            shot("66-firm-more-menu")
            let edit = app.buttons[zh ? "小修改" : "Small fix"].firstMatch
            if tap(edit, "edit", 3) { shot("66b-firm-edit-sheet", settle: 2); tap(app.buttons["firm.edit.close"], "firm.edit.close", 5) }
        }
        for _ in 0..<3 { app.swipeUp() }
        if tap(app.buttons["firm.conversation"], "firm.conversation", 5) { shot("68-firm-conversation", settle: 1.5); tap(app.buttons["firm.conversation.close"], "conversation close", 5) }
        // Duo puts the native back control in its side toolbar without a nav-bar label.
        let sideBack = app.buttons["BackButton"]
        if sideBack.exists {
            sideBack.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            let back = app.navigationBars.buttons.firstMatch
            if back.exists { back.tap() }
        }
        if tap(app.buttons["firm.row.mtr-call"], "firm.row.mtr-call", 8) { shot("67-firm-call-request", settle: 2) }
    }}

    // MARK: 70-75 subscription, top-up, backup consent

    @MainActor func test06Subscription() throws { try eachLanguage {
        let session = try SKTestSession(configurationFileNamed: "Workdeck")
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        session.storefront = zh ? "CHN" : "USA"; session.locale = Locale(identifier: zh ? "zh_CN" : "en_US")
        let app = launch(["-AWDSubscriptionUITest"])
        if wait(app.buttons["subscription.buy"], "subscription.buy", 20) { shot("70-subscription", settle: 2) }
        let recharge = launch(["-AWDSubscriptionUITest", "-AWDRechargeUITest"])
        if wait(recharge.buttons["recharge.buy"], "recharge.buy", 20) { shot("75-recharge", settle: 2) }
        session.storefront = "HKG"
        let missing = launch(["-AWDSubscriptionUITest", "-AWDSubscriptionMissingProduct"])
        if wait(missing.staticTexts["subscription.unavailable"], "subscription.unavailable", 20) { shot("71-subscription-unavailable") }
        missing.terminate()
    }}

    @MainActor func test07BackupConsent() { eachLanguage {
        let app = launch(["-AWDWorkspaceUITest", "-AWDConsentUITest"])
        if wait(app.buttons["backup.decline"], "backup.decline") { shot("72-backup-consent-first-run", settle: 2) }
        let failing = launch(["-AWDWorkspaceUITest", "-AWDConsentUITest", "-AWDConsentFailureUITest"])
        if tap(failing.buttons["backup.decline"], "backup.decline") { shot("73-backup-consent-failure", settle: 2) }
    }}

    /// German labels and the largest accessibility text size on login, calendar and the firm matter.
    @MainActor func test08LongTextAndLargestType() {
        lang = "de"
        let login = launch(["-AWDLoginUITest", "-AWDPrivacyConsentUITest"])
        if wait(login.buttons["privacy.accept"], "privacy.accept") { shot("80-de-privacy-notice") }
        tap(login.buttons["privacy.accept"], "privacy.accept")
        if wait(login.textFields["login.identity"], "login.identity") { shot("81-de-login") }
        login.terminate()
        lang = "zh-Hans"
        extra = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        defer { extra = [] }
        let ax = launch(["-AWDLoginUITest"])
        if wait(ax.textFields["login.identity"], "login.identity") { shot("82-ax-login") }
        ax.terminate()
        let cal = launch(tsBase + ["-AWDCalendarRich"])
        if tap(tab(cal, ["calendar"]), "calendar tab", 20) { shot("83-ax-calendar", settle: 2) }
        cal.terminate()
        let firm = launch(["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDFirmUITest", "-AWDFirmFixture"])
        guard tap(firm.buttons["capture.settings"], "capture.settings", 20), tap(firm.buttons["settings.firm"], "settings.firm") else { return }
        while firm.buttons["firm.leave"].waitForExistence(timeout: 3) { firm.buttons["firm.leave"].firstMatch.tap() }
        let link = firm.textFields["firm.join.link"]
        guard wait(link, "firm.join.link") else { return }
        typeWhenFocused(link, "https://aifirm.aiworkdeck.com/all")
        firm.buttons["firm.join.connect"].tap()
        _ = wait(firm.staticTexts["firm.join.status"], "firm.join.status")
        tap(firm.buttons["firm.join.close"], "firm.join.close")
        tap(firm.buttons["settings.close"], "settings.close", 5)
        guard tap(tab(firm, ["doc.text", "text.document"]), "reviews tab") else { return }
        if wait(firm.buttons["firm.row.mtr-review"], "firm.row.mtr-review") { shot("84-ax-firm-inbox", settle: 2) }
        tap(firm.buttons["firm.row.mtr-review"], "firm.row.mtr-review")
        shot("85-ax-firm-matter", settle: 2.5)
    }
}

