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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import com.aiworkdeck.mobile.ScreenshotMode
import com.aiworkdeck.mobile.design.ConfirmDialog
import com.aiworkdeck.mobile.design.FormField
import com.aiworkdeck.mobile.design.KitSheet
import com.aiworkdeck.mobile.design.LoadingLine
import com.aiworkdeck.mobile.design.PrimaryButton
import com.aiworkdeck.mobile.design.SecondaryButton
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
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
import com.aiworkdeck.mobile.design.maintained
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.design.ReadableWidth
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.*
import com.aiworkdeck.mobile.BuildConfig
import com.aiworkdeck.mobile.features.settings.ProScreen
import com.aiworkdeck.mobile.features.settings.planTitle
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
    /** Read before a status or calendar without cloud access is shown, for its sentence and its buttons. */
    var postpaidEntry by mutableStateOf(PostpaidEntry.unknown)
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
        try {
            val restore = read({ PersonalConversationStore.clear(context); conversationStore = null }, { CalendarReminders.replace(context, it) })
            if (restore && !busy) restoreConversation(conversationStore ?: PersonalConversationStore.open(context, backend))
        } finally { loading = false }
    }
    /** Both requests of a load, without the parts that need Android. Returns whether the conversation can be restored. */
    internal suspend fun read(clearStore: suspend () -> Unit, replaceReminders: suspend (List<PersonalCalendarEvent>) -> Unit): Boolean {
        var restore = false
        // The kind of account is read at most until it is known in this load. A failed read never replaces a known kind;
        // another account or region starts with a new state.
        var entry = PostpaidEntry.unknown
        suspend fun learnEntry() {
            if (entry == PostpaidEntry.unknown) entry = backend.billingEntry()
            if (entry != PostpaidEntry.unknown) postpaidEntry = entry
        }
        try {
            val next = backend.personalStatus()
            if (!next.canUseCloud) learnEntry()
            status = next; error = null
            if (status?.consentEnabled == false) {
                clearStore()
                desktopCopy = null; copyTargets = null; messages.clear(); sources = emptyList(); conversationId = null; pending = null; sendFailed = false; draft = ""
            } else if (status?.enabled == true && status?.canUseCloud == true) restore = true
            else { messages.clear(); sources = emptyList() }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { error = userFacingMessage(e) }
        try {
            val next = backend.personalCalendar()
            if (!next.canReadCloud) learnEntry()
            calendar = next; calendarError = null
            replaceReminders(calendar?.takeIf { it.enabled && it.canReadCloud }?.events ?: emptyList())
        } catch (e: CancellationException) { throw e } catch (e: Exception) { calendarError = userFacingMessage(e) }
        // The assistant can be on without a conversation: it was just turned on and the status request failed.
        return restore || (conversationStore == null && status?.enabled == true && status?.canUseCloud == true)
    }
    /** The part of [configure] before the reload, without what needs Android. */
    internal suspend fun save(feature: String, enabled: Boolean, clearStore: suspend () -> Unit) {
        if (feature != "assistant") { backend.personalSettings(feature, enabled); return }
        status = backend.personalAssistantSettings(enabled); error = null
        if (!enabled) {
            clearStore()
            desktopCopy = null; copyTargets = null; messages.clear(); sources = emptyList(); conversationId = null; pending = null; sendFailed = false; draft = ""
        }
    }
    suspend fun configure(feature: String, enabled: Boolean, context: android.content.Context) = operations.withLock {
        loading = true
        try {
            save(feature, enabled) { PersonalConversationStore.clear(context); conversationStore = null }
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
        if (ScreenshotMode.walkthrough) {
            val question = PersonalQuestion(conversationId, message)
            pending = question
            showPending()
            if (text === draft || draft.trim() == message) draft = ""
            busy = true; error = null; sendFailed = false; sendFailedReason = null
            try {
                kotlinx.coroutines.delay(1_400)
                messages.add("assistant" to ScreenshotMode.assistantExchange.second)
                sources = listOf(PersonalSource("mac-1", "hc-a", ScreenshotMode.projects.first().name, "2026-12-18T08:00:00Z"))
                conversationId = "walkthrough-conversation"
                pending = null
            } finally {
                busy = false
            }
            return
        }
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

    /** "Refresh" beside Retry when the question may already be done: only reads, by the same request id. Anything but its answer changes nothing. */
    suspend fun checkAgain() {
        val question = pending ?: return
        val store = conversationStore ?: return
        if (busy || loading || !store.isCurrent()) return
        busy = true
        try {
            val reply = backend.personalRequest(question.requestId)
            if (reply.status != "completed") return
            val history = backend.personalHistory(reply.conversationId)
            if (!store.isCurrent() || pending?.requestId != question.requestId || history.conversationId != reply.conversationId) return
            messages.clear(); messages.addAll(history.messages.map { it.role to it.content })
            sources = reply.sources; conversationId = reply.conversationId; pending = null; sendFailed = false; sendFailedReason = null; saveConversation()
        } catch (e: CancellationException) { throw e } catch (e: Exception) { /* not known yet: the sentence, Refresh and Retry stay */ }
        finally { busy = false }
    }
}

@Composable
/** 日程 / 助理两栏的内容；切哪一栏由外壳的底部栏决定（[tab] = "calendar" | "assistant"）。 */
fun PersonalWorkspaceScreen(state: PersonalWorkspaceState, tab: String, notificationEventId: String?, onOpen: (Overlay) -> Unit, onProject: (RelayProject) -> Unit,
                            account: AccountUser? = null, onBack: (() -> Unit)? = null) {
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
    LaunchedEffect(Unit) {
        if (ScreenshotMode.enabled && (ScreenshotMode.assistantState != null || ScreenshotMode.calendarState != null)) { state.seedForScreenshot(); state.seedCalendarForScreenshot() }
        else state.load(context)
    }
    LaunchedEffect(state.reportConversationId, state.reportId) {
        if (state.reportConversationId != null && state.reportId != null) state.refreshReportProgress()
    }
    LaunchedEffect(notificationEventId, state.calendar) {
        if (notificationEventId != null) { state.selected = state.calendar?.events?.find { it.id == notificationEventId } }
    }
    LightStatusBar()
    if (state.tab == "assistant") {
        AssistantPane(state, account, wxpayPro, onOpen, onProject, onConsent = { consent = it }, onPro = { proOpen = true }, onBack = onBack)
    } else CalendarPane(state, account, wxpayPro, days, onDays = { days = it }, project = project, onProjectFilter = { project = it },
        reminders = reminders, notificationError = notificationError, onOpen = onOpen, onConsent = { consent = it }, onPro = { proOpen = true },
        onReminders = { on ->
            if (!on) { CalendarReminders.clear(context); reminders = false }
            else if (Build.VERSION.SDK_INT >= 33) launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
            else { reminders = CalendarReminders.enable(context); notificationError = !reminders; scope.launch { CalendarReminders.replace(context, state.calendar?.events ?: emptyList()) } }
        },
        onTurnOff = { scope.launch { state.configure("calendar", false, context); CalendarReminders.clear(context); reminders = false } })
    if (state.reportConversationId != null) ReportSheet(state)
    state.copyTargets?.let { targets -> CopySheet(state, targets) }
    if (proOpen) ProScreen(onClose = { paid -> proOpen = false; if (paid) scope.launch { state.load(context) } })
    when (consent) {
        "assistant" -> AssistantConsentScreen(ServiceLocator.prefs.accountRegion,
            onAgree = { scope.launch { state.configure("assistant", true, context) } }, onDismiss = { consent = null })
        "calendar" -> ConfirmDialog(tr("personal.calendar"), tr("personal.calendarConsent"), confirm = tr("personal.turnOn"),
            onConfirm = { consent = null; scope.launch { state.configure("calendar", true, context) } }, onDismiss = { consent = null })
    }
    state.selected?.let { event -> EventSheet(event, onDismiss = { state.selected = null }, onFiles = {
        state.selected = null; onProject(RelayProject(event.deviceId, null, event.projectKey, event.projectName, event.projectUid))
    }) }
}

/**
 * Calendar (spec 5): the quiet top bar of the other tabs (menu, title, avatar), the range switch as the one control,
 * then a flat list grouped by day: a small day label, and rows with the time in a fixed tabular column, the title and
 * the project. The project filter, phone reminders and turning sync off live in the menu. Pull down to refresh.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CalendarPane(
    state: PersonalWorkspaceState, account: AccountUser?, wxpayPro: Boolean, days: Int, onDays: (Int) -> Unit, project: String,
    onProjectFilter: (String) -> Unit, reminders: Boolean, notificationError: Boolean, onOpen: (Overlay) -> Unit,
    onConsent: (String) -> Unit, onPro: () -> Unit, onReminders: (Boolean) -> Unit, onTurnOff: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val calendar = state.calendar
    val gated = calendar != null && (!calendar.enabled || !calendar.canReadCloud)
    var menu by remember { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding()) {
        SheetTopBar(tr("personal.calendar"), onClose = null,
            leading = if (calendar?.enabled == true && calendar.canReadCloud) ({
                Box {
                    RoundIconButton(R.drawable.ic_more_horiz, tr("firm.action.more"), { menu = true }, filled = false)
                    CalendarMenu(calendar, expanded = menu, onDismiss = { menu = false }, project = project, onProjectFilter = onProjectFilter,
                        reminders = reminders, onReminders = onReminders, onTurnOff = onTurnOff, busy = state.loading)
                }
            }) else null,
            trailing = { AccountButton(account) { onOpen(Overlay.Settings) } })
        if (gated) {
            val actions = buildList<Pair<String, () -> Unit>> {
                if (calendar.canWriteCloud && !calendar.enabled) add(tr("personal.turnOn") to { onConsent("calendar") })
                if (!calendar.canReadCloud && offersPro(calendar.cloudAccess, state.postpaidEntry, wxpayPro)) add(planTitle() to onPro)
                if (!calendar.canReadCloud && subscriptionNoticeLinksAccount(BuildConfig.FLAVOR)) add(tr("settings.account") to { onOpen(Overlay.Settings) })
            }
            val sentence = tr(if (calendar.canReadCloud) "personal.calendarConsent" else cloudNoticeKey("personal.subscription", calendar.cloudAccess, calendar.billing, state.postpaidEntry, BuildConfig.FLAVOR, ServiceLocator.prefs.accountRegion))
            Box(Modifier.weight(1f).fillMaxWidth()) {
                GateState(title = tr("personal.calendar"), body = sentence, primary = actions.getOrNull(0), secondary = actions.getOrNull(1), busy = state.loading,
                    modifier = Modifier.align(Alignment.CenterStart).padding(horizontal = Tk.Sp.s5).arrive())
            }
            return@Column
        }
        Segmented(listOf(1, 3, 5).map { it to (if (it == 1) tr("personal.today") else tr("personal.nextDays", mapOf("days" to it))) }, days,
            modifier = Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.s5, vertical = Tk.Sp.s2)) { onDays(it) }
        Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) { if (calendar == null && state.loading) LoadingLine() }
        Column(Modifier.padding(horizontal = Tk.Sp.s5)) {
            maintained(state.calendarError) { state.load(context) }?.let { StatusLine(it, error = true, actionsEnabled = !state.loading, actions = listOf(tr("project.retry") to { scope.launch { state.load(context) } })) }
            if (notificationError) StatusLine(tr("personal.remindersUnavailable"), error = true)
            if (calendar?.isTruncated == true) StatusLine(tr("personal.calendarTruncated"))
        }
        val zone = remember { java.time.ZoneId.systemDefault() }
        val open = calendar?.events.orEmpty().filter { project.isEmpty() || it.projectIdentity == project }.sortedBy { it.dueDate + (it.dueTime ?: "") }
        val events = open.filter { it.within(days) }
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { refreshing = true; state.load(context); refreshing = false } },
            modifier = Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = Tk.Sp.s3, end = Tk.Sp.s3, bottom = Tk.Sp.s4)) {
                if (events.isEmpty() && calendar != null) item(key = "empty") {
                    // Empty: the gate-state block, with the nearest upcoming item when there is one beyond the range.
                    Column(Modifier.fillMaxWidth().padding(top = Tk.Sp.s10).arrive()) {
                        Text(tr("personal.noEvents"), style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.padding(horizontal = Tk.Sp.s2).semantics { heading() })
                        open.firstOrNull { it.within(3650) }?.let { next ->
                            Text(calendarDayLabel(next.dueDate), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.padding(horizontal = Tk.Sp.s2).padding(top = Tk.Sp.s6, bottom = Tk.Sp.s1))
                            EventRow(next, zone) { state.selected = next }
                        }
                    }
                }
                events.groupBy { it.dueDate }.forEach { (date, list) ->
                    item(key = "d-$date") {
                        Text(calendarDayLabel(date), style = Fonts.small(), color = Tk.L.fgMuted,
                            modifier = Modifier.padding(horizontal = Tk.Sp.s2).padding(top = Tk.Sp.s5, bottom = Tk.Sp.s1).semantics { heading() })
                    }
                    itemsIndexed(list, key = { _, e -> e.id }) { i, event ->
                        if (i > 0) Box(Modifier.padding(start = 64.dp + Tk.Sp.s2, end = Tk.Sp.s2).fillMaxWidth().height(1.dp).background(Tk.L.rule))
                        EventRow(event, zone) { state.selected = event }
                    }
                }
            }
        }
    }
}

/** "Today · Fri 18 Dec" / "今天 · 12月18日周五": the phone's own date pattern; "Today" only for today. */
internal fun calendarDayLabel(date: String, today: java.time.LocalDate = java.time.LocalDate.now(), locale: java.util.Locale = java.util.Locale.forLanguageTag(com.aiworkdeck.mobile.design.L10n.locale)): String {
    val d = runCatching { java.time.LocalDate.parse(date) }.getOrNull() ?: return date
    val pattern = runCatching { android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMdEEE") }.getOrNull() ?: "EEE d MMM"
    val text = java.time.format.DateTimeFormatter.ofPattern(pattern, locale).format(d)
    return if (d == today) tr("personal.today") + " · " + text else text
}

/**
 * One event: the time in a fixed 52dp tabular column, the title (lead) and the project (body); the zone only when it is
 * not the phone's. At large font scales (>= 1.5x) the time stacks above the title so `14:30` is never clipped.
 */
@Composable
private fun EventRow(event: PersonalCalendarEvent, zone: java.time.ZoneId, onClick: () -> Unit) {
    val time = event.dueTime?.take(5).orEmpty()
    val other = event.timeZone.takeIf { it.isNotBlank() && runCatching { java.time.ZoneId.of(it).normalized() != zone.normalized() }.getOrDefault(true) }
    val sub = listOfNotNull(event.projectName.ifBlank { null }, other).joinToString(" · ")
    val largeFont = LocalDensity.current.fontScale >= 1.5f
    val rowMod = Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm))
        .clickable(role = Role.Button, onClick = onClick).padding(horizontal = Tk.Sp.s2, vertical = Tk.Sp.s3)
    if (largeFont) {
        Column(rowMod, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (time.isNotEmpty()) Text(time, style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted, maxLines = 1)
            Text(event.title, style = Fonts.lead(), color = Tk.L.fg, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (sub.isNotEmpty()) Text(sub, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    } else {
        Row(rowMod, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            Text(time, style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted, maxLines = 1,
                modifier = Modifier.width(52.dp).padding(top = 1.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(event.title, style = Fonts.lead(), color = Tk.L.fg, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(sub, style = Fonts.body(), color = Tk.L.fgMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** The calendar's secondary controls: which projects, phone reminders (with what they can and cannot do), turning sync off. */
@Composable
private fun CalendarMenu(calendar: PersonalCalendar, expanded: Boolean, onDismiss: () -> Unit, project: String, onProjectFilter: (String) -> Unit,
                         reminders: Boolean, onReminders: (Boolean) -> Unit, onTurnOff: () -> Unit, busy: Boolean) {
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss, shape = RoundedCornerShape(Tk.R.md), containerColor = Tk.L.card,
        border = androidx.compose.foundation.BorderStroke(1.dp, Tk.L.rule),
        tonalElevation = 0.dp, shadowElevation = 8.dp, modifier = Modifier.widthIn(min = 196.dp, max = 320.dp)) {
        @Composable fun check(on: Boolean) = if (on) Icon(painterResource(R.drawable.ic_check), null, tint = Tk.L.accentText, modifier = Modifier.size(20.dp))
            else Spacer(Modifier.size(20.dp))
        DropdownMenuItem(text = { Text(tr("personal.allProjects"), style = Fonts.lead(), color = Tk.L.fg) }, leadingIcon = { check(project.isEmpty()) },
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            onClick = { onProjectFilter(""); onDismiss() })
        calendar.events.distinctBy { it.projectIdentity }.forEach { event ->
            DropdownMenuItem(text = { Text(event.projectName, style = Fonts.lead(), color = Tk.L.fg, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                leadingIcon = { check(project == event.projectIdentity) },
                contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
                onClick = { onProjectFilter(event.projectIdentity); onDismiss() })
        }
        HorizontalDivider(color = Tk.L.rule)
        DropdownMenuItem(
            text = { Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(tr("personal.reminders"), style = Fonts.lead(), color = Tk.L.fg)
                Text(tr("personal.remindersHint"), style = Fonts.small(), color = Tk.L.fgMuted)
            } },
            trailingIcon = { Switch(checked = reminders, onCheckedChange = null, colors = SwitchDefaults.colors(
                checkedTrackColor = Tk.L.accent, checkedThumbColor = Tk.L.onAccent, checkedBorderColor = Tk.L.accent,
                uncheckedTrackColor = Tk.L.track, uncheckedThumbColor = Tk.L.fgFaint, uncheckedBorderColor = Tk.L.ruleStrong)) },
            onClick = { onReminders(!reminders) }, contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2))
        HorizontalDivider(color = Tk.L.rule)
        DropdownMenuItem(text = { Text(tr("personal.turnOffCalendar"), style = Fonts.lead(), color = if (busy) Tk.L.fgFaint else Tk.L.danger) }, enabled = !busy,
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            onClick = { onDismiss(); onTurnOff() })
    }
}

/** An event's detail as a sheet: title, when, project, its files; "Browse files" is the one action. */
@Composable
private fun EventSheet(event: PersonalCalendarEvent, onDismiss: () -> Unit, onFiles: () -> Unit) {
    // The title is the sheet's heading in the body (title size), so the bar carries only the X.
    KitSheet("", onDismiss) { _ ->
        Column(Modifier.fillMaxWidth().padding(horizontal = Tk.Sp.s5).padding(bottom = Tk.Sp.s4), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
            Text(event.title, style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.padding(top = Tk.Sp.s2))
            Text(listOfNotNull(calendarDayLabel(event.dueDate), event.dueTime?.take(5)).joinToString(" "), style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted)
            val zone = java.time.ZoneId.systemDefault()
            val other = event.timeZone.takeIf { it.isNotBlank() && runCatching { java.time.ZoneId.of(it).normalized() != zone.normalized() }.getOrDefault(true) }
            Text(listOfNotNull(event.projectName, other).joinToString(" · "), style = Fonts.body(), color = Tk.L.fgMuted)
            if (event.files.isNotEmpty()) Column(Modifier.padding(top = Tk.Sp.s4)) {
                event.files.forEachIndexed { i, f ->
                    if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(Tk.L.rule))
                    Row(Modifier.fillMaxWidth().heightIn(min = RowMin), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                        Icon(painterResource(R.drawable.ic_file_outline), null, tint = Tk.L.fgMuted, modifier = Modifier.size(20.dp))
                        Text(f.fileName, style = Fonts.lead(), color = Tk.L.fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            PrimaryButton(tr("project.files"), onClick = onFiles, modifier = Modifier.padding(top = Tk.Sp.s5))
        }
    }
}

/** Report this conversation (AS9): a sheet with the privacy line, the description field and Send as the one primary button. */
@Composable
private fun ReportSheet(state: PersonalWorkspaceState) {
    val scope = rememberCoroutineScope()
    KitSheet(tr("personal.report.conversation"), onDismiss = { state.reportConversationId = null }, dismissible = !state.reporting) { _ ->
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Tk.Sp.s5).padding(bottom = Tk.Sp.s4),
            verticalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
            if (state.reportSubmitted) {
                Text(tr("personal.report.sent"), style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.padding(top = Tk.Sp.s2))
                state.reportProgress?.let { progress ->
                    Text(tr(if (progress.resolved) "personal.report.resolved" else "personal.report.processing"), style = Fonts.body(), color = Tk.L.fgMuted)
                    val response = progress.reporterResponse?.takeIf { it.isNotBlank() }
                    if (response == null) Text(tr("personal.report.noResponse"), style = Fonts.body(), color = Tk.L.fgMuted)
                    else Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.md)).background(Tk.L.raised).padding(Tk.Sp.s4),
                        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
                        Text(tr("personal.report.response"), style = Fonts.small(), color = Tk.L.fgMuted)
                        Text(response, style = Fonts.lead(), color = Tk.L.fg)
                        progress.responsePublishedAt?.let { published ->
                            Text(tr("personal.report.responsePublishedAt", mapOf("time" to personalSourceDate(published).ifBlank { published })), style = Fonts.small(), color = Tk.L.fgMuted)
                        }
                    }
                }
                maintained(state.reportProgressError) { state.refreshReportProgress() }?.let { StatusLine(it, error = true) }
                SecondaryButton(tr("personal.report.refreshProgress"), onClick = { scope.launch { state.refreshReportProgress() } }, busy = state.reportRefreshing,
                    modifier = Modifier.padding(top = Tk.Sp.s2))
            } else {
                Text(tr("personal.report.privacy"), style = Fonts.body(), color = Tk.L.fgMuted)
                FormField(state.reportDescription, { state.reportDescription = it.take(2000) }, tr("personal.report.reason"), minLines = 4, maxLines = 8,
                    enabled = !state.reporting)
                maintained(state.reportError)?.let { StatusLine(it, error = true) }
                PrimaryButton(tr("personal.send"), onClick = { scope.launch { state.submitReport() } }, busy = state.reporting,
                    enabled = state.reportDescription.isNotBlank(), modifier = Modifier.padding(top = Tk.Sp.s1))
            }
        }
    }
}

/** Copy the conversation to a project: a sheet with what is copied, then the projects as rows; tapping one copies. */
@Composable
private fun CopySheet(state: PersonalWorkspaceState, targets: List<PersonalCopyDestination>) {
    val scope = rememberCoroutineScope()
    KitSheet(tr("personal.copy.title"), onDismiss = { state.copyTargets = null }, dismissible = !state.loading) { _ ->
        Box(Modifier.fillMaxWidth().height(2.dp).padding(horizontal = Tk.Sp.s5)) { if (state.loading) LoadingLine() }
        LazyColumn(Modifier.fillMaxWidth(), contentPadding = PaddingValues(start = Tk.Sp.s5, end = Tk.Sp.s5, bottom = Tk.Sp.s6)) {
            item(key = "hint") {
                Column(Modifier.padding(top = Tk.Sp.s2, bottom = Tk.Sp.s3), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
                    Text(tr("personal.copy.hint"), style = Fonts.body(), color = Tk.L.fgMuted)
                    if (state.copyNeedsUpgrade) Text(tr("personal.copy.upgrade"), style = Fonts.body(), color = Tk.L.fgMuted)
                    maintained(state.error)?.let { StatusLine(it, error = true) }
                }
            }
            if (targets.isEmpty()) item(key = "none") { Text(tr("project.emptyTitle"), style = Fonts.lead(), color = Tk.L.fgMuted, modifier = Modifier.padding(vertical = Tk.Sp.s4)) }
            itemsIndexed(targets, key = { i, t -> "$i:" + t.id }) { i, target ->
                if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(Tk.L.rule))
                Row(Modifier.fillMaxWidth().heightIn(min = RowMin).clip(RoundedCornerShape(Tk.R.sm))
                    .clickable(enabled = !state.loading, role = Role.Button) { scope.launch { state.copyTo(target) } }.padding(vertical = Tk.Sp.s2),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3)) {
                    Icon(painterResource(R.drawable.ic_folder), null, tint = Tk.L.fgMuted, modifier = Modifier.size(20.dp))
                    Text(target.label, style = Fonts.lead(), color = if (state.loading) Tk.L.fgMuted else Tk.L.fg, modifier = Modifier.weight(1f),
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

/**
 * What to say under "Not sent · Retry": the server's own reason when it gave one the user can act on (quota, access,
 * rate limit, signed out, maintenance); nothing for network failures, HTTP errors without a message or a malformed reply.
 */
internal fun sendFailureReason(e: Exception): String? = when (e) {
    is Unauthorized, is MaintenanceException -> e.message
    is ApiError -> e.message?.trim()?.takeIf {
        it.isNotEmpty() && it != tr("error.network") && it != tr("error.badResponse") && it != tr("error.server", mapOf("code" to e.code))
    }
    else -> null
}

/** The account avatar (30) in a 48dp touch target; opens the Account sheet. */
@Composable
private fun AccountButton(account: AccountUser?, onClick: () -> Unit) =
    com.aiworkdeck.mobile.design.AccountAvatarButton(account, onClick, Modifier.testTag("personal.settings"))

/**
 * The Assistant (visual upgrade spec 3): quiet top bar (menu, title, avatar), the conversation on `page`, a thinking
 * line at the answer's position, inline status lines and the composer. When the assistant is off or there is no
 * cloud access a gate replaces the conversation and the composer is hidden.
 */
@Composable
private fun AssistantPane(
    state: PersonalWorkspaceState, account: AccountUser?, wxpayPro: Boolean, onOpen: (Overlay) -> Unit, onProject: (RelayProject) -> Unit,
    onConsent: (String) -> Unit, onPro: () -> Unit, onBack: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val status = state.status
    val gated = status != null && (!status.enabled || !status.canUseCloud)
    val usable = status?.enabled == true && status.canUseCloud
    Column(Modifier.fillMaxSize().background(Tk.L.page).safeDrawingPadding().imePadding()) {
        var menu by remember { mutableStateOf(false) }
        SheetTopBar(tr(if (onBack == null) "personal.assistant" else "assistants.personal"), onClose = null,
            leading = {
                Row {
                    // Opened from the list of assistants: the way back comes first. On its own in the tab there is none.
                    if (onBack != null) RoundIconButton(R.drawable.ic_back, tr("common.back"), onBack, filled = false)
                    Box {
                        RoundIconButton(R.drawable.ic_more_horiz, tr("firm.action.more"), { menu = true }, filled = false)
                        AssistantMenu(state, expanded = menu, onDismiss = { menu = false }, scope = scope, context = context)
                    }
                }
            },
            trailing = { AccountButton(account) { onOpen(Overlay.Settings) } })
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (gated) {
                // Same rules as before for which way out is offered; the first is the one primary button.
                val actions = buildList<Pair<String, () -> Unit>> {
                    if (status.canUseCloud && !status.backupEnabled) add(tr("backup.title") to { onOpen(Overlay.Backup) })
                    if (!status.canUseCloud && offersPro(status.cloudAccess, state.postpaidEntry, wxpayPro)) add(planTitle() to onPro)
                    if (!status.canUseCloud && subscriptionNoticeLinksAccount(BuildConfig.FLAVOR)) add(tr("settings.account") to { onOpen(Overlay.Settings) })
                    if (status.canUseCloud && status.backupEnabled) add(tr("personal.turnOn") to { onConsent("assistant") })
                }
                val sentence = tr(if (status.canUseCloud) "personal.assistantConsent" else cloudNoticeKey("personal.subscription", status.cloudAccess, status.billing, state.postpaidEntry, BuildConfig.FLAVOR, ServiceLocator.prefs.accountRegion))
                GateState(title = tr("personal.assistant"), body = sentence, primary = actions.getOrNull(0), secondary = actions.getOrNull(1), busy = state.loading,
                    modifier = Modifier.align(Alignment.CenterStart).padding(horizontal = Tk.Sp.s5).arrive())
            } else Conversation(state, usable, onProject, onRetry = { scope.launch { state.retry() } }, onRefresh = { scope.launch { state.checkAgain() } },
                onSuggest = { text -> haptics.performHapticFeedback(HapticFeedbackType.ContextClick); scope.launch { state.send(text) } })
        }
        Column(Modifier.padding(horizontal = Tk.Sp.s5)) {
            maintained(state.error) { state.load(context) }?.let { StatusLine(it, error = true, actions = listOf(tr("project.retry") to { scope.launch { state.load(context) } }), actionsEnabled = !state.loading) }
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
    val night = com.aiworkdeck.mobile.design.LocalNightPaper.current
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        shape = RoundedCornerShape(Tk.R.md),
        containerColor = if (night) Tk.D.surface2 else Tk.L.card,
        border = androidx.compose.foundation.BorderStroke(1.dp, if (night) Tk.D.fgFaint.copy(alpha = 0.55f) else Tk.L.ruleStrong),
        tonalElevation = 0.dp,
        shadowElevation = 14.dp,
        modifier = Modifier.widthIn(min = 204.dp),
    ) {
        @Composable fun item(label: String, enabled: Boolean, danger: Boolean = false, action: () -> Unit) = DropdownMenuItem(
            text = { Text(label, style = Fonts.lead(), color = if (!enabled) Tk.L.fgFaint else if (danger) Tk.L.danger else Tk.L.fg) },
            contentPadding = PaddingValues(horizontal = Tk.Sp.s4, vertical = Tk.Sp.s2),
            enabled = enabled, onClick = { onDismiss(); action() })
        val idle = !state.busy && !state.loading
        item(tr("personal.newChat"), idle && state.pending == null) { state.newConversation() }
        item(tr("personal.copy.title"), idle && state.pending == null && state.messages.isNotEmpty()) { scope.launch { state.prepareCopy() } }
        if (state.messages.any { it.first == "assistant" }) item(tr("personal.report.conversation"), !state.reporting && state.conversationId != null) { state.openReport() }
        if (state.status?.enabled == true) {
            HorizontalDivider(color = Tk.L.rule)
            item(tr("personal.turnOffAssistant"), idle, danger = true) { scope.launch { state.configure("assistant", false, context) } }
        }
    }
}

/** Messages, sources and the thinking line; the empty state with three starter questions when there is nothing yet. */
@Composable
private fun Conversation(state: PersonalWorkspaceState, usable: Boolean, onProject: (RelayProject) -> Unit, onRetry: () -> Unit, onRefresh: () -> Unit, onSuggest: (String) -> Unit) {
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
                        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.sm)).clickable(role = Role.Button) { onSuggest(text) }.testTag(key)) {
                            Text(text, style = Fonts.lead(), color = Tk.L.fg, modifier = Modifier.heightIn(min = RowMin).wrapContentHeight().padding(vertical = Tk.Sp.s3))
                            Box(Modifier.fillMaxWidth().height(1.dp).background(Tk.L.rule))
                        }
                    }
                }
            }
            itemsIndexed(state.messages, key = { i, _ -> "m$i" }) { i, message ->
                val pendingBubble = state.sendFailed && i == state.messages.lastIndex && message.first == "user" && state.pending?.message == message.second
                Box(Modifier.arrive(enabled = i >= settled)) {
                    PersonalMessage(message.first, message.second, failed = pendingBubble, failedReason = maintained(state.sendFailedReason).takeIf { pendingBubble },
                        retryEnabled = !state.busy && !state.loading, onRefresh = onRefresh, onRetry = onRetry)
                }
            }
            if (state.sources.isNotEmpty() && !state.busy) {
                item(key = "sources-label") { Text(tr("personal.sources"), style = Fonts.small(), color = Tk.L.fgMuted, modifier = Modifier.arrive()) }
                items(state.sources) { source ->
                    // R2: each source is a hairline pill with a document icon (prototype .a-src), as on the iPhone.
                    Box(Modifier.heightIn(min = Tk.touchMin).arrive(), contentAlignment = Alignment.CenterStart) {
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
            if (state.busy && state.pending != null) item(key = "thinking-${state.pending?.requestId}") { ThinkingLine(state.pending?.requestId) }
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
        "report", "reported" -> {
            messages.add("user" to question); messages.add("assistant" to answer); conversationId = "shot-conversation"; reportConversationId = conversationId
            if (kind == "reported") { reportSubmitted = true; reportId = 1; reportProgress = AssistantReport(1, "OPEN") }
        }
        "copy" -> {
            messages.add("user" to question); messages.add("assistant" to answer); conversationId = "shot-conversation"
            copyTargets = ScreenshotMode.projects.map { PersonalCopyDestination(it) }
        }
    }
}

/** Debug screenshot runs (`--es awdCalendar events|empty|gate|detail`): a seeded Calendar, no account and no request. */
internal fun PersonalWorkspaceState.seedCalendarForScreenshot() {
    val kind = ScreenshotMode.calendarState ?: return
    val today = java.time.LocalDate.now()
    val names = ScreenshotMode.projects.map { it.name }
    val titles = ScreenshotMode.demoCalendarTitles
    fun ev(i: Int, day: Long, time: String?, project: Int) = PersonalCalendarEvent(id = "e$i", deviceId = "mac-1", projectKey = "p-${project + 1}",
        projectName = names[project], title = titles[i], dueDate = today.plusDays(day).toString(), dueTime = time, timeZone = java.time.ZoneId.systemDefault().id,
        status = "OPEN", files = if (i == 0) listOf(PersonalCalendarFile(kotlinx.serialization.json.JsonPrimitive(1), "evidence-list-v3.xlsx")) else emptyList())
    val events = when (kind) {
        "empty" -> listOf(ev(3, 9, "09:30", 2))
        else -> listOf(ev(0, 0, "14:30", 0), ev(1, 0, "17:00", 1), ev(2, 1, "10:00", 0), ev(3, 2, "09:30", 2))
    }
    calendar = PersonalCalendar(enabled = kind != "gate", subscriptionActive = true, events = if (kind == "gate") emptyList() else events)
    if (kind == "detail") selected = events.first()
}
