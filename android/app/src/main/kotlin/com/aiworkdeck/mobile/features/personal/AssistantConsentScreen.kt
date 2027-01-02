// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.FullScreenLayer
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.TextLinkButton
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.readableWidth
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.mobilePrivacyUrl

/** Contract keys of the four parts, title to text. The two sites send content to different processors. */
internal fun assistantConsentSections(region: AccountRegion): List<Pair<String, String>> {
    val key = "personal.assistantConsent"
    return listOf(
        "$key.content.title" to "$key.content",
        "$key.processor.title" to "$key.processor.${region.raw}",
        "$key.billing.title" to "$key.billing",
        "$key.off.title" to "$key.off",
    )
}

/**
 * What the user agrees to before the Assistant is turned on (dev-board#3076). Opening or closing it sends nothing. The
 * processor and the policy follow the account's site, not the edition: the international edition also signs in to
 * mainland accounts.
 */
@Composable
internal fun AssistantConsentScreen(region: AccountRegion, busy: Boolean = false, onAgree: () -> Unit, onDismiss: () -> Unit) {
    val uriHandler = LocalUriHandler.current
    var linkFailed by remember { mutableStateOf(false) }
    // The layer slides away after the answer; a second tap on the way out must not agree twice.
    var agreed by remember { mutableStateOf(false) }
    // The layer's window takes its direction from the phone's language, not from the app's (as in ConfirmDialog).
    val direction = LocalLayoutDirection.current
    FullScreenLayer(onDismiss) { close ->
        CompositionLocalProvider(LocalLayoutDirection provides direction) {
            Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
                SheetTopBar("", onClose = close, modifier = Modifier.readableWidth(), closeTag = "assistantConsent.close")
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth()
                    .padding(horizontal = Tk.Sp.s5).padding(bottom = Tk.Sp.s4), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s5)) {
                    Text(tr("personal.assistantConsent.title"), style = Fonts.display(), color = Tk.L.fg,
                        modifier = Modifier.padding(top = Tk.Sp.s2).semantics { heading() })
                    assistantConsentSections(region).forEach { (title, text) ->
                        Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                            Text(tr(title), style = Fonts.lead().copy(fontWeight = FontWeight.SemiBold), color = Tk.L.fg, modifier = Modifier.semantics { heading() })
                            Text(tr(text), style = Fonts.body(), color = Tk.L.fg)
                        }
                    }
                    TextLinkButton(tr("privacy.policy"), { linkFailed = runCatching { uriHandler.openUri(mobilePrivacyUrl(region.raw)) }.isFailure },
                        modifier = Modifier.offset(x = -Tk.Sp.s2).testTag("assistantConsent.privacy"), underlined = true)
                    if (linkFailed) StatusLine(tr("login.webError"), error = true)
                }
                Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    PrimaryButton(tr("backup.enable"), onClick = { if (!agreed && !busy) { agreed = true; onAgree(); close() } }, enabled = !busy, modifier = Modifier.testTag("assistantConsent.agree"))
                    TextLinkButton(tr("backup.decline"), close, modifier = Modifier.fillMaxWidth().testTag("assistantConsent.decline"))
                }
            }
        }
    }
}
