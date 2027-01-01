// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// One turn of the Assistant (visual upgrade spec 3). The user's turn is a soft bubble on the trailing side that hugs
/// its text; the answer is plain text on the page with a copy icon and the AI notice under it.
struct PersonalMessageView: View {
    let message: PersonalMessage
    var failed = false
    var failureReason: String? = nil
    var refresh: (() -> Void)? = nil
    var canRefresh = true
    var retry: () -> Void = {}
    /// It may have been sent: the reason stands alone, in full.
    private var maybeProcessed: Bool { failureReason == tr("error.maybeProcessed") }

    var body: some View {
        if message.role == "assistant" {
            VStack(alignment: .leading, spacing: T.Sp.s2) {
                // Not selectable: a native copy would leave out the AI notice that every copy must carry.
                Text(Self.rendered(message.displayedContent))
                    .font(T.F.lead())
                    .lineSpacing(6)
                    .foregroundStyle(T.LD.fg)
                    .tint(T.LD.accentText)
                    .textSelection(.disabled)
                    .fixedSize(horizontal: false, vertical: true)
                AnswerFooter(copyText: message.copyText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .trailing, spacing: T.Sp.s1) {
                // Long-press copies (the system's own text menu).
                Text(message.content)
                    .font(T.F.lead())
                    .foregroundStyle(T.LD.fg)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.lg, style: .continuous))
                    .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in width * 0.8 }
                if failed {
                    HStack(spacing: T.Sp.s2) {
                        if !maybeProcessed {
                            Text(tr("personal.notSent")).font(T.F.small()).foregroundStyle(T.LD.danger)
                                .accessibilityIdentifier("personal.notSent")
                        } else if let refresh {
                            Button(tr("common.refresh"), action: refresh)
                                .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                                .disabled(!canRefresh)
                                .accessibilityIdentifier("personal.refreshSent")
                        }
                        Button(tr("project.retry"), action: retry)
                            .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                            .accessibilityIdentifier("personal.retrySend")
                    }
                    .transition(.opacity)
                    if let failureReason {
                        Text(failureReason)
                            .font(T.F.small())
                            .foregroundStyle(T.LD.fgMuted)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(maybeProcessed ? nil : 2)
                            .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in width * 0.8 }
                            .accessibilityIdentifier("personal.notSentReason")
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Inline Markdown (bold, italic, code, links); paragraphs and list lines keep their line breaks.
    /// Text that does not parse is shown as it is.
    static func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Copy icon and the AI notice in one quiet row under each answer (C4). The icon turns into a check for 1.5 s.
struct AnswerFooter: View {
    let copyText: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: T.Sp.s1) {
            Button {
                UIPasteboard.general.string = copyText
                copied = true
                UIAccessibility.post(notification: .announcement, argument: tr("personal.copied"))
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(T.F.lead())
                    .foregroundStyle(T.LD.fgFaint)
                    .frame(minWidth: T.touchMin, minHeight: T.touchMin)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressFeedbackStyle())
            .sensoryFeedback(.impact(weight: .light), trigger: copied) { _, now in now }
            .accessibilityLabel(tr("personal.copyMessage"))
            .accessibilityIdentifier("personal.copyMessage")
            .padding(.leading, -12)
            Text(tr("personal.aiGenerated"))
                .font(T.F.small())
                .foregroundStyle(T.LD.fgFaint)
                .accessibilityIdentifier("personal.aiGenerated")
        }
    }
}

/// At the place of the coming answer: a pulsing dot and a short line; after 8 seconds the line says it is still
/// working (C5). With Reduce Motion the dot does not pulse.
struct ThinkingLine: View {
    @State private var long = false
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: T.Sp.s2) {
            Circle()
                .fill(T.LD.accentText)
                .frame(width: 8, height: 8)
                .opacity(dim ? 0.35 : 1)
            Text(tr(long ? "personal.thinkingLong" : "personal.processing"))
                .font(T.F.body())
                .foregroundStyle(T.LD.fgMuted)
                .contentTransition(.opacity)
        }
        .frame(minHeight: T.touchMin, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("personal.thinking")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation(T.A.arrive) { long = true }
        }
    }
}
