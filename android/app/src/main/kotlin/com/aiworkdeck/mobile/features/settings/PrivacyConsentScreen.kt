package com.aiworkdeck.mobile.features.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.TextLinkButton
import androidx.compose.ui.unit.em
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.mobileTermsUrl

/**
 * Shown before restoring a session or requesting device permissions. Spec 5: `page`, 20 margins, the title as
 * display, the notice text unchanged, the two documents as text buttons under it, then the one primary button with
 * the way out as a text button, pinned at the bottom.
 */
@Composable
fun PrivacyConsentScreen(onAccept: () -> Unit, onDecline: () -> Unit) {
    LightStatusBar()
    val uriHandler = LocalUriHandler.current
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        Column(
            modifier = Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth()
                .padding(horizontal = Tk.Sp.s5).padding(top = Tk.Sp.s10, bottom = Tk.Sp.s4),
            verticalArrangement = Arrangement.spacedBy(Tk.Sp.s4),
        ) {
            Text(tr("privacy.title"), style = Fonts.display(), color = Tk.L.fg)
            Text(tr("privacy.summary"), style = Fonts.lead().copy(lineHeight = 1.45.em), color = Tk.L.fg)
            // The two documents belong together: one row of underlined text buttons, flush with the text above.
            FlowRow(Modifier.fillMaxWidth().offset(x = -Tk.Sp.s2), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                TextLinkButton(tr("login.terms"), { uriHandler.openUri(mobileTermsUrl(BuildConfig.FLAVOR)) }, underlined = true)
                TextLinkButton(tr("privacy.policy"), { uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR)) }, underlined = true)
            }
        }
        Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
            PrimaryButton(tr("privacy.accept"), onClick = onAccept)
            TextLinkButton(tr("privacy.decline"), onDecline, modifier = Modifier.fillMaxWidth(), color = Tk.L.fgMuted)
        }
    }
}
