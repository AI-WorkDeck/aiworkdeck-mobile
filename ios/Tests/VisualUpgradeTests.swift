// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// Visual upgrade round 1 (dev-board#2528): avatar initials, usage bar fill, balance figure, account restore, language.
final class VisualUpgradeTests: XCTestCase {

    // MARK: Avatar initials (spec 2.1)

    func testChineseNamesShowTheirLastTwoCharacters() {
        XCTAssertEqual(AvatarInitials.of("张三"), "张三")
        XCTAssertEqual(AvatarInitials.of("王小明"), "小明")
        XCTAssertEqual(AvatarInitials.of("欧阳娜娜"), "娜娜")
        XCTAssertEqual(AvatarInitials.of("陆"), "陆")
        XCTAssertEqual(AvatarInitials.of(" 陆律师 "), "律师")
        XCTAssertEqual(AvatarInitials.of("阿依古丽·买买提"), "买提")
    }

    func testOtherNamesShowFirstLettersOfFirstAndLastWord() {
        XCTAssertEqual(AvatarInitials.of("Ada Lovelace"), "AL")
        XCTAssertEqual(AvatarInitials.of("ada"), "A")
        XCTAssertEqual(AvatarInitials.of("Jean-Luc  de la Picard"), "JP")
        XCTAssertEqual(AvatarInitials.of("élodie martin"), "ÉM")
        XCTAssertEqual(AvatarInitials.of("Counsel Lu"), "CL")
    }

    func testEmptyPhoneAndEmailGiveTheGlyph() {
        for value in [nil, "", "   ", "13800007301", "138 0000 7301", "+86 138-0000-7301", "138****7301", "someone@example.com"] {
            XCTAssertNil(AvatarInitials.of(value), String(describing: value))
        }
    }

    func testAccountNameSkipsPhoneAndEmail() {
        let phoneOnly = AccountUser(id: 1, username: "13800007301", displayName: "13800007301", avatarUrl: "", role: "USER")
        XCTAssertNil(phoneOnly.personalName)
        let named = AccountUser(id: 1, username: "13800007301", displayName: "王小明", avatarUrl: "", role: "USER")
        XCTAssertEqual(named.personalName, "王小明")
        let emailUser = AccountUser(id: 1, username: "ada", displayName: "a@b.com", avatarUrl: "", role: "USER")
        XCTAssertEqual(emailUser.personalName, "ada")
    }

    func testAvatarAddressIsAbsoluteOrResolvedAgainstTheAccountHost() {
        func user(_ url: String) -> AccountUser { AccountUser(id: 1, username: "", displayName: "", avatarUrl: url, role: "USER") }
        XCTAssertNil(user("").avatarURL)
        XCTAssertNil(user("not a url").avatarURL)
        XCTAssertNil(user("file:///etc/passwd").avatarURL)
        XCTAssertEqual(user("https://cdn.example.com/a.png").avatarURL?.absoluteString, "https://cdn.example.com/a.png")
        XCTAssertEqual(user("/files/avatar/1.png").avatarURL?.host, Backend.baseURL.host)
    }

    // MARK: Usage bar and balance (spec 2.4, 4)

    @MainActor func testUsageBarFill() {
        XCTAssertNil(UsageBar.fillWidth(nil, width: 300))
        XCTAssertNil(UsageBar.fillWidth(0, width: 300))
        XCTAssertEqual(UsageBar.fillWidth(0.000_001, width: 300), 2, "A used value above zero shows at least 2 pt")
        XCTAssertEqual(UsageBar.fillWidth(0.5, width: 300), 150)
        XCTAssertEqual(UsageBar.fillWidth(1.7, width: 300), 300)
        XCTAssertEqual(SettingsView.fraction(22, 20_000)!, 0.0011, accuracy: 1e-9)
        XCTAssertNil(SettingsView.fraction(5, 0))
    }

    @MainActor func testBalanceFigureKeepsTheContractTextAndSplitsOnlyTheSign() {
        for (cents, currency) in [(Int64(1_091_423), "CNY"), (-1250, "CNY"), (5, "USD"), (0, "CNY")] {
            let text = SettingsView.formatAmount(cents: cents, currency: currency)
            let figure = SettingsView.figure(text)
            XCTAssertEqual(String(figure.characters), text)
            XCTAssertEqual(figure.runs.count, 2, text)
            XCTAssertEqual(String(figure.characters[figure.runs.first!.range]), currency == "USD" ? "$" : "¥")
        }
    }

