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
        // Reset even when a recorded failure unwinds out of launch() (continueAfterFailure = false).
        defer { launchAttempt = 0 }
        launchAttempt = 1
        app.launch()
        guard lostProcess else { return }
        app.terminate()
        launchAttempt = 2
        app.launch()
    }

    /// Set the device orientation; for a landscape orientation, wait until the app's window really is landscape.
    /// On the iPhone Duo simulator XCUIDevice changes the device orientation but never rotates the interface, so a
    /// landscape check could only fail with a misleading "control did not reach its visible state". Skip with the
    /// real reason instead (dev-board#2390). Landscape is covered on iPhone, and on Duo by hand before release.
    @MainActor func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation, timeout: TimeInterval = 8) throws {
        XCUIDevice.shared.orientation = orientation
        guard orientation.isLandscape else { return }
        let window = app.windows.firstMatch
        let wide = NSPredicate { _, _ in let f = window.frame; return f.width > f.height }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: wide, object: window)], timeout: timeout)
        if result != .completed {
            throw XCTSkip("The interface did not rotate to landscape within \(Int(timeout)) s on this simulator (the iPhone Duo simulator does not rotate the interface with XCUIDevice.orientation); landscape is checked on iPhone. dev-board#2390")
        }
    }

    /// Tap a text field, wait until it really has keyboard focus, then type. Typing right after the tap failed on CI
    /// with "Neither element nor any descendant has keyboard focus" while the keyboard was still coming up.
    /// 20 s: on the CI runners a single XCTest idle check can take about 6 s (dev-board#2343 run 5).
    @MainActor func typeWhenFocused(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 20) {
        element.tap()
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        let wait = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: element)], timeout: timeout)
        XCTAssertEqual(wait, .completed, "The field did not get keyboard focus in \(Int(timeout)) s")
        element.typeText(text)
    }
}
