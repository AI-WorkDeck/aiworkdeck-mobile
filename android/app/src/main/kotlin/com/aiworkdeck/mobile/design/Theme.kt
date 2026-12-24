package com.aiworkdeck.mobile.design

import android.app.Activity
import android.content.ContextWrapper

import androidx.compose.foundation.isSystemInDarkTheme
import com.aiworkdeck.contract.ContractBrand
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat

/**
 * 当前屏是否深色：功能性深色（取景器、影像浏览，调用方显式传 `dark = true`），或普通屏跟随
 * 系统深色模式。组件读 [LocalOnDark] 决定用 `Tk.L` 还是 `Tk.D` / `*OnDark` 状态色。
 */
val LocalOnDark = staticCompositionLocalOf { false }

/**
 * A normal (light) screen while the system is in dark mode: `Tk.L` reads `Tk.Paper.Night`.
 * Set only by `WorkdeckTheme(dark = false)`; functional dark screens never set it.
 */
val LocalNightPaper = staticCompositionLocalOf { false }

/**
 * Material3 在这里只当容器：只喂 colorScheme.background/onBackground，其余配色、字号、间距
 * 组件一律直读 [Tk]，不经 MaterialTheme 的 typography/shape。
 */
@Composable
fun WorkdeckTheme(dark: Boolean, content: @Composable () -> Unit) {
    // dark = true is the functional dark (always dark); dark = false follows the system dark mode.
    val night = !dark && systemDark()
    CompositionLocalProvider(LocalOnDark provides (dark || night), LocalNightPaper provides night) {
        // 每个 Material 槽位都接到令牌上：漏接的槽会回落到 Material 默认的紫色（11-12 实测满屏淡紫）。
        val scheme = if (dark) {
            darkColorScheme(
                primary = Tk.D.fg, onPrimary = Tk.D.bg, primaryContainer = Tk.D.surface, onPrimaryContainer = Tk.D.fg,
                secondary = Tk.D.fgMuted, onSecondary = Tk.D.bg, secondaryContainer = Tk.D.surface, onSecondaryContainer = Tk.D.fg,
                tertiary = Tk.D.fgMuted, onTertiary = Tk.D.bg,
                background = Tk.D.bg, onBackground = Tk.D.fg,
                surface = Tk.D.surface, onSurface = Tk.D.fg, surfaceVariant = Tk.D.surface, onSurfaceVariant = Tk.D.fgMuted,
                surfaceContainer = Tk.D.surface, surfaceContainerHigh = Tk.D.surface, surfaceContainerHighest = Tk.D.surface,
                surfaceContainerLow = Tk.D.bg, surfaceContainerLowest = Tk.D.bg,
                outline = Tk.D.rule, outlineVariant = Tk.D.rule,
                inverseSurface = Tk.D.fg, inverseOnSurface = Tk.D.bg, inversePrimary = Tk.Paper.Day.accentText,
                error = Tk.S.failedOnDark, onError = Tk.D.bg,
            )
        } else {
            lightColorScheme(
                // primary tints text buttons, progress and cursors, so it is the text accent. A filled Material
                // Button that wants the accent fill passes containerColor = Tk.L.accent and contentColor = Tk.L.onAccent.
                primary = Tk.L.accentText, onPrimary = Tk.L.bg, primaryContainer = Tk.L.accentWash, onPrimaryContainer = Tk.L.accentText,
                secondary = Tk.L.accentText, onSecondary = Tk.L.bg, secondaryContainer = Tk.L.accentWash, onSecondaryContainer = Tk.L.accentText,
                tertiary = Tk.L.fgMuted, onTertiary = Tk.L.bg,
                background = Tk.L.bg, onBackground = Tk.L.fg,
                surface = Tk.L.bg, onSurface = Tk.L.fg, surfaceVariant = Tk.L.sunken, onSurfaceVariant = Tk.L.fgMuted,
                surfaceContainer = Tk.L.bg, surfaceContainerHigh = Tk.L.bg, surfaceContainerHighest = Tk.L.sunken,
                surfaceContainerLow = Tk.L.bg, surfaceContainerLowest = Tk.L.bg,
                outline = Tk.L.ruleStrong, outlineVariant = Tk.L.rule,
                // Snackbar: inverse of the page. Its action needs an accent that reads on that inverse.
                inverseSurface = Tk.L.fg, inverseOnSurface = Tk.L.bg,
                inversePrimary = if (night) Tk.Paper.Day.accentText else Tk.S.arrivedOnDark,
                error = Tk.S.failedText, onError = Tk.L.bg,
            )
        }
        MaterialTheme(colorScheme = scheme, content = content)
    }
}

/**
 * 全屏 Dialog 有自己的窗口，在 Dialog 内调用即改它的状态栏图标颜色；Activity 主窗口由
 * `MainActivity` 统一按当前屏（深色取景器/资料库 vs 浅色屏）与系统深色模式决定，避免切页时
 * `onDispose` 覆盖主窗口状态栏图标颜色。
 */
@Composable
fun LightStatusBar() {
    val view = LocalView.current
    val night = systemDark()
    DisposableEffect(view, night) {
        val window = (view.parent as? DialogWindowProvider)?.window
        val controller = window?.let { WindowCompat.getInsetsController(it, view) }
        val previous = controller?.isAppearanceLightStatusBars
        controller?.isAppearanceLightStatusBars = !night
        onDispose { if (previous != null) controller.isAppearanceLightStatusBars = previous }
    }
}

/** The phone's dark setting; always false for a brand without a dark theme. */
@Composable
fun systemDark(): Boolean = ContractBrand.darkMode && isSystemInDarkTheme()
