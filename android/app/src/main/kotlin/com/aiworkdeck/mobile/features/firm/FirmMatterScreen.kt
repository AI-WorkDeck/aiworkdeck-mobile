// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.firm

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.aiworkdeck.mobile.design.*
import com.aiworkdeck.mobile.features.workspace.FilePreview
import com.aiworkdeck.mobile.features.workspace.PreviewKind
import com.aiworkdeck.mobile.services.firm.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.Request
import java.io.File
import java.security.MessageDigest

private enum class Layer { None, Reply, Edit, Signoff, Conversation, Pdf }

/**
 * One matter, in the order a partner reads it: the client's list for the lawyer, how red flags were settled,
 * what changed, the document; the conversation one tap away (iOS FirmMatterView). Its own action bar.
 */
@Composable
fun FirmMatterScreen(portal: FirmPortal, ref: FirmMatterSummary, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val link = portal.link(ref.linkID)
    var matter by remember { mutableStateOf<FirmMatter?>(null) }
    var edits by remember { mutableStateOf<List<FirmDiff.Row>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }
    // Review shots open a layer directly (`--es awdScreen signoff|reply|edit|conversation`, debug screenshot mode only).
    var layer by remember { mutableStateOf(if (!com.aiworkdeck.mobile.ScreenshotMode.enabled) Layer.None else when (com.aiworkdeck.mobile.ScreenshotMode.screen) {
        "signoff" -> Layer.Signoff; "reply" -> Layer.Reply; "edit" -> Layer.Edit; "conversation" -> Layer.Conversation; else -> Layer.None }) }
    var pdfUrl by remember { mutableStateOf<String?>(null) }
    var toast by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmSendBack by remember { mutableStateOf(false) }
    var moreOpen by remember { mutableStateOf(false) }

    suspend fun load() {
        val client = link?.client() ?: run { error = tr("firm.error.access"); return }
        try {
            val m = client.matter(ref.id)
            val v = m.latest; val p = m.previous
            edits = if (v != null && p != null) withContext(Dispatchers.Default) { FirmDiff.rows(p.markdown, v.markdown) } else emptyList()
            matter = m; error = null
        } catch (e: CancellationException) { throw e } catch (e: FirmPortalError) { error = tr(e.messageKey) }
    }
    fun show(text: String) = scope.launch { toast = text; delay(2500); toast = null }
    /** Runs one portal action, then reloads the matter and the inbox. */
    suspend fun act(work: suspend (FirmPortalClient) -> Unit): Boolean {
        val client = link?.client() ?: return false
        busy = true
        return try { work(client); load(); portal.refresh(); true }
        catch (e: CancellationException) { throw e }
        catch (e: FirmPortalError) { show(tr(e.messageKey)); load(); false }
        finally { busy = false }
    }
    LaunchedEffect(ref.uid) { load() }
    BackHandler(enabled = layer == Layer.None && !busy, onBack = onClose)
    val lawyer = link?.let { l -> l.state.value.me?.let { me -> if (me.kind == "lawyer") me.lawyerName?.text?.takeIf { it.isNotEmpty() } ?: me.name ?: "" else "" } } ?: ""

    LightStatusBar()
    Box(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        Column(Modifier.fillMaxSize()) {
            // Pushed from the inbox: a round back arrow at the leading edge, the inline title (spec 2.6).
            SheetTopBar(matter?.template?.text ?: "", onClose = null,
                leading = { RoundIconButton(com.aiworkdeck.mobile.R.drawable.ic_back, tr("common.back"), { if (!busy) onClose() }, filled = false) })
            val m = matter
            Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) { if (busy || (m == null && error == null)) LoadingLine() }
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s4),
                verticalArrangement = Arrangement.spacedBy(Tk.Sp.s6)) {
                // A failed reload keeps the last content and says so, with Retry; a first load that fails still shows
                // which matter this is, never a blank page.
                error?.let { msg ->
                    Column(Modifier.fillMaxWidth().testTag("firm.matter.error")) {
                        if (m == null) Text(FirmText.title(ref.client, ref.company, ref.template?.text), style = Fonts.title(), color = Tk.L.fg)
                        StatusLine(msg, error = true, actionsEnabled = !busy, actions = listOf(tr("project.retry") to {
                            scope.launch { busy = true; try { load() } finally { busy = false } }
                        }), modifier = Modifier.testTag("firm.matter.retry"))
                    }
                }
                if (m != null) {
                    Header(m)
                    ForLawyer(m)
                    Flags(m)
                    Changes(m, edits)
                    Document(m) { pdfUrl = it; layer = Layer.Pdf }
                    val count = m.transcript.count { it.role != "event" }
                    Row(Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(role = Role.Button) { layer = Layer.Conversation }
                        .testTag("firm.conversation"), verticalAlignment = Alignment.CenterVertically) {
                        Text(tr("firm.matter.conversation", mapOf("count" to count)), style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.weight(1f))
                        Icon(painterResource(com.aiworkdeck.mobile.R.drawable.ic_chevron_right), null, tint = Tk.L.fgMuted, modifier = Modifier.size(20.dp))
                    }
                }
            }
            if (m != null && m.status !in setOf("signed", "closed")) {
                Hairline(color = Tk.L.rule)
                // One primary (sign off); reply is secondary; the rarer actions sit behind the round ⋯.
                Row(Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2), verticalAlignment = Alignment.CenterVertically) {
                    SecondaryButton(tr("firm.action.reply"), onClick = { layer = Layer.Reply }, enabled = !busy, modifier = Modifier.weight(1f).testTag("firm.reply"))
                    Box {
                        RoundIconButton(com.aiworkdeck.mobile.R.drawable.ic_more_horiz, tr("firm.action.more"), { if (!busy) moreOpen = true }, modifier = Modifier.testTag("firm.more"))
                        DropdownMenu(expanded = moreOpen, onDismissRequest = { moreOpen = false }, shape = RoundedCornerShape(Tk.R.md), containerColor = Tk.L.card,
                            tonalElevation = 0.dp, shadowElevation = 6.dp) {
                            @Composable fun item(label: String, action: () -> Unit) = DropdownMenuItem(text = { Text(label, style = Fonts.lead(), color = Tk.L.fg) },
                                onClick = { moreOpen = false; action() })
                            if (m.consult?.status == "requested") item(tr("firm.call.confirm")) { scope.launch { act { it.consult(m.id, "scheduled") } } }
                            if (m.consult?.status == "scheduled") item(tr("firm.call.done")) { scope.launch { act { it.consult(m.id, "done") } } }
                            if (m.latest != null) item(tr("firm.edit.title")) { layer = Layer.Edit }
                            if (m.status != "awaiting_client") item(tr("firm.sendBack")) { confirmSendBack = true }
                        }
                    }
                    PrimaryButton(tr("firm.action.signoff"), onClick = { layer = Layer.Signoff }, enabled = !busy && m.latest != null,
                        modifier = Modifier.weight(1f).testTag("firm.signoff"))
                }
            }
        }
        androidx.compose.animation.AnimatedVisibility(toast != null, enter = overlayEnter(), exit = overlayExit(), modifier = Modifier.align(Alignment.TopCenter).padding(top = 64.dp)) {
            var last by remember { mutableStateOf("") }
            toast?.let { last = it }
            Text(last, style = Fonts.body(), color = Tk.L.fg, modifier = Modifier.clip(RoundedCornerShape(Tk.R.pill)).background(Tk.L.raised)
                .padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2).testTag("firm.toast"))
        }
    }

    val m = matter
    if (m != null) OverlayHost(layer != Layer.None) {
        var shown by remember { mutableStateOf(layer) }
        if (layer != Layer.None) shown = layer
        when (shown) {
            Layer.Reply -> FirmReplyLayer(m, onCancel = { layer = Layer.None }) { text ->
                act { it.message(m.id, text, lawyer) }.also { if (it) { layer = Layer.None; show(tr("firm.reply.sent")) } }
            }
            Layer.Edit -> m.latest?.let { v -> FirmEditLayer(v, onCancel = { layer = Layer.None }) { md, note ->
                act { it.saveVersion(m.id, md, note, lawyer) }.also { if (it) layer = Layer.None }
            } }
            Layer.Signoff -> m.latest?.let { v -> link?.let { l -> FirmSignoffLayer(portal, l, m, v, onCancel = { layer = Layer.None },
                onSigned = { pdf -> scope.launch { load(); portal.refresh() }; if (pdf != null) { pdfUrl = pdf; layer = Layer.Pdf } else layer = Layer.None },
                onStale = { scope.launch { load() } }) } }
            Layer.Conversation -> FirmConversationLayer(m) { layer = Layer.None }
            Layer.Pdf -> pdfUrl?.let { FirmPdfLayer(it, portal.scope) { layer = Layer.None } }
            Layer.None -> {}
        }
    }
    if (confirmSendBack) ConfirmDialog(tr("firm.sendBack"), tr("firm.sendBack.confirm"), confirm = tr("firm.sendBack"),
        onConfirm = { confirmSendBack = false; scope.launch { act { it.setStatus(ref.id, "awaiting_client") } } }, onDismiss = { confirmSendBack = false })
}

