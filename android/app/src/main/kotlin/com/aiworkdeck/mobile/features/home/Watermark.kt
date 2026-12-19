package com.aiworkdeck.mobile.features.home

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material3.Text
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.services.Loc
import java.time.Instant

/**
 * 淡水印：时间到秒、项目名、坐标与精度。
 *
 * **只叠加在取景与展示层，不烧录进照片字节**：照片是 JPEG 直出保 SHA-256「原始采集」，
 * 烧录会毁掉证据链（决策 D3，与 iOS 同）。
 */
@Composable
fun Watermark(now: Instant, projectName: String, loc: Loc?, modifier: Modifier = Modifier, coordOverride: String? = null) {
    // 底部轻暗色渐变衬底 + 投影：浅色纸面、强光天空下仍清晰可读，不抢画面
    val shadow = Shadow(Color.Black.copy(alpha = 0.65f), Offset(0f, 1.5f), 4f)
    Box(
        modifier
            .fillMaxWidth()
            .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.58f))))
            .padding(top = Tk.Sp.s6, start = Tk.Sp.s3, end = Tk.Sp.s3, bottom = Tk.Sp.s3),
    ) {
        Column {
            Text(WatermarkFormat.time(now), style = Fonts.mono(Tk.Ty.small).copy(shadow = shadow), color = Color.White.copy(alpha = 0.94f))
            Text(
                projectName, style = Fonts.micro().copy(shadow = shadow), color = Color.White.copy(alpha = 0.88f),
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Text(coordOverride ?: WatermarkFormat.coord(loc), style = Fonts.mono(Tk.Ty.nano).copy(shadow = shadow), color = Color.White.copy(alpha = 0.86f))
        }
    }
}
