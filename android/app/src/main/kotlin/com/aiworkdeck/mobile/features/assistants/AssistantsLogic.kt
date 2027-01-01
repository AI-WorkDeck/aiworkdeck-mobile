// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.features.assistants

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.settings.formatMoney
import com.aiworkdeck.mobile.model.IsoTime
import com.aiworkdeck.mobile.services.AssignmentItem
import com.aiworkdeck.mobile.services.AssignmentTrigger
import com.aiworkdeck.mobile.services.AssistantSummary
import com.aiworkdeck.mobile.services.AssistantsFailure
import com.aiworkdeck.mobile.services.ChatFailure
import com.aiworkdeck.mobile.services.ChatMessage
import com.aiworkdeck.mobile.services.ChatOption
import com.aiworkdeck.mobile.services.ChatQuestion
import com.aiworkdeck.mobile.services.EntryCost
import com.aiworkdeck.mobile.services.InboxEntry
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

// Pure rules of the Assistants area (spec docs/specs/2026-12-22-assistants-area.md, section 4), checked against
// contract/fixtures/assistants.json. No Compose and no Android here.

/** A dictionary key and its raw values; dates and times are formatted only when drawn ([text]). */
data class Line(val key: String, val params: Map<String, Any> = emptyMap())

// MARK: - List

private val TONES = setOf("pine", "slate", "sand", "plum", "ink")

/** `"<tone>:<character>"`; an unknown tone reads as pine, a missing character as the name's first one. */
fun avatarOf(a: AssistantSummary): Pair<String, String> {
    val tone = a.avatar?.substringBefore(':')?.takeIf { it in TONES } ?: "pine"
    val glyph = a.avatar?.substringAfter(':', "")?.trim().orEmpty().ifEmpty {
        val name = a.name.trim()
        if (name.isEmpty()) "" else String(Character.toChars(name.codePointAt(0))).uppercase()
    }
    return tone to glyph
}

/** A count worth showing: 0 shows nothing, and null means unknown. */
fun shownCount(count: Int?): Int? = count?.takeIf { it > 0 }

fun failureKey(reason: AssistantsFailure, fallback: String): String = when (reason) {
    AssistantsFailure.busy -> "assistants.chat.busy"
    AssistantsFailure.rateLimited -> "error.rateLimited"
    AssistantsFailure.unauthorized -> "error.unauthorized"
    AssistantsFailure.gone -> "assistants.gone"
    AssistantsFailure.relayBusy -> "assistants.relayBusy"
    AssistantsFailure.noBalance -> "assistants.chat.noBalance"
    AssistantsFailure.signedOut -> "assistants.chat.signedOut"
    AssistantsFailure.maintenance -> "maintenance.later"
    AssistantsFailure.maybeProcessed -> "error.maybeProcessed"
    AssistantsFailure.other -> fallback
}

// MARK: - Instructions

enum class TaskGroup(val key: String) { running("firm.inbox.inProgress"), waiting("assistants.tasks.waiting"), done("assistants.tasks.done") }

fun groupOf(a: AssignmentItem): TaskGroup = when {
    a.state == "COMPLETED" -> TaskGroup.done
    a.lastRun?.status == "QUEUED" || a.lastRun?.status == "RUNNING" -> TaskGroup.running
    else -> TaskGroup.waiting
}

fun triggerLine(t: AssignmentTrigger?): Line? = when (t?.type) {
    "NEW_FILE" -> Line("assistants.trigger.newFile")
    "SCHEDULE" -> t.timeOfDay?.let { time ->
        when (t.frequency) {
            "DAILY" -> Line("assistants.trigger.daily", mapOf("time" to time))
            "WEEKLY" -> t.dayOfWeek?.takeIf { it in 1..7 }?.let { Line("assistants.trigger.weekly.$it", mapOf("time" to time)) }
            else -> null
        }
    }
    "DATE_APPROACHING" -> t.targetDate?.let { date ->
        val params = buildMap<String, Any> { put("date", date); t.targetLabel?.takeIf { it.isNotBlank() }?.let { put("label", it) } }
        when (val days = t.leadDays ?: 0) {
            0 -> Line("assistants.trigger.onDay", params)
            1 -> Line("assistants.trigger.dayBefore", params)
            else -> Line("assistants.trigger.daysBefore", params + ("days" to days))
        }
    }
    else -> null
}