/** Section label: small and quiet, sentence case (spec 1.2). */
@Composable private fun SectionTitle(text: String) = Text(text, style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.semantics { heading() })

@Composable
private fun Header(m: FirmMatter) = Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
    Text(FirmText.title(m.client, m.company, m.template?.text ?: FirmMarkdown.firstHeading(m.latest?.markdown)), style = Fonts.title(), color = Tk.L.fg)
    m.lawyerDisplayName?.let { Text(tr("firm.matter.requestedLawyer", mapOf("name" to it)), style = Fonts.body(), color = Tk.L.fgMuted) }
    m.consult?.takeIf { it.status == "requested" || it.status == "scheduled" }?.let { c ->
        Text(if (c.status == "scheduled") tr("firm.matter.callScheduled") else FirmText.callLine(c.times).let { (k, v) -> tr(k, v) },
            style = Fonts.body(), color = if (c.status == "requested") Tk.L.danger else Tk.L.accentText, modifier = Modifier.testTag("firm.call"))
    }
}

@Composable
private fun ForLawyer(m: FirmMatter) = Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2), modifier = Modifier.testTag("firm.forLawyer")) {
    val items = m.forLawyer ?: emptyList()
    SectionTitle(tr("firm.matter.forLawyer") + if (items.isEmpty()) "" else " · ${items.size}")
    if (items.isEmpty()) Text(tr("firm.matter.forLawyerEmpty"), style = Fonts.body(), color = Tk.L.fgMuted)
    items.forEachIndexed { i, q ->
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.md)).background(Tk.L.raised).padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3),
            horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            Text("${i + 1}", style = Fonts.tabular(Fonts.lead(FontWeight.SemiBold)), color = Tk.L.accentText)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                FirmText.section(q.section)?.takeIf { !q.text.startsWith(q.section ?: "") }?.let { Text(it, style = Fonts.small(), color = Tk.L.fgMuted) }
                Text(q.text, style = Fonts.lead(), color = Tk.L.fg)
            }
        }
    }
}

