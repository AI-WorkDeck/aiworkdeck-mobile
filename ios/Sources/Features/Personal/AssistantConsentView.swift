// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// What the user agrees to before the Assistant is turned on (dev-board#3076): the content, who processes it, the charge
/// and what turning it off deletes, with the privacy policy one tap away. Opening or closing this page sends nothing.
struct AssistantConsentView: View {
    var region = AccountRegion.current
    let agree: () -> Void
    var busy = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var linkFailed = false
    @State private var agreed = false

    /// Contract keys of the four parts, title then text. The two sites send content to different processors.
    static func sections(_ region: AccountRegion) -> [(title: String, text: String)] {
        let key = "personal.assistantConsent"
        return [
            (key + ".content.title", key + ".content"),
            (key + ".processor.title", key + ".processor." + region.rawValue),
            (key + ".billing.title", key + ".billing"),
            (key + ".off.title", key + ".off"),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: T.Sp.s5) {
                    PageHeading(text: tr("personal.assistantConsent.title"))
                    ForEach(Self.sections(region), id: \.text) { section in
                        VStack(alignment: .leading, spacing: T.Sp.s1) {
                            Text(tr(section.title))
                                .font(T.F.lead(.semibold)).foregroundStyle(T.LD.fg)
                                .accessibilityAddTraits(.isHeader)
                            Text(tr(section.text))
                                .font(T.F.body()).foregroundStyle(T.LD.fg)
                                .lineSpacing(3)
                                .accessibilityIdentifier(section.text)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Button(tr("privacy.policy")) {
                            openURL(region.privacyURL) { linkFailed = !$0 }
                        }
                        .buttonStyle(TextButtonStyle(font: T.F.body()))
                        .accessibilityIdentifier("assistantConsent.privacy")
                        if linkFailed { StatusLine(text: tr("login.webError"), isError: true) }
                    }
                }
                .padding(.horizontal, T.Sp.s5)
                .padding(.top, T.Sp.s2)
                .padding(.bottom, T.Sp.s6)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(T.LD.page.ignoresSafeArea())
            .pinnedActions(on: T.LD.page) {
                Button(tr("backup.enable")) {
                    // The page can still be tapped while it closes.
                    guard !agreed && !busy else { return }
                    agreed = true; dismiss(); agree()
                }
                    .buttonStyle(PrimaryButtonStyle())
                    // The style keeps one line; at the largest text sizes the label shrinks instead of being cut off.
                    .minimumScaleFactor(0.4)
                    .disabled(busy)
                    .accessibilityIdentifier("assistantConsent.agree")
                Button(tr("backup.decline")) { dismiss() }
                    .buttonStyle(TextButtonStyle())
                    .accessibilityIdentifier("assistantConsent.decline")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SheetCloseButton { dismiss() }.accessibilityIdentifier("assistantConsent.close")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { agreed = false }
    }
}
