// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest

/// Pictures of the capture-side and file screens for the visual upgrade, round 2 part B (dev-board#2528): capture home,
/// recording (running, paused, saved), video paused, project picker, projects, files, search, download confirm, reader,
/// offline, queue and transfer detail, library and viewer. Made-up data from the UI-test and store-screenshot seeds only.
///
/// Appearance comes from the simulator (`xcrun simctl ui <udid> appearance light|dark`); pass its name as
/// TEST_RUNNER_AWD_APPEARANCE. With TEST_RUNNER_AWD_SHOT_DIR set every picture is also written there as
/// <cell>/<name>.png. TEST_RUNNER_AWD_SHOT_LANGS picks the languages (default "en,zh-Hans"); TEST_RUNNER_AWD_SHOT_TEXT
/// sets a content size category (e.g. UICTContentSizeCategoryAccessibilityXL) and adds "-<size>" to the cell name.
/// A missing control is logged and the walk moves on, so one change cannot hide every other picture.
final class VisualUpgradeShotsPartBTests: AWDUITestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var appearance: String { env["AWD_APPEARANCE"] ?? "light" }
    private var languages: [String] { (env["AWD_SHOT_LANGS"] ?? "en,zh-Hans").split(separator: ",").map(String.init) }
    private var textSize: String? { env["AWD_SHOT_TEXT"].flatMap { $0.isEmpty ? nil : $0 } }
    private var language = "en"

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    private func cell() -> String {
        let base = language.hasPrefix("zh") ? "zh-\(appearance)" : "\(language)-\(appearance)"
        return textSize.map { base + "-" + ($0.contains("Accessibility") ? "ax" : "large") } ?? base
    }

    private func log(_ text: String) {
        print("PARTB-SHOT [\(cell())] \(text)")
        guard let dir = env["AWD_SHOT_DIR"] else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(cell()).appendingPathComponent("_log.txt")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = Data("\(Date()) \(name) \(text)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) { handle.seekToEndOfFile(); handle.write(line); try? handle.close() }
        else { try? line.write(to: url) }
    }

    @MainActor private func shot(_ name: String, settle: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: settle)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        // CI names end in -<lang>-<light|dark> (ios-auth-check.yml exports attachments by name).
        attachment.name = "\(name)\(textSize == nil ? "" : "-ax")-\(language)-\(appearance)"; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = env["AWD_SHOT_DIR"] {
            let folder = URL(fileURLWithPath: dir).appendingPathComponent(cell())
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        }
        log("shot \(name)")
    }

    @MainActor @discardableResult private func wait(_ element: XCUIElement, _ what: String, _ timeout: TimeInterval = 15) -> Bool {
        if element.waitForExistence(timeout: timeout) { return true }
        log("MISSING \(what)"); return false
    }

    @MainActor @discardableResult private func tap(_ element: XCUIElement, _ what: String, _ timeout: TimeInterval = 15) -> Bool {
        guard wait(element, what, timeout) else { return false }
        if !element.isHittable {
            log("not hittable \(what), tapping its centre")
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return true
        }
        element.tap(); return true
    }

    @MainActor private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        // -AWDNoRecordingRecovery: drafts left by RecordingFlowTests must not put a recovery alert over these shots.
        var arguments = args + ["-AWDNoRecordingRecovery", "-AWDUITestLocale", language, "-AppleLanguages", "(\(language))",
                                "-AppleLocale", language.hasPrefix("zh") ? "zh_CN" : (language == "de" ? "de_DE" : "en_US")]
        if let textSize { arguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchArguments = arguments
        launchReady(app)
        dismissEarlierRecordingNotice(in: app)
        return app
    }

    @MainActor private func captureTab(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "identifier IN %@", ["camera", "camera.fill"])).firstMatch
    }

    @MainActor private func hideKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        for label in ["Search", "search", "搜索", "Suchen", "Done", "完成", "Return", "return"] where app.keyboards.buttons[label].exists {
            app.keyboards.buttons[label].tap(); if !app.keyboards.firstMatch.exists { return }
        }
        app.swipeDown(velocity: .slow)
    }

    private let seeds = ["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceDemoNames"]

    /// Capture > project > browse, by identifier only, so it works in every interface language.
    @MainActor private func openProjects(_ app: XCUIApplication, firstProjectID: String = "workspace.project.alpha") {
        if !app.buttons["capture.project"].waitForExistence(timeout: 10) { tap(captureTab(app), "capture tab") }
        guard tap(app.buttons["capture.project"], "capture.project") else { return }
        guard tap(app.buttons["projectPicker.none"], "projectPicker.none") else { return }
        guard wait(app.buttons["workspace.close"], "workspace.close") else { return }
        if !app.buttons[firstProjectID].isHittable {
            let back = app.buttons["BackButton"]
            if back.exists { back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            else {
                let navBack = app.navigationBars.buttons.firstMatch
                if navBack.exists { navBack.tap() }
            }
        }
    }

    // MARK: 10-20 capture home, project picker, projects, files, reading, empty queue and library

    @MainActor func testCaptureProjectsAndFiles() {
        for code in languages {
            language = code
            let app = launch(seeds)
            guard wait(app.buttons["capture.shutter"], "capture.shutter", 20) else { continue }
            shot("10-capture-home", settle: 2.5)
            tap(app.buttons["capture.project"], "capture.project")
            if wait(app.buttons["projectPicker.none"], "projectPicker.none") { shot("11-project-picker") }
            tap(app.buttons["projectPicker.none"], "projectPicker.none")
            if wait(app.buttons["workspace.close"], "workspace.close") { shot("12-workspace-temporary-project", settle: 2) }
            let first = app.buttons["workspace.project.hc-a"]
            if !first.exists || !first.isHittable {
                let back = app.buttons["BackButton"]
                if back.exists { back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
                else {
                    let navBack = app.navigationBars.buttons.firstMatch
                    if navBack.exists { navBack.tap() }
                }
            }
            if wait(first, "workspace.project.hc-a") { shot("13-projects-list") }
            tap(first, "workspace.project.hc-a")
            let search = app.textFields["workspace.fileSearch"]
            guard wait(search, "workspace.fileSearch") else { app.terminate(); continue }
            shot("14-project-files", settle: 2)
            if tap(app.buttons["workspace.folder.Documents"], "folder Documents", 5) {
                shot("14b-project-folder-documents", settle: 2)
                app.swipeUp(); shot("14c-project-folder-scrolled")
                tap(app.buttons["workspace.folderRoot"], "folderRoot", 5)
            }
            typeWhenFocused(search, "document-1")
            shot("15-file-search-results-keyboard")
            search.typeText("zzz")
            hideKeyboard(app)
            shot("16-file-search-no-results")
            search.tap(); search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3)); hideKeyboard(app)
            if tap(app.buttons["workspace.file.1"], "workspace.file.1") {
                if wait(app.buttons["workspace.confirmDownload"], "confirmDownload") { shot("17-file-download-confirm") }
                tap(app.buttons["workspace.confirmDownload"], "confirmDownload")
                if wait(app.otherElements["workspace.preview"], "workspace.preview") { shot("18-file-reading", settle: 3) }
                if tap(app.buttons["workspace.toggleFileList"], "toggleFileList", 5) { shot("18b-file-reading-list") }
                tap(app.buttons["workspace.closeReading"], "closeReading", 5)
            }
            if tap(app.buttons["workspace.capture"], "workspace.capture", 5) {
                if wait(app.buttons["capture.close"], "capture.close") { shot("12b-capture-from-project", settle: 2) }
                tap(app.buttons["capture.close"], "capture.close", 5)
            }
            tap(app.buttons["workspace.close"], "workspace.close")
            if tap(app.buttons["capture.queue"], "capture.queue") { shot("19-queue-empty", settle: 2); tap(app.buttons["queue.close"], "queue.close") }
            if tap(app.buttons["capture.library"], "capture.library") { shot("20-library-empty", settle: 2); tap(app.buttons["library.close"], "library.close") }
            app.terminate()
        }
    }

    // MARK: 21-28 audio recording, paused, saved; queue, detail, library and viewer with the record

    @MainActor func testRecordingQueueLibrary() {
        for code in languages {
            language = code
            let app = launch(["-AWDRecordingUITest"])
            if !app.buttons["capture.recordAudio"].waitForExistence(timeout: 8) { tap(captureTab(app), "capture tab") }
            guard tap(app.buttons["capture.recordAudio"], "capture.recordAudio") else { app.terminate(); continue }
            for _ in 0..<5 { if allowVisibleRecordingPermission() { Thread.sleep(forTimeInterval: 1) } }
            let pause = app.buttons["capture.pause"]
            guard wait(pause, "capture.pause") else { app.terminate(); continue }
            for _ in 0..<4 { if allowVisibleRecordingPermission() { Thread.sleep(forTimeInterval: 1.5) } else { Thread.sleep(forTimeInterval: 0.5) } }
            shot("21-recording-in-progress", settle: 3)
            pause.tap()
            if wait(app.staticTexts["recording.paused"], "recording.paused", 10) { shot("22-recording-paused") }
            tap(app.buttons["capture.stopPaused"], "capture.stopPaused")
            if wait(app.buttons["capture.recordAudio"], "recordAudio after stop") { shot("23-recording-saved-audio-mode") }
            if tap(app.buttons["capture.queue"], "capture.queue") {
                let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queue.item.'")).firstMatch
                if wait(item, "queue.item") {
                    shot("24-queue-with-recording", settle: 2)
                    item.tap(); shot("25-queue-detail", settle: 2)
                    app.swipeUp(); shot("25b-queue-detail-bottom")
                    tap(app.buttons["queue.back"], "queue.back", 5)
                }
                tap(app.buttons["queue.close"], "queue.close")
            }
            if tap(app.buttons["capture.library"], "capture.library") {
                let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library.item.'")).firstMatch
                if wait(item, "library.item") {
                    shot("26-library-with-recording", settle: 2)
                    item.tap(); shot("27-viewer-audio", settle: 2.5)
                    if tap(app.buttons["viewer.details"], "viewer.details", 5) { shot("28-viewer-details", settle: 2) }
                }
            }
            app.terminate()
        }
    }

    @MainActor func testPausedVideo() {
        for code in languages {
            language = code
            let video = launch(["-AWDRecordingUITest", "-AWDPausedVideoUITest"])
            if !video.buttons["capture.shutter"].waitForExistence(timeout: 8) { tap(captureTab(video), "capture tab") }
            if wait(video.staticTexts["recording.paused"], "recording.paused", 15) { shot("29b-video-paused", settle: 2) }
            video.terminate()
        }
    }

    // MARK: German and the largest text size on capture, projects and files

    @MainActor func testLongWordsAndLargestType() {
        language = "de"
        var app = launch(seeds)
        if wait(app.buttons["capture.shutter"], "capture.shutter", 20) { shot("10-capture-home", settle: 2) }
        openProjects(app, firstProjectID: "workspace.project.hc-a")
        if wait(app.buttons["workspace.project.hc-a"], "workspace.project.hc-a") { shot("13-projects-list") }
        app.terminate()
        for code in ["zh-Hans", "de"] {
            language = code
            app = launch(seeds + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
            if wait(app.buttons["capture.shutter"], "capture.shutter", 20) { shotAX("10-capture-home") }
            openProjects(app, firstProjectID: "workspace.project.hc-a")
            if wait(app.buttons["workspace.project.hc-a"], "workspace.project.hc-a") { shotAX("13-projects-list") }
            if tap(app.buttons["workspace.project.hc-a"], "workspace.project.hc-a"),
               tap(app.buttons["workspace.folder.Documents"], "folder Documents", 8) { shotAX("14b-project-folder-documents") }
            app.terminate()
        }
    }

    @MainActor private func shotAX(_ name: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(name)-ax-\(language)-\(appearance)"; attachment.lifetime = .keepAlways; add(attachment)
    }

    // MARK: 80-82 offline project, subfolder, unsupported file

    @MainActor func testOfflineAndFolders() {
        for code in languages {
            language = code
            let app = launch(["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDWorkspaceOffline"])
            openProjects(app)
            if tap(app.buttons["workspace.project.alpha"], "workspace.project.alpha") { shot("80-project-files-offline", settle: 2) }
            app.terminate()
            let folder = launch(["-AWDWorkspaceUITest", "-AWDPersonalUITest", "-AWDFolderUITest"])
            openProjects(folder)
            guard tap(folder.buttons["workspace.project.alpha"], "workspace.project.alpha") else { folder.terminate(); continue }
            tap(folder.buttons["workspace.folder.Documents"], "folder Documents", 8)
            if tap(folder.buttons["workspace.folder.Documents/Nested"], "folder nested", 8) {
                shot("81-project-subfolder", settle: 1.5)
                if tap(folder.buttons["workspace.file.unsupported"], "unsupported file", 5) { shot("82-file-unsupported", settle: 2) }
            }
            folder.terminate()
        }
    }

    // MARK: 90-96 store screenshot mode (populated capture, queue, library, viewer, recording, project picker)

    @MainActor func testScreenshotMode() {
        for code in languages {
            language = code
            for (n, name) in [(1, "90-shotmode-capture"), (3, "91-shotmode-queue"), (4, "92-shotmode-library"), (5, "93-shotmode-viewer"),
                              (6, "94-shotmode-recording"), (8, "96-shotmode-project-picker")] {
                let app = launch(["-AWDScreenshotMode", "-AWDScreenshotScreen", String(n)])
                shot(name, settle: 5)
                if n == 3 {
                    let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'queue.item.'")).firstMatch
                    if tap(item, "queue.item", 5) { shot("91b-shotmode-queue-detail", settle: 2) }
                }
                if n == 5, tap(app.buttons["viewer.details"], "viewer.details", 5) { shot("93b-shotmode-viewer-details", settle: 2) }
                app.terminate()
            }
        }
    }
}