/** The rule is the computer's clock, as set there. Where the phone's clock will say something else at that moment, the sentence says whose it is. */
fun triggerText(a: AssignmentItem, locale: Locale = Locale.forLanguageTag(L10n.locale), zone: ZoneId = ZoneId.systemDefault()): String? =
    triggerLine(a.trigger)?.text(locale)?.let { if (isComputerTime(a, zone)) it + unbroken(tr("assistants.trigger.computerTime", mapOf("trigger" to ""))) else it }

/** The note goes to the next line whole: a line may end before it, not inside it. Chinese, Japanese, Korean and Thai
 *  could be broken between any letters or words, the others at the spaces. */
private fun unbroken(note: String): String = note.take(1) + note.drop(1).map { c ->
    when {
        c == ' ' -> "\u00a0"
        (c >= '\u2e80' || c in '\u0e00'..'\u0e7f') && Character.getType(c) != Character.NON_SPACING_MARK.toInt() -> "\u2060$c"
        else -> "$c"
    }
}.joinToString("")

/** Only a sentence that says a time. Nothing to compare with (paused, completed) means no. */
fun isComputerTime(a: AssignmentItem, zone: ZoneId = ZoneId.systemDefault()): Boolean {
    val time = triggerLine(a.trigger)?.params?.get("time") as? String ?: return false
    val next = a.nextFireAt?.let { IsoTime.parse(it, zone) } ?: return false
    return DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).format(next.atZone(zone)) != time.take(5)
}

/** A row's third line: what is wrong, or else the month's spending. A completed one has neither. */
fun thirdLine(a: AssignmentItem): Line? = problemKey(a)?.let { Line(it) } ?: if (groupOf(a) == TaskGroup.done) null else monthLine(a)

private fun monthLine(a: AssignmentItem): Line? {
    val cap = a.capCents?.let { formatMoney(it, a.capCurrency ?: "CNY") } ?: return null
    val spent = a.spentMonth ?: return Line("assistants.month.cap", mapOf("cap" to cap))
    val cents = spent.cents
    if (spent.unknown || cents == null) return Line("assistants.month.settling", mapOf("cap" to cap))
    return Line(if (spent.pending || spent.estimate) "assistants.month.about" else "assistants.month.spent",
        mapOf("spent" to formatMoney(cents, spent.currency ?: a.capCurrency ?: "CNY"), "cap" to cap))
}

/** What keeps it from working, shown in place of the month's spending. */
fun problemKey(a: AssignmentItem): String? = when {
    groupOf(a) != TaskGroup.waiting -> null
    a.state == "PAUSED" -> when (a.pausedReason) {
        "CAP" -> "assistants.state.pausedCap"
        "CAP_LOW" -> "assistants.state.pausedCapLow"
        "NO_BALANCE" -> "assistants.state.pausedBalance"
        "NOT_SIGNED_IN" -> "assistants.state.pausedSignIn"
        "COST_UNKNOWN" -> "assistants.state.pausedCost"
        "MODEL_GONE" -> "assistants.state.pausedModel"
        "NO_ACCESS" -> "assistants.state.pausedAccess"
        "ERROR" -> "assistants.state.pausedError"
        else -> "assistants.state.paused"
    }
    a.lastRun?.status == "FAILED" -> "assistants.state.lastFailed"
    else -> null
}

// MARK: - Needs you

enum class EntryAction { accept, ignore, undo }