    /// Subscription use is money in the balance's own currency on every phone app (dev-board#2911).
    @MainActor func testSubscriptionUsageIsMoney() {
        XCTAssertEqual(SettingsView.usageCaption(used: 18_600, limit: 20_000, currency: "CNY"), "¥186.00 / ¥200.00")
        XCTAssertEqual(SettingsView.usageCaption(used: 22, limit: 74_500, currency: "USD"), "$0.22 / $745.00")
        // dev-board#2991：国际站 Pro 没有每周上限，两个数相同，「每周」那一行不显示
        XCTAssertTrue(SettingsView.hasWeeklyLimit(monthly: 74_500, weekly: 20_000))
        XCTAssertTrue(SettingsView.hasWeeklyLimit(monthly: 10_000, weekly: 2_700))
        XCTAssertFalse(SettingsView.hasWeeklyLimit(monthly: 2_000, weekly: 2_000))
        XCTAssertTrue(SettingsView.hasWeeklyLimit(monthly: 0, weekly: 2_700))
        XCTAssertFalse(SettingsView.hasWeeklyLimit(monthly: 2_000, weekly: 0))
    }

    // MARK: Account after a relaunch (spec 4, code-map 5.3)

    @MainActor func testRestoredSessionFetchesTheAccountWithoutBlocking() async {
        let model = AppModel()
        model.currentSession = { "stored-session" }
        let gate = AsyncGate()
        model.accountFetcher = { session, _ in
            XCTAssertEqual(session, "stored-session")
            await gate.wait()
            return AccountUser(id: 42, username: "13800007301", displayName: "王小明", avatarUrl: "https://cdn.example.com/a.png", role: "USER")
        }
        let task = model.restoreSession()
        XCTAssertNotNil(task)
        // Signed in at once with the empty placeholder: the interface does not wait for the network.
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.account?.id, 0)
        await gate.open()
        await task?.value
        XCTAssertEqual(model.account?.id, 42)
        XCTAssertEqual(model.account?.displayName, "王小明")
        XCTAssertEqual(model.account?.username, "13800007301")
        XCTAssertEqual(model.account?.avatarUrl, "https://cdn.example.com/a.png")
    }

    @MainActor func testFailedAccountFetchKeepsTheSessionAndThePlaceholder() async {
        let model = AppModel()
        model.currentSession = { "stored-session" }
        model.accountFetcher = { _, _ in throw URLError(.notConnectedToInternet) }
        await model.restoreSession()?.value
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.account?.id, 0)
    }

    @MainActor func testNoSessionMeansNoAccountAndNoRequest() async {
        let model = AppModel()
        model.currentSession = { nil }
        model.accountFetcher = { _, _ in XCTFail("No session, no request"); throw URLError(.badURL) }
        XCTAssertNil(model.restoreSession())
        XCTAssertNil(model.account)
        await model.refreshAccount()
        XCTAssertNil(model.account)
    }

    @MainActor func testALateAnswerForAnotherSessionIsDropped() async {
        let model = AppModel()
        var session: String? = "first"
        model.currentSession = { session }
        model.accountFetcher = { _, _ in
            session = "second"
            return AccountUser(id: 7, username: "u", displayName: "First person", avatarUrl: "", role: "USER")
        }
        await model.restoreSession()?.value
        XCTAssertEqual(model.account?.id, 0)
    }

    @MainActor func testOpeningTheSheetRefreshesAnAccountThatIsAlreadyFilled() async {
        let model = AppModel()
        model.currentSession = { "s" }
        model.account = AccountUser(id: 9, username: "u", displayName: "Old", avatarUrl: "", role: "USER")
        model.accountFetcher = { _, _ in AccountUser(id: 9, username: "u", displayName: "New", avatarUrl: "", role: "USER") }
        await model.refreshAccount()
        XCTAssertEqual(model.account?.displayName, "New")
    }

    // MARK: Language (spec 6)

    @MainActor func testForegroundFollowsAPhoneLanguageChangeUnlessTheUserChose() {
        let suite = "vu-language-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let savedLanguages = L10n.systemLanguages, savedLocale = L10n.locale, savedPreference = L10n.preference
        defer { L10n.systemLanguages = savedLanguages; L10n.locale = savedLocale; L10n.preference = savedPreference }

        L10n.systemLanguages = { ["en-US", "zh-Hans-CN"] }
        L10n.apply(region: .cn, defaults: defaults)
        XCTAssertEqual(L10n.locale, "en", "Primary phone language English: English, even with a Chinese region")
        L10n.systemLanguages = { ["zh-Hans-CN", "en-US"] }
        L10n.apply(region: .cn, defaults: defaults)
        XCTAssertEqual(L10n.locale, "zh-Hans", "Re-resolving picks up the new phone language")

        defaults.set("en", forKey: L10n.defaultsKey)
        L10n.apply(region: .cn, defaults: defaults)
        XCTAssertEqual(L10n.locale, "en", "A stored in-app choice wins over a Chinese phone")
    }
}

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