@Composable
private fun Flags(m: FirmMatter) {
    val v = m.flagsVersion ?: return
    val flags = v.notes?.flags?.takeIf { it.isNotEmpty() } ?: return
    Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2), modifier = Modifier.testTag("firm.flags")) {
        SectionTitle(tr("firm.matter.flags") + " · " + tr("firm.matter.version", mapOf("n" to v.n)))
        flags.forEach { FlagRow(it, m.settlement(it)) }
        val fresh = m.newFlags
        val latest = m.latest
        if (fresh.isNotEmpty() && latest != null) {
            // Flags the newest draft raised after the client settled the others: never hidden behind them.
            Text(tr("firm.matter.flagsNew", mapOf("n" to latest.n)), style = Fonts.small(), color = Tk.L.danger, modifier = Modifier.testTag("firm.flags.new"))
            fresh.forEach { FlagRow(it, null) }
        }
    }
}

@Composable
private fun FlagRow(f: FirmFlag, settlement: String?) = Row(Modifier.heightIn(min = Tk.touchMin), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
    Box(Modifier.size(8.dp).clip(CircleShape).background(if (f.level == "high") Tk.S.failed else Tk.S.waiting))
    Text(listOfNotNull(FirmText.section(f.section), f.title).filter { it.isNotEmpty() }.joinToString(" · "), style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.weight(1f))
    val night = LocalOnDark.current
    val color = when (settlement) { "lawyer" -> if (night) Tk.S.waitingOnDark else Tk.S.waiting; null -> Tk.L.fgMuted; else -> Tk.L.accentText }
    Text(tr(FirmIdentity.settlementKey(settlement)), style = Fonts.small(), color = color)
}

