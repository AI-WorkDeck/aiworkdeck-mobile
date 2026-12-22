// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.aiworkdeck.mobile.services.AWAY_OFFLINE
import com.aiworkdeck.mobile.services.AssignmentsData
import com.aiworkdeck.mobile.services.AssistantSummary
import com.aiworkdeck.mobile.services.AssistantsApi
import com.aiworkdeck.mobile.services.AssistantsCache
import com.aiworkdeck.mobile.services.AssistantsData
import com.aiworkdeck.mobile.services.AssistantsFailure
import com.aiworkdeck.mobile.services.AssistantsReply
import com.aiworkdeck.mobile.services.ChatData
import com.aiworkdeck.mobile.services.ChatMessage
import com.aiworkdeck.mobile.services.ChatQuestion
import com.aiworkdeck.mobile.services.InboxData
import com.aiworkdeck.mobile.services.InboxEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.UUID

/**
 * One list read from the computer: the data, or why there is none. While the computer is offline the last good list
 * stays, [dimmed]; a failed refresh keeps what is on screen and says so ([failed]).
 */
class Pane<T : Any>(private val fetch: suspend () -> AssistantsReply<T>, private val cached: () -> T?, private val store: (T) -> Unit,
                    private val merge: (T) -> T = { it }) {
    var data by mutableStateOf<T?>(null)
        private set
    /** The computer is away: what to do about it. */
    var away by mutableStateOf<String?>(null)
        private set
    var dimmed by mutableStateOf(false)
        private set
    var failed by mutableStateOf<String?>(null)
        private set
    var loading by mutableStateOf(false)
        private set
    private val turn = Mutex()
    private var edits = 0

    /** Changes the list at once, ahead of the server; an answer that left the server before this is dropped. */
    fun edit(change: (T) -> T) { edits++; data = data?.let(change) }

    suspend fun refresh(): AssistantsReply<T> = turn.withLock {
        loading = true
        try {
            var seen: Int
            var reply: AssistantsReply<T>
            do { seen = edits; reply = fetch() } while (seen != edits)
            when (reply) {
                is AssistantsReply.Ok -> { store(reply.data); data = merge(reply.data); away = null; dimmed = false; failed = null }
                is AssistantsReply.Away -> {
                    away = reply.key; failed = null
                    data = if (reply.key == AWAY_OFFLINE) data ?: cached() else null
                    dimmed = data != null
                }
                is AssistantsReply.Failed, AssistantsReply.Disabled -> {
                    failed = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.loadFailed")
                    if (data == null) { data = cached(); dimmed = data != null }
                }
            }
            reply
        } finally { loading = false }
    }

    /** Something to show before the first answer: the last list, without its counts. */
    fun preload() { if (data == null) { data = cached(); dimmed = data != null } }
}

/** The Assistants tab: the list, the tab's badge, and the open assistant. Lives as long as the session does. */
class AssistantsHome(private val api: AssistantsApi, private val cache: AssistantsCache, val scope: CoroutineScope) {
    private val pane = Pane(api::list, { cache.load("list", AssistantsData.serializer()) }, { cache.save("list", AssistantsData.serializer(), it) })
    /** This server does not offer the area: the tab is the cloud assistant alone, as before. */
    var hidden by mutableStateOf(cache.hidden)
        private set
    var open by mutableStateOf<AssistantArea?>(null)
        private set

    init { if (!hidden) pane.preload() }

    val assistants: List<AssistantSummary> get() = pane.data?.assistants.orEmpty()
    val away: String? get() = pane.away
    val failed: String? get() = pane.failed
    val loading: Boolean get() = pane.loading
    val loaded: Boolean get() = pane.data != null || pane.away != null || pane.failed != null
    val dimmed: Boolean get() = pane.dimmed
    /** Counts are only shown while they are known to be current. */
    val badge: Int? get() = if (hidden || dimmed) null else shownCount(pane.data?.pendingTotal)
    fun pendingOf(a: AssistantSummary): Int? = if (dimmed) null else shownCount(a.pendingCount)

    suspend fun refresh() {
        val reply = pane.refresh()
        when (reply) {
            AssistantsReply.Disabled -> { hidden = true; open = null }
            is AssistantsReply.Ok, is AssistantsReply.Away -> hidden = false
            // A failure says nothing about the area: stay as the last answer left it.
            is AssistantsReply.Failed -> return
        }
        cache.hidden = hidden
    }

