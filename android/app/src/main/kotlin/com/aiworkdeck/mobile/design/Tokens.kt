package com.aiworkdeck.mobile.design

import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.aiworkdeck.contract.T

/**
 * `com.aiworkdeck.contract.T` 转成 Compose 类型：颜色 ARGB `Long` → `Color`，间距 `Int`(dp) → `Dp`，
 * 字号 `Int`(sp) → `TextUnit`。逐字段手写，不用反射——契约改了字段这里编译不过，比运行时漏映射早发现。
 */
object Tk {
    /**
     * 浅色（主界面之外大多数屏）。底是纯白不是浅灰。
     *
     * Follows system dark mode: on a normal screen with the system in dark mode ([LocalNightPaper])
     * each member reads [Paper.Night] instead of [Paper.Day], so call sites stay `Tk.L.x`.
     * Functional dark screens (`WorkdeckTheme(dark = true)`) never set the local and keep [Paper.Day].
     * Members are `@Composable` getters; outside composition use [Paper.Day] / [Paper.Night] directly.
     */
    object L {
        private val p: Paper @Composable @ReadOnlyComposable get() = Paper.of(LocalNightPaper.current)
        // Roles of the visual upgrade (spec 1.1); see [Paper] for each one's use.
        val page: Color @Composable @ReadOnlyComposable get() = p.page
        val groupedPage: Color @Composable @ReadOnlyComposable get() = p.groupedPage
        val card: Color @Composable @ReadOnlyComposable get() = p.card
        val raised: Color @Composable @ReadOnlyComposable get() = p.raised
        val track: Color @Composable @ReadOnlyComposable get() = p.track
        val fg: Color @Composable @ReadOnlyComposable get() = p.fg
        val fgMuted: Color @Composable @ReadOnlyComposable get() = p.fgMuted
        val fgFaint: Color @Composable @ReadOnlyComposable get() = p.fgFaint
        val rule: Color @Composable @ReadOnlyComposable get() = p.rule
        val ruleStrong: Color @Composable @ReadOnlyComposable get() = p.ruleStrong
        /** The accent FILL (buttons, send, avatar, switch track). Text and icons use [accentText]. */
        val accent: Color @Composable @ReadOnlyComposable get() = p.accent
        /** Links, tinted icons, selected tab, accent text, progress and bar fills on a dark page. */
        val accentText: Color @Composable @ReadOnlyComposable get() = p.accentText
        /** Text/icons on an [accent] fill (PrimaryButton): white in both modes. */
        val onAccent: Color @Composable @ReadOnlyComposable get() = p.onAccent
        val danger: Color @Composable @ReadOnlyComposable get() = p.danger
        val warning: Color @Composable @ReadOnlyComposable get() = p.warning
        // Older names, kept for current call sites.
        val bg: Color @Composable @ReadOnlyComposable get() = p.bg
        val sunken: Color @Composable @ReadOnlyComposable get() = p.sunken
        val accentWash: Color @Composable @ReadOnlyComposable get() = p.accentWash
    }

    /** 深色（取景器、影像浏览——功能性深色，不是全局主题）。 */
    object D {
        val bg: Color = Color(T.D.bg)
        val surface: Color = Color(T.D.surface)
        val fg: Color = Color(T.D.fg)
        val fgMuted: Color = Color(T.D.fgMuted)
        val rule: Color = Color(T.D.rule)
        val groupedBg: Color = Color(T.D.groupedBg)
        val surface2: Color = Color(T.D.surface2)
        val surface3: Color = Color(T.D.surface3)
        val fgFaint: Color = Color(T.D.fgFaint)
        val ruleStrong: Color = Color(T.D.ruleStrong)
        /** The dark accent fill (white on it, 5.03:1). Dark accent text is [S.arrivedOnDark]. */
        val accent: Color = Color(T.D.accent)
    }

    /** Assistant avatars: background and character colour of a tone (contract AvL / AvD); an unknown tone is pine. */
    @Composable @ReadOnlyComposable
    fun avatarTone(tone: String): Pair<Color, Color> = avatarTone(tone, LocalNightPaper.current)
    fun avatarTone(tone: String, night: Boolean): Pair<Color, Color> {
        val (bg, fg) = when (tone) {
            "slate" -> if (night) T.AvD.slateBg to T.AvD.slateFg else T.AvL.slateBg to T.AvL.slateFg
            "sand" -> if (night) T.AvD.sandBg to T.AvD.sandFg else T.AvL.sandBg to T.AvL.sandFg
            "plum" -> if (night) T.AvD.plumBg to T.AvD.plumFg else T.AvL.plumBg to T.AvL.plumFg
            "ink" -> if (night) T.AvD.inkBg to T.AvD.inkFg else T.AvL.inkBg to T.AvL.inkFg
            else -> if (night) T.AvD.pineBg to T.AvD.pineFg else T.AvL.pineBg to T.AvL.pineFg
        }
        return Color(bg) to Color(fg)
    }

