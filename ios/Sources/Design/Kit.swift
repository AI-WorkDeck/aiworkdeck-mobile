// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

// Shared components of the visual upgrade (spec section 2, dev-board#2528). One implementation each; feature views
// compose these instead of rebuilding rows, buttons and bars per screen. Colours are the adaptive roles (T.LD), sizes
// the contract scales (T.Ty, T.R, T.Sp), so every piece follows light and dark and Dynamic Type.

// MARK: - Press feedback

/// Opacity 0.85 and scale 0.98 in `fast`; with Reduce Motion only the opacity changes.
struct PressFeedbackStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressable(configuration: configuration) }

    private struct Pressable: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.85 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(T.A.press, value: configuration.isPressed)
        }
    }
}

extension View {
    /// Fade plus an 8-pt rise in `base` for something arriving; a plain fade with Reduce Motion.
    func arrivalTransition(reduceMotion: Bool) -> some View {
        transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
    }
}

// MARK: - Avatar

/// Photo when it loads; else initials on the accent fill; with no usable name a filled person glyph (spec 2.1).
/// Sizes in use: 30 in a top bar (inside a 44 touch area), 64 in the account header.
struct Avatar: View {
    let name: String?
    let url: URL?
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(T.LD.accent)
            if let initials = AvatarInitials.of(name) {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(T.LD.onAccent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(size * 0.1)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.46, weight: .regular))
                    .foregroundStyle(T.LD.onAccent)
            }
            if let url {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

extension AccountUser {
    /// The first of display name and user name that is a person's name (dev-board#2256), else nil.
    var personalName: String? {
        [displayName, username].map(PersonalName.of).first { !$0.isEmpty }
    }

    /// Absolute photo address; a server path is resolved against the account's host. Empty means no photo.
    var avatarURL: URL? {
        let raw = avatarUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("/") && !raw.hasPrefix("//") { return URL(string: raw, relativeTo: Backend.baseURL)?.absoluteURL }
        guard let url = URL(string: raw), url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

// MARK: - Grouped section and rows

/// Optional small label, then a card of rows (radius lg), then an optional footnote. Never a card inside a card.
struct GroupedSection<Content: View>: View {
    var label: String? = nil
    var footnote: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                Text(label)
                    .font(T.F.small())
                    .foregroundStyle(T.LD.fgFaint)
                    .padding(.horizontal, T.Sp.s4)
                    .padding(.bottom, T.Sp.s2)
                    .accessibilityAddTraits(.isHeader)
            }
            GroupCard { content }
            if let footnote {
                Text(footnote)
                    .font(T.F.small())
                    .foregroundStyle(T.LD.fgFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, T.Sp.s4)
                    .padding(.top, T.Sp.s2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The card itself. Every row draws a hairline on its top edge; the card pulls its content up by one hairline and
/// clips it, so the first row's line is hidden and only lines between rows show, whichever rows are present.
struct GroupCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.displayScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.top, -1 / scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(T.LD.card)
            .clipShape(RoundedRectangle(cornerRadius: T.R.lg, style: .continuous))
    }
}

extension View {
    /// The hairline between rows: `rule`, inset 16 from the leading edge.
    func rowSeparator() -> some View { modifier(RowSeparator()) }
}

private struct RowSeparator: ViewModifier {
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            Rectangle().fill(T.LD.rule).frame(height: 1 / scale).padding(.leading, T.Sp.s4)
        }
    }
}

/// Title on the leading side, quiet value on the trailing side, chevron when the row opens something.
/// Side by side when it fits; stacked when the text is large or long, so nothing is clipped.
struct RowLabel: View {
    let title: String
    var value: String? = nil
    var valueColor: Color = T.LD.fgMuted
    var chevron = false
    var titleColor: Color = T.LD.fg
    /// `chevron.forward` opens something; `chevron.up.chevron.down` opens a menu.
    var chevronSymbol = "chevron.forward"

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: T.Sp.s3) {
                Text(title).foregroundStyle(titleColor).lineLimit(1)
                Spacer(minLength: T.Sp.s3)
                if let value { Text(value).foregroundStyle(valueColor).lineLimit(1) }
                if chevron { Chevron(symbol: chevronSymbol) }
            }
            HStack(alignment: .center, spacing: T.Sp.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(titleColor).fixedSize(horizontal: false, vertical: true)
                    if let value { Text(value).foregroundStyle(valueColor).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
                if chevron { Chevron(symbol: chevronSymbol) }
            }
        }
        .font(T.F.lead())
        .monospacedDigit()
        .padding(.horizontal, T.Sp.s4)
        .padding(.vertical, T.Sp.s3)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct Chevron: View {
    var symbol = "chevron.forward"
    var body: some View {
        Image(systemName: symbol)
            .font(T.F.small().weight(.semibold))
            .foregroundStyle(T.LD.fgFaint)
            .accessibilityHidden(true)
    }
}

/// A row that only shows a value.
struct ValueRow: View {
    let title: String
    let value: String?
    var body: some View {
        RowLabel(title: title, value: value).rowSeparator().accessibilityElement(children: .combine)
    }
}

/// A row that opens something: the whole row is the target, highlighted while pressed.
struct NavRow: View {
    let title: String
    var value: String? = nil
    var valueColor: Color = T.LD.fgMuted
    let action: () -> Void
    var body: some View {
        Button(action: action) { RowLabel(title: title, value: value, valueColor: valueColor, chevron: true) }
            .buttonStyle(RowPressStyle())
            .rowSeparator()
    }
}

/// Title, optional second line, switch tinted with the accent.
struct ToggleRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var id: String? = nil
    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(T.F.lead()).foregroundStyle(T.LD.fg)
                if let detail {
                    Text(detail).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(T.LD.accent)
        .accessibilityIdentifier(id ?? "")
        .padding(.horizontal, T.Sp.s4)
        .padding(.vertical, T.Sp.s3)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .rowSeparator()
    }
}

