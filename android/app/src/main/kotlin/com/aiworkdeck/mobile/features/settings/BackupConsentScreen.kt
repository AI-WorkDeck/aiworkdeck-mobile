package com.aiworkdeck.mobile.features.settings

import com.aiworkdeck.mobile.design.readableWidth
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun BackupConsentScreen(onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val backend = remember { ServiceLocator.backend.accountSnapshot() }
    var consent by remember { mutableStateOf<BackupConsent?>(null) }
    var postpaidEntry by remember { mutableStateOf(PostpaidEntry.unknown) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var disable by remember { mutableStateOf(false) }
    suspend fun load() {
        busy = true; error = null
        try {
            if (com.aiworkdeck.mobile.ScreenshotMode.demo) consent = com.aiworkdeck.mobile.ScreenshotMode.demoBackup
            else {
                val next = backend.backupConsent()
                if (!next.canWriteCloud) backend.billingEntry().let { if (it != PostpaidEntry.unknown) postpaidEntry = it }   // a failed read keeps what is known
                consent = next
            }
        }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = maintenanceOr(e, "backup.error") }
        finally { busy = false }
    }
    fun save(enabled: Boolean) { scope.launch {
        busy = true; error = null
        try { consent = backend.setBackupConsent(enabled); onClose() }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = maintenanceOr(e, "backup.error") }
        finally { busy = false }
    } }
    LaunchedEffect(Unit) { load() }
    // 与 iOS 同：还没做选择（开启或暂不开启）时不能直接关掉；读取失败时允许关。
    val closable = consent?.decided != false || error != null
    androidx.activity.compose.BackHandler(enabled = !busy) { if (closable) onClose() }
    LightStatusBar()
    // Spec 5 (first-run consent): `page`, 20 margins, the title as display, the message, one primary button and the
    // way out as a text button under it. Only the round X closes it, and only once a choice exists.
    WorkdeckTheme(dark = false) {
        Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
            SheetTopBar("", onClose = if (closable) ({ if (!busy) onClose() }) else null, modifier = Modifier.readableWidth())
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).readableWidth().padding(horizontal = Tk.Sp.s5),
                verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                Text(tr("backup.title"), style = Fonts.display(), color = Tk.L.fg, modifier = Modifier.padding(top = Tk.Sp.s2))
                Text(tr("backup.message"), style = Fonts.lead(), color = Tk.L.fg)
                consent?.let { state ->
                    val notice = cloudNoticeKey("backup.subscriptionRequired", state.cloudAccess, state.billing, postpaidEntry, com.aiworkdeck.mobile.BuildConfig.FLAVOR, ServiceLocator.prefs.accountRegion)
                    // The current state, and why it cannot be turned on, are what the user acts on: kept as one quiet line each.
                    Text(tr(if (state.enabled) "backup.enabled" else "backup.disabled"), style = Fonts.body(), color = Tk.L.fgMuted)
                    if (!state.canWriteCloud) Text(tr(notice), style = Fonts.body(),
                        color = if (notice == "postpaid.restricted") Tk.L.danger else Tk.L.fgMuted)
                }
                if (consent == null && busy) LoadingLine(Modifier.padding(top = Tk.Sp.s4))
                maintained(error) { load() }?.let { StatusLine(it, error = true, actions = listOf(tr("project.retry") to { scope.launch { load() } }), actionsEnabled = !busy) }
            }
            consent?.let { state ->
                Column(Modifier.readableWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    if (state.enabled) SecondaryButton(tr("backup.disable"), onClick = { disable = true }, enabled = !busy)
                    else if (state.canWriteCloud) PrimaryButton(tr("backup.enable"), onClick = { save(true) }, busy = busy)
                    if (!state.decided) TextLinkButton(tr("backup.decline"), onClick = { save(false) }, enabled = !busy, modifier = Modifier.fillMaxWidth())
                }
            }
        }
        if (disable) ConfirmDialog(tr("backup.disable"), tr("backup.disableMessage"), confirm = tr("backup.disable"), destructive = true,
            onConfirm = { disable = false; save(false) }, onDismiss = { disable = false })
    }
}
