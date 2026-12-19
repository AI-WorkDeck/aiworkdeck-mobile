// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.design.CheckRow
import com.aiworkdeck.mobile.design.KitSheet
import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountRegion
import com.aiworkdeck.mobile.services.ServiceLocator

/**
 * The language choice (login and Account): "Follow system" and the 20 languages in their own names, a check on the
 * current one. Picking applies at once and closes the sheet.
 */
@Composable
fun LanguageSheet(region: AccountRegion, onDismiss: () -> Unit) {
    KitSheet(tr("settings.language"), onDismiss) { close ->
        val options = listOf(L10n.SYSTEM_PREFERENCE to tr("settings.languageFollowSystem")) + L10n.supportedLocales.map { it.code to it.nativeName }
        LazyColumn(Modifier.fillMaxWidth().padding(bottom = Tk.Sp.s4)) {
            itemsIndexed(options, key = { _, o -> o.first }) { i, (code, label) ->
                if (i > 0) Box(Modifier.padding(start = Tk.Sp.s4).fillMaxWidth().height(1.dp).background(Tk.L.rule))
                CheckRow(label, selected = L10n.preference == code, onClick = {
                    ServiceLocator.prefs.appLocale = code
                    L10n.applyPreference(code, region)
                    close()
                })
            }
        }
    }
}
