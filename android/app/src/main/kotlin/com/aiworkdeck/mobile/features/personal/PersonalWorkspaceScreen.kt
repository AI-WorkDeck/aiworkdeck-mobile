// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.personal

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.text.style.TextOverflow
import com.aiworkdeck.mobile.R
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.Avatar
import com.aiworkdeck.mobile.design.GateState
import com.aiworkdeck.mobile.design.Motion
import com.aiworkdeck.mobile.design.RoundIconButton
import com.aiworkdeck.mobile.design.RowMin
import com.aiworkdeck.mobile.design.SheetTopBar
import com.aiworkdeck.mobile.design.StatusLine
import com.aiworkdeck.mobile.design.arrive
import com.aiworkdeck.mobile.design.reduceMotion
import com.aiworkdeck.mobile.model.PersonalName
import com.aiworkdeck.mobile.design.Segmented
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.Overlay
import com.aiworkdeck.mobile.design.Fonts
import com.aiworkdeck.mobile.design.LightStatusBar
import com.aiworkdeck.mobile.design.Tk
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.design.ReadableWidth
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.*
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.features.settings.ProScreen
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class PersonalWorkspaceState(
    private val backend: Backend = ServiceLocator.backend.accountSnapshot(),
    private var conversationStore: PersonalConversationStore? = null,
) {
    var tab by mutableStateOf("assistant")
    var status by mutableStateOf<PersonalStatus?>(null)
    var calendar by mutableStateOf<PersonalCalendar?>(null)
    var conversationId: String? = null
    var pending: PersonalQuestion? = null
    val messages = mutableStateListOf<Pair<String, String>>()
    var sources by mutableStateOf<List<PersonalSource>>(emptyList())
    var draft by mutableStateOf("")
    var busy by mutableStateOf(false)
    /**
     * The pending question was not answered (send failed, or a relaunch found it failed): its bubble stays with
     * "Not sent" and Retry under it, and Retry re-sends the same request id ([retry]). The text is not put back.
     */
    var sendFailed by mutableStateOf(false)
    /** The server's own reason for the failure (quota, access, rate limit...), shown under Retry; null for network failures. */
    var sendFailedReason by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var calendarError by mutableStateOf<String?>(null)
    var selected by mutableStateOf<PersonalCalendarEvent?>(null)
    var copyTargets by mutableStateOf<List<PersonalCopyDestination>?>(null)
    var copyNeedsUpgrade by mutableStateOf(false)
    var desktopCopy by mutableStateOf<PersonalDesktopCopy?>(null)
    private var recentDesktopCopies: List<DesktopCopyReceipt> = emptyList()
    var copySuccess by mutableStateOf(false)
    var reportConversationId by mutableStateOf<String?>(null)
    var reportDescription by mutableStateOf("")
    var reporting by mutableStateOf(false)
    var reportSubmitted by mutableStateOf(false)
    var reportError by mutableStateOf<String?>(null)
    var reportId by mutableStateOf<Long?>(null)
    var reportProgress by mutableStateOf<AssistantReport?>(null)
    var reportRefreshing by mutableStateOf(false)
    var reportProgressError by mutableStateOf<String?>(null)
    private var reportedConversationId: String? = null
    fun openReport() {
        if (reporting || conversationStore?.isCurrent() != true) return
        val id = conversationId ?: return
        if (reportedConversationId != id) {
            reportId = null; reportProgress = null; reportDescription = ""
        }
        reportConversationId = id
        reportSubmitted = reportId != null; reportError = null; reportProgressError = null
    }
    suspend fun submitReport() {
        val id = reportConversationId ?: return
        val store = conversationStore ?: return
        if (reporting || reportSubmitted || reportDescription.isBlank() || !store.isCurrent()) return
        reporting = true; reportError = null
        try {
            val submittedId = backend.reportAssistant(id, reportDescription)
            if (store.isCurrent() && reportConversationId == id) {
                reportId = submittedId; reportedConversationId = id; reportProgress = null
                reportProgressError = null; reportSubmitted = true
            }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { if (store.isCurrent() && reportConversationId == id) reportError = userFacingMessage(e) }
        finally { reporting = false }
    }
    suspend fun refreshReportProgress() {
        val id = reportId ?: return
        val store = conversationStore ?: return
        if (reportRefreshing || !store.isCurrent()) return
        reportRefreshing = true; reportProgressError = null
        try {
            val progress = backend.assistantReport(id) ?: throw ApiError(1, tr("error.badResponse"))
            if (store.isCurrent() && reportId == id) reportProgress = progress
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) {
            if (store.isCurrent() && reportId == id) reportProgressError = userFacingMessage(e)
        } finally { reportRefreshing = false }
    }
    suspend fun prepareCopy() {
        if (busy || loading || pending != null || conversationId == null) return
        val store = conversationStore ?: return
        if (!store.isCurrent()) return
        loading = true; error = null; copySuccess = false; recentDesktopCopies = emptyList()
        try {
            val id = conversationId ?: return
            var desktopReady = false
            try {
                val recent = backend.personalDesktopCopies(id)
                if (!store.isCurrent() || conversationId != id) return
                recentDesktopCopies = recent
                val current = desktopCopy
                val restored = if (current == null) recent.firstOrNull() else recent.firstOrNull { it.requestId == current.request.requestId }
                if (restored != null) { desktopCopy = PersonalDesktopCopy(restored.request, restored); saveConversation() }
                desktopReady = true
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                if (!store.isCurrent()) return
                error = userFacingMessage(e)
            }
            val projects = backend.myProjects()
            if (store.isCurrent() && conversationId == id) {
                copyTargets = PersonalCopyDestination.targets(projects).filter { desktopReady || it.desktop == null }
                copyNeedsUpgrade = PersonalCopyDestination.needsUpgrade(projects)
            }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) error = userFacingMessage(e) }
        finally { loading = false }
    }
    suspend fun copyTo(project: RelayProject) {
        if (busy || loading || pending != null) return
        val id = conversationId ?: return
        val target = personalCopyTarget(project) ?: return
        val store = conversationStore ?: return
        if (!store.isCurrent()) return
        loading = true; error = null
        try {
            val result = backend.personalCopy(id, target)
            if (!store.isCurrent() || conversationId != id) return
            check(result.mode == "copy" && result.sourcePreserved && !result.filesCopied && result.sourceConversationId == id && result.targetProjectId == target) { tr("error.badResponse") }
            copySuccess = true; copyTargets = null
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) error = userFacingMessage(e) }
        finally { loading = false }
    }
    suspend fun copyTo(destination: PersonalCopyDestination) {
        val location = destination.desktop
        if (location == null) { copyTo(destination.project); return }
        if (!PersonalCopyDestination.eligible(location)) return
        val id = conversationId ?: return
        val existing = desktopCopy
        val request = existing?.request?.takeIf { it.sourceConversationId == id && it.targetProjectUid == location.projectUid &&
            it.targetDeviceId == location.deviceId && it.targetProjectKey == location.key && existing.receipt?.terminal != true }
            ?: recentDesktopCopies.firstOrNull { it.sourceConversationId == id && it.targetProjectUid == location.projectUid &&
                it.targetDeviceId == location.deviceId && it.targetProjectKey == location.key }?.takeUnless { it.terminal }?.request
            ?: DesktopCopyRequest(sourceConversationId = id, targetProjectUid = location.projectUid!!, targetDeviceId = location.deviceId, targetProjectKey = location.key)
        submitDesktopCopy(request)
    }
    suspend fun retryDesktopCopy() {
        val current = desktopCopy ?: return
        if (!current.canRetry) return
        val request = if (current.receipt?.terminal == true) current.request.copy(requestId = java.util.UUID.randomUUID().toString()) else current.request
        submitDesktopCopy(request)
    }
    private suspend fun submitDesktopCopy(request: DesktopCopyRequest) {
        val store = conversationStore ?: return
        if (busy || loading || pending != null || conversationId != request.sourceConversationId || !store.isCurrent()) return
        loading = true; error = null
        try {
            val previous = desktopCopy?.takeIf { it.request == request }
            desktopCopy = previous ?: PersonalDesktopCopy(request)
            check(store.save(PersonalConversation(conversationId, pending, desktopCopy))) { tr("error.network") }
            val receipt = backend.personalDesktopCopy(request)
            if (!store.isCurrent() || conversationId != request.sourceConversationId || desktopCopy?.request != request) return
            desktopCopy = PersonalDesktopCopy(request, receipt); saveConversation(); copyTargets = null
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) error = userFacingMessage(e) }
        finally { loading = false }
    }
    suspend fun refreshDesktopCopy() {
        val current = desktopCopy ?: return
        val store = conversationStore ?: return
        if (busy || loading || !store.isCurrent() || conversationId != current.request.sourceConversationId) return
        loading = true; error = null
        try {
            val receipt = backend.personalDesktopCopyStatus(current.request)
            if (!store.isCurrent() || desktopCopy?.request != current.request || conversationId != current.request.sourceConversationId) return
            desktopCopy = PersonalDesktopCopy(current.request, receipt); saveConversation()
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) error = userFacingMessage(e) }
        finally { loading = false }
    }
    private val operations = Mutex()
    private fun saveConversation() { conversationStore?.save(PersonalConversation(conversationId, pending, desktopCopy)) }
    fun newConversation() { desktopCopy = null; copySuccess = false; copyTargets = null; messages.clear(); sources = emptyList(); conversationId = null; pending = null; sendFailed = false; sendFailedReason = null; draft = ""; saveConversation() }
    /** The pending question's bubble is the last message (it never got an answer); added once, never twice. */
    private fun showPending() { pending?.let { if (messages.lastOrNull() != ("user" to it.message)) messages.add("user" to it.message) } }
    internal suspend fun restoreConversation(store: PersonalConversationStore) {
        conversationStore = store
        if (!store.isCurrent()) return
        val saved = store.load()
        conversationId = saved.conversationId; pending = saved.pending; desktopCopy = saved.desktopCopy?.takeIf { it.request.sourceConversationId == conversationId }
        pending?.let { question ->
            // The unanswered question shows as its bubble with the thinking line under it, not as text in the field.
            showPending(); sendFailed = false; sendFailedReason = null; busy = true
            try {
                val reply = backend.personalRequest(question.requestId)
                if (!store.isCurrent()) { messages.clear(); return }
                if (pending?.requestId != question.requestId) return
                conversationId = reply.conversationId
                if (reply.status == "completed") pending = null
                else sendFailed = true
                saveConversation()
            } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) { sendFailed = true; sendFailedReason = sendFailureReason(e) } }
            finally { busy = false }
        }
        conversationId?.let { id ->
            try {
                val history = backend.personalHistory(id)
                if (!store.isCurrent() || conversationId != id || history.conversationId != id) return
                messages.clear(); messages.addAll(history.messages.map { it.role to it.content })
                showPending()
                sources = history.messages.lastOrNull { it.role == "assistant" }?.sources.orEmpty()
            } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent()) error = userFacingMessage(e) }
        }
    }
    suspend fun load(context: android.content.Context) = operations.withLock { fetch(context) }
    private suspend fun fetch(context: android.content.Context) {
        loading = true
        var restore = false
        try {
            try {
                status = backend.personalStatus(); error = null
                if (status?.consentEnabled == false) {
                    PersonalConversationStore.clear(context); conversationStore = null
                    desktopCopy = null; copyTargets = null; messages.clear(); sources = emptyList(); conversationId = null; pending = null; sendFailed = false; draft = ""
                } else if (status?.enabled == true && status?.canUseCloud == true) restore = true
                else { messages.clear(); sources = emptyList() }
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = userFacingMessage(e) }
            try { calendar = backend.personalCalendar(); calendarError = null; CalendarReminders.replace(context, calendar?.takeIf { it.enabled && it.canReadCloud }?.events ?: emptyList()) }
            catch (e: CancellationException) { throw e } catch (e: Exception) { calendarError = userFacingMessage(e) }
            if (restore && !busy) restoreConversation(conversationStore ?: PersonalConversationStore.open(context, backend))
        } finally { loading = false }
    }
    suspend fun configure(feature: String, enabled: Boolean, context: android.content.Context) = operations.withLock {
        loading = true
        try {
            backend.personalSettings(feature, enabled)
            if (feature == "assistant" && !enabled) {
                PersonalConversationStore.clear(context); conversationStore = null
                desktopCopy = null; copyTargets = null; messages.clear(); sources = emptyList(); conversationId = null; pending = null; sendFailed = false; draft = ""
            }
            fetch(context)
        }
        catch (e: CancellationException) { throw e } catch (e: Exception) { if (feature == "calendar") calendarError = userFacingMessage(e) else error = userFacingMessage(e) }
        finally { loading = false }
    }
    /**
     * Sends [text] (the field by default) optimistically (spec 3, C7): the question is persisted as [pending] with its
     * request id, its bubble is appended and the field clears at once; the answer is appended when it arrives. On
     * failure the bubble stays, [sendFailed] is set and [retry] re-sends the same request id. Sending the pending
     * question's text again is that same retry; a new question replaces an unanswered one (its bubble is removed).
     */
    suspend fun send(text: String = draft) {
        val message = text.trim()
        if (busy || loading || message.isEmpty() || status?.enabled != true || status?.canUseCloud != true) return
        val store = conversationStore ?: return
        if (!store.isCurrent()) return
        val previous = pending
        val question = previous?.takeIf { it.message == message } ?: PersonalQuestion(conversationId, message)
        if (previous != null && previous != question && messages.lastOrNull() == ("user" to previous.message)) messages.removeAt(messages.lastIndex)
        pending = question; saveConversation()
        showPending()
        if (text === draft || draft.trim() == message) draft = ""
        busy = true; error = null; sendFailed = false; sendFailedReason = null
        try {
            val reply = backend.personalChat(question)
            if (!store.isCurrent() || pending?.requestId != question.requestId) return
            check(reply.requestId == question.requestId && reply.status == "completed") { tr("error.network") }
            showPending()
            messages.add("assistant" to reply.answer)
            sources = reply.sources; conversationId = reply.conversationId; pending = null; saveConversation()
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (store.isCurrent() && pending?.requestId == question.requestId) { sendFailed = true; sendFailedReason = sendFailureReason(e) } }
        finally { busy = false }
    }

    /** Re-sends the unanswered question with its original request id (the "Retry" under its bubble). */
    suspend fun retry() { pending?.let { send(it.message) } }
}

