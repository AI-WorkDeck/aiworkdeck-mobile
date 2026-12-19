package com.aiworkdeck.mobile.design

import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/**
 * 字重/字体不是纯数据，手写在这里；尺寸引用 [Tk.Ty]（生成自契约）。
 * 与 iOS `T.F`（`ios/Sources/Design/Typography.swift`）同名同用途。
 */
object Fonts {
    /** 只给关键数字：等宽、Light。 */
    fun hero(): TextStyle = TextStyle(fontSize = Tk.Ty.hero, fontWeight = FontWeight.Light, fontFamily = FontFamily.Monospace)
    /** The one key number on a page (balance): semibold, tabular digits. */
    fun figure(): TextStyle = TextStyle(fontSize = Tk.Ty.figure, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
    /**
     * Chat text, row titles and values, input text; button labels pass [FontWeight.SemiBold]. 17sp, the contract's lead
     * as is: one step above [body], which Android already draws at 16sp (+1sp, dev-board#2403), so the two stay distinct.
     */
    fun lead(weight: FontWeight = FontWeight.Normal): TextStyle = TextStyle(fontSize = Tk.Ty.lead, fontWeight = weight)
    /** The Assistant answer (spec 3): [lead] with about 1.5 line height, the same size as the user's own text. */
    fun answer(): TextStyle = lead().copy(lineHeight = 1.5.em)
    /** Figures in a column or beside a bar (usage, amounts): the same style with tabular digits. */
    fun tabular(style: TextStyle): TextStyle = style.copy(fontFeatureSettings = "tnum")
    fun display(): TextStyle = TextStyle(fontSize = Tk.Ty.display, fontWeight = FontWeight.SemiBold)
    fun title(): TextStyle = TextStyle(fontSize = Tk.Ty.title, fontWeight = FontWeight.SemiBold)
    /** The recording clock in Capture's audio mode (prototype .c-time, 84 thin). */
    fun clock(): TextStyle = TextStyle(fontSize = Tk.Ty.clock, fontWeight = FontWeight.Thin)
    fun heading(): TextStyle = TextStyle(fontSize = Tk.Ty.heading, fontWeight = FontWeight.SemiBold)
    /** One step above the shared 15: at 15 sp Android text read visibly smaller than the iPhone's body (lead, R2 review). */
    fun body(): TextStyle = TextStyle(fontSize = (Tk.Ty.body.value + 1).sp)
    fun small(): TextStyle = TextStyle(fontSize = Tk.Ty.small)
    fun micro(): TextStyle = TextStyle(fontSize = Tk.Ty.micro)

    /**
     * 全大写、字距拉开的小标签——这套排版的签名。字距在这里（0.14em），大写在调用方做
     * （`text.uppercase()`）：`TextStyle` 没有大小写变换，中文文案本来就没有大小写，
     * 只对英文词典生效，符合预期。
     */
    fun nano(): TextStyle = TextStyle(fontSize = Tk.Ty.nano, fontWeight = FontWeight.Medium, letterSpacing = 0.14.em)

    /** 哈希、时间、坐标、计数一律等宽——取证信息要能逐字符核对。 */
    fun mono(size: TextUnit, weight: FontWeight = FontWeight.Normal): TextStyle =
        TextStyle(fontSize = size, fontWeight = weight, fontFamily = FontFamily.Monospace)
}