/// A centred title in the danger colour (sign out).
struct DestructiveRow: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(T.F.lead())
                .foregroundStyle(T.LD.danger)
                .multilineTextAlignment(.center)
                .padding(.horizontal, T.Sp.s4)
                .padding(.vertical, T.Sp.s3)
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .rowSeparator()
    }
}

/// Rows highlight with the raised surface while pressed (a row inside a card does not shrink).
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? T.LD.raised : Color.clear)
            .animation(T.A.press, value: configuration.isPressed)
    }
}

// MARK: - Usage bar

/// Label and "used / limit" above a 4-pt bar; the fill turns to the warning colour at 90% or more and a used value
/// above zero always shows at least 2 pt of fill. `fraction == nil` draws the empty track (not loaded or no quota).
struct UsageBar: View {
    let label: String
    let caption: String
    let fraction: Double?
    var separator = true

    var body: some View {
        VStack(alignment: .leading, spacing: T.Sp.s2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: T.Sp.s3) {
                    Text(label).lineLimit(1)
                    Spacer(minLength: T.Sp.s3)
                    Text(caption).lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).fixedSize(horizontal: false, vertical: true)
                    Text(caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(T.F.body())
            .monospacedDigit()
            .foregroundStyle(T.LD.fgMuted)
            Capsule()
                .fill(T.LD.track)
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        if let fill = Self.fillWidth(fraction, width: g.size.width) {
                            Capsule().fill((fraction ?? 0) >= 0.9 ? T.LD.warning : T.LD.accentText).frame(width: fill)
                        }
                    }
                }
        }
        .padding(.horizontal, T.Sp.s4)
        .padding(.vertical, T.Sp.s3 + 2)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .modifier(OptionalSeparator(on: separator))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(caption)
    }

    /// nil = nothing to draw.
    static func fillWidth(_ fraction: Double?, width: CGFloat) -> CGFloat? {
        guard let fraction, fraction > 0, width > 0 else { return nil }
        return max(2, min(1, fraction) * width)
    }
}

private struct OptionalSeparator: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.rowSeparator() } else { content }
    }
}

// MARK: - Buttons

/// Full-width accent capsule, 50 high (compact: content width, 36 high). One per screen.
struct PrimaryButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, compact: compact)
    }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(T.F.lead(.semibold))
                .foregroundStyle(T.LD.onAccent)
                .lineLimit(1)
                .padding(.horizontal, compact ? T.Sp.s4 : T.Sp.s5)
                .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 36 : 50)
                .background(T.LD.accent, in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
                .modifier(PressedLook(pressed: configuration.isPressed))
        }
    }
}

/// Same shape on the raised surface with the primary text colour.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration) }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(T.F.lead(.semibold))
                .foregroundStyle(T.LD.fg)
                .lineLimit(1)
                .padding(.horizontal, T.Sp.s5)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(T.LD.raised, in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
                .modifier(PressedLook(pressed: configuration.isPressed))
        }
    }
}

