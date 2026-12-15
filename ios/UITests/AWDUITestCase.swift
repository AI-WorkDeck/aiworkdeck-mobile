// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Base class for the app's UI tests (dev-board#2343).
///
/// On the GitHub macOS runners XCTest sometimes loses track of a freshly launched app: the simulator starts it
/// (it has a pid and logs normally), but the test runner caches "No application process found matching pid …"
/// and `launch()` gives up after three minutes with "Application '…' does not have a process ID". Retrying the
/// whole test does not help much, because it costs the full timeout first.
///
/// `launchReady(_:)` retries only that launch step, once, and only for that exact issue:
/// - any other issue during launch (a crash on launch, a failed install, a timeout) is recorded as usual and fails the test;
/// - the retry is visible: a "launch retried" note in the log and as an attachment;
/// - if the second launch also has no process, that failure is recorded and the test fails.
class AWDUITestCase: XCTestCase {
    /// 0 = not launching, 1 = first attempt (the one issue may be absorbed), 2 = second attempt (nothing is absorbed).
    /// Internal so the self-test can drive it without launching the app.
    var launchAttempt = 0
    var lostProcess = false

    static let lostProcessMessage = "does not have a process ID"

    override func record(_ issue: XCTIssue) {
        if launchAttempt == 1, issue.compactDescription.contains(Self.lostProcessMessage) {
            lostProcess = true
            let note = "AWD launch retried: XCTest lost the launched app (\(issue.compactDescription))"
            print(note)
            let attachment = XCTAttachment(string: note)
            attachment.name = "launch retried"; attachment.lifetime = .keepAlways; add(attachment)
            return
        }
        super.record(issue)
    }

    /// `app.launch()` with one retry for the XCTest "no process ID" race described above.
    @MainActor func launchReady(_ app: XCUIApplication) {
        lostProcess = false
        launchAttempt = 1
        app.launch()
        launchAttempt = 0
        guard lostProcess else { return }
        app.terminate()
        launchAttempt = 2
        app.launch()
        launchAttempt = 0
    }

    /// Tap a text field, wait until it really has keyboard focus, then type. Typing right after the tap failed on CI
    /// with "Neither element nor any descendant has keyboard focus" while the keyboard was still coming up.
    @MainActor func typeWhenFocused(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 10) {
        element.tap()
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        let wait = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: element)], timeout: timeout)
        XCTAssertEqual(wait, .completed, "The field did not get keyboard focus in \(Int(timeout)) s")
        element.typeText(text)
    }
}