    /** 状态点颜色。只用于小圆点与小字号文本，不做色块。 */
    object S {
        val waiting: Color = Color(T.S.waiting)
        val moving: Color = Color(T.S.moving)
        val arrived: Color = Color(T.S.arrived)
        val failed: Color = Color(T.S.failed)
        val waitingOnDark: Color = Color(T.S.waitingOnDark)
        val movingOnDark: Color = Color(T.S.movingOnDark)
        val arrivedOnDark: Color = Color(T.S.arrivedOnDark)
        val failedOnDark: Color = Color(T.S.failedOnDark)
        /**
         * Error and destructive text. On any dark surface ([LocalOnDark]: functional dark screens and
         * system dark mode) [failed] is only 3.4:1, so text reads [failedOnDark]. Dots, icons and
         * borders keep [failed].
         */
        val failedText: Color @Composable @ReadOnlyComposable get() = if (LocalOnDark.current) failedOnDark else failed
    }

    object Sp {
        val s1: Dp = T.Sp.s1.dp
        val s2: Dp = T.Sp.s2.dp
        val s3: Dp = T.Sp.s3.dp
        val s4: Dp = T.Sp.s4.dp
        val s5: Dp = T.Sp.s5.dp
        val s6: Dp = T.Sp.s6.dp
        val s8: Dp = T.Sp.s8.dp
        val s10: Dp = T.Sp.s10.dp
        val s16: Dp = T.Sp.s16.dp
        val gutter: Dp = T.Sp.gutter.dp
    }

    object Ty {
        val hero: TextUnit = T.Ty.hero.sp
        val display: TextUnit = T.Ty.display.sp
        val title: TextUnit = T.Ty.title.sp
        val reading: TextUnit = T.Ty.reading.sp
        val clock: TextUnit = T.Ty.clock.sp
        val heading: TextUnit = T.Ty.heading.sp
        val body: TextUnit = T.Ty.body.sp
        val small: TextUnit = T.Ty.small.sp
        val micro: TextUnit = T.Ty.micro.sp
        val nano: TextUnit = T.Ty.nano.sp
        val figure: TextUnit = T.Ty.figure.sp
        /** 17sp, one step above Android's body (16sp through [Fonts.body]). */
        val lead: TextUnit = T.Ty.lead.sp
    }

    /** Corner radii (dp). `pill` is any value past half the height: a capsule. */
    object R {
        val sm: Dp = T.R.sm.dp
        val md: Dp = T.R.md.dp
        val lg: Dp = T.R.lg.dp
        val field: Dp = T.R.field.dp
        val pill: Dp = T.R.pill.dp
    }

    /**
     * The normal screens' palette, light ([Day]) and system dark mode ([Night]); the same roles as iOS `T.LD`
     * (visual upgrade spec 1.1). Every value is an existing contract token. Functional dark screens use [D].
     *
     * Roles: [page] flat pages; [groupedPage] settings and forms; [card] groups on a grouped page; [raised] user
     * bubble, input field, secondary button, bars; [track] usage-bar track and pressed [raised]; [fg] / [fgMuted] /
     * [fgFaint] text steps; [rule] hairlines; [ruleStrong] focused field outline; [accent] the FILL; [accentText]
     * accent-coloured text and icons; [onAccent] text on [accent]; [danger] error text; [warning] usage at 90% or more.
     * Older names: [bg] (= [page]), [sunken] (Mist / the dark card surface), [accentWash] (selected row).
     */
    data class Paper(
        val page: Color, val groupedPage: Color, val card: Color, val raised: Color, val track: Color,
        val fg: Color, val fgMuted: Color, val fgFaint: Color, val rule: Color, val ruleStrong: Color,
        val accent: Color, val accentText: Color, val onAccent: Color, val danger: Color, val warning: Color,
        val bg: Color, val sunken: Color, val accentWash: Color,
    ) {
        companion object {
            val Day = Paper(
                page = Color(T.L.bg), groupedPage = Color(T.L.grouped), card = Color(T.L.bg), raised = Color(T.L.sunken),
                track = Color(T.L.track), fg = Color(T.L.fg), fgMuted = Color(T.L.fgMuted), fgFaint = Color(T.L.fgFaint),
                rule = Color(T.L.rule), ruleStrong = Color(T.L.ruleStrong), accent = Color(T.L.accent),
                accentText = Color(T.L.accent), onAccent = Color.White, danger = Color(T.S.failed), warning = Color(T.S.waiting),
                bg = Color(T.L.bg), sunken = Color(T.L.sunken), accentWash = Color(T.L.accentWash),
            )
            val Night = Paper(
                page = Color(T.D.bg), groupedPage = Color(T.D.groupedBg), card = Color(T.D.surface), raised = Color(T.D.surface2),
                track = Color(T.D.surface3), fg = Color(T.D.fg), fgMuted = Color(T.D.fgMuted), fgFaint = Color(T.D.fgFaint),
                rule = Color(T.D.rule), ruleStrong = Color(T.D.ruleStrong), accent = Color(T.D.accent),
                accentText = Color(T.S.arrivedOnDark), onAccent = Color.White, danger = Color(T.S.failedOnDark),
                warning = Color(T.S.waitingOnDark),
                bg = Color(T.D.bg), sunken = Color(T.D.surface), accentWash = Color(T.D.rule),
            )
            fun of(night: Boolean): Paper = if (night) Night else Day
        }
    }

    /** 最小可点触尺寸——现场单手操作，闭着眼睛也要按得到。 */
    val touchMin: Dp = T.touchMin.dp
}
