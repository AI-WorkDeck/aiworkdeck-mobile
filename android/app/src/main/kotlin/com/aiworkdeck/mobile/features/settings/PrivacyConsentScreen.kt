package com.aiworkdeck.mobile.features.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.mobilePrivacyUrl
import com.aiworkdeck.mobile.services.mobileTermsUrl

/** Shown before restoring a session or requesting device permissions. */
@Composable
fun PrivacyConsentScreen(onAccept: () -> Unit, onDecline: () -> Unit) {
    LightStatusBar()
    val uriHandler = LocalUriHandler.current
    Column(
        modifier = Modifier.fillMaxSize().background(Tk.L.bg).safeDrawingPadding().readableWidth()
            .verticalScroll(rememberScrollState()).padding(Tk.Sp.gutter),
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s6),
    ) {
        Text(tr("privacy.title"), style = Fonts.display(), color = Tk.L.fg)
        Text(tr("privacy.summary"), style = Fonts.body(), color = Tk.L.fg)
        // The two documents belong together: adjacent rows, flush with the text above (as on iOS).
        Column {
            TextButton(onClick = { uriHandler.openUri(mobileTermsUrl(BuildConfig.FLAVOR)) }, contentPadding = PaddingValues(0.dp)) {
                Text(tr("login.terms"), color = Tk.L.accentText)
            }
            TextButton(onClick = { uriHandler.openUri(mobilePrivacyUrl(BuildConfig.FLAVOR)) }, contentPadding = PaddingValues(0.dp)) {
                Text(tr("privacy.policy"), color = Tk.L.accentText)
            }
        }
        Button(onClick = onAccept, modifier = Modifier.fillMaxWidth(), colors = ButtonDefaults.buttonColors(containerColor = Tk.L.accent, contentColor = Tk.L.onAccent)) { Text(tr("privacy.accept")) }
        TextButton(onClick = onDecline, modifier = Modifier.fillMaxWidth()) { Text(tr("privacy.decline"), color = Tk.L.accentText) }
    }
}
