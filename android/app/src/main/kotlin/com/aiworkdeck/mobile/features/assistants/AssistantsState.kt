// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.aiworkdeck.mobile.services.AWAY_NO_DESKTOP
import com.aiworkdeck.mobile.services.AWAY_OFFLINE
import com.aiworkdeck.mobile.services.AssignmentsData
import com.aiworkdeck.mobile.services.AssistantSummary
import com.aiworkdeck.mobile.services.AssistantsApi
import com.aiworkdeck.mobile.services.AssistantsData
import com.aiworkdeck.mobile.services.AssistantsFailure
import com.aiworkdeck.mobile.services.AssistantsReply
import com.aiworkdeck.mobile.services.ChatData
import com.aiworkdeck.mobile.services.ChatFailure
import com.aiworkdeck.mobile.services.ChatMessage
import com.aiworkdeck.mobile.services.ChatOption
import com.aiworkdeck.mobile.services.ChatQuestion
import com.aiworkdeck.mobile.services.InboxData
import com.aiworkdeck.mobile.services.InboxEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.UUID

/** One request at a time: whoever asks while one is on its way waits for that one instead of sending another. */
internal class SingleFlight {
    private val turn = Mutex()
    private var finished = 0
    /** Null: someone else's request has just answered. */
    suspend fun <R> run(work: suspend () -> R): R? {
        val before = finished
        return turn.withLock { if (finished != before) null else work().also { finished++ } }
    }
}

/** Neither belongs to the list it was asked for: the session is over, or the assistant is. */
private fun AssistantsReply<*>.isElsewhere(onGone: () -> Unit): Boolean = when ((this as? AssistantsReply.Failed)?.reason) {
    AssistantsFailure.unauthorized -> true
    AssistantsFailure.gone -> { onGone(); true }
    else -> false
}

/**
 * One list read from the computer: the data, or why there is none. While the computer is offline what this process
 * already has stays, [dimmed]; a failed refresh keeps what is on screen and says so ([failed]). Memory only.
 */
class Pane<T : Any>(private val merge: (T) -> T = { it }, private val onGone: () -> Unit = {}, private val fetch: suspend () -> AssistantsReply<T>) {
    var data by mutableStateOf<T?>(null)
        private set
    /** The computer is away: what to do about it. */
    var away by mutableStateOf<String?>(null)
        private set
    var failed by mutableStateOf<String?>(null)
        private set
    var loading by mutableStateOf(false)
        private set
    val dimmed: Boolean get() = data != null && away != null
    private val flight = SingleFlight()
    private var edits = 0

    /** Changes the list at once, ahead of the server; an answer that left the server before this is dropped. */
    fun edit(change: (T) -> T) { edits++; data = data?.let(change) }

    /** Null when another refresh, already on its way, has just answered. */
    suspend fun refresh(): AssistantsReply<T>? = flight.run {
        loading = true
        try {
            var seen: Int
            var reply: AssistantsReply<T>
            do { seen = edits; reply = fetch() } while (seen != edits)
            if (!reply.isElsewhere(onGone)) when (reply) {
                is AssistantsReply.Ok -> { data = merge(reply.data); away = null; failed = null }
                is AssistantsReply.Away -> leave(reply.key)
                is AssistantsReply.Failed, AssistantsReply.Disabled ->
                    failed = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.loadFailed")
            }
            reply
        } finally { loading = false }
    }

    /** With no computer, or one that is too old, the sentence stands alone. */
    fun leave(key: String) { away = key; failed = null; if (key != AWAY_OFFLINE) data = null }
}

/**
 * The Assistants tab: the list, the tab's badge, and the open assistant. Lives as long as the session does, and keeps
 * each assistant's page, so a draft or a message on its way survives going back or to another tab.
 */