@Composable
/** 日程 / 助理两栏的内容；切哪一栏由外壳的底部栏决定（[tab] = "calendar" | "assistant"）。 */
fun PersonalWorkspaceScreen(state: PersonalWorkspaceState, tab: String, notificationEventId: String?, onOpen: (Overlay) -> Unit, onProject: (RelayProject) -> Unit,
                            account: AccountUser? = null) {
    state.tab = tab
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var consent by remember { mutableStateOf<String?>(null) }
    var days by remember { mutableStateOf(3) }
    var project by remember { mutableStateOf("") }
    var reminders by remember { mutableStateOf(CalendarReminders.enabled(context)) }
    var notificationError by remember { mutableStateOf(false) }
    // Personal Pro with WeChat pay (POLISH M3); after a payment the notices reload from the server
    val wxpayPro = remember { showsWxpayPro(BuildConfig.FLAVOR, ServiceLocator.prefs.accountRegion) }
    var proOpen by remember { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        notificationError = !granted; reminders = granted && CalendarReminders.enable(context)
        if (reminders) scope.launch { CalendarReminders.replace(context, state.calendar?.events ?: emptyList()) }
    }
    LaunchedEffect(Unit) { if (ScreenshotMode.enabled && ScreenshotMode.assistantState != null) state.seedForScreenshot() else state.load(context) }
    LaunchedEffect(state.reportConversationId, state.reportId) {
        if (state.reportConversationId != null && state.reportId != null) state.refreshReportProgress()
    }
    LaunchedEffect(notificationEventId, state.calendar) {
        if (notificationEventId != null) { state.selected = state.calendar?.events?.find { it.id == notificationEventId } }
    }
    LightStatusBar()
    if (state.tab == "assistant") {
        AssistantPane(state, account, wxpayPro, onOpen, onProject, onConsent = { consent = it }, onPro = { proOpen = true })
    } else Column(Modifier.fillMaxSize().background(Tk.L.bg).safeDrawingPadding().padding(horizontal = Tk.Sp.gutter).imePadding()) {
        // R2 (dev-board#2342): the same header as Projects and Reviews, a large title with the account avatar.
        Row(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2), verticalAlignment = Alignment.CenterVertically) {
            Text(tr("personal." + state.tab), style = com.aiworkdeck.mobile.features.workspace.LargeTitle, color = Tk.L.fg, maxLines = 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).semantics { heading() })
            AccountButton(account) { onOpen(Overlay.Settings) }
        }
        run {
            val calendar = state.calendar
            if (calendar != null && (!calendar.enabled || !calendar.canReadCloud)) Notice(tr(if (calendar.canReadCloud) "personal.calendarConsent" else if (calendar.cloudAccess?.frozen == true) "postpaid.restricted" else subscriptionNoticeKey(BuildConfig.FLAVOR))) {
                if (!calendar.canReadCloud && calendar.cloudAccess?.frozen != true && wxpayPro) Link(tr("subscription.wxpay.title")) { proOpen = true }
                if (!calendar.canReadCloud && subscriptionNoticeLinksAccount(BuildConfig.FLAVOR)) Link(tr("settings.account")) { onOpen(Overlay.Settings) }
                if (calendar.canWriteCloud) Link(tr("personal.turnOn")) { consent = "calendar" }
            }
            Row(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                Segmented(listOf(1, 3, 5).map { it to (if (it == 1) tr("personal.today") else tr("personal.nextDays", mapOf("days" to it))) }, days,
                    modifier = Modifier.weight(1f)) { days = it }
                Link(tr("common.refresh")) { scope.launch { state.load(context) } }
            }
            var expanded by remember { mutableStateOf(false) }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Row(Modifier.heightIn(min = Tk.touchMin).clickable(role = Role.Button) { expanded = true }, verticalAlignment = Alignment.CenterVertically) {
                        Text(calendar?.events?.find { it.projectIdentity == project }?.projectName ?: tr("personal.allProjects"), style = Fonts.body(), color = Tk.L.accentText)
                        Icon(painterResource(R.drawable.ic_expand), contentDescription = null, tint = Tk.L.accentText, modifier = Modifier.size(20.dp))
                    }
                    DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                        DropdownMenuItem(text = { Text(tr("personal.allProjects")) }, onClick = { project = ""; expanded = false })
                        calendar?.events?.distinctBy { it.projectIdentity }?.forEach { event -> DropdownMenuItem(text = { Text(event.projectName) }, onClick = { project = event.projectIdentity; expanded = false }) }
                    }
                }
            }
            Row(Modifier.fillMaxWidth().heightIn(min = Tk.touchMin), verticalAlignment = Alignment.CenterVertically) {
                Text(tr("personal.reminders"), style = Fonts.body(), color = Tk.L.fg, modifier = Modifier.weight(1f))
                Switch(checked = reminders, enabled = calendar?.enabled == true && calendar.canReadCloud, onCheckedChange = { on ->
                    if (!on) { CalendarReminders.clear(context); reminders = false }
                    else if (Build.VERSION.SDK_INT >= 33) launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
                    else { reminders = CalendarReminders.enable(context); notificationError = !reminders; scope.launch { CalendarReminders.replace(context, calendar?.events ?: emptyList()) } }
                })
            }
            Text(tr("personal.remindersHint"), style = Fonts.micro(), color = Tk.L.fgMuted)
            if (notificationError) Text(tr("personal.remindersUnavailable"), style = Fonts.small(), color = Tk.S.failedText)
            if (calendar?.isTruncated == true) Text(tr("personal.calendarTruncated"), style = Fonts.micro(), color = Tk.L.fgMuted)
            HorizontalDivider(color = Tk.L.rule, modifier = Modifier.padding(top = Tk.Sp.s3))
            val events = calendar?.events.orEmpty().filter { it.within(days) && (project.isEmpty() || it.projectIdentity == project) }.sortedBy { it.dueDate + (it.dueTime ?: "") }
            LazyColumn(Modifier.weight(1f)) {
                if (events.isEmpty()) item { Text(tr("personal.noEvents"), style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.padding(vertical = Tk.Sp.s8)) }
                items(events, key = { it.id }) { event ->
                    Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { state.selected = event }.padding(vertical = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                        Text(event.title, style = Fonts.heading(), color = Tk.L.fg)
                        Text(event.dueDate + " " + (event.dueTime ?: "") + " · " + event.timeZone, style = Fonts.mono(Tk.Ty.small), color = Tk.L.fgMuted)
                        Text(event.projectName, style = Fonts.small(), color = Tk.L.fgMuted)
                    }
                    HorizontalDivider(color = Tk.L.rule)
                }
            }
            state.calendarError?.let { Text(it, style = Fonts.small(), color = Tk.S.failedText) }
            if (calendar?.enabled == true) Link(tr("personal.turnOff"), muted = true) { scope.launch { state.configure("calendar", false, context); CalendarReminders.clear(context); reminders = false } }
        }
    }
    if (state.reportConversationId != null) {
        AlertDialog(onDismissRequest = { if (!state.reporting) state.reportConversationId = null },
            title = { Text(tr("personal.report.conversation")) },
            text = { Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (state.reportSubmitted) {
                    Text(tr("personal.report.sent"))
                    state.reportProgress?.let { progress ->
                        Text(tr(if (progress.resolved) "personal.report.resolved" else "personal.report.processing"))
                        val response = progress.reporterResponse?.takeIf { it.isNotBlank() }
                        if (response == null) Text(tr("personal.report.noResponse"))
                        else {
                            Text(tr("personal.report.response"), style = MaterialTheme.typography.titleSmall)
                            Text(response)
                            progress.responsePublishedAt?.let { published ->
                                Text(tr("personal.report.responsePublishedAt", mapOf("time" to personalSourceDate(published).ifBlank { published })))
                            }
                        }
                    }
                    if (state.reportRefreshing) { Text(tr("common.loading")); LinearProgressIndicator(Modifier.fillMaxWidth()) }
                    state.reportProgressError?.let { Text(it, color = Tk.S.failedText) }
                } else {
                    Text(tr("personal.report.privacy"))
                    OutlinedTextField(value = state.reportDescription, onValueChange = { state.reportDescription = it.take(2000) },
                        enabled = !state.reporting, label = { Text(tr("personal.report.reason")) }, maxLines = 5)
                    if (state.reporting) { Text(tr("personal.processing")); LinearProgressIndicator(Modifier.fillMaxWidth()) }
                    state.reportError?.let { Text(it, color = Tk.S.failedText) }
                }
            } },
            confirmButton = {
                if (state.reportSubmitted) TextButton(onClick = { scope.launch { state.refreshReportProgress() } },
                    enabled = !state.reportRefreshing) { Text(tr("personal.report.refreshProgress")) }
                else TextButton(onClick = { scope.launch { state.submitReport() } },
                    enabled = !state.reporting && state.reportDescription.isNotBlank()) { Text(tr("personal.send")) }
            },
            dismissButton = { TextButton(enabled = !state.reporting, onClick = { state.reportConversationId = null }) {
                Text(tr(if (state.reportSubmitted) "common.close" else "common.cancel"))
            } })
    }
    state.copyTargets?.let { targets ->
        AlertDialog(onDismissRequest = { if (!state.loading) state.copyTargets = null },
            title = { Text(tr("personal.copy.title")) },
            text = { Column { Text(tr("personal.copy.hint")); if (state.copyNeedsUpgrade) Text(tr("personal.copy.upgrade")); state.error?.let { Text(it, color = Tk.S.failedText) }; if (targets.isEmpty()) Text(tr("project.emptyTitle")); LazyColumn { items(targets) { target -> TextButton(enabled = !state.loading, onClick = { scope.launch { state.copyTo(target) } }) { Text(target.label) } } } } },
            confirmButton = {}, dismissButton = { TextButton(enabled = !state.loading, onClick = { state.copyTargets = null }) { Text(tr("common.cancel")) } })
    }
    if (proOpen) ProScreen(onClose = { paid -> proOpen = false; if (paid) scope.launch { state.load(context) } })
    consent?.let { feature -> AlertDialog(onDismissRequest = { consent = null }, title = { Text(tr("personal." + feature)) }, text = { Text(tr("personal." + feature + "Consent")) }, confirmButton = { TextButton(onClick = { consent = null; scope.launch { state.configure(feature, true, context) } }) { Text(tr("common.ok")) } }, dismissButton = { TextButton(onClick = { consent = null }) { Text(tr("common.cancel")) } }) }
    state.selected?.let { event -> AlertDialog(onDismissRequest = { state.selected = null }, title = { Text(event.title) }, text = { Column { Text(event.dueDate + " " + (event.dueTime ?: "") + " · " + event.timeZone); Text(event.projectName); event.files.forEach { Text(it.fileName) } } }, confirmButton = { TextButton(onClick = { state.selected = null; onProject(RelayProject(event.deviceId, null, event.projectKey, event.projectName, event.projectUid)) }) { Text(tr("project.files")) } }, dismissButton = { TextButton(onClick = { state.selected = null }) { Text(tr("common.close")) } }) }
}