@Composable
private fun Changes(m: FirmMatter, edits: List<FirmDiff.Row>) {
    val v = m.latest ?: return
    Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2), modifier = Modifier.testTag("firm.changes")) {
        SectionTitle(tr("firm.matter.changes", mapOf("n" to v.n)))
        if (m.previous == null) { Text(tr("firm.matter.firstVersion"), style = Fonts.body(), color = Tk.L.fgMuted); return@Column }
        (v.notes?.changes ?: emptyList()).forEach { Text("• $it", style = Fonts.body(), color = Tk.L.fg) }
        edits.forEach { e ->
            when (e) {
                is FirmDiff.Row.Removed -> Text(whole(tr("firm.change.removed"), e.text, Tk.S.failedText, TextDecoration.LineThrough), style = Fonts.body())
                is FirmDiff.Row.Added -> Text(whole(tr("firm.change.added"), e.text, Tk.L.accentText, null), style = Fonts.body())
                // Both versions of a reworded sentence, one right under the other, differing words marked.
                is FirmDiff.Row.Changed -> Column(Modifier.padding(vertical = Tk.Sp.s1).semantics(mergeDescendants = true) {}.testTag("firm.change"),
                    verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                    Text(sentence(tr("firm.change.before"), e.old, Tk.L.fgMuted, Tk.S.failedText, TextDecoration.LineThrough), style = Fonts.body())
                    Text(sentence(tr("firm.change.after"), e.new, Tk.L.fg, Tk.L.accentText, TextDecoration.Underline), style = Fonts.body())
                }
            }
        }
    }
}

/** An added or deleted line. The word in front says which: colour alone is not enough. */
@Composable
private fun whole(label: String, line: String, color: Color, decoration: TextDecoration?) = buildAnnotatedString {
    withStyle(SpanStyle(color = Tk.L.fgMuted, fontWeight = FontWeight.SemiBold)) { append("$label  ") }
    withStyle(SpanStyle(color = color, textDecoration = decoration)) { append(FirmMarkdown.plain(line)) }
}

@Composable
private fun sentence(label: String, pieces: List<FirmDiff.Piece>, text: Color, mark: Color, decoration: TextDecoration) = buildAnnotatedString {
    withStyle(SpanStyle(color = Tk.L.fgMuted, fontWeight = FontWeight.SemiBold)) { append("$label  ") }
    pieces.forEach { p ->
        withStyle(if (p.changed) SpanStyle(color = mark, fontWeight = FontWeight.SemiBold, textDecoration = decoration) else SpanStyle(color = text)) { append(p.text) }
    }
}

@Composable
private fun Document(m: FirmMatter, onPdf: (String) -> Unit) {
    val v = m.latest
    Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(tr("firm.matter.document") + (v?.let { " · " + tr("firm.matter.version", mapOf("n" to it.n)) } ?: ""))
            Spacer(Modifier.weight(1f))
            v?.pdfUrl?.let { url -> TextLinkButton(tr("firm.matter.pdf"), { onPdf(url) }, modifier = Modifier.testTag("firm.pdf"), small = true) }
        }
        if (v == null) { Text(tr("firm.matter.noDraft"), style = Fonts.body(), color = Tk.L.fgMuted); return@Column }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.md)).border(1.dp, Tk.L.rule, RoundedCornerShape(Tk.R.md)).padding(Tk.Sp.s4).testTag("firm.document"),
            verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            for (b in FirmMarkdown.blocks(v.markdown)) {
                if (b.level > 0) Text(FirmMarkdown.plain(b.text), style = if (b.level <= 1) Fonts.title() else Fonts.lead(FontWeight.SemiBold), color = Tk.L.fg, modifier = Modifier.padding(top = Tk.Sp.s2))
                else Text(FirmMarkdown.plain(b.text), style = Fonts.body(), color = Tk.L.fg)
            }
        }
    }
}

