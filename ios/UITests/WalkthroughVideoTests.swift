// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Single-launch, human-paced zh-Hans Round 5 operation walkthrough for dev-board#2528 video recording.
///
/// Runs inside `xcrun simctl io <udid> recordVideo --display=primary` on CI (iPhone and iPhone Duo,
/// Light and Dark) off PR #269 (`39c706c`). Every screen transition uses native iOS animations with
/// zero jump cuts; synthetic UI-test seeds only.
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
    }

    // MARK: - Helpers

    @MainActor private func tab(_ app: XCUIApplication, _ icons: [String]) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "identifier IN %@", icons + icons.map { $0 + ".fill" })).firstMatch
    }

    @MainActor private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Single-query wait + tap (avoids double waitForExistence / isHittable overhead on CI VMs).
    @MainActor private func waitAndTap(
        _ element: XCUIElement,
        _ name: String,
        timeout: TimeInterval = 15
    ) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing \(name)")
        element.tap()
    }

    @MainActor private func tapSegment(_ app: XCUIApplication, _ label: String) {
        let seg = app.segmentedControls.buttons[label].firstMatch
        if seg.exists {
            seg.tap()
            return
        }
        waitAndTap(app.buttons[label].firstMatch, "segment \(label)", timeout: 8)
    }

    /// Smooth, human-paced vertical scroll inside the main viewport / sheet.
    @MainActor private func gentleScrollDown(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14))
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.0)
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

    private func writeMarkerMeta(startEpoch: TimeInterval, pausedEpoch: TimeInterval, endEpoch: TimeInterval) {
        guard let dir = env["AWD_MARKER_DIR"], !dir.isEmpty else { return }
        let folder = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "start_epoch": startEpoch,
            "paused_epoch": pausedEpoch,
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
                pause(0.6)
            } else {
                break
            }
        }
    }

    // MARK: - Pre-recording permission warmup

    /// Grants microphone permission before `recordVideo` starts so zero OS popups interrupt the film.
    @MainActor func testWarmupPermissions() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = baseArgs
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        waitAndTap(app.buttons["capture.recordAudio"], "warmup capture.recordAudio", timeout: 20)
        for _ in 0..<12 {
            if allowVisibleRecordingPermission() { pause(0.8) }
            if app.buttons["capture.pause"].exists { break }
            pause(0.5)
        }
        XCTAssertTrue(app.buttons["capture.pause"].waitForExistence(timeout: 15), "Warmup recording did not start")
        pause(1.2)
        app.buttons["capture.pause"].tap()
        waitAndTap(app.buttons["capture.stopPaused"], "warmup stopPaused", timeout: 10)
        _ = app.buttons["录音已保存 · 打开资料库播放"].waitForExistence(timeout: 15)
    }

    // MARK: - Main continuous walkthrough

    @MainActor func testHumanWalkthrough() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = baseArgs
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        XCTAssertTrue(app.buttons["capture.shutter"].waitForExistence(timeout: 20))

        // Navigate to Assistant first so the trimmed video begins directly on the settled Assistant screen.
        waitAndTap(tab(app, ["bubble.left.and.bubble.right"]), "assistant tab", timeout: 20)
        let starter = app.buttons["personal.suggest.today"]
        XCTAssertTrue(starter.waitForExistence(timeout: 15), "Assistant starter suggestion did not appear")
        pause(1.0)

        let startEpoch = writeMarkerFrame("start")

        // 1. Assistant: empty -> tap starter -> Markdown answer -> copy checkmark -> ... menu -> dismiss
        pause(0.9)
        starter.tap()
        let copyButton = app.buttons["personal.copyMessage"]
        XCTAssertTrue(copyButton.waitForExistence(timeout: 15), "Assistant answer did not appear")
        pause(1.2)

        copyButton.tap()
        pause(0.6)

        app.buttons["personal.actions"].tap()
        pause(1.1)
        // Dismiss native SwiftUI Menu popover by tapping lower-center neutral area.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).tap()
        pause(0.3)

        // 2. Settings / Account sheet: header + balance + usage bars -> smooth scroll (frosted top bar, Cloud/Firm/Capture/General/About/Sign out) -> close X
        app.buttons["personal.settings"].tap()
        let settingsClose = app.buttons["settings.close"]
        XCTAssertTrue(settingsClose.waitForExistence(timeout: 15), "Settings sheet did not open")
        pause(1.2)

        gentleScrollDown(app)
        pause(0.9)
        gentleScrollDown(app)
        pause(0.9)
        gentleScrollDown(app)
        pause(1.0)

        settingsClose.tap()
        XCTAssertTrue(app.buttons["personal.settings"].waitForExistence(timeout: 10))
        pause(0.2)

        // 3. Calendar: Today / Next 3 / Next 5 -> full-width symmetric Event detail sheet (localized TZ, zero Asia/Shanghai) -> dismiss
        tab(app, ["calendar"]).tap()
        let event = app.staticTexts["Review evidence checklist"]
        XCTAssertTrue(event.waitForExistence(timeout: 15), "Calendar event did not load")
        pause(0.8)

        tapSegment(app, "今天")
        pause(0.7)
        tapSegment(app, "未来 3 天")
        pause(0.5)
        tapSegment(app, "未来 5 天")
        pause(0.7)

        event.tap()
        let eventClose = app.buttons["calendar.event.close"]
        XCTAssertTrue(eventClose.waitForExistence(timeout: 10), "Calendar event detail did not open")
        pause(1.4)
        eventClose.tap()
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        pause(0.2)

        // 4. Capture (Photo 2-tab -> one-tap Start Audio uniformly dark in Light & Dark -> live 5-bar voice level + monotonic clock
        //    -> Pause #1 ~3s -> Resume -> Pause #2 ~3s -> Stop and save -> idle audio 3-tab)
        tab(app, ["camera"]).tap()
        let recordAudio = app.buttons["capture.recordAudio"]
        XCTAssertTrue(recordAudio.waitForExistence(timeout: 15), "Capture tab did not appear")
        pause(1.0)

        recordAudio.tap()
        dismissSystemAlertsIfAny(rounds: 2)
        let pauseBtn = app.buttons["capture.pause"]
        XCTAssertTrue(pauseBtn.waitForExistence(timeout: 15), "Audio recording did not enter active state")
        pause(3.0)

        // Pause #1 held ~3s: shows amber paused notice, `继续录音` caption under paused ▶ shutter, high-contrast `停止并保存`.
        pauseBtn.tap()
        XCTAssertTrue(app.staticTexts["recording.paused"].waitForExistence(timeout: 10), "Paused status did not appear")
        pause(0.25)
        let pausedEpoch = writeMarkerFrame("paused")
        pause(2.6)

        // Tap big shutter to resume recording.
        app.buttons["capture.shutter"].tap()
        XCTAssertTrue(pauseBtn.waitForExistence(timeout: 10), "Recording did not resume")
        pause(2.4)

        // Pause #2 held ~3s, then Stop and save.
        pauseBtn.tap()
        let stopPaused = app.buttons["capture.stopPaused"]
        XCTAssertTrue(stopPaused.waitForExistence(timeout: 10), "capture.stopPaused did not appear")
        pause(2.6)
        stopPaused.tap()
        XCTAssertTrue(app.buttons["capture.mode.photo"].waitForExistence(timeout: 15), "Did not settle into idle audio mode")
        // Ensure save(draft) + AppModel.refresh() completes before opening Queue, then hold 1.5s showing save banner + Queue attention dot.
        _ = app.buttons["录音已保存 · 打开资料库播放"].waitForExistence(timeout: 12)
        pause(1.5)

        // 5. Queue: list (clean `选择项目后上传` under `未归类`) -> Transfer detail (录制时间 + SHA-256 copy button) -> back -> close
        app.buttons["capture.queue"].tap()
        let queueItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queue.item.'")).firstMatch
        XCTAssertTrue(queueItem.waitForExistence(timeout: 15), "Recording item did not appear in Queue")
        pause(1.0)

        queueItem.tap()
        let queueBack = app.buttons["queue.back"]
        XCTAssertTrue(queueBack.waitForExistence(timeout: 10), "Queue transfer detail did not open")
        let queueStatus = app.staticTexts["queue.selectedStatus"]
        XCTAssertTrue(queueStatus.waitForExistence(timeout: 10), "queue.selectedStatus did not appear")
        XCTAssertEqual(queueStatus.label, "未归类", "Queue detail status should show 未归类 instead of Uploading contradiction")
        pause(1.4)

        queueBack.tap()
        pause(0.5)
        waitAndTap(app.buttons["queue.close"], "queue.close", timeout: 10)
        XCTAssertTrue(app.buttons["capture.library"].waitForExistence(timeout: 10))
        // Hold briefly on idle Audio so auto-cleared save banner + Queue attention dot are clearly visible.
        pause(0.9)

        // 6. Library: grid (real audio duration `0:xx`) -> Audio ViewerView -> info drawer (single `未归类 · 选择项目后上传`, 录制时间, SHA-256 copy button) -> close
        app.buttons["capture.library"].tap()
        let libraryItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library.item.'")).firstMatch
        XCTAssertTrue(libraryItem.waitForExistence(timeout: 15), "Recording item did not appear in Library")
        pause(1.2)

        libraryItem.tap()
        let viewerDetails = app.buttons["viewer.details"]
        XCTAssertTrue(viewerDetails.waitForExistence(timeout: 15), "Audio viewer did not open")
        pause(1.2)

        // Open Audio viewer details drawer to show single `未归类 · 选择项目后上传`, 录制时间, SHA-256 copy button, and ZERO arm64.
        viewerDetails.tap()
        pause(1.8)
        viewerDetails.tap()
        pause(0.4)

        let closeViewer = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "Close"])).firstMatch
        waitAndTap(closeViewer, "viewer close", timeout: 10)
        pause(0.5)

        waitAndTap(app.buttons["library.close"], "library.close", timeout: 10)
        XCTAssertTrue(app.buttons["capture.shutter"].waitForExistence(timeout: 10))
        pause(1.5)

        let endEpoch = writeMarkerFrame("end")
        writeMarkerMeta(startEpoch: startEpoch, pausedEpoch: pausedEpoch, endEpoch: endEpoch)
        pause(0.8)
    }
}
