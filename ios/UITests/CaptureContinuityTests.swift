import XCTest

final class CaptureContinuityTests: AWDUITestCase {
    override func tearDown() async throws {
        // No explicit terminate here (dev-board#2343): on CI it twice hung in XCTest's terminate for the whole time
        // allowance. The next launch() already replaces a running app (terminate_running_process).
        await MainActor.run {
            XCUIDevice.shared.orientation = .portrait
        }
        try await super.tearDown()
    }

    @MainActor
    func testAudioKeepsDestinationAndElapsedTimeThroughRotation() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // The notification prompt follows the microphone one and would cover the stop button.
        app.launchArguments = ["-AWDRecordingUITest", "-AWDNoNotificationPromptUITest"]
        launchReady(app)
        openPersonalCapture(app)
        startAudioRecordingWithOneTap(app)
        let shutter = app.buttons["capture.shutter"]
        let destination = app.staticTexts["capture.destination"]
        XCTAssertEqual(destination.label, "Huachuang Tech Series A diligence")
        var elapsed = seconds(app.staticTexts["recording.elapsed"].label)
        XCTAssertGreaterThanOrEqual(elapsed, 0)
        for orientation: UIDeviceOrientation in [.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            try rotate(app, to: orientation)
            guard waitForReadyControl(ReadyControl(element: shutter, identifier: "capture.shutter", label: "Stop recording"),
                                      in: app, portrait: orientation == .portrait, timeout: 15) != nil else { return }
            XCTAssertEqual(destination.label, "Huachuang Tech Series A diligence")
            let next = seconds(app.staticTexts["recording.elapsed"].label)
            XCTAssertGreaterThanOrEqual(next, elapsed)
            elapsed = next
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "Audio capture \(orientation.rawValue)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        XCTAssertGreaterThan(elapsed, 0)
        app.buttons["capture.pause"].tap()
        XCTAssertEqual(shutter.label, "Resume audio")
        let pausedElapsed = app.staticTexts["recording.elapsed"].label
        try rotate(app, to: .landscapeLeft)
        guard waitForReadyControl(ReadyControl(element: shutter, identifier: "capture.shutter", label: "Resume audio"),
                                  in: app, portrait: false, timeout: 15) != nil else { return }
        XCTAssertEqual(app.staticTexts["recording.elapsed"].label, pausedElapsed)
        shutter.tap()
        XCTAssertEqual(shutter.label, "Stop recording")
        shutter.tap()
        let saved = app.buttons["Recording saved · Open library to play"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        XCTAssertEqual(destination.label, "Huachuang Tech Series A diligence")
    }

    private func seconds(_ label: String) -> Int {
        let parts = label.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }
}
