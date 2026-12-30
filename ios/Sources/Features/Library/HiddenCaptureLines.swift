// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Says how many captures on this phone the signed-in account does not see, and why (dev-board#3091).
struct HiddenCaptureLines: View {
    let hidden: HiddenCaptures
    /// Nil on a page of one project: the old captures may be in others, so they are shown from the library.
    var onView: ((HiddenCaptures) -> Void)?
    /// The batch the question was asked about: a capture found later is not shown by an answer given earlier.
    @State private var asked: HiddenCaptures?

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            if hidden.verifying > 0 {
                StatusLine(text: tr("library.hiddenVerifying", ["n": String(hidden.verifying)]))
                    .accessibilityIdentifier("library.hiddenVerifying")
            }
            if !hidden.unrecorded.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    StatusLine(text: tr("library.hiddenUnrecorded", ["n": String(hidden.unrecorded.count)]))
                        .accessibilityIdentifier("library.hiddenUnrecorded")
                    if onView != nil {
                        Button(tr("library.unrecordedView")) { asked = hidden }
                            .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                            .accessibilityIdentifier("library.unrecordedView")
                    }
                }
            }
            if hidden.otherAccount > 0 {
                StatusLine(text: tr("library.hiddenOther", ["n": String(hidden.otherAccount)]))
                    .accessibilityIdentifier("library.hiddenOther")
            }
        }
        .alert(tr("library.unrecordedConfirm.title", ["n": String(asked?.unrecorded.count ?? 0)]), isPresented: Binding(
            get: { asked != nil }, set: { if !$0 { asked = nil } }
        ), presenting: asked) { batch in
            Button(tr("library.unrecordedView")) { onView?(batch) }
            Button(tr("common.cancel"), role: .cancel) {}
        } message: { _ in Text(tr("library.unrecordedConfirm.text")) }
    }
}