    fun show(a: AssistantSummary) { open = AssistantArea(a.id, pane.data?.deviceId, a.name, a.recentMatterName?.takeIf { it.isNotBlank() }, api, cache, this) }
    fun close() { open = null }

    // The list may show another computer by now: its counts are not [device]'s.
    internal fun adjust(device: String?, assistantId: Long, by: Int) = pane.edit { d ->
        if (d.deviceId != device) d else d.copy(pendingTotal = d.pendingTotal?.let { (it + by).coerceAtLeast(0) },
            assistants = d.assistants.map { if (it.id == assistantId) it.copy(pendingCount = it.pendingCount?.let { n -> (n + by).coerceAtLeast(0) }) else it })
    }
    internal fun setTotal(device: String?, total: Int) = pane.edit { if (it.deviceId != device) it else it.copy(pendingTotal = total) }
}

enum class AssistantTab(val key: String) { chat("assistants.tab.chat"), tasks("assistants.tab.tasks"), decisions("assistants.tab.decisions") }

/** Where an assistant's last lists are kept: ids are only unique on one computer. */
private fun slot(kind: String, device: String?, id: Long) = if (device == null) "$kind-$id" else "$kind-$id-$device"

/** One assistant's page. [device]: the computer it was listed from. [matterName]: named in the second opening line. */
class AssistantArea(val id: Long, val device: String?, val name: String, val matterName: String?, api: AssistantsApi, cache: AssistantsCache, home: AssistantsHome) {
    var tab by mutableStateOf(AssistantTab.chat)
    val chat = AssistantChat(id, device, api)
    val tasks = slot("tasks", device, id).let { slot ->
        Pane({ api.tasks(device, id) }, { cache.load(slot, AssignmentsData.serializer()) }, { cache.save(slot, AssignmentsData.serializer(), it) })
    }
    val decisions = AssistantDecisions(id, device, api, cache, home)
}

/**
 * What needs the user's decision. A decision shows at once and is put back if it did not go through. An entry left
 * aside stays in its place for this visit so it can be brought back.
 */
class AssistantDecisions(private val assistantId: Long, private val device: String?, private val api: AssistantsApi, cache: AssistantsCache, private val home: AssistantsHome) {
    private val handled = mutableMapOf<Long, Pair<Int, InboxEntry>>()
    private val slot: String = slot("inbox", device, assistantId)
    val pane = Pane({ api.inbox(device, assistantId) }, { cache.load(slot, InboxData.serializer()) }, { d ->
        // Only what a greyed-out row shows; the reports' text stays off the phone's storage.
        cache.save(slot, InboxData.serializer(), d.copy(entries = d.entries.map { it.copy(did = null, needs = null, remarks = null, outputFile = null, failure = null) }))
    }, ::merge)
    /** The entry on screen; kept even when the list no longer has it. */
    var opened by mutableStateOf<InboxEntry?>(null)
        private set
    var deciding by mutableStateOf<EntryAction?>(null)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    val entries: List<InboxEntry> get() = pane.data?.entries.orEmpty().filter { it.decision != "ACCEPTED" }
    val pending: Int? get() = if (pane.dimmed) null else shownCount(pane.data?.pendingCount)

    /** Not while a decision is on its way: the list would still have the entry undecided. */
    suspend fun refresh() { if (deciding == null) pane.refresh() }

    private fun merge(fresh: InboxData): InboxData {
        val list = fresh.entries.filter { it.assistantId == null || it.assistantId == assistantId }.toMutableList()
        for ((id, kept) in handled.toMap()) {
            if (list.any { it.id == id }) handled.remove(id) else list.add(kept.first.coerceAtMost(list.size), kept.second)
        }
        opened?.let { o -> list.firstOrNull { it.id == o.id }?.let { opened = it } }
        return fresh.copy(entries = list)
    }

    /** Shows [entry] now and reads it again from the computer. */
    suspend fun open(entry: InboxEntry) { opened = entry; error = null; reload(entry.id) }
    fun close() { opened = null; error = null }

    private suspend fun reload(id: Long): InboxEntry? {
        val fresh = (api.entry(device, id) as? AssistantsReply.Ok)?.data?.entry?.takeIf { it.id == id } ?: return null
        if (deciding == null || error != null) replace(fresh)
        return fresh
    }

    private fun replace(entry: InboxEntry) {
        if (opened?.id == entry.id) opened = entry
        pane.edit { d ->
            val at = d.entries.indexOfFirst { it.id == entry.id }
            if (at >= 0 && entry.decision != "PENDING") handled[entry.id] = at to entry else handled.remove(entry.id)
            d.copy(entries = d.entries.map { if (it.id == entry.id) entry else it })
        }
    }