/** A proposed revision has to be gone through on the computer. */
fun needsDesktop(e: InboxEntry): Boolean = e.revisionProposal != null

/** What can be done from the phone. A revision left aside is deleted, so it cannot be brought back. */
fun actionsOf(e: InboxEntry): List<EntryAction> {
    val simple = e.status != "FAILED" && !needsDesktop(e)
    return when (e.decision) {
        "PENDING" -> if (simple) listOf(EntryAction.accept, EntryAction.ignore) else listOf(EntryAction.ignore)
        "IGNORED" -> if (simple) listOf(EntryAction.undo) else emptyList()
        else -> emptyList()
    }
}

/** Accept is shown but off, with the reason beside it. */
fun opensOnDesktop(e: InboxEntry): Boolean = e.decision == "PENDING" && e.status != "FAILED" && needsDesktop(e)

fun statusKey(e: InboxEntry): String? = when {
    e.decision == "ACCEPTED" -> "assistants.entry.accepted"
    e.decision == "IGNORED" -> "assistants.entry.ignored"
    e.status == "FAILED" -> "assistants.entry.failed"
    else -> null
}

/** The reason often opens with the title's own words: then the reason is the heading and is not said again below it. */
private fun reasonOf(e: InboxEntry): String = if (e.status == "FAILED") e.failure?.message?.trim().orEmpty() else ""
fun headingOf(e: InboxEntry): String = reasonOf(e).takeIf { e.title.isNotEmpty() && it.startsWith(e.title) } ?: e.title
fun failureText(e: InboxEntry): String? = reasonOf(e).takeIf { it.isNotEmpty() && !headingOf(e).startsWith(it) }

/** Key null: the amount alone. Null: there is nothing to say about the cost. */
data class CostLine(val key: String?, val amount: String?)

fun costLine(c: EntryCost?): CostLine? {
    val amount = c?.cents?.let { formatMoney(it, c.currency ?: "CNY") }
    return when (c?.state) {
        "SETTLED" -> amount?.let { CostLine(null, it) }
        "ESTIMATE" -> amount?.let { CostLine("assistants.cost.about", it) }
        "PENDING" -> CostLine("assistants.cost.settling", null)
        "UNKNOWN" -> CostLine("assistants.cost.unknown", null)
        "NOT_BILLED" -> CostLine("assistants.cost.notBilled", null)
        else -> null
    }
}

fun CostLine.text(): String = ltr(amount.orEmpty()).let { if (key == null) it else tr(key, mapOf("amount" to it)) }

// MARK: - Conversation

/** A message as it is drawn. [end]: it is an answer that broke off, and why (a dictionary key). */
data class ShownMessage(val id: String, val role: String, val text: String, val truncated: Boolean, val end: String?)

/** One line of the conversation. A question keeps its place, and its [id], from the moment it is asked to long after. */
sealed interface ChatRow {
    val id: String
    data class Message(val message: ShownMessage) : ChatRow { override val id get() = message.id }
    /** [chosen] null: waiting for the user. */
    data class Question(val question: ChatQuestion, val chosen: ChatOption?) : ChatRow { override val id get() = "q-" + question.id }
}

/** The one line an answered question ends with. */
fun chosenText(o: ChatOption): String = when (o.id) {
    "approve" -> tr("assistants.chat.confirmed")
    "cancel" -> tr("assistants.chat.cancelled")
    else -> o.label
}

/** What a computer writes at the end of an answer that broke off, in each language it knows. */
private val STOP_MARKS = listOf("[已中断]", "[已中斷]", "[Interrupted]")
private val BROKEN_MARKS = listOf("[生成出错，已中断]", "[生成出錯，已中斷]", "[Generation error, interrupted]")