/**
 * What to say under "Not sent · Retry": the server's own reason when it gave one the user can act on (quota, access,
 * rate limit, signed out); nothing for network failures, HTTP errors without a message or a malformed reply.
 */
internal fun sendFailureReason(e: Exception): String? = when (e) {
    is Unauthorized -> e.message
    is ApiError -> e.message?.trim()?.takeIf {
        it.isNotEmpty() && it != tr("error.network") && it != tr("error.badResponse") && it != tr("error.server", mapOf("code" to e.code))
    }
    else -> null
}

/** The account avatar (30) in a 48dp touch target; opens the Account sheet. */
@Composable
private fun AccountButton(account: AccountUser?, onClick: () -> Unit) {
    Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClick)
        .semantics { contentDescription = tr("home.settings") }.testTag("personal.settings"), contentAlignment = Alignment.Center) {
        Avatar(name = account?.let { a -> listOf(a.displayName, a.username).firstOrNull { PersonalName.of(it).isNotEmpty() } }, avatarUrl = account?.avatarUrl, size = 30.dp)
    }
}

/**
 * The Assistant (visual upgrade spec 3): quiet top bar (menu, title, avatar), the conversation on `page`, a thinking
 * line at the answer's position, inline status lines and the composer. When the assistant is off or there is no
 * cloud access a gate replaces the conversation and the composer is hidden.
 */
