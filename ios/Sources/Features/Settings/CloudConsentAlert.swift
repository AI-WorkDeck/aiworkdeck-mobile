// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The separate consent for AI in the cloud (dev-board#2650). A system alert: both answers look the same.
enum CloudConsentQuestion: Equatable { case first, afterNo, agreed }

private struct CloudConsentAlert: ViewModifier {
    @Binding var question: CloudConsentQuestion?
    /// true = agreed and saved; false = said no and saved. Not called when nothing was saved.
    let answered: (Bool) -> Void
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { asked in
                if asked != .agreed { Button(tr("cloudConsent.agree")) { save(true) } }
                Button(tr(asked == .agreed ? "cloudConsent.withdraw" : "cloudConsent.decline")) { save(false) }
                Button(tr("cloudConsent.view")) {
                    openURL(AccountRegion.current.privacyURL)
                    // Reading the notice is no answer: the question is still there when the user comes back.
                    Task { @MainActor in try? await Task.sleep(for: .milliseconds(400)); question = asked }
                }
                if asked == .agreed { Button(tr("common.close"), role: .cancel) {} }
            } message: { asked in
                Text((asked == .afterNo ? tr("cloudConsent.needed") + "\n\n" : "") + tr("cloudConsent.message") + (asked == .first ? "\n\n" + tr("cloudConsent.once") : ""))
            }
            .alert(MaintenanceState.shared.line ?? tr("cloudConsent.failed"), isPresented: $failed) { Button(tr("common.ok"), role: .cancel) {} }
    }

    private var title: String {
        // The fact itself: at the largest text sizes the text below scrolls while the answers are already in view.
        tr(question == .agreed ? "cloudConsent.yes" : "cloudConsent.title")
    }

    private func save(_ agree: Bool) {
        let session = SessionStore.current
        Task { @MainActor in
            do {
                _ = try await API.shared.setCloudConsent(agree)
                guard session == SessionStore.current else { return }
                // A no switches the sorting off: Settings shows it, and switching it on again offers the consent again.
                if !agree { CaptureOrganizationStore.setEnabled(false) }
                answered(agree)
            } catch { if session == SessionStore.current { failed = true } }
        }
    }
}

/// With sorting switched on, asks right after a capture is finished and before it is sorted: not when the app starts (it opens
/// on Capture) and not during a recording. Once per app run; without an answer captures stay unsorted.
private struct CloudConsentAfterCapture: ViewModifier {
    /// Grows with every finished capture.
    let finished: Int
    @State private var question: CloudConsentQuestion?
    /// The account (session and site) that was asked or needs no question.
    @MainActor private static var settledFor: String?

    @MainActor private static var free: Bool {
        let camera = CameraService.shared, audio = AudioRecorderService.shared
        return !camera.isRecording && !camera.isStartingRecording && !audio.isRecording && !audio.isBusy
    }

    func body(content: Content) -> some View {
        content
            .cloudConsentAlert($question)
            .task(id: finished) {
                guard finished > 0, let account = CaptureOrganizationStore.scope(), Self.settledFor != account,
                      CaptureOrganizationStore.enabled(),
                      let consent = try? await API.shared.cloudConsent(), account == CaptureOrganizationStore.scope(), !Task.isCancelled else { return }
                // The recording may still be saved, however long that takes. The end of a next one starts this anew.
                while consent.state == .ask, !Self.free, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled, account == CaptureOrganizationStore.scope() else { return }
                Self.settledFor = account
                if consent.state == .ask { question = .first }
            }
    }
}

extension View {
    func cloudConsentAlert(_ question: Binding<CloudConsentQuestion?>, answered: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(CloudConsentAlert(question: question, answered: answered))
    }
    func asksCloudConsent(afterCapture finished: Int) -> some View { modifier(CloudConsentAfterCapture(finished: finished)) }
}