/**
 * Full-screen layer over the matter (spec 2.6): the inline title with the round X at the leading edge, the content,
 * and the layer's one action as the primary button pinned at the bottom, above the keyboard.
 */
@Composable
private fun LayerScaffold(title: String, closeLabel: String, onCancel: () -> Unit, trailing: (@Composable () -> Unit)? = null,
                          busy: Boolean = false, backDismisses: Boolean = true, bottom: (@Composable () -> Unit)? = null,
                          content: @Composable ColumnScope.() -> Unit) {
    // Back never drops work in flight; a dirty draft is left only through the X (iOS blocks swipe-dismiss the same way).
    BackHandler(enabled = true) { if (!busy && backDismisses) onCancel() }
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        SheetTopBar(title, onClose = null, leading = { RoundIconButton(com.aiworkdeck.mobile.R.drawable.ic_close, closeLabel, { if (!busy) onCancel() }) },
            trailing = trailing)
        Column(Modifier.weight(1f).fillMaxWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3), content = content)
        bottom?.let { Box(Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3)) { it() } }
    }
}

@Composable
private fun FirmReplyLayer(matter: FirmMatter, onCancel: () -> Unit, send: suspend (String) -> Boolean) {
    val scope = rememberCoroutineScope()
    var text by remember { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    LayerScaffold(FirmText.title(matter.client, matter.company, matter.template?.text ?: FirmMarkdown.firstHeading(matter.latest?.markdown)), tr("common.cancel"), onCancel,
        busy = sending, backDismisses = text.isBlank(), bottom = {
            PrimaryButton(tr("firm.reply.send"), onClick = { sending = true; scope.launch { send(text.trim()); sending = false } },
                enabled = text.isNotBlank(), busy = sending, modifier = Modifier.testTag("firm.reply.send"))
        }) {
        // Ready-made openings: small raised chips that add their sentence to the reply.
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
            for ((label, body) in listOf("firm.reply.question" to "firm.reply.question.text", "firm.reply.terms" to "firm.reply.terms.text", "firm.reply.callTime" to "firm.reply.callTime.text")) {
                Box(Modifier.heightIn(min = Tk.touchMin), contentAlignment = Alignment.Center) {
                    Text(tr(label), style = Fonts.body(), color = Tk.L.fg, modifier = Modifier.clip(RoundedCornerShape(Tk.R.sm)).background(Tk.L.raised)
                        .clickable(enabled = !sending, role = Role.Button) { text = if (text.isBlank()) tr(body) else text.trimEnd() + "\n" + tr(body) }
                        .padding(horizontal = Tk.Sp.s3, vertical = Tk.Sp.s2))
                }
            }
        }
        FormField(text, { text = it }, tr("firm.reply.placeholder"), minLines = 6, enabled = !sending, modifier = Modifier.testTag("firm.reply.text"))
    }
}

@Composable
private fun FirmEditLayer(version: FirmVersion, onCancel: () -> Unit, save: suspend (String, String) -> Boolean) {
    val scope = rememberCoroutineScope()
    var markdown by remember { mutableStateOf(version.markdown) }
    var note by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    LayerScaffold(tr("firm.edit.title"), tr("common.cancel"), onCancel, busy = saving, backDismisses = markdown == version.markdown && note.isBlank(), bottom = {
        PrimaryButton(tr("firm.edit.save", mapOf("n" to version.n + 1)), onClick = { saving = true; scope.launch { save(markdown, note); saving = false } },
            enabled = markdown != version.markdown, busy = saving, modifier = Modifier.testTag("firm.edit.save"))
    }) {
        FormField(note, { note = it }, tr("firm.edit.note"), enabled = !saving, modifier = Modifier.testTag("firm.edit.note"))
        FormField(markdown, { markdown = it }, "", minLines = 8, enabled = !saving, modifier = Modifier.weight(1f).testTag("firm.edit.text"))
    }
}

