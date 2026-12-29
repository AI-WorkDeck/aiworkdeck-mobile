// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// 跟随系统深浅色的令牌对（T.L 浅 / T.D 深）。给跟随系统外观的界面用（个人、工作区、律所审阅）；
/// 首页与图库恒为深色，直接用 T.D。只组合现有令牌，不新造颜色。
/// Android 的同一套角色在 `android/.../design/Tokens.kt` 的 `Tk.Paper`（经 `Tk.L` 读取）。
extension T {
    enum LD {
        // MARK: Roles (visual upgrade spec 1.1, 2026-12-18). Feature code picks these; the always-dark
        // camera, library and viewer keep T.D. Every value is an existing contract token (palette roles).

        /// Flat pages: projects, files, chat, calendar.
        static let page = pair(T.L.bg, T.D.bg)
        /// Grouped pages: settings, account, forms, detail sheets.
        static let groupedPage = pair(T.L.grouped, T.D.groupedBg)
        /// Groups on a grouped page.
        static let card = pair(T.L.bg, T.D.surface)
        /// User bubble, input field, secondary button, bars (Mist in light).
        static let raised = pair(T.L.sunken, T.D.surface2)
        /// Usage bar track; pressed state of `raised`.
        static let track = pair(T.L.track, T.D.surface3)
        static let fg = pair(T.L.fg, T.D.fg)
        /// Secondary text, values.
        static let fgMuted = pair(T.L.fgMuted, T.D.fgMuted)
        /// Captions, placeholders, chevrons. At least 4.5:1 on every surface above (scripts/check-palette.mjs).
        static let fgFaint = pair(T.L.fgFaint, T.D.fgFaint)
        /// Hairlines inside cards and lists.
        static let rule = pair(T.L.rule, T.D.rule)
        /// Field outline when focused, dividers on `raised`.
        static let ruleStrong = pair(T.L.ruleStrong, T.D.ruleStrong)
        /// FILL: primary button, send button, avatar, bar fill (a dark bar fill uses `accentText`). Not for text.
        static let accent = pair(T.L.accent, T.D.accent)
        /// Links, tinted icons, selected tab, accent-coloured text.
        static let accentText = pair(T.L.accent, T.S.arrivedOnDark)
        /// Text and icons on `accent`: white in both modes (9.53:1 light, 5.03:1 dark).
        static let onAccent = pair(.white, .white)
        /// Error text, sign out.
        static let danger = pair(T.S.failed, T.S.failedOnDark)
        /// Usage at or above 90%.
        static let warning = pair(T.S.waiting, T.S.waitingOnDark)

        // MARK: Older names, kept so current call sites keep their look

        /// Same as `card`.
        static let surface = card
        /// Same as `danger`.
        static let failedText = danger
        /// Input field on a card. Dark is the 10% white rule, not `raised`; new code uses `raised`.
        static let field = pair(T.L.sunken, T.D.rule)
        /// Fixed bar over the page (Mist in light, the card surface in dark). Always with a `rule` line on its edge.
        static let bar = pair(T.L.sunken, T.D.surface)
        /// Selected row. Dark is the 10% white rule.
        static let selection = pair(T.L.accentWash, T.D.rule)
        /// Accent text on a toolbar pill. Dark uses fg: the earlier note put the dark accent text at about 4.4:1 on the
        /// dark pill, and the toolbar glass behind it is not a solid surface the palette check can compute. Not a spec role.
        static let pillText = pair(T.L.accent, T.D.fg)

        static func pair(_ light: Color, _ dark: Color) -> Color {
            Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        }
    }
}

extension View {
    /// 列表 / 表单铺在纸面上，不用 iOS 分组灰。行底另用 `.listRowBackground(T.LD.surface)`。
    func paperList() -> some View {
        scrollContentBackground(.hidden).background(T.LD.groupedPage)
    }

    /// R2 (dev-board#2342): one flat page, rows divided by thin lines, no cards.
    func flatList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).background(T.LD.page)
    }
}

extension View {
    /// For a full-screen cover opened over the always-dark viewfinder: light or dark as the phone is set (dev-board#2342).
    func followsSystemAppearance() -> some View { modifier(SystemAppearance()) }
}

/// Leaving the cover's scheme unset would inherit Capture's dark, and so would the window scene's traits.
/// The screen's traits are not overridden by any window: they are the phone's setting. They are read when the
/// cover opens, when the app comes back to the front (the switch is in Settings or Control Center) and on any
/// trait change the scene reports.
private struct SystemAppearance: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @State private var scheme = Self.system
    @State private var registration: (any UITraitChangeRegistration)?

    private static var scene: UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }
    private static var system: ColorScheme { ContractBrand.darkMode && scene?.screen.traitCollection.userInterfaceStyle == .dark ? .dark : .light }

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
            .onAppear {
                scheme = Self.system
                registration = Self.scene?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (_: UIWindowScene, _) in
                    scheme = Self.system
                }
            }
            .onChange(of: phase) { _, now in if now == .active { scheme = Self.system } }
            .onDisappear {
                if let registration { Self.scene?.unregisterForTraitChanges(registration) }
                registration = nil
            }
    }
}
