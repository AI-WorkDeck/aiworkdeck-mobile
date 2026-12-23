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
                Text(tr("cloudConsent.message") + (asked == .first ? "\n\n" + tr("cloudConsent.once") : ""))
            }
            .alert(tr("cloudConsent.failed"), isPresented: $failed) { Button(tr("common.ok"), role: .cancel) {} }
    }

    private var title: String {
        switch question {
        case .afterNo: tr("cloudConsent.needed")
        case .agreed: tr("cloudConsent.yes")
        default: tr("cloudConsent.title")
        }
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

/// Opening Capture with sorting switched on asks before the first capture is sorted, until there is an answer. Never during
/// a recording: the check looks again right before the question, because one can start while the server is asked.
private struct CloudConsentBeforeCapture: ViewModifier {
    @State private var question: CloudConsentQuestion?
    /// The session that needs no question any more.
    @MainActor private static var settledFor: String?

    @MainActor private static var free: Bool {
        let camera = CameraService.shared, audio = AudioRecorderService.shared
        return !camera.isRecording && !camera.isStartingRecording && !audio.isRecording && !audio.isBusy
    }

    func body(content: Content) -> some View {
        content
            .cloudConsentAlert($question)
            .task {
                guard let session = SessionStore.current, Self.settledFor != session, CaptureOrganizationStore.enabled(), Self.free,
                      let consent = try? await API.shared.cloudConsent(), session == SessionStore.current, !Task.isCancelled else { return }
                guard consent.state == .ask else { Self.settledFor = session; return }
                if Self.free { question = .first }
            }
    }
}

extension View {
    func cloudConsentAlert(_ question: Binding<CloudConsentQuestion?>, answered: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(CloudConsentAlert(question: question, answered: answered))
    }
    func asksCloudConsentBeforeCapture() -> some View { modifier(CloudConsentBeforeCapture()) }
}