class AssistantsHome(private val api: AssistantsApi, val scope: CoroutineScope) {
    private val pane = Pane(::current, fetch = ::list)
    /** Decisions the computer has not answered yet; until then its counts are not the ones to show. */
    private var undecided = 0
    /** The computer that answered last. Asked for by name: left to choose, the cloud may pick one that is too old. */
    private var device: String? = null
    private val pages = mutableMapOf<Pair<String?, Long>, AssistantArea>()
    /** This server does not offer the area: the tab is the cloud assistant alone, as before. */
    var hidden by mutableStateOf(false)
        private set
    var open by mutableStateOf<AssistantArea?>(null)
        private set
    /** The assistant that was open is no longer on the computer. Said once, until something else is opened. */
    var gone by mutableStateOf(false)
        private set

    val assistants: List<AssistantSummary> get() = pane.data?.assistants.orEmpty()
    val away: String? get() = pane.away
    val failed: String? get() = pane.failed
    val loading: Boolean get() = pane.loading
    val loaded: Boolean get() = pane.data != null || pane.away != null || pane.failed != null
    val dimmed: Boolean get() = pane.dimmed
    /** Counts are only shown while they are known to be current. */
    val badge: Int? get() = if (hidden || dimmed) null else shownCount(pane.data?.pendingTotal)
    fun pendingOf(a: AssistantSummary): Int? = if (dimmed) null else shownCount(a.pendingCount)

    private fun current(fresh: AssistantsData): AssistantsData = pane.data.takeIf { undecided > 0 } ?: fresh

    private suspend fun list(): AssistantsReply<AssistantsData> {
        val asked = device
        val first = api.list(asked)
        // Away: whichever other computer the cloud finds, if that one answers.
        val reply = if (asked == null || first !is AssistantsReply.Away) first
            else api.list(null).let { if (it is AssistantsReply.Ok || it is AssistantsReply.Away && first.key == AWAY_NO_DESKTOP) it else first }
        (reply as? AssistantsReply.Ok)?.data?.deviceId?.let { device = it }
        return reply
    }

    suspend fun refresh() {
        when (pane.refresh()) {
            AssistantsReply.Disabled -> { hidden = true; open = null; pages.clear() }
            is AssistantsReply.Ok, is AssistantsReply.Away -> hidden = false
            // A failure says nothing about the area: stay as the last answer left it.
            is AssistantsReply.Failed, null -> {}
        }
    }

    /** Ids are only unique on one computer. */
    fun show(a: AssistantSummary) {
        val device = pane.data?.deviceId
        gone = false
        open = pages.getOrPut(device to a.id) { AssistantArea(a, device, api, this) }
    }
    fun close() { open?.decisions?.close(); open = null; gone = false }

    internal fun listed(device: String?, id: Long): AssistantSummary? = pane.data?.takeIf { it.deviceId == device }?.assistants?.firstOrNull { it.id == id }

    internal fun forget(area: AssistantArea) {
        if (pages.remove(area.device to area.id) == null) return
        pane.edit { d -> if (d.deviceId != area.device) d else d.copy(assistants = d.assistants.filter { it.id != area.id }) }
        if (open === area) { open = null; gone = true }
        scope.launch { refresh() }
    }

    // The list may show another computer by now: its counts are not [device]'s.
    internal fun adjust(device: String?, assistantId: Long, by: Int) = pane.edit { d ->
        if (d.deviceId != device) d else d.copy(pendingTotal = d.pendingTotal?.let { (it + by).coerceAtLeast(0) },
            assistants = d.assistants.map { if (it.id == assistantId) it.copy(pendingCount = it.pendingCount?.let { n -> (n + by).coerceAtLeast(0) }) else it })
    }
    /** The counts change with the tap; [decisionEnded] takes back what did not go through, or has the computer's own [total]. */
    internal fun decisionBegan(device: String?, assistantId: Long, by: Int) { undecided++; adjust(device, assistantId, by) }
    internal fun decisionEnded(device: String?, assistantId: Long, by: Int = 0, total: Int? = null) {
        undecided--
        adjust(device, assistantId, by)
        if (total != null && undecided == 0) pane.edit { if (it.deviceId != device) it else it.copy(pendingTotal = total) }
    }
}

enum class AssistantTab(val key: String) { chat("assistants.tab.chat"), tasks("assistants.tab.tasks"), decisions("assistants.tab.decisions") }