@Composable
private fun AssistantPane(
    state: PersonalWorkspaceState, account: AccountUser?, wxpayPro: Boolean, onOpen: (Overlay) -> Unit, onProject: (RelayProject) -> Unit,
    onConsent: (String) -> Unit, onPro: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val status = state.status
    val gated = status != null && (!status.enabled || !status.canUseCloud)
    val usable = status?.enabled == true && status.canUseCloud
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding().imePadding()) {
        var menu by remember { mutableStateOf(false) }
        SheetTopBar(tr("personal.assistant"), onClose = null,
            leading = {
                Box {
                    RoundIconButton(R.drawable.ic_more_horiz, tr("firm.action.more"), { menu = true }, filled = false)
                    AssistantMenu(state, expanded = menu, onDismiss = { menu = false }, scope = scope, context = context)
                }
            },
            trailing = { AccountButton(account) { onOpen(Overlay.Settings) } })
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (gated) {
                // Same rules as before for which way out is offered; the first is the one primary button.
                val actions = buildList<Pair<String, () -> Unit>> {
                    if (status.canUseCloud && !status.backupEnabled) add(tr("backup.title") to { onOpen(Overlay.Backup) })
                    if (!status.canUseCloud && status.cloudAccess?.frozen != true && wxpayPro) add(tr("subscription.wxpay.title") to onPro)
                    if (!status.canUseCloud && subscriptionNoticeLinksAccount(BuildConfig.FLAVOR)) add(tr("settings.account") to { onOpen(Overlay.Settings) })
                    if (status.canUseCloud && status.backupEnabled) add(tr("personal.turnOn") to { onConsent("assistant") })
                }
                val sentence = tr(if (status.canUseCloud) "personal.assistantConsent" else if (status.cloudAccess?.frozen == true) "postpaid.restricted" else subscriptionNoticeKey(BuildConfig.FLAVOR))
                GateState(title = tr("personal.assistant"), body = sentence, primary = actions.getOrNull(0), secondary = actions.getOrNull(1), busy = state.loading,
                    modifier = Modifier.align(Alignment.CenterStart).padding(horizontal = Tk.Sp.s5).arrive())
            } else Conversation(state, usable, onProject, onRetry = { scope.launch { state.retry() } },
                onSuggest = { text -> haptics.performHapticFeedback(HapticFeedbackType.ContextClick); scope.launch { state.send(text) } })
        }
        Column(Modifier.padding(horizontal = Tk.Sp.s5)) {
            state.error?.let { StatusLine(it, error = true, actions = listOf(tr("project.retry") to { scope.launch { state.load(context) } }), actionsEnabled = !state.loading) }
            state.desktopCopy?.let { copy ->
                StatusLine(tr(copy.statusKey), actionsEnabled = !state.loading && !state.busy, actions = buildList {
                    add(tr("common.refresh") to { scope.launch { state.refreshDesktopCopy() } })
                    if (copy.canRetry) add(tr("project.retry") to { scope.launch { state.retryDesktopCopy() } })
                })
            }
            if (state.copySuccess) StatusLine(tr("personal.copy.success"))
        }
        if (!gated) Composer(state) {
            haptics.performHapticFeedback(HapticFeedbackType.ContextClick)
            if (status?.enabled != true) onConsent("assistant") else scope.launch { state.send() }
        }
    }
}