    private fun count(by: Int) {
        pane.edit { it.copy(pendingCount = it.pendingCount?.let { n -> (n + by).coerceAtLeast(0) }) }
        home.adjust(device, assistantId, by)
    }

    suspend fun decide(entry: InboxEntry, action: EntryAction) {
        if (deciding != null || pane.away != null || action !in actionsOf(entry)) return
        val target = when (action) { EntryAction.accept -> "ACCEPTED"; EntryAction.ignore -> "IGNORED"; EntryAction.undo -> "PENDING" }
        val by = if (action == EntryAction.undo) 1 else -1
        deciding = action; error = null
        try {
            replace(entry.copy(decision = target)); count(by)
            val reply = api.decide(device, entry.id, target)
            val data = (reply as? AssistantsReply.Ok)?.data
            val saved = data?.entry?.takeIf { it.decision == target }
            if (saved != null) {
                replace(saved)
                data.pendingCount?.let { home.setTotal(device, it) }
            } else {
                replace(entry); count(-by)
                error = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.saveFailed")
                // The computer may have taken a request whose answer never arrived: ask it what stands.
                val truth = reload(entry.id)
                if (truth != null && truth.decision == target) { count(by); error = null }
            }
        } finally { deciding = null }
        pane.refresh(); home.refresh()
    }
}

/** What the user just sent, until the computer's own copy of it arrives. Retry keeps the same [requestId]. */
data class Outgoing(val requestId: String, val text: String, val conversationId: String?, val accepted: Boolean = false, val failed: String? = null)

/** One conversation with an assistant: short requests, then a poll every two seconds while it is answering. */
class AssistantChat(private val assistantId: Long, private val device: String?, private val api: AssistantsApi, private val newId: () -> String = { UUID.randomUUID().toString() }) {
    enum class Composer { enabled, busy, disabled }

    val messages = mutableStateListOf<ChatMessage>()
    var draft by mutableStateOf("")
    var outgoing by mutableStateOf<Outgoing?>(null)
        private set
    var running by mutableStateOf(false)
        private set
    var activity by mutableStateOf<String?>(null)
        private set
    var question by mutableStateOf<ChatQuestion?>(null)
        private set
    /** The option being sent, and whether the last one did not go through. */
    var answering by mutableStateOf<String?>(null)
        private set
    var answerFailed by mutableStateOf(false)
        private set
    var stopping by mutableStateOf(false)
        private set
    var stopFailed by mutableStateOf(false)
        private set
    var away by mutableStateOf<String?>(null)
        private set
    var failed by mutableStateOf<String?>(null)
        private set
    /** The first answer arrived: until then an empty page is not an empty conversation. */
    var loaded by mutableStateOf(false)
        private set
    /** Ask again shortly. The screen runs [poll] while this holds. */
    var polling by mutableStateOf(false)
        private set
    private var conversationId: String? = null
    /** "New chat" was chosen and nothing sent yet: without an id the server would bring back the last conversation. */
    private var fresh = false
    private var answeredId: String? = null
    /** Polls still owed after something was accepted, in case the turn has not started yet. */
    private var grace = 0
    private var misses = 0
    /** Bumped by every action, so an answer that was already on its way cannot undo it. */
    private var step = 0

    val composer: Composer get() = when {
        // Until the conversation is known a message could land in the wrong one.
        away != null || !loaded -> Composer.disabled
        running || polling || outgoing?.let { it.failed == null && !it.accepted } == true -> Composer.busy
        else -> Composer.enabled
    }
    val showOpeners: Boolean get() = loaded && messages.isEmpty() && outgoing == null && question == null && composer == Composer.enabled
    val canStartNew: Boolean get() = composer == Composer.enabled && (messages.isNotEmpty() || outgoing != null)
    /** The answering line is on: [activity], or the plain sentence when it is null. A question replaces it. */
    val working: Boolean get() = composer == Composer.busy && question == null

    suspend fun refresh() {
        if (fresh && away == null && failed == null) return
        val at = step
        // From the last question on, not from the last message: an answer grows until its turn ends.
        val after = messages.lastOrNull { it.role == "user" }?.id
        val reply = if (fresh) api.chat(device, assistantId, null, null) else api.chat(device, assistantId, conversationId, after)
        if (at != step) return
        when (reply) {
            is AssistantsReply.Ok -> { misses = 0; away = null; failed = null; loaded = true; if (!fresh) take(reply.data) }
            is AssistantsReply.Away -> miss { away = reply.key }
            is AssistantsReply.Failed, AssistantsReply.Disabled -> miss {
                failed = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.loadFailed")
            }
        }
    }