/// Accent text, 44 high touch area.
struct TextButtonStyle: ButtonStyle {
    var font: Font = T.F.lead()
    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, font: font) }
    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let font: Font
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(font)
                .foregroundStyle(T.LD.accentText)
                .frame(minHeight: T.touchMin)
                .contentShape(Rectangle())
                .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
                .animation(T.A.press, value: configuration.isPressed)
        }
    }
}

private struct PressedLook: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(pressed ? 0.85 : 1)
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .animation(T.A.press, value: pressed)
    }
}

/// A button label that keeps its width while busy: the title is replaced by a small progress ring.
struct BusyLabel: View {
    let title: String
    let busy: Bool
    var body: some View {
        ZStack {
            Text(title).opacity(busy ? 0 : 1)
            if busy { ProgressView().controlSize(.small).tint(T.LD.onAccent) }
        }
    }
}

/// The 32-pt round send button inside a composer (C6): accent with an up arrow when there is something to send,
/// the track colour with a faint arrow when empty or busy. 44-pt touch area.
struct RoundSendButton: View {
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(enabled ? T.LD.onAccent : T.LD.fgFaint)
                .frame(width: 32, height: 32)
                .background(enabled ? T.LD.accent : T.LD.track, in: Circle())
                .frame(width: T.touchMin, height: T.touchMin)
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedbackStyle())
        .disabled(!enabled)
        .animation(T.A.press, value: enabled)
    }
}

// MARK: - Sheet top bar

/// The round X at the leading edge of a sheet (spec 2.6). System close style on iOS 26 and later.
struct SheetCloseButton: View {
    let action: () -> Void
    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                Button(role: .close, action: action)
            } else {
                Button(action: action) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(T.LD.fgMuted)
                        .frame(width: 30, height: 30)
                        .background(T.LD.raised, in: Circle())
                        .frame(width: T.touchMin, height: T.touchMin)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel(tr("common.close"))
    }
}

extension View {
    /// Inline title and the round X at the leading edge. Use inside the sheet's NavigationStack.
    /// Frosted material navigation bar blurs scrolled content softly instead of razor-slicing text or bleeding behind the title.
    func sheetTopBar(_ title: String, closeID: String, closeDisabled: Bool = false, onClose: @escaping () -> Void) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.regularMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SheetCloseButton(action: onClose).disabled(closeDisabled).accessibilityIdentifier(closeID)
                }
            }
    }
}

// MARK: - Empty / gate state and inline status

/// Vertically centred, left aligned inside 20 margins: optional title, one sentence, then the actions
/// (one primary button, optionally one text button). No icons, no illustrations.
struct GateState<Actions: View>: View {
    var title: String? = nil
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: T.Sp.s6)
            if let title {
                Text(title).font(T.F.title()).foregroundStyle(T.LD.fg)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, T.Sp.s2)
            }
            Text(message).font(T.F.body()).foregroundStyle(T.LD.fgMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, T.Sp.s6)
            VStack(alignment: .leading, spacing: T.Sp.s2) { actions }
            Spacer(minLength: T.Sp.s6)
        }
        .padding(.horizontal, T.Sp.s5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

extension View {
    /// Once maintenance is over (dev-board#3198), fetches again what it had refused: `error` is what the page keeps.
    /// Not for anything the user has to decide on again: a question, a payment, a deletion.
    func afterMaintenance(_ error: String?, reload: @escaping @MainActor () async -> Void) -> some View {
        onChange(of: Maintenance.shared.isLine(error) && MaintenanceState.shared.line == nil, initial: true) { _, over in
            if over { Task { await reload() } }
        }
    }
}

/// One small line for errors and notices; errors in the danger colour with a Retry text button beside them.
/// Never an alert for an error the user can recover from.
struct StatusLine: View {
    let text: String
    var isError = false
    var retry: (() -> Void)? = nil
    var retryID: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: T.Sp.s2) {
            Text(text)
                .font(T.F.small())
                .foregroundStyle(isError && !Maintenance.shared.isLine(text) ? T.LD.danger : T.LD.fgMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button(tr("project.retry"), action: retry)
                    .buttonStyle(TextButtonStyle(font: T.F.small().weight(.semibold)))
                    .accessibilityIdentifier(retryID ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
