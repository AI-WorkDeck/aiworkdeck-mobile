// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

@preconcurrency import AVFoundation
import SwiftUI
import XCTest
@testable import Workdeck

/// 取景页重建时不许卡住主线程（dev-board#3117）。
///
/// 模拟器没有摄像头，但真的 AVCaptureSession 照样能“运行”：没有画面，系统每次重建管线都等满
/// 9 秒。所以在运行中的会话上挂一次预览层，主线程就停 9–18 秒，不用替身也能稳定复现。
@MainActor
final class CameraFreezeTests: XCTestCase {
    @Observable
    final class Stage {
        var audio = false
        var login = 0
    }

    /// 与 HomeView 一样按档位建、拆取景画面。
    private struct ModeHost: View {
        let stage: Stage
        var body: some View {
            if stage.audio { Color.gray } else { CameraPreview(screen: CameraService.shared.screen) }
        }
    }

    /// 与 WorkdeckApp 一样，换登录就把整棵视图重建。
    private struct LoginHost: View {
        let stage: Stage
        let recorder: AudioRecorderService
        let model: AppModel
        var body: some View {
            HomeView(paused: false, onOpenLibrary: {}, onOpenQueue: {}, onOpenSettings: {},
                     recorder: recorder, cameraStartForTesting: { CameraService.shared.startRunning() })
                .id(stage.login)
                .environment(model)
                .environment(\.scenePhase, .active)
        }
    }

    private let camera = CameraService.shared
    private var window: UIWindow!

    override func setUp() async throws {
        window = UIWindow(windowScene: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!)
    }

    override func tearDown() async throws {
        window.isHidden = true
        window.rootViewController = nil
        window = nil
        camera.stop()
        await drainCameraQueue()
    }

    private func show(_ view: some View) {
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
    }

    /// Waits for everything queued so far and says, on that queue, whether the camera was on right then.
    @discardableResult
    private func drainCameraQueue() async -> Bool {
        await withCheckedContinuation { done in
            camera.sessionQueue.async { [session = camera.session] in done.resume(returning: session.isRunning) }
        }
    }

    /// `isRunning` turns true long before `startRunning()` returns, and a layer that goes away in between
    /// cancels the start. Wait for the queue itself, or the test never meets a camera that is really on.
    /// Without a camera a start also ends in a runtime error, after which the app stops the session: start again.
    private func turnCameraOn() async {
        for _ in 1...4 {
            camera.startRunning()
            if await drainCameraQueue() { return }
        }
        XCTFail("The capture session never started")
    }

    /// 改一次界面，量主线程多久才空出手来。
    private func stall(_ change: () -> Void) async -> TimeInterval {
        let start = CACurrentMediaTime()
        change()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        return CACurrentMediaTime() - start
    }

    private func preview(in view: UIView) -> UIView? {
        if view.layer is AVCaptureVideoPreviewLayer { return view }
        return view.subviews.lazy.compactMap(preview).first
    }

    func testSwitchingBetweenPhotoAndAudioFiftyTimesNeverStallsAndLeavesTheCameraOff() async throws {
        let stage = Stage()
        show(ModeHost(stage: stage))
        await turnCameraOn()
        for round in 1...50 {
            let off = await stall { stage.audio = true; camera.stop() }
            let on = await stall { stage.audio = false; camera.startRunning() }
            guard max(off, on) < 1 else { return XCTFail("switch \(round) held the main thread for \(max(off, on)) s") }
        }
        XCTAssertNotNil(preview(in: window), "Photo mode must show the viewfinder again")
        stage.audio = true
        camera.stop()
        // At most the switch already under way is still ahead of this stop, not the hundred queued above.
        let asked = CACurrentMediaTime()
        let stillOn = await drainCameraQueue()
        XCTAssertFalse(stillOn, "The camera must be off in audio mode")
        XCTAssertLessThan(CACurrentMediaTime() - asked, 40)
    }

    func testSigningOutAndInTwentyTimesNeverStalls() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = Stage()
        show(LoginHost(stage: stage, recorder: AudioRecorderService(store: EvidenceStore(root: root), pendingDrafts: { [] }),
                       model: AppModel()))
        await turnCameraOn()
        for round in 1...20 {
            // CaptureFlowView stops the camera as the old tree goes away.
            let held = await stall { stage.login += 1; camera.stop() }
            guard held < 1 else { return XCTFail("sign-in \(round) held the main thread for \(held) s") }
        }
        XCTAssertNotNil(preview(in: window), "The new account's capture page must have the viewfinder")
    }

    /// 全屏页盖上来时画面跟过去，关掉后要还给下面那一页，不能留一块黑。
    func testViewfinderReturnsToThePageThatIsStillOnScreen() {
        let screen = CameraScreen(session: AVCaptureSession())
        window.makeKeyAndVisible()
        let pages = [CGRect(x: 0, y: 0, width: 300, height: 400), CGRect(x: 0, y: 0, width: 200, height: 100)].map {
            let page = CameraPreview.PreviewView(frame: $0)
            page.screen = screen
            return page
        }
        pages.forEach(window.addSubview)
        XCTAssertTrue(screen.superview === pages[1])
        pages[1].removeFromSuperview()
        XCTAssertTrue(screen.superview === pages[0])
        XCTAssertEqual(screen.frame, pages[0].bounds)
        pages[0].frame.size.width = 250
        XCTAssertEqual(screen.frame.width, 250)
    }

    /// 页面更新时换了画面或回调，都要跟上，不能停在刚建时的那一份。
    func testAnUpdatedPageUsesTheNewViewfinderAndCallback() throws {
        let screens = [CameraScreen(session: AVCaptureSession()), CameraScreen(session: AVCaptureSession())]
        var heard: [Int] = []
        let host = UIHostingController(rootView: CameraPreview(screen: screens[0]) { _, _ in heard.append(0) })
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let page = try XCTUnwrap(screens[0].superview)
        host.rootView = CameraPreview(screen: screens[1]) { _, _ in heard.append(1) }
        window.layoutIfNeeded()
        XCTAssertTrue(screens[1].superview === page)
        XCTAssertNil(screens[0].superview)
        heard = []
        page.removeFromSuperview()
        XCTAssertEqual(heard, [1])
    }
}
