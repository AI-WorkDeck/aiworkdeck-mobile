// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.firm

import com.aiworkdeck.mobile.design.readableWidth
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.firm.FirmAccess
import com.aiworkdeck.mobile.services.firm.FirmLink
import com.aiworkdeck.mobile.services.firm.FirmPortal
import com.aiworkdeck.mobile.services.firm.FirmPortalLink
import com.aiworkdeck.mobile.services.firm.FirmStatus
import kotlinx.coroutines.launch

/** Join a firm's portal and manage linked portals (iOS FirmJoinView). The Reviews tab appears once a firm approves. */
@Composable
fun FirmJoinScreen(portal: FirmPortal, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val links by portal.links.collectAsState()
    var link by remember { mutableStateOf("") }
    var trial by remember { mutableStateOf("") }
    var showTrial by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    fun join() = scope.launch {
        error = null
        val id = FirmPortalLink.portal(link) ?: run { error = tr("firm.join.badHost"); return@launch }
        working = true
        try {
            if (portal.scope == null) portal.restore()
            val key = portal.connect(id, if (showTrial) trial else null)
            error = key?.let { tr(it) }
            if (key == null) { link = ""; trial = ""; showTrial = false }
        } finally { working = false }
    }
    BackHandler(enabled = !working, onBack = onClose)
    LightStatusBar()
    // Spec 5 (S2): a form on `page` with the round X; linked portals as rows; the link field on `raised`; "Connect" as
    // the one primary button, pinned above the keyboard; the trial code as a text button until it is needed.
    WorkdeckTheme(dark = false) {
        Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
            SheetTopBar(tr("firm.settings.title"), onClose = { if (!working) onClose() }, modifier = Modifier.readableWidth())
            Column(
                Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s5),
                verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
            ) {
                // Every linked portal stays visible, including one that can't be reached now, so it can be retried or removed.
                for (l in links) LinkRow(l, onCheck = { scope.launch { l.check() } }, onLeave = { portal.disconnect(l.portalID) })
                if (links.isNotEmpty()) Text(tr("firm.join.title"), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s4))
                Text(tr("firm.join.body"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(top = Tk.Sp.s2))
                FormField(link, { link = it }, tr("firm.join.link"), keyboardType = KeyboardType.Uri, enabled = !working,
                    modifier = Modifier.testTag("firm.join.link"))
                if (showTrial) FormField(trial, { trial = it }, tr("firm.trial.code"), secret = true, enabled = !working,
                    modifier = Modifier.testTag("firm.join.trial"))
                else TextLinkButton(tr("firm.trial.use"), { showTrial = true }, enabled = !working, modifier = Modifier.offset(x = -Tk.Sp.s2))
                error?.let { StatusLine(it, error = true, modifier = Modifier.testTag("firm.join.error")) }
            }
            PrimaryButton(tr("firm.join.connect"), onClick = { join() }, busy = working, enabled = link.isNotBlank(),
                modifier = Modifier.readableWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3).testTag("firm.join.connect"))
        }
    }
}

@Composable
private fun LinkRow(l: FirmLink, onCheck: () -> Unit, onLeave: () -> Unit) {
    val state by l.state.collectAsState()
    if (state.access == FirmAccess.none) return
    Column(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2)) {
        val status = FirmStatus.link(state.access, l.firmName)
        Text(status?.let { tr(it.first, it.second) } ?: l.firmName, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.testTag("firm.join.status"))
        if (state.access == FirmAccess.failed) Text(tr("firm.error.network"), style = Fonts.body(), color = Tk.L.danger)
        state.me?.trialUntil?.let { Text(tr("firm.trial.until", mapOf("date" to it.take(10))), style = Fonts.body(), color = Tk.L.fgMuted) }
        Row(Modifier.offset(x = -Tk.Sp.s2), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
            if (state.access in setOf(FirmAccess.pending, FirmAccess.checking, FirmAccess.failed)) TextLinkButton(tr("firm.status.check"), onCheck)
            TextLinkButton(tr("firm.leave"), onLeave, color = Tk.L.danger, modifier = Modifier.testTag("firm.leave"))
        }
        Hairline(color = Tk.L.rule)
    }
}
