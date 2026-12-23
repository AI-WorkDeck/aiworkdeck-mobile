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

/// Opening Capture with sorting switched on asks once, before the first capture is sorted. Never during a recording.
private struct CloudConsentBeforeCapture: ViewModifier {
    @State private var question: CloudConsentQuestion?
    @MainActor private static var askedFor: String?

    func body(content: Content) -> some View {
        content
            .cloudConsentAlert($question)
            .task {
                guard let session = SessionStore.current, Self.askedFor != session, CaptureOrganizationStore.enabled(),
                      !AudioRecorderService.shared.isRecording else { return }
                Self.askedFor = session
                guard let consent = try? await API.shared.cloudConsent() else { Self.askedFor = nil; return }
                if consent.state == .ask, session == SessionStore.current, !AudioRecorderService.shared.isRecording { question = .first }
            }
    }
}

extension View {
    func cloudConsentAlert(_ question: Binding<CloudConsentQuestion?>, answered: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(CloudConsentAlert(question: question, answered: answered))
    }
    func asksCloudConsentBeforeCapture() -> some View { modifier(CloudConsentBeforeCapture()) }
}
