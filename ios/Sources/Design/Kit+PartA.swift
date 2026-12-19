// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

// Shared pieces added in visual upgrade round 2, part A (account-side and review screens, dev-board#2528).
// Same rules as Kit.swift: adaptive roles only, contract sizes, Dynamic Type, press feedback on every control.

// MARK: - Page heading

/// The one large title of a full page (login, first-run notice, backup consent): `display`, primary text.
struct PageHeading: View {
    let text: String
    var body: some View {
        Text(text)
            .font(T.F.display())
            .foregroundStyle(T.LD.fg)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Fields

extension View {
    /// A text field on the raised surface: radius `md`, 50 high at one line, text in `lead`.
    func fieldBox(minHeight: CGFloat = 50) -> some View {
        font(T.F.lead())
            .foregroundStyle(T.LD.fg)
            .tint(T.LD.accentText)
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(T.LD.raised, in: RoundedRectangle(cornerRadius: T.R.md, style: .continuous))
    }

    /// A text field that is itself a row of a card: no fill of its own, 52 high, hairline above.
    func fieldRow() -> some View {
        font(T.F.lead())
            .foregroundStyle(T.LD.fg)
            .tint(T.LD.accentText)
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .rowSeparator()
    }
}

// MARK: - Choice rows

/// One option of a single choice (a plan, an amount): title, optional second line, a check on the selected one.
struct SelectRow: View {
    let title: String
    var detail: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: T.Sp.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(T.F.lead()).foregroundStyle(T.LD.fg).monospacedDigit()
                    if let detail { Text(detail).font(T.F.body()).foregroundStyle(T.LD.fgMuted).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: T.Sp.s3)
                Image(systemName: "checkmark")
                    .font(T.F.lead(.semibold))
                    .foregroundStyle(T.LD.accentText)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected)
        .animation(T.A.press, value: selected)
        .rowSeparator()
    }
}

/// An attestation the user ticks (not a setting, so a checkbox rather than a switch): circle at the leading edge.
struct CheckboxRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: T.Sp.s3) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(T.F.lead())
                    .foregroundStyle(isOn ? T.LD.accentText : T.LD.fgFaint)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                Text(title).font(T.F.lead()).foregroundStyle(T.LD.fg)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: isOn)
        .animation(T.A.press, value: isOn)
        .rowSeparator()
    }
}

/// A row whose title is an action in the accent text colour (Restore, Check again): no chevron, whole row tappable.
struct ActionRow: View {
    let title: String
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: T.Sp.s3) {
                Text(title).font(T.F.lead()).foregroundStyle(T.LD.accentText).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: T.Sp.s3)
                if busy { ProgressView().controlSize(.small).tint(T.LD.fgFaint) }
            }
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .rowSeparator()
    }
}

/// Plain text inside a card (an explanation, a status, a response): `body` by default, padded like a row.
struct CardText: View {
    let text: String
    var font: Font = T.F.body()
    var color: Color = T.LD.fgMuted

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, T.Sp.s4)
            .padding(.vertical, T.Sp.s3)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .rowSeparator()
    }
}

// MARK: - Destructive button

/// The secondary capsule with the label in the danger colour (turn off backup, disconnect).
struct DestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .font(T.F.lead(.semibold))
                .foregroundStyle(T.LD.danger)
                .lineLimit(1)
                .padding(.horizontal, T.Sp.s5)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(T.LD.raised, in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(T.A.press, value: configuration.isPressed)
        }
    }
}

// MARK: - Pinned actions and loading

extension View {
    /// The screen's one primary action (and at most a text button under it), pinned above the home indicator or
    /// the keyboard. The bar takes the page colour so content scrolls under it without a seam.
    func pinnedActions<Actions: View>(on background: Color, @ViewBuilder _ actions: () -> Actions) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: T.Sp.s1) { actions() }
                .padding(.horizontal, T.Sp.s5)
                .padding(.top, T.Sp.s3)
                .padding(.bottom, T.Sp.s3)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .background(background.ignoresSafeArea(edges: .bottom))
        }
    }
}

/// Loading where the content will be: a small ring in a row-high slot, never alone in the middle of the screen.
struct LoadingSlot: View {
    var body: some View {
        ProgressView()
            .controlSize(.regular)
            .tint(T.LD.fgFaint)
            .frame(maxWidth: .infinity, minHeight: 52)
            .accessibilityLabel(tr("common.loading"))
    }
}

/// A button label that keeps its size while busy, with the ring in a colour that suits the button (the kit's
/// `BusyLabel` is for the accent fill only).
struct RingLabel: View {
    let title: String
    let busy: Bool
    var tint: Color = T.LD.fgFaint
    var body: some View {
        ZStack {
            Text(title).opacity(busy ? 0 : 1)
            if busy { ProgressView().controlSize(.small).tint(tint) }
        }
    }
}

// MARK: - Chip

/// A small choice that inserts or filters something (reply starters): `body` text on the raised surface, radius `sm`,
/// 36 high inside a 44-pt touch area.
struct ChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .font(T.F.body())
                .foregroundStyle(T.LD.fg)
                .lineLimit(1)
                .padding(.horizontal, T.Sp.s3)
                .frame(minHeight: 36)
                .background(configuration.isPressed ? T.LD.track : T.LD.raised,
                            in: RoundedRectangle(cornerRadius: T.R.sm, style: .continuous))
                .frame(minHeight: T.touchMin)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(T.A.press, value: configuration.isPressed)
        }
    }
}
