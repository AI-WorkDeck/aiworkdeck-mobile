// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// The launch retry must absorb only XCTest's "no process ID" issue, only on the first attempt (dev-board#2343).
/// No app is launched here: the issues are recorded directly.
final class AWDUITestCaseSelfTests: AWDUITestCase {
    private func issue(_ text: String) -> XCTIssue { XCTIssue(type: .assertionFailure, compactDescription: text) }

    func testFirstAttemptAbsorbsOnlyTheLostProcessIssue() {
        launchAttempt = 1
        record(issue("Application 'com.example.selftest' does not have a process ID"))
        launchAttempt = 0
        XCTAssertTrue(lostProcess, "The lost-process issue on the first attempt is absorbed and marks a retry")
    }

    func testACrashOnLaunchIsNeverAbsorbed() {
        XCTExpectFailure("A crash during launch must fail the test, never trigger the retry")
        launchAttempt = 1
        record(issue("Application 'com.example.selftest' crashed in Workdeck"))
        launchAttempt = 0
        XCTAssertFalse(lostProcess)
    }

    func testSecondAttemptIsNeverAbsorbed() {
        XCTExpectFailure("If the second launch also has no process, the test fails")
        launchAttempt = 2
        record(issue("Application 'com.example.selftest' does not have a process ID"))
        launchAttempt = 0
    }

    func testOutsideALaunchNothingIsAbsorbed() {
        XCTExpectFailure("Outside launchReady the same message is an ordinary failure")
        record(issue("Application 'com.example.selftest' does not have a process ID"))
        XCTAssertFalse(lostProcess)
    }
}