@Composable
private fun FirmConversationLayer(matter: FirmMatter, onClose: () -> Unit) {
    val entries = matter.transcript.filter { it.role != "event" }
    LayerScaffold(tr("firm.matter.conversation", mapOf("count" to entries.size)), tr("common.close"), onClose) {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s5)) {
            for (e in entries) Column(verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                val who = when (e.role) { "user" -> tr("firm.who.client"); "lawyer" -> e.name?.takeIf { it.isNotEmpty() } ?: tr("firm.tab"); else -> tr("firm.who.assistant") }
                Text(who, style = Fonts.small(), color = if (e.role == "lawyer") Tk.L.accentText else Tk.L.fgMuted)
                Text(FirmMarkdown.plain(e.content), style = Fonts.answer(), color = Tk.L.fg)
            }
        }
    }
}

/** Sign-off: the identity shown (never typed), three attestations, then the device owner (screen lock). */
@Composable
private fun FirmSignoffLayer(portal: FirmPortal, link: FirmLink, matter: FirmMatter, version: FirmVersion, onCancel: () -> Unit,
                             onSigned: (String?) -> Unit, onStale: () -> Unit) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var conflicts by remember { mutableStateOf(false) }
    var engagement by remember { mutableStateOf(false) }
    var reviewed by remember { mutableStateOf(false) }
    var details by remember { mutableStateOf(portal.savedDetails(link.portalID)) }
    var signing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val signer = link.signer(matter)
    val ready = FirmIdentity.signoffReady(conflicts, engagement, reviewed, signer)
    val asks = link.asksDetails
    suspend fun sign() {
        val s = signer ?: run { error = tr("firm.error.access"); return }
        val client = link.client() ?: run { error = tr("firm.error.access"); return }
        try {
            val given = if (asks) details.mapValues { it.value.trim() } else emptyMap()
            val pdf = client.signoff(matter.id, version.n, s.name, given)
            if (asks) portal.saveDetails(link.portalID, given)
            onSigned(pdf?.takeIf { FirmPortalLink.isPortalUrl(it) })
        } catch (e: CancellationException) { throw e } catch (e: FirmPortalError) {
            error = tr(e.messageKey)
            if (e.code == "version_changed") { reviewed = false; onStale() }
        }
    }
    val ownerCheck = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) scope.launch { sign(); signing = false } else signing = false
    }
    LayerScaffold(tr("firm.signoff.title", mapOf("n" to version.n)), tr("common.cancel"), { if (!signing) onCancel() }, busy = signing, bottom = {
        PrimaryButton(tr("firm.signoff.confirm", mapOf("n" to version.n)), onClick = {
            signing = true; error = null
            // Device-owner confirmation before an irreversible professional act; no screen lock means the confirmations alone (as on iOS).
            val intent = ownerCheckIntent(context, version.n)
            if (intent != null) ownerCheck.launch(intent) else scope.launch { sign(); signing = false }
        }, enabled = ready, busy = signing, modifier = Modifier.testTag("firm.signoff.confirm"))
    }) {
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(FirmText.title(matter.client, matter.company, matter.template?.text ?: FirmMarkdown.firstHeading(matter.latest?.markdown)), style = Fonts.title(), color = Tk.L.fg)
                matter.template?.text?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
            }
            SectionTitle(tr("firm.signoff.signer"))
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.md)).background(Tk.L.raised).padding(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s3)
                .testTag("firm.signoff.signer")) {
                Text(signer?.name ?: "—", style = Fonts.lead(FontWeight.SemiBold), color = Tk.L.fg)
                signer?.detail?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
            }
            if (asks) for ((key, label) in listOf("title" to "firm.signoff.lawyerTitle", "firm" to "firm.signoff.firm", "admission" to "firm.signoff.admission")) {
                FormField(details[key] ?: "", { details = details + (key to it) }, tr(label), enabled = !signing, modifier = Modifier.testTag("firm.signoff.$key"))
            }
            if (signer?.demo == true) Text(tr("firm.signoff.demo"), style = Fonts.body(), color = Tk.L.fgMuted)
            else if (asks) Text(tr("firm.signoff.firmHint"), style = Fonts.body(), color = Tk.L.fgMuted)
            Column {
                Check(tr("firm.signoff.conflicts"), conflicts, "firm.signoff.conflicts") { conflicts = it }
                Check(tr("firm.signoff.engagement"), engagement, "firm.signoff.engagement") { engagement = it }
                Check(tr("firm.signoff.reviewed", mapOf("n" to version.n)), reviewed, "firm.signoff.reviewed") { reviewed = it }
            }
            Text(tr("firm.signoff.footer"), style = Fonts.small(), color = Tk.L.fgMuted)
            error?.let { StatusLine(it, error = true, modifier = Modifier.testTag("firm.signoff.error")) }
        }
    }
}

