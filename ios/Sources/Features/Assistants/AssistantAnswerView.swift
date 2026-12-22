// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// One answer. `note`: something about the text itself, right under it. `end`: why it broke off (a dictionary key), on a
/// line of its own at the end. Whatever was written keeps the copy icon and the AI notice; with nothing written there is only `end`.
struct AssistantAnswerView: View {
    let blocks: [MarkdownBlock]
    let note: String?
    let end: String?

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            // Not selectable: a native copy would leave out the AI notice that every copy must carry.
            if !blocks.isEmpty { AnswerBlocks(blocks: blocks, color: T.LD.fg).textSelection(.disabled) }
            if let note { Text(note).font(T.F.small()).foregroundStyle(T.LD.fgMuted).fixedSize(horizontal: false, vertical: true) }
            if end == nil || !blocks.isEmpty { AnswerFooter(copyText: tr("personal.aiGenerated") + "\n" + AnswerMarkdown.plain(blocks)) }
            if let end { Text(tr(end)).font(T.F.body()).foregroundStyle(T.LD.fgMuted).accessibilityIdentifier("assistants.chat.ended") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AnswerBlocks: View {
    let blocks: [MarkdownBlock]
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                view(block).padding(.top, i == 0 ? 0 : gap(blocks[i - 1], block))
            }
        }
    }

    private func gap(_ above: MarkdownBlock, _ block: MarkdownBlock) -> CGFloat {
        if above.isItem, block.isItem { return T.Sp.s1 + 2 }
        if case .heading = block { return T.Sp.s5 }
        return T.Sp.s3
    }

    @ViewBuilder private func view(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let runs): text(runs)
        case .heading(let runs): text(runs.map(bold)).accessibilityAddTraits(.isHeader)
        case .item(let depth, let marker, let runs):
            HStack(alignment: .firstTextBaseline, spacing: T.Sp.s1) {
                Text(marker).font(T.F.lead()).monospacedDigit().foregroundStyle(color).frame(minWidth: 16, alignment: .leading)
                text(runs)
            }
            .padding(.leading, 20 * CGFloat(depth))
        case .quote(let inner):
            AnyView(AnswerBlocks(blocks: inner, color: T.LD.fgMuted))
                .padding(.leading, T.Sp.s3 + 2)
                .overlay(alignment: .leading) { Rectangle().fill(T.LD.ruleStrong).frame(width: 2) }
        case .code(let source):
            // Lines are kept whole and the block scrolls sideways; code reads from the left in every language.
            ScrollView(.horizontal, showsIndicators: false) {
                Text(source).font(T.F.body().monospaced()).foregroundStyle(T.LD.fg)
                    .fixedSize()
                    .padding(T.Sp.s3)
            }
            .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.md, style: .continuous))
            .environment(\.layoutDirection, .leftToRight)
        case .table(let rows):
            VStack(alignment: .leading, spacing: T.Sp.s4) {
                ForEach(Array(rows.prefix(AnswerMarkdown.maxRows).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: T.Sp.s1) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            text(cell.label.map(bold) + [MarkdownRun(text: AnswerMarkdown.separator(cell.label), bold: true)] + cell.value)
                        }
                    }
                }
                if rows.count > AnswerMarkdown.maxRows {
                    Text(tr("assistants.table.more", ["count": String(rows.count - AnswerMarkdown.maxRows)])).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("assistants.table.more")
                }
            }
        case .rule: Hairline(color: T.LD.rule)
        }
    }

    private func bold(_ run: MarkdownRun) -> MarkdownRun { var run = run; run.bold = true; return run }

    private func text(_ runs: [MarkdownRun]) -> some View {
        Text(Self.attributed(runs))
            .font(T.F.lead())
            .lineSpacing(6)
            .foregroundStyle(color)
            .tint(T.LD.accentText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func attributed(_ runs: [MarkdownRun]) -> AttributedString {
        runs.reduce(into: AttributedString()) { out, run in
            // Code reads from the left inside a right-to-left sentence too.
            var part = AttributedString(run.code && L10n.isRTL ? "\u{2066}\(run.text)\u{2069}" : run.text)
            var intent: InlinePresentationIntent = []
            if run.bold { intent.insert(.stronglyEmphasized) }
            if run.italic { intent.insert(.emphasized) }
            if run.code {
                part.backgroundColor = T.LD.raised
                // Chinese set in a monospaced font falls apart, and there is nothing to line up in it.
                if !run.text.unicodeScalars.contains(where: { (0x2E80...0xFFEF).contains($0.value) }) { intent.insert(.code) }
            }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            if let link = run.link, let url = URL(string: link) { part.link = url; part.underlineStyle = .single }
            out += part
        }
    }
}