internal fun shownMessage(m: ChatMessage): ShownMessage {
    // Such a mark has the last line to itself. Anywhere else it is something the answer quotes.
    val text = m.text.trimEnd()
    fun without(marks: List<String>) = if (text.substringAfterLast('\n').trim() in marks) text.substringBeforeLast('\n', "").trim() else null
    val stopped = if (m.stopped == false) null else without(STOP_MARKS)
    val broken = without(BROKEN_MARKS)
    return when {
        m.role != "assistant" -> ShownMessage(m.id, m.role, m.text, m.truncated, null)
        broken != null -> ShownMessage(m.id, m.role, broken, m.truncated, "assistants.entry.failed")
        m.stopped == true || stopped != null -> ShownMessage(m.id, m.role, stopped ?: m.text, m.truncated, "assistants.chat.stopped")
        else -> ShownMessage(m.id, m.role, m.text, m.truncated, null)
    }
}

/** [text] without the [question] it ends with; null when it does not end with it. */
internal fun withoutQuestion(text: String, question: String): String? {
    fun even(s: String) = s.replace("\r\n", "\n").replace(Regex("\n{3,}"), "\n\n").trim()
    val asked = even(question)
    return even(text).takeIf { asked.isNotEmpty() && it.endsWith(asked) }?.removeSuffix(asked)?.trim()
}

/**
 * The messages as they are drawn. The computer also ends its last message with the reason of a failure: that is said
 * once, on the line for it ([failure]), and not as an answer.
 */
fun shownMessages(messages: List<ChatMessage>, failure: ChatFailure?): List<ShownMessage> {
    val shown = messages.map(::shownMessage)
    val last = shown.lastOrNull()?.takeIf { it.role == "assistant" }
    if (failure == null || last == null) return shown
    val reason = failure.message?.trim().orEmpty()
    val rest = if (reason.isEmpty()) last.text else last.text.trim().removeSuffix(reason).trim()
    return shown.dropLast(1) + if (rest.isEmpty()) emptyList() else listOf(last.copy(text = rest, end = null))
}

/** Why the last turn came to nothing: a sentence of ours, or the computer's own words. */
data class FailureLine(val key: String?, val text: String?)

fun failureLine(f: ChatFailure?): FailureLine? = when (f?.kind) {
    null -> f?.let { own(it) }
    "NO_BALANCE" -> FailureLine("assistants.chat.noBalance", null)
    "NOT_SIGNED_IN" -> FailureLine("assistants.chat.signedOut", null)
    else -> own(f)
}
private fun own(f: ChatFailure): FailureLine =
    f.message?.trim()?.takeIf { it.isNotEmpty() }?.let { FailureLine(null, it) } ?: FailureLine("assistants.entry.failed", null)

// MARK: - Text

/** An amount keeps its own order inside a right-to-left sentence (the symbol would move behind the number). */
private fun ltr(amount: String): String = if (L10n.isRtl) "\u2066$amount\u2069" else amount

/** When a report was finished: the date as the triggers write it, and the time to the minute. */
fun finishedText(raw: String?, locale: Locale = Locale.forLanguageTag(L10n.locale), zone: ZoneId = ZoneId.systemDefault()): String? = raw?.let {
    val at = IsoTime.parse(it, zone) ?: return it
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(locale).format(at.atZone(zone))
}

fun Line.text(locale: Locale = Locale.forLanguageTag(L10n.locale)): String {
    val vars = params.toMutableMap()
    (vars["time"] as? String)?.let { raw ->
        vars["time"] = runCatching { DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale).format(LocalTime.parse(raw)) }.getOrDefault(raw)
    }
    (vars["date"] as? String)?.let { raw ->
        val date = runCatching { DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(LocalDate.parse(raw)) }.getOrDefault(raw)
        vars["date"] = vars.remove("label")?.let { tr("assistants.trigger.labeled", mapOf("date" to date, "label" to it)) } ?: date
    }
    for (name in listOf("spent", "cap")) (vars[name] as? String)?.let { vars[name] = ltr(it) }
    return tr(key, vars)
}
