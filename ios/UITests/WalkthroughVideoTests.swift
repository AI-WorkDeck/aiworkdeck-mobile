// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Single-launch, human-paced zh-Hans operation walkthrough for dev-board#2528 video recording.
///
/// Runs inside `xcrun simctl io <udid> recordVideo` on CI (iPhone and iPhone Duo, Light and Dark).
/// Every screen transition uses native iOS animations with zero jump cuts; synthetic UI-test seeds only.
final class WalkthroughVideoTests: AWDUITestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private let baseArgs = [
        "-AWDWorkspaceUITest",
        "-AWDPersonalUITest",
        "-AWDWorkspaceDemoNames",
        "-AWDAccountSeed",
        "-AWDAssistantRich",
        "-AWDCalendarRich",
        "-AWDNoRecordingRecovery",
        "-AWDUITestLocale", "zh-Hans",
        "-AppleLanguages", "(zh-Hans)",
        "-AppleLocale", "zh_Hans_CN",
    ]

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - Helpers

    @MainActor private func tab(_ app: XCUIApplication, _ icons: [String]) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "identifier IN %@", icons + icons.map { $0 + ".fill" })).firstMatch
    }

    @MainActor private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    @MainActor @discardableResult private func tapElement(
        _ element: XCUIElement,
        _ name: String,
        timeout: TimeInterval = 15
    ) -> Bool {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing \(name)")
        if !element.isHittable {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return true
        }
        element.tap()
        return true
    }

    @MainActor private func tapSegment(_ app: XCUIApplication, _ label: String) {
        let seg = app.segmentedControls.buttons[label].firstMatch
        if seg.waitForExistence(timeout: 5) {
            tapElement(seg, "segment \(label)", timeout: 5)
            return
        }
        tapElement(app.buttons[label].firstMatch, "button \(label)", timeout: 5)
    }

    /// Smooth, human-paced vertical scroll inside the main viewport / sheet.
    @MainActor private func gentleScrollDown(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.0)
    }

    @MainActor private func writeMarkerFrame(_ name: String) -> TimeInterval {
        let now = Date().timeIntervalSince1970
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "walkthrough-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["AWD_MARKER_DIR"], !dir.isEmpty {
            let folder = URL(fileURLWithPath: dir)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        }
        print("WALKTHROUGH_MARKER \(name) \(String(format: "%.3f", now))")
        return now
    }

    private func writeMarkerMeta(startEpoch: TimeInterval, endEpoch: TimeInterval) {
        guard let dir = env["AWD_MARKER_DIR"], !dir.isEmpty else { return }
        let folder = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "start_epoch": startEpoch,
            "end_epoch": endEpoch,
            "duration": endEpoch - startEpoch,
            "appearance": env["AWD_APPEARANCE"] ?? "light",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: folder.appendingPathComponent("markers.json"))
        }
    }

    @MainActor private func dismissSystemAlertsIfAny(rounds: Int = 5) {
        for _ in 0..<rounds {
            if allowVisibleRecordingPermission() {
                pause(0.8)
            } else {
                break
            }
        }
    }

    // MARK: - Pre-recording permission warmup

    /// Grants microphone and notification prompts before `recordVideo` starts so zero OS popups interrupt the film.
    @MainActor func testWarmupPermissions() {
        let app = XCUIApplication()
        app.launchArguments = baseArgs
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        XCTAssertTrue(app.buttons["capture.recordAudio"].waitForExistence(timeout: 20))
        app.buttons["capture.recordAudio"].tap()
        for _ in 0..<8 {
            if allowVisibleRecordingPermission() { pause(0.8) }
            if app.buttons["capture.pause"].exists { break }
            pause(0.4)
        }
        XCTAssertTrue(app.buttons["capture.pause"].waitForExistence(timeout: 15), "Warmup recording did not start")
        // Catch any delayed notification authorization prompt.
        for _ in 0..<4 {
            if allowVisibleRecordingPermission() { pause(0.8) } else { pause(0.4) }
        }
        tapElement(app.buttons["capture.pause"], "warmup pause", timeout: 10)
        tapElement(app.buttons["capture.stopPaused"], "warmup stopPaused", timeout: 10)
        _ = app.buttons["capture.mode.photo"].waitForExistence(timeout: 10)
    }

    // MARK: - Main continuous walkthrough

    @MainActor func testHumanWalkthrough() {
        let app = XCUIApplication()
        app.launchArguments = baseArgs
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        XCTAssertTrue(app.buttons["capture.shutter"].waitForExistence(timeout: 20))

        // Navigate to Assistant first so the trimmed video begins directly on the settled Assistant screen.
        tapElement(tab(app, ["bubble.left.and.bubble.right"]), "assistant tab", timeout: 20)
        let starter = app.buttons["personal.suggest.today"]
        XCTAssertTrue(starter.waitForExistence(timeout: 15), "Assistant starter suggestion did not appear")
        pause(0.4)

        let startEpoch = writeMarkerFrame("start")

        // 1. Assistant: empty -> tap starter -> answer -> copy -> ... menu -> dismiss
        pause(1.6)
        tapElement(starter, "personal.suggest.today", timeout: 10)
        let copyButton = app.buttons["personal.copyMessage"]
        XCTAssertTrue(copyButton.waitForExistence(timeout: 15), "Assistant answer did not appear")
        pause(2.0)

        tapElement(copyButton, "personal.copyMessage", timeout: 10)
        pause(1.2)

        tapElement(app.buttons["personal.actions"], "personal.actions", timeout: 10)
        pause(1.6)
        // Dismiss native SwiftUI Menu popover by tapping lower-center neutral area.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        pause(0.7)

        // 2. Settings / Account sheet: header + balance + usage -> smooth scroll to Cloud/Firm/Capture/General/About/Sign out -> close
        tapElement(app.buttons["personal.settings"], "personal.settings", timeout: 10)
        let settingsClose = app.buttons["settings.close"]
        XCTAssertTrue(settingsClose.waitForExistence(timeout: 15), "Settings sheet did not open")
        pause(2.0)

        gentleScrollDown(app)
        pause(1.6)
        gentleScrollDown(app)
        pause(1.5)
        let terms = app.buttons["settings.terms"]
        for _ in 0..<2 where !(terms.exists && terms.isHittable) {
            gentleScrollDown(app)
            pause(1.1)
        }
        pause(1.6)

        tapElement(settingsClose, "settings.close", timeout: 10)
        XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 10))
        pause(0.6)

        // 3. Calendar: Today / Next 3 days / Next 5 days -> Event detail sheet -> dismiss
        tapElement(tab(app, ["calendar"]), "calendar tab", timeout: 15)
        let event = app.staticTexts["Review evidence checklist"]
        XCTAssertTrue(event.waitForExistence(timeout: 15), "Calendar event did not load")
        pause(1.5)

        tapSegment(app, "今天")
        pause(1.5)
        tapSegment(app, "未来 3 天")
        pause(1.2)
        tapSegment(app, "未来 5 天")
        pause(1.5)

        tapElement(event, "calendar event", timeout: 10)
        let eventClose = app.buttons["calendar.event.close"]
        XCTAssertTrue(eventClose.waitForExistence(timeout: 10), "Calendar event detail did not open")
        pause(1.8)
        tapElement(eventClose, "calendar.event.close", timeout: 10)
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        pause(0.6)

        // 4. Capture + Audio recording: record ~3s -> pause (hold 1.8s) -> resume ~2.2s -> pause -> stopPaused -> saved idle audio
        tapElement(tab(app, ["camera"]), "capture tab", timeout: 15)
        let recordAudio = app.buttons["capture.recordAudio"]
        XCTAssertTrue(recordAudio.waitForExistence(timeout: 15), "Capture tab did not appear")
        pause(1.5)

        tapElement(recordAudio, "capture.recordAudio", timeout: 10)
        dismissSystemAlertsIfAny(rounds: 4)
        let pauseBtn = app.buttons["capture.pause"]
        XCTAssertTrue(pauseBtn.waitForExistence(timeout: 15), "Audio recording did not enter active state")
        dismissSystemAlertsIfAny(rounds: 2)
        pause(3.0)

        tapElement(pauseBtn, "capture.pause", timeout: 10)
        XCTAssertTrue(app.staticTexts["recording.paused"].waitForExistence(timeout: 10), "Paused status did not appear")
        pause(1.8)

        // Tap big shutter to resume recording.
        tapElement(app.buttons["capture.shutter"], "capture.shutter resume", timeout: 10)
        XCTAssertTrue(pauseBtn.waitForExistence(timeout: 10), "Recording did not resume")
        pause(2.2)

        tapElement(pauseBtn, "capture.pause second", timeout: 10)
        let stopPaused = app.buttons["capture.stopPaused"]
        XCTAssertTrue(stopPaused.waitForExistence(timeout: 10), "capture.stopPaused did not appear")
        pause(0.8)
        tapElement(stopPaused, "capture.stopPaused", timeout: 10)
        XCTAssertTrue(app.buttons["capture.mode.photo"].waitForExistence(timeout: 15), "Did not settle into idle audio mode")
        pause(1.8)

        // 5. Queue: open -> tap recording item -> Transfer detail -> back -> close
        tapElement(app.buttons["capture.queue"], "capture.queue", timeout: 10)
        let queueItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queue.item.'")).firstMatch
        XCTAssertTrue(queueItem.waitForExistence(timeout: 15), "Recording item did not appear in Queue")
        pause(1.5)

        tapElement(queueItem, "queue.item", timeout: 10)
        let queueBack = app.buttons["queue.back"]
        XCTAssertTrue(queueBack.waitForExistence(timeout: 10), "Queue transfer detail did not open")
        pause(1.8)

        tapElement(queueBack, "queue.back", timeout: 10)
        pause(0.7)
        tapElement(app.buttons["queue.close"], "queue.close", timeout: 10)
        XCTAssertTrue(app.buttons["capture.library"].waitForExistence(timeout: 10))
        pause(0.7)

        // 6. Library: open -> tap recording item -> Audio viewer (hold 2s) -> close viewer -> close library
        tapElement(app.buttons["capture.library"], "capture.library", timeout: 10)
        let libraryItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library.item.'")).firstMatch
        XCTAssertTrue(libraryItem.waitForExistence(timeout: 15), "Recording item did not appear in Library")
        pause(1.5)

        tapElement(libraryItem, "library.item", timeout: 10)
        XCTAssertTrue(app.buttons["viewer.details"].waitForExistence(timeout: 15), "Audio viewer did not open")
        pause(2.0)

        let closeViewer = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "Close"])).firstMatch
        tapElement(closeViewer, "viewer close", timeout: 10)
        pause(0.7)

        tapElement(app.buttons["library.close"], "library.close", timeout: 10)
        XCTAssertTrue(app.buttons["capture.shutter"].waitForExistence(timeout: 10))
        pause(0.5)

        let endEpoch = writeMarkerFrame("end")
        writeMarkerMeta(startEpoch: startEpoch, endEpoch: endEpoch)
        pause(0.4)
    }
}
