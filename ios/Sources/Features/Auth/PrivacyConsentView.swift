// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// First-launch privacy notice (same text as Android). iOS has no "decline and exit": apps must not quit
/// themselves, so the user can read the documents or leave the app the usual way.
/// Follows the phone's appearance (visual upgrade round 2): the notice text is unchanged, only the layout is.
struct PrivacyConsentView: View {
    let onAccept: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: T.Sp.s5) {
                PageHeading(text: tr("privacy.title"))
                    .accessibilityIdentifier("privacy.title")
                Text(tr("privacy.summary")).font(T.F.body()).foregroundStyle(T.LD.fg)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                // The two documents, side by side as text buttons; stacked when they do not fit.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: T.Sp.s5) { links }
                    VStack(alignment: .leading, spacing: 0) { links }
                }
            }
            .padding(.horizontal, T.Sp.s5)
            .padding(.top, T.Sp.s8)
            .padding(.bottom, T.Sp.s6)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(T.LD.page.ignoresSafeArea())
        .pinnedActions(on: T.LD.page) {
            Button(tr("privacy.accept"), action: onAccept)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("privacy.accept")
        }
    }

    @ViewBuilder private var links: some View {
        Button(tr("login.terms")) { openURL(AccountRegion.current.termsURL) }
            .buttonStyle(TextButtonStyle())
            .accessibilityIdentifier("privacy.terms")
        Button(tr("privacy.policy")) { openURL(AccountRegion.current.privacyURL) }
            .buttonStyle(TextButtonStyle())
            .accessibilityIdentifier("privacy.policy")
    }
}
