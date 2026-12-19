// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

// Shared pieces for the capture-side and file screens of the visual upgrade (round 2, part B, dev-board#2528):
// flat browsing lists (projects, files, queue, project picker), their section labels, loading and empty blocks, and
// the transfer-status colours as adaptive pairs. Everything builds on Kit.swift and the contract tokens.

extension T.LD {
    /// Transfer status "moving" (staged in the relay): the existing status token and its on-dark pair.
    static let moving = pair(T.S.moving, T.S.movingOnDark)
    /// Transfer status "arrived" (landed on the computer).
    static let arrived = pair(T.S.arrived, T.S.arrivedOnDark)
}

// MARK: - Flat list rows (component 3 on a flat page: 20 side margin, hairline under each row)

/// A row of a flat browsing list: optional leading symbol, title in `lead`, optional second line in `body` `fgMuted`,
/// then whatever trails it (a value, a check, a chevron). 52 high at least; the whole row is the touch target.
struct FlatRowLabel<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var titleLines = 1
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: T.Sp.s3) {
            if let icon {
                Image(systemName: icon)
                    .font(T.F.lead())
                    .foregroundStyle(T.LD.accentText)
                    .frame(minWidth: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(T.F.lead())
                    .foregroundStyle(T.LD.fg)
                    .lineLimit(titleLines)
                    .truncationMode(.middle)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(T.F.body())
                        .foregroundStyle(T.LD.fgMuted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: T.Sp.s2)
            trailing
        }
        .padding(.horizontal, T.Sp.s5)
        .padding(.vertical, T.Sp.s2)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension FlatRowLabel where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, icon: String? = nil, titleLines: Int = 1) {
        self.init(title: title, subtitle: subtitle, icon: icon, titleLines: titleLines) { EmptyView() }
    }
}

extension View {
    /// The hairline under a row of a flat list, inset to the text's leading edge (20, or `inset`).
    func flatRowSeparator(inset: CGFloat = T.Sp.s5) -> some View { modifier(FlatRowSeparator(inset: inset)) }
}

private struct FlatRowSeparator: ViewModifier {
    let inset: CGFloat
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            Rectangle().fill(T.LD.rule).frame(height: 1 / scale).padding(.leading, inset)
        }
    }
}

/// A quiet label above a group of rows in a flat list: `small`, `fgFaint`, sentence case, with an optional trailing
/// count or value.
struct FlatSectionLabel: View {
    let text: String
    var trailing: String? = nil
    var trailingColor: Color = T.LD.fgFaint

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).foregroundStyle(T.LD.fgFaint)
            Spacer(minLength: T.Sp.s2)
            if let trailing { Text(trailing).foregroundStyle(trailingColor).monospacedDigit() }
        }
        .font(T.F.small())
        .padding(.horizontal, T.Sp.s5)
        .padding(.top, T.Sp.s6)
        .padding(.bottom, T.Sp.s2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Loading and empty blocks inside a list

/// Loading where the content will be: a small ring and one line, aligned with the rows (never a lone spinner).
struct LoadingLine: View {
    let text: String
    var body: some View {
        HStack(spacing: T.Sp.s2) {
            ProgressView().controlSize(.small).tint(T.LD.fgMuted)
            Text(text).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
        }
        .padding(.horizontal, T.Sp.s5)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The empty / gate block (component 7) placed at the top of a list rather than centred on a page: title, one
/// sentence, then at most one primary and one text button, left aligned inside 20 margins. No icons.
struct EmptyBlock<Actions: View>: View {
    var title: String? = nil
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(T.F.title()).foregroundStyle(T.LD.fg)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, T.Sp.s2)
            }
            Text(message).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: T.Sp.s2) { actions }
                .padding(.top, T.Sp.s5)
        }
        .padding(.horizontal, T.Sp.s5)
        .padding(.top, T.Sp.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EmptyBlock where Actions == EmptyView {
    init(title: String? = nil, message: String) {
        self.init(title: title, message: message) { EmptyView() }
    }
}

// MARK: - Buttons

/// A text button in the danger colour (stop and save, discard). 44-pt touch area.
struct DangerTextButtonStyle: ButtonStyle {
    var font: Font = T.F.lead()
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, font: font) }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let font: Font
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(font)
                .foregroundStyle(T.LD.danger)
                .frame(minHeight: T.touchMin)
                .contentShape(Rectangle())
                .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
                .animation(T.A.press, value: configuration.isPressed)
        }
    }
}

/// A 44-pt symbol button for a bar (list toggle, focus, back). Tinted with the text accent.
struct BarIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(T.F.lead(.medium))
                .foregroundStyle(T.LD.accentText)
                .frame(width: T.touchMin, height: T.touchMin)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedbackStyle())
        .accessibilityLabel(label)
    }
}