    /** One missed answer in the middle of a turn is no reason to stop following it. */
    private fun miss(giveUp: () -> Unit) {
        if (polling && ++misses < MAX_MISSES) return
        misses = 0; polling = false; running = false; activity = null; question = null
        giveUp()
    }

    private fun take(d: ChatData) {
        if (conversationId != null && d.conversationId != null && d.conversationId != conversationId) return
        d.conversationId?.let { conversationId = it }
        val known = messages.map { it.id }.toSet()
        var moved = false
        for (m in d.messages) {
            val i = messages.indexOfFirst { it.id == m.id }
            if (i < 0) { messages.add(m); moved = true } else if (messages[i] != m) { messages[i] = m; moved = true }
        }
        outgoing?.let { o -> if (d.messages.any { it.id !in known && it.role == "user" && (o.accepted || it.text.trim() == o.text) }) outgoing = null }
        val q = d.question?.takeIf { it.id != answeredId }
        // With a question open it is the user's turn.
        running = d.running && q == null; activity = d.activity?.takeIf { running && it.isNotBlank() }
        if (q?.id != question?.id) answerFailed = false
        question = q
        if (!running) { stopping = false; stopFailed = false }
        if (running || moved || q != null) grace = 0 else if (grace > 0) grace--
        polling = running || grace > 0
    }

    /** Follows the turn until it ends. */
    suspend fun poll() { while (polling) { delay(POLL_MS); if (polling) refresh() } }

    /** Sends [text]; sending an unsent message's text again is a retry, a different one replaces it. */
    suspend fun send(text: String = draft) {
        val message = text.trim()
        if (message.isEmpty() || composer != Composer.enabled) return
        val again = outgoing?.takeIf { it.text == message }
        if (draft.trim() == message) draft = ""
        deliver(again?.copy(failed = null) ?: Outgoing(newId(), message, conversationId))
    }

    suspend fun retry() { outgoing?.takeIf { it.failed != null && composer == Composer.enabled }?.let { deliver(it.copy(failed = null)) } }

    private suspend fun deliver(o: Outgoing) {
        step++; outgoing = o; failed = null
        val reply = api.send(device, assistantId, o.requestId, o.conversationId, o.text)
        // A poll may already have brought the computer's copy of this very message.
        if (outgoing?.requestId != o.requestId) return
        step++
        when {
            reply is AssistantsReply.Ok && reply.data.accepted -> {
                reply.data.conversationId?.let { conversationId = it }
                fresh = false; loaded = true; outgoing = o.copy(accepted = true); running = true; activity = null; follow()
            }
            reply is AssistantsReply.Away -> { outgoing = o.copy(failed = reply.key); away = reply.key }
            else -> {
                val reason = (reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other
                outgoing = o.copy(failed = failureKey(reason, NOT_SENT))
                // It is still on the last question: follow that one, then the message can be sent again.
                if (reason == AssistantsFailure.busy && !fresh) { running = true; follow(); grace = 0 }
            }
        }
    }

    private fun follow() { grace = GRACE; misses = 0; polling = true }

    suspend fun answer(optionId: String) {
        val q = question ?: return
        val id = conversationId ?: return
        if (answering != null) return
        answering = optionId; answerFailed = false
        try {
            val reply = api.answer(device, assistantId, id, q.id, optionId)
            step++
            if (reply is AssistantsReply.Ok && reply.data.accepted) { answeredId = q.id; question = null; running = true; activity = null; follow() }
            else answerFailed = true
        } finally { answering = null }
    }

    suspend fun stop() {
        val id = conversationId ?: return
        if (stopping || !running) return
        stopping = true; stopFailed = false
        val reply = api.stop(device, assistantId, id)
        // Stopped: the poll goes on until the computer says the turn is over.
        if (reply !is AssistantsReply.Ok || !reply.data.stopped) { stopping = false; stopFailed = running }
    }

    fun startNew() {
        if (!canStartNew) return
        step++; fresh = true; conversationId = null; messages.clear(); outgoing = null; question = null; answeredId = null
        activity = null; running = false; polling = false; answerFailed = false; stopFailed = false; failed = null
    }

    companion object {
        const val POLL_MS = 2_000L
        const val NOT_SENT = "personal.notSent"
        private const val GRACE = 5
        private const val MAX_MISSES = 5
    }
}