/** The ⋯ menu: the conversation actions that used to sit in a row under the composer. */
@Composable
private fun AssistantMenu(state: PersonalWorkspaceState, expanded: Boolean, onDismiss: () -> Unit, scope: kotlinx.coroutines.CoroutineScope, context: android.content.Context) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss, shape = RoundedCornerShape(Tk.R.md), containerColor = Tk.L.card,
        tonalElevation = 0.dp, shadowElevation = 6.dp) {
        @Composable fun item(label: String, enabled: Boolean, danger: Boolean = false, action: () -> Unit) = DropdownMenuItem(
            text = { Text(label, style = Fonts.lead(), color = if (!enabled) Tk.L.fgFaint else if (danger) Tk.L.danger else Tk.L.fg) },
            enabled = enabled, onClick = { onDismiss(); action() })
        val idle = !state.busy && !state.loading
        item(tr("personal.newChat"), idle && state.pending == null) { state.newConversation() }
        item(tr("personal.copy.title"), idle && state.pending == null && state.messages.isNotEmpty()) { scope.launch { state.prepareCopy() } }
        if (state.messages.any { it.first == "assistant" }) item(tr("personal.report.conversation"), !state.reporting && state.conversationId != null) { state.openReport() }
        if (state.status?.enabled == true) item(tr("personal.turnOff"), idle, danger = true) { scope.launch { state.configure("assistant", false, context) } }
    }
}