/** One assistant's page, kept while the session lasts. [device]: the computer it was listed from. */
class AssistantArea(private val opened: AssistantSummary, val device: String?, api: AssistantsApi, private val home: AssistantsHome) {
    val id: Long = opened.id
    /** As listed now, or as it was when the page was opened. */
    private val assistant: AssistantSummary get() = home.listed(device, id) ?: opened
    val name: String get() = assistant.name
    /** Named in the second opening line. */
    val matterName: String? get() = assistant.recentMatterName?.takeIf { it.isNotBlank() }
    var tab by mutableStateOf(AssistantTab.chat)
    val chat = AssistantChat(id, device, api, onGone = ::gone)
    val tasks = Pane(onGone = ::gone) { api.tasks(device, id) }
    val decisions = AssistantDecisions(id, device, api, home, ::gone)
    private fun gone() = home.forget(this)
}

/**
 * What needs the user's decision. A decision shows at once and is put back if it did not go through. An entry left
 * aside stays in its place for this visit so it can be brought back.
 */
class AssistantDecisions(private val assistantId: Long, private val device: String?, private val api: AssistantsApi, private val home: AssistantsHome,
                         private val onGone: () -> Unit = {}) {
    private val handled = mutableMapOf<Long, Pair<Int, InboxEntry>>()
    val pane = Pane(::merge, onGone) { api.inbox(device, assistantId) }
    /** The entry on screen; kept even when the list no longer has it. */
    var opened by mutableStateOf<InboxEntry?>(null)
        private set
    /** The entries whose decision is on its way. The others can be decided meanwhile. */
    var deciding by mutableStateOf<Set<Long>>(emptySet())
        private set
    /** Decisions that did not go through: what to say, by entry (a dictionary key). */
    var errors by mutableStateOf<Map<Long, String>>(emptyMap())
        private set

    val entries: List<InboxEntry> get() = pane.data?.entries.orEmpty().filter { it.decision != "ACCEPTED" }
    val pending: Int? get() = if (pane.dimmed) null else shownCount(pane.data?.pendingCount)

    /** Not while a decision is on its way: the list would still have the entry undecided. */
    suspend fun refresh() { if (deciding.isEmpty()) pane.refresh() }

    private fun merge(fresh: InboxData): InboxData {
        if (deciding.isNotEmpty()) pane.data?.let { return it }
        val list = fresh.entries.filter { it.assistantId == null || it.assistantId == assistantId }.toMutableList()
        for ((id, kept) in handled.toMap()) {
            if (list.any { it.id == id }) handled.remove(id) else list.add(kept.first.coerceAtMost(list.size), kept.second)
        }
        opened?.let { o -> list.firstOrNull { it.id == o.id }?.let { opened = it } }
        return fresh.copy(entries = list)
    }

    /** Shows [entry] now and reads it again from the computer. */
    suspend fun open(entry: InboxEntry) { opened = entry; errors -= entry.id; reload(entry.id) }
    fun close() { opened = null }

    /** [settling]: a decision was put back, so what the computer says replaces it. */
    private suspend fun reload(id: Long, settling: Boolean = false): InboxEntry? {
        val reply = api.entry(device, id)
        if (reply.isElsewhere(onGone)) return null
        val fresh = (reply as? AssistantsReply.Ok)?.data?.entry?.takeIf { it.id == id } ?: return null
        if (id !in deciding || settling) replace(fresh)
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

    private fun count(by: Int) = pane.edit { it.copy(pendingCount = it.pendingCount?.let { n -> (n + by).coerceAtLeast(0) }) }

    suspend fun decide(entry: InboxEntry, action: EntryAction) {
        if (entry.id in deciding || pane.away != null || action !in actionsOf(entry)) return
        val target = when (action) { EntryAction.accept -> "ACCEPTED"; EntryAction.ignore -> "IGNORED"; EntryAction.undo -> "PENDING" }
        val by = if (action == EntryAction.undo) 1 else -1
        deciding += entry.id; errors -= entry.id
        var ended = false
        fun end(by: Int = 0, total: Int? = null) { if (!ended) { ended = true; home.decisionEnded(device, assistantId, by, total) } }
        try {
            replace(entry.copy(decision = target)); count(by); home.decisionBegan(device, assistantId, by)
            val reply = api.decide(device, entry.id, target)
            val data = (reply as? AssistantsReply.Ok)?.data
            val saved = data?.entry?.takeIf { it.decision == target }
            if (saved != null) {
                replace(saved)
                end(total = data.pendingCount)
            } else {
                replace(entry); count(-by); end(-by)
                if (reply.isElsewhere(onGone)) return
                // With the computer away that is what there is to say; anything else did not go through.
                if (reply is AssistantsReply.Away) pane.leave(reply.key)
                else errors += entry.id to failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.saveFailed")
                // The computer may have taken a request whose answer never arrived: ask it what stands.
                val truth = reload(entry.id, settling = true)
                if (truth != null && truth.decision == target) { count(by); home.adjust(device, assistantId, by); errors -= entry.id }
            }
        } finally { deciding -= entry.id; end() }
        refresh(); home.refresh()
    }
}

/** What the user just sent, until the computer's own copy of it arrives. Retry keeps the same [requestId]. */
data class Outgoing(val requestId: String, val text: String, val conversationId: String?, val accepted: Boolean = false, val failed: String? = null)

/** A question the user answered here. [messageId]: the message that asked it, once it is in the conversation. */
private data class Answered(val question: ChatQuestion, val chosen: ChatOption, val messageId: String? = null)

/**
 * One conversation with an assistant: short requests, then a poll every two seconds while it is answering, and every
 * fifteen while it is only being looked at.
 */
class AssistantChat(private val assistantId: Long, private val device: String?, private val api: AssistantsApi, private val onGone: () -> Unit = {},
                    private val newId: () -> String = { UUID.randomUUID().toString() }) {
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
    /** The option being sent, and what to say when the last one did not go through (a dictionary key). */
    var answering by mutableStateOf<String?>(null)
        private set
    var answerFailed by mutableStateOf<String?>(null)
        private set
    var stopping by mutableStateOf(false)
        private set
    var stopFailed by mutableStateOf<String?>(null)
        private set
    var away by mutableStateOf<String?>(null)
        private set
    var failed by mutableStateOf<String?>(null)
        private set
    private var failure by mutableStateOf<ChatFailure?>(null)
    /** The computer has more of this conversation than it sent. */
    var earlier by mutableStateOf(false)
        private set
    /** The first answer arrived: until then an empty page is not an empty conversation. */
    var loaded by mutableStateOf(false)
        private set
    /** Ask again shortly. The screen runs [poll] while this holds. */
    var polling by mutableStateOf(false)
        private set
    private val flight = SingleFlight()
    private var conversationId: String? = null
    /** "New chat" was chosen and nothing sent yet: without an id the server would bring back the last conversation. */
    private var fresh = false
    private var answeredId: String? = null
    private var answered by mutableStateOf<List<Answered>>(emptyList())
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
    val showOpeners: Boolean get() = loaded && messages.isEmpty() && outgoing == null && question == null && lastFailure == null && composer == Composer.enabled
    val canStartNew: Boolean get() = composer == Composer.enabled && (messages.isNotEmpty() || outgoing != null)
    /** The answering line is on: [activity], or the plain sentence when it is null. A question replaces it. */
    val working: Boolean get() = composer == Composer.busy && question == null
    /** Why the last turn came to nothing. Said until the next message is sent. */
    val lastFailure: ChatFailure? get() = failure.takeIf { composer != Composer.busy && outgoing == null && question == null }

    /** The messages as they are drawn. */
    val shown: List<ShownMessage> get() = shownMessages(messages, lastFailure)

    /** The messages with the questions in their places: an answered one stays where it was asked. */
    val rows: List<ChatRow> get() = buildList {
        for (m in shown) {
            val asked = answered.firstOrNull { it.messageId == m.id }
            val rest = asked?.let { withoutQuestion(m.text, it.question.text) }
            if (rest == null || rest.isNotEmpty()) add(ChatRow.Message(if (rest == null) m else m.copy(text = rest)))
            if (asked != null) add(ChatRow.Question(asked.question, asked.chosen))
        }
        answered.filter { it.messageId == null }.forEach { add(ChatRow.Question(it.question, it.chosen)) }
        question?.let { add(ChatRow.Question(it, null)) }
    }

    suspend fun refresh() { flight.run { ask() } }

    private suspend fun ask() {
        if (fresh && away == null && failed == null) return
        val at = step
        // During a turn from the user's last message on: an answer grows until its turn ends, and a question is written
        // into the message that asked it once it is answered.
        val turn = polling || running || outgoing != null || question != null || answered.any { it.messageId == null }
        val after = (if (turn) messages.lastOrNull { it.role == "user" } else messages.lastOrNull())?.id
        val reply = if (fresh) api.chat(device, assistantId, null, null) else api.chat(device, assistantId, conversationId, after)
        if (at != step || reply.isElsewhere(onGone)) return
        when (reply) {
            is AssistantsReply.Ok -> { misses = 0; away = null; failed = null; loaded = true; if (!fresh) take(reply.data, whole = after == null) }
            is AssistantsReply.Away -> miss { away = reply.key }
            is AssistantsReply.Failed, AssistantsReply.Disabled -> if ((reply as? AssistantsReply.Failed)?.reason == AssistantsFailure.maintenance)
                failed = failureKey(AssistantsFailure.maintenance, "assistants.loadFailed")   // no missed answer: a turn is followed again afterwards
            else miss {
                failed = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, "assistants.loadFailed")
            }
        }
    }

    /** One missed answer in the middle of a turn is no reason to stop following it. */
    private fun miss(giveUp: () -> Unit) {
        if (polling && ++misses < MAX_MISSES) return
        misses = 0; polling = false; running = false; activity = null
        giveUp()
    }

    private fun take(d: ChatData, whole: Boolean) {
        if (conversationId != null && d.conversationId != null && d.conversationId != conversationId) return
        d.conversationId?.let { conversationId = it }
        if (d.truncated) earlier = true else if (whole) earlier = false
        val known = messages.map { it.id }.toSet()
        var moved = false
        for (m in d.messages) {
            val i = messages.indexOfFirst { it.id == m.id }
            if (i < 0) { messages.add(m); moved = true } else if (messages[i] != m) { messages[i] = m; moved = true }
        }
        outgoing?.let { o -> if (d.messages.any { it.id !in known && it.role == "user" && (o.accepted || it.text.trim() == o.text) }) outgoing = null }
        if (moved) answered = answered.mapNotNull { a ->
            if (a.messageId != null) a
            else d.messages.lastOrNull { it.role == "assistant" && withoutQuestion(it.text, a.question.text) != null }?.let { a.copy(messageId = it.id) }
                // The conversation went on without it: what the computer has is what is shown.
                ?: a.takeIf { d.messages.all { it.id in known } }
        }
        val q = d.question?.takeIf { it.id != answeredId }
        // With a question open it is the user's turn.
        running = d.running && q == null; activity = d.activity?.takeIf { running && it.isNotBlank() }
        if (q?.id != question?.id) answerFailed = null
        question = q; failure = d.failure
        if (!running) { stopping = false; stopFailed = null }
        if (running || moved || q != null) grace = 0 else if (grace > 0) grace--
        polling = running || grace > 0
        // Taken, and still not in the conversation: it can be sent again, under the same id.
        if (!polling) outgoing = outgoing?.let { if (it.accepted && it.failed == null) it.copy(failed = NOT_SENT) else it }
    }

    /** Follows the turn until it ends. */
    suspend fun poll() { while (polling) { delay(POLL_MS); if (polling) refresh() } }

    /** While the conversation is on screen: follows a turn, and between turns looks for what was said elsewhere. */
    suspend fun watch() { while (true) { if (polling) poll() else { delay(IDLE_MS); if (!polling) refresh() } } }

    /** Sends [text]; sending an unsent message's text again is a retry, a different one replaces it. */
    suspend fun send(text: String = draft) {
        val message = text.trim()
        if (message.isEmpty() || composer != Composer.enabled) return
        val again = outgoing?.takeIf { it.text == message }
        if (draft.trim() == message) draft = ""
        deliver(again?.copy(failed = null) ?: Outgoing(newId(), message, conversationId))
    }

    suspend fun retry() { outgoing?.takeIf { it.failed != null && composer == Composer.enabled }?.let { deliver(it.copy(failed = null)) } }

    private suspend fun deliver(o: Outgoing, again: Boolean = false) {
        step++; outgoing = o; failed = null; failure = null
        val reply = api.send(device, assistantId, o.requestId, o.conversationId, o.text)
        // The computer knows this id from another text: the same message once more, under a new one.
        if (!again && (reply as? AssistantsReply.Ok)?.data?.kind == "REQUEST_REUSED") return deliver(o.copy(requestId = newId()), again = true)
        // A poll may already have brought the computer's copy of this very message.
        if (outgoing?.requestId != o.requestId) return
        step++
        if (reply.isElsewhere(onGone)) return
        when {
            reply is AssistantsReply.Ok && reply.data.accepted -> {
                reply.data.conversationId?.let { conversationId = it }
                fresh = false; loaded = true; outgoing = o.copy(accepted = true); running = true; activity = null; follow(SENT_GRACE)
            }
            reply is AssistantsReply.Away -> { outgoing = o.copy(failed = reply.key); away = reply.key }
            else -> {
                val reason = (reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other
                outgoing = o.copy(failed = failureKey(reason, NOT_SENT))
                // It is still on the last question: follow that one, then the message can be sent again.
                if (reason == AssistantsFailure.busy && !fresh) { running = true; follow(); grace = 0 }
                // The computer said no: something changed there, so look at once.
                if (reply is AssistantsReply.Ok) refresh()
            }
        }
    }

    private fun follow(polls: Int = GRACE) { grace = polls; misses = 0; polling = true }

    suspend fun answer(optionId: String) {
        val q = question ?: return
        val id = conversationId ?: return
        if (answering != null) return
        answering = optionId; answerFailed = null
        try {
            val reply = api.answer(device, assistantId, id, q.id, optionId)
            step++
            if (reply.isElsewhere(onGone)) return
            if (reply is AssistantsReply.Ok && reply.data.accepted) { answeredId = q.id; question = null
                q.options.firstOrNull { it.id == optionId }?.let { answered = answered + Answered(q, it) }; failure = null; running = true; activity = null; follow() }
            else { answerFailed = notSent(reply); if (reply is AssistantsReply.Ok) refresh() }
        } finally { answering = null }
    }

    suspend fun stop() {
        val id = conversationId ?: return
        if (stopping || !running) return
        stopping = true; stopFailed = null
        val reply = api.stop(device, assistantId, id)
        // Stopped: the poll goes on until the computer says the turn is over.
        if (reply.isElsewhere(onGone) || reply is AssistantsReply.Ok && reply.data.stopped) return
        stopping = false
        // Nothing to stop: the answer may just have finished.
        if (reply is AssistantsReply.Ok) refresh()
        stopFailed = if (running) notSent(reply) else null
    }

    private fun notSent(reply: AssistantsReply<*>) = failureKey((reply as? AssistantsReply.Failed)?.reason ?: AssistantsFailure.other, NOT_SENT)

    fun startNew() {
        if (!canStartNew) return
        step++; fresh = true; conversationId = null; messages.clear(); outgoing = null; question = null; answeredId = null; answered = emptyList()
        activity = null; running = false; polling = false; answerFailed = null; stopFailed = null; failed = null; failure = null; earlier = false
    }

    companion object {
        const val POLL_MS = 2_000L
        const val IDLE_MS = 15_000L
        const val NOT_SENT = "personal.notSent"
        private const val GRACE = 5
        /** A minute: a message that was taken shows up in the conversation as soon as its turn starts. */
        private const val SENT_GRACE = 30
        private const val MAX_MISSES = 5
    }
}
