// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// 跟随系统深浅色的令牌对（T.L 浅 / T.D 深）。给跟随系统外观的界面用（个人、工作区、律所审阅）；
/// 首页与图库恒为深色，直接用 T.D。只组合现有令牌，不新造颜色。
extension T {
    enum LD {
        /// 平铺页面底：浅色 bg（色源 light/surface，即页面底）/ 深色 bg
        static let page = pair(T.L.bg, T.D.bg)
        /// 分组页面底（卡片下面那层）：浅色 sunken（色源 light/bg）/ 深色 bg
        static let groupedPage = pair(T.L.sunken, T.D.bg)
        /// 卡片与列表行：浅色 bg（色源 light/surface）/ 深色 surface
        static let surface = pair(T.L.bg, T.D.surface)
        /// 卡片上的输入框底。深色没有 sunken 令牌，用 10% 白的 rule 做填充。
        static let field = pair(T.L.sunken, T.D.rule)
        /// Fixed bar over the page (Mist in light, the raised surface in dark). Always with a `rule` line on its edge.
        static let bar = pair(T.L.sunken, T.D.surface)
        /// 选中行。深色没有 accentWash 令牌，同样用 rule 填充。
        static let selection = pair(T.L.accentWash, T.D.rule)
        static let fg = pair(T.L.fg, T.D.fg)
        static let fgMuted = pair(T.L.fgMuted, T.D.fgMuted)
        /// 深色没有 fgFaint 令牌，退到 fgMuted（宁可清楚一点，不新造灰）。
        /// Decoration only (separators, placeholder glyphs): about 2.5:1. Text that carries information uses fgMuted (lane X rule).
        static let fgFaint = pair(T.L.fgFaint, T.D.fgMuted)
        static let rule = pair(T.L.rule, T.D.rule)
        static let accent = pair(T.L.accent, T.S.arrivedOnDark)
        /// Text on a filled toolbar pill. The dark accent on the dark pill is about 4.4:1, under 4.5, so dark uses fg.
        static let pillText = pair(T.L.accent, T.D.fg)
        /// Error text: danger on light (5.3:1), danger-text on dark (7.5:1). S.failed alone is 3.3:1 on the dark page (#239 review M2).
        static let failedText = pair(T.S.failed, T.S.failedOnDark)
        /// Label on a filled accent button: white on the light accent, dark ink on the pale dark accent
        /// (white on Sage #93B9AA is 2.15:1; the dark page #151A19 on it is 8.18:1).
        static let onAccent = pair(.white, T.D.bg)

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
    private static var system: ColorScheme { scene?.screen.traitCollection.userInterfaceStyle == .dark ? .dark : .light }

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