/** Messages, sources and the thinking line; the empty state with three starter questions when there is nothing yet. */
@Composable
private fun Conversation(state: PersonalWorkspaceState, usable: Boolean, onProject: (RelayProject) -> Unit, onRetry: () -> Unit, onSuggest: (String) -> Unit) {
    val list = rememberLazyListState()
    val empty = state.messages.isEmpty() && !state.busy
    // Empty: the title and questions sit at the bottom, 24dp above the composer field (12 here + its own 12).
    // Messages present at the first frame (a restored history) appear without the arrival motion when scrolled back.
    var settled by remember { mutableStateOf(state.messages.size) }
    LaunchedEffect(state.messages.size) { kotlinx.coroutines.delay(Motion.baseMs.toLong()); settled = state.messages.size }
    LaunchedEffect(state.messages.size, state.busy) {
        val last = list.layoutInfo.totalItemsCount - 1
        if (last >= 0) list.animateScrollToItem(last)
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), state = list,
            verticalArrangement = if (empty) Arrangement.Bottom else Arrangement.spacedBy(Tk.Sp.s5),
            contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, top = Tk.Sp.s4, bottom = if (empty) Tk.Sp.s3 else Tk.Sp.s4)) {
            if (empty) item(key = "empty") {
                Column(Modifier.fillMaxWidth().arrive()) {
                    Text(tr("personal.ask"), style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.padding(bottom = Tk.Sp.s3).semantics { heading() })
                    if (usable) for (key in listOf("personal.suggest.today", "personal.suggest.week", "personal.suggest.projects")) {
                        val text = tr(key)
                        Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { onSuggest(text) }.testTag(key)) {
                            Text(text, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.heightIn(min = RowMin).wrapContentHeight().padding(vertical = Tk.Sp.s3))
                            Box(Modifier.fillMaxWidth().height(1.dp).background(Tk.L.rule))
                        }
                    }
                }
            }
            itemsIndexed(state.messages, key = { i, _ -> "m$i" }) { i, message ->
                val pendingBubble = state.sendFailed && i == state.messages.lastIndex && message.first == "user" && state.pending?.message == message.second
                Box(Modifier.arrive(enabled = i >= settled)) {
                    PersonalMessage(message.first, message.second, failed = pendingBubble, failedReason = state.sendFailedReason.takeIf { pendingBubble },
                        retryEnabled = !state.busy && !state.loading, onRetry = onRetry)
                }
            }
            if (state.sources.isNotEmpty() && !state.busy) {
                item(key = "sources-label") { Text(tr("personal.sources"), style = Fonts.small(), color = Tk.L.fgMuted) }
                items(state.sources) { source ->
                    // R2: each source is a hairline pill with a document icon (prototype .a-src), as on the iPhone.
                    Box(Modifier.heightIn(min = Tk.touchMin), contentAlignment = Alignment.CenterStart) {
                        Row(Modifier.heightIn(min = 40.dp).clip(RoundedCornerShape(20.dp)).border(1.dp, Tk.L.rule, RoundedCornerShape(20.dp))
                            .clickable(role = Role.Button) { onProject(RelayProject(source.deviceId, null, source.projectKey, source.projectName)) }
                            .padding(horizontal = Tk.Sp.s4), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                            Icon(painterResource(R.drawable.ic_file_outline), null, tint = Tk.L.fg, modifier = Modifier.size(18.dp))
                            Text(source.projectName, style = Fonts.small(), color = Tk.L.fg, maxLines = 2, overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false))
                            personalSourceDate(source.sourceUpdatedAt).takeIf { it.isNotBlank() }?.let { Text(it, style = Fonts.micro(), color = Tk.L.fgMuted, maxLines = 1, softWrap = false) }
                        }
                    }
                }
            }
            if (state.busy && state.pending != null) item(key = "thinking-${state.pending?.requestId}") { ThinkingLine(state.pending?.requestId, Modifier.animateItem()) }
        }
    }
}

