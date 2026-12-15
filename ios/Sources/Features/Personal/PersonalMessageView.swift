// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct PersonalMessageView: View {
    let message: PersonalMessage
    var body: some View {
        Group {
            if message.role == "assistant" {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("personal.aiGenerated")).font(T.F.small()).foregroundStyle(T.LD.fgMuted)
                        .accessibilityIdentifier("personal.aiGenerated")
                    Text(message.displayedContent).font(T.F.reading()).lineSpacing(6).foregroundStyle(T.LD.fg).textSelection(.disabled)
                    Button(tr("personal.copyMessage")) { UIPasteboard.general.string = message.copyText }
                        .font(T.F.small()).accessibilityIdentifier("personal.copyMessage")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // R2: the question is a soft bubble that fits its text, on the right (as in the prototype).
                Text(message.content).font(T.F.body()).foregroundStyle(T.LD.fg).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(T.LD.field, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(T.LD.rule, lineWidth: 1))
                    .padding(.leading, 48)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .tint(T.LD.pillText)
    }
}