@Suppress("DEPRECATION")
private fun ownerCheckIntent(context: Context, version: Int): Intent? {
    val km = context.getSystemService(KeyguardManager::class.java) ?: return null
    if (!km.isDeviceSecure) return null
    return km.createConfirmDeviceCredentialIntent(tr("firm.signoff.title", mapOf("n" to version)), tr("firm.signoff.reason"))
}

@Composable
private fun Check(title: String, on: Boolean, tag: String, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm)).toggleable(on, role = Role.Checkbox) { onChange(it) }.testTag(tag),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
        Checkbox(checked = on, onCheckedChange = null, colors = CheckboxDefaults.colors(checkedColor = Tk.L.accent, uncheckedColor = Tk.L.fgMuted, checkmarkColor = Tk.L.onAccent))
        Text(title, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.weight(1f))
    }
}

/** Downloads a signed PDF from an allowlisted portal host only (no account credential sent) and shows it. */
@Composable
private fun FirmPdfLayer(url: String, scope: String?, onClose: () -> Unit) {
    val context = LocalContext.current
    var file by remember(url) { mutableStateOf<File?>(null) }
    var failed by remember(url) { mutableStateOf(false) }
    LaunchedEffect(url) {
        if (!FirmPortalLink.isPortalUrl(url)) { failed = true; return@LaunchedEffect }
        file = runCatching { withContext(Dispatchers.IO) { downloadPdf(context, FirmPortalLink.localize(url), scope) } }.getOrNull()
        failed = file == null
    }
    LayerScaffold(tr("firm.matter.pdf"), tr("common.close"), onClose, trailing = {
        file?.let { f -> TextLinkButton(tr("files.openWith"), {
            val uri = FileProvider.getUriForFile(context, context.packageName + ".preview", f)
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/pdf").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            runCatching { context.startActivity(Intent.createChooser(view, tr("files.openWith"))) }
        }) }
    }) {
        when {
            file != null -> FilePreview(file!!, PreviewKind.Pdf, Modifier.fillMaxSize())
            failed -> StatusLine(tr("firm.error.network"), error = true)
            else -> LoadingLine()
        }
    }
}

/**
 * Blocking; call on Dispatchers.IO. Saved under the preview FileProvider path (per account scope, so another account
 * never sees it; the whole folder is removed on sign-out, see [FirmPdf.folder]) so it can be opened in another app.
 * Redirects are not followed: only the allowlisted URL itself may serve the signed PDF.
 */
private fun downloadPdf(context: Context, url: String, scope: String?): File? {
    val dir = File(FirmPdf.folder(context.filesDir), scope ?: return null).apply { mkdirs() }
    val name = MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).take(12).joinToString("") { "%02x".format(it) } + ".pdf"
    val body = FirmPdf.client.newCall(Request.Builder().url(url).get().build()).execute()
        .use { r -> if (r.isSuccessful && r.request.url.toString() == url) r.body?.bytes() else null } ?: return null
    if (!FirmPdf.looksLikePdf(body)) return null
    return File(dir, name).apply { writeBytes(body) }
}