/**
 * Thinking (spec 3, C5): at the answer's position, an 8dp accentText dot pulsing between 1 and 0.35 every 900 ms and
 * `personal.processing`; after 8 s the text becomes `personal.thinkingLong`. With reduced motion the dot stays still.
 */
@Composable
private fun ThinkingLine(requestId: String?, modifier: Modifier = Modifier) {
    var long by remember(requestId) { mutableStateOf(false) }
    LaunchedEffect(requestId) { kotlinx.coroutines.delay(8_000); long = true }
    val still = reduceMotion()
    val pulse = if (still) 1f else rememberInfiniteTransition(label = "thinking").animateFloat(1f, 0.35f,
        infiniteRepeatable(tween(900, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "dot").value
    Row(modifier.fillMaxWidth().heightIn(min = Tk.touchMin).arrive(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        Box(Modifier.size(8.dp).graphicsLayer { alpha = pulse }.clip(CircleShape).background(Tk.L.accentText))
        Crossfade(long, animationSpec = tween(Motion.baseMs), label = "thinking-text") { late ->
            Text(tr(if (late) "personal.thinkingLong" else "personal.processing"), style = Fonts.body(), color = Tk.L.fgMuted)
        }
    }
}

/**
 * Composer (spec 3, C6): one field on `raised` (radius field, at least 44 high, grows to 5 lines) with a 32dp round
 * send button inside at the trailing bottom: accent with an up arrow when there is text, `track` when empty or busy.
 * Return inserts a line break. 12 around it; imePadding on the pane keeps it above the keyboard.
 */
@Composable
private fun Composer(state: PersonalWorkspaceState, onSend: () -> Unit) {
    val canSend = !state.busy && !state.loading && state.draft.isNotBlank() && state.status?.canUseCloud == true
    Box(Modifier.fillMaxWidth().widthIn(max = ReadableWidth).padding(Tk.Sp.s3).heightIn(min = 44.dp)
        .clip(RoundedCornerShape(Tk.R.field)).background(Tk.L.raised)) {
        BasicTextField(value = state.draft, onValueChange = { state.draft = it },
            textStyle = Fonts.lead().copy(color = Tk.L.fg), cursorBrush = SolidColor(Tk.L.accentText), maxLines = 5,
            modifier = Modifier.fillMaxWidth().padding(start = Tk.Sp.s4, end = 48.dp, top = 11.dp, bottom = 11.dp).testTag("personal.input")
                .semantics { contentDescription = tr("personal.askShort") },
            decorationBox = { inner ->
                Box { if (state.draft.isEmpty()) Text(tr("personal.askShort"), style = Fonts.lead(), color = Tk.L.fgFaint, maxLines = 1); inner() }
            })
        Box(Modifier.align(Alignment.BottomEnd).size(44.dp).clip(CircleShape)
            .clickable(enabled = canSend, role = Role.Button, onClickLabel = tr("personal.send"), onClick = onSend)
            .semantics { contentDescription = tr("personal.send") }.testTag("personal.send"), contentAlignment = Alignment.Center) {
            val fill by animateColorAsState(if (canSend) Tk.L.accent else Tk.L.track, tween(Motion.fastMs), label = "send")
            Box(Modifier.size(32.dp).clip(CircleShape).background(fill), contentAlignment = Alignment.Center) {
                Icon(painterResource(R.drawable.ic_arrow_upward), contentDescription = null, tint = if (canSend) Tk.L.onAccent else Tk.L.fgFaint,
                    modifier = Modifier.size(20.dp))
            }
        }
    }
}

/** Debug screenshot runs (`--es awdAssistant ...`): one of the four states, with no account and no request. */
internal fun PersonalWorkspaceState.seedForScreenshot() {
    val kind = ScreenshotMode.assistantState ?: return
    val (question, answer) = ScreenshotMode.assistantExchange
    status = PersonalStatus(enabled = true, subscriptionActive = true, backupEnabled = true, summaryCount = 2)
    messages.clear(); sources = emptyList(); error = null; sendFailed = false; busy = false; pending = null
    when (kind) {
        "thinking" -> { pending = PersonalQuestion(message = question); messages.add("user" to question); busy = true }
        "answer" -> {
            messages.add("user" to question); messages.add("assistant" to answer)
            sources = listOf(PersonalSource("mac-1", "hc-a", ScreenshotMode.projects.first().name, "2026-12-18T08:00:00Z"))
        }
        "failed" -> { pending = PersonalQuestion(message = question); messages.add("user" to question); sendFailed = true; sendFailedReason = tr("postpaid.restricted") }
        "gate" -> status = PersonalStatus(enabled = false, subscriptionActive = true, backupEnabled = true, summaryCount = 2)
    }
}

/** 浅底提示块：说明 + 一排操作。 */
@Composable
private fun Notice(text: String, actions: @Composable RowScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2).clip(RoundedCornerShape(10.dp)).background(Tk.L.sunken).padding(Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
        Text(text, style = Fonts.small(), color = Tk.L.fg)
        Row(horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s4), content = actions)
    }
}

/** 文字操作：品牌色、至少一个触摸高度。 */
@Composable
private fun Link(text: String, enabled: Boolean = true, muted: Boolean = false, onClick: () -> Unit) {
    Text(text, style = Fonts.small(), color = if (!enabled) Tk.L.fgFaint else if (muted) Tk.L.fgMuted else Tk.L.accentText,
        modifier = Modifier.heightIn(min = Tk.touchMin).clickable(enabled = enabled, role = Role.Button, onClick = onClick).wrapContentHeight())
}
