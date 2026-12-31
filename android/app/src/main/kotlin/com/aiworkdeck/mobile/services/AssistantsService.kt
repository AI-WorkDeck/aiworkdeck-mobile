// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

// The assistants live on the user's computer; the phone reaches them through the relay (spec docs/specs/2026-12-22-assistants-area.md).

@Serializable data class AssistantSummary(val id: Long, val name: String = "", val avatar: String? = null, val pendingCount: Int? = null,
    /** The matter it covers that changed last; names it in the second opening line. */
    val recentMatterName: String? = null)
@Serializable data class AssistantsData(
    /** The computer these were listed from. Ids mean something only there, so everything asked about them later names it. */
    val deviceId: String? = null, val assistants: List<AssistantSummary> = emptyList(), val pendingTotal: Int? = null)

@Serializable data class AssignmentTrigger(val type: String? = null, val frequency: String? = null, val dayOfWeek: Int? = null, val timeOfDay: String? = null,
    val targetDate: String? = null, val leadDays: Int? = null, val targetLabel: String? = null)
@Serializable data class AssignmentRun(val status: String? = null)
@Serializable data class AssignmentSpend(val cents: Long? = null, val currency: String? = null, val pending: Boolean = false,
    val estimate: Boolean = false, val unknown: Boolean = false)
@Serializable data class AssignmentItem(val id: Long, val title: String = "", val projectName: String? = null, val trigger: AssignmentTrigger? = null,
    val state: String = "ACTIVE", val pausedReason: String? = null, val lastRun: AssignmentRun? = null, val nextFireAt: String? = null, val spentMonth: AssignmentSpend? = null,
    val capCents: Long? = null, val capCurrency: String? = null)
@Serializable data class AssignmentsData(val assignments: List<AssignmentItem> = emptyList())

@Serializable data class EntryFile(val name: String = "")
@Serializable data class EntryCost(val state: String? = null, val cents: Long? = null, val currency: String? = null)
@Serializable data class EntryFailure(val message: String? = null)
@Serializable data class InboxEntry(val id: Long, val assistantId: Long? = null, val projectName: String? = null, val title: String = "",
    val status: String = "SUCCEEDED", val decision: String = "PENDING", val did: String? = null, val needs: String? = null, val remarks: String? = null,
    val outputFile: EntryFile? = null, val cost: EntryCost? = null, val failure: EntryFailure? = null,
    val revisionProposal: JsonObject? = null, val finishedAt: String? = null)
@Serializable data class InboxData(val pendingCount: Int? = null, val entries: List<InboxEntry> = emptyList())
@Serializable data class EntryData(val entry: InboxEntry? = null, val pendingCount: Int? = null)

@Serializable data class ChatMessage(val id: String, val role: String, val text: String = "", val truncated: Boolean = false,
    /** The user stopped this answer. Null: a computer that does not say, and marks it in the text instead. */
    val stopped: Boolean? = null)
@Serializable data class ChatOption(val id: String, val label: String = "")
@Serializable data class ChatQuestion(val id: String, val text: String = "", val options: List<ChatOption> = emptyList())
@Serializable data class ChatData(val conversationId: String? = null, val messages: List<ChatMessage> = emptyList(), val running: Boolean = false,
    val activity: String? = null, val question: ChatQuestion? = null, val failure: ChatFailure? = null,
    /** The cloud left out earlier messages. */
    val truncated: Boolean = false)
/** Why the last turn came to nothing. */
@Serializable data class ChatFailure(val kind: String? = null, val message: String? = null)
@Serializable data class ChatSent(val conversationId: String? = null, val accepted: Boolean = false,
    /** Why it was not accepted, where the phone can do something about it. */
    val kind: String? = null)
@Serializable data class ChatDone(val accepted: Boolean = false, val stopped: Boolean = false)

/** What came back, already sorted into the cases the screens tell apart. */
sealed interface AssistantsReply<out T> {
    data class Ok<T>(val data: T) : AssistantsReply<T>
    /** The computer did not answer: [key] says what to do about it. */
    data class Away(val key: String) : AssistantsReply<Nothing>
    /** This server does not offer the area (switched off, or it has no such route). */
    data object Disabled : AssistantsReply<Nothing>
    data class Failed(val reason: AssistantsFailure = AssistantsFailure.other) : AssistantsReply<Nothing>
}

enum class AssistantsFailure { busy, rateLimited, unauthorized,
    /** The assistant was deleted on the computer. */
    gone,
    /** Too many requests are waiting for the computer; this one never reached it. */
    relayBusy,
    /** The computer's account cannot pay for an answer, or is signed out. */
    noBalance, signedOut, maintenance, maybeProcessed, other }

const val AWAY_OFFLINE = "assistants.offline"
const val AWAY_NO_DESKTOP = "assistants.noDesktop"
const val AWAY_OUTDATED = "assistants.updateDesktop"

/** The relay routes; an interface so the screens' state is tested without a network. [device]: see [AssistantsData.deviceId]. */
interface AssistantsApi {
    /** Without a [device] the cloud picks one. */
    suspend fun list(device: String?): AssistantsReply<AssistantsData>
    suspend fun tasks(device: String?, assistantId: Long): AssistantsReply<AssignmentsData>
    suspend fun inbox(device: String?, assistantId: Long): AssistantsReply<InboxData>
    suspend fun entry(device: String?, id: Long): AssistantsReply<EntryData>
    suspend fun decide(device: String?, id: Long, decision: String): AssistantsReply<EntryData>
    suspend fun chat(device: String?, assistantId: Long, conversationId: String?, after: String?): AssistantsReply<ChatData>
    /** Without a [conversationId] the computer starts a new conversation. */
    suspend fun send(device: String?, assistantId: Long, requestId: String, conversationId: String?, text: String): AssistantsReply<ChatSent>
    suspend fun answer(device: String?, assistantId: Long, conversationId: String, questionId: String, optionId: String): AssistantsReply<ChatDone>
    suspend fun stop(device: String?, assistantId: Long, conversationId: String): AssistantsReply<ChatDone>
}

/**
 * [call] is [Backend.assistantsCall]: path under /api/mobile/, a body for POST, and back the HTTP status and text.
 * [onSignedOut]: the session is no longer valid, whichever request found out.
 */
class AssistantsService(private val call: suspend (path: String, body: JsonObject?) -> Pair<Int, String>, private val onSignedOut: () -> Unit = {}) : AssistantsApi {
    override suspend fun list(device: String?) = request("assistants" + query("deviceId" to device), AssistantsData.serializer())
    override suspend fun tasks(device: String?, assistantId: Long) =
        request("assistants/$assistantId/assignments" + query("deviceId" to device), AssignmentsData.serializer())
    override suspend fun inbox(device: String?, assistantId: Long) =
        request("assignments/inbox" + query("status" to "pending", "limit" to "100", "assistantId" to "$assistantId", "deviceId" to device), InboxData.serializer())
    override suspend fun entry(device: String?, id: Long) = request("assignments/inbox/$id" + query("deviceId" to device), EntryData.serializer())
    override suspend fun decide(device: String?, id: Long, decision: String) =
        request("assignments/inbox/$id/decision", EntryData.serializer(), body("decision" to decision, "deviceId" to device))
    override suspend fun chat(device: String?, assistantId: Long, conversationId: String?, after: String?) =
        request("assistants/$assistantId/chat" + query("conversationId" to conversationId, "after" to after, "deviceId" to device), ChatData.serializer())
    override suspend fun send(device: String?, assistantId: Long, requestId: String, conversationId: String?, text: String) =
        request("assistants/$assistantId/chat", ChatSent.serializer(),
            body("requestId" to requestId, "conversationId" to conversationId, "text" to text, "deviceId" to device))
    override suspend fun answer(device: String?, assistantId: Long, conversationId: String, questionId: String, optionId: String) =
        request("assistants/$assistantId/chat/answer", ChatDone.serializer(),
            body("conversationId" to conversationId, "questionId" to questionId, "optionId" to optionId, "deviceId" to device))
    override suspend fun stop(device: String?, assistantId: Long, conversationId: String) =
        request("assistants/$assistantId/chat/stop", ChatDone.serializer(), body("conversationId" to conversationId, "deviceId" to device))

    /** What is null is left out, here and in [query]. */
    private fun body(vararg fields: Pair<String, String?>) = buildJsonObject { for ((name, value) in fields) if (value != null) put(name, value) }
    private fun query(vararg fields: Pair<String, String?>) =
        fields.filter { it.second != null }.joinToString("&") { (name, value) -> name + "=" + encode(value!!) }.let { if (it.isEmpty()) "" else "?$it" }
    private fun encode(value: String) = java.net.URLEncoder.encode(value, "UTF-8")

    /** What the relay had no room for is asked once more, by itself. */
    private suspend fun <T> request(path: String, type: KSerializer<T>, body: JsonObject? = null): AssistantsReply<T> {
        val reply = once(path, type, body)
        if ((reply as? AssistantsReply.Failed)?.reason != AssistantsFailure.relayBusy) return reply
        delay(PAUSE_MS)
        return once(path, type, body)
    }

    private suspend fun <T> once(path: String, type: KSerializer<T>, body: JsonObject?): AssistantsReply<T> = try {
        val (status, text) = call(path, body)
        if (status == 401) throw Unauthorized()
        if (body != null && maybeProcessed(status, text)) AssistantsReply.Failed(AssistantsFailure.maybeProcessed) else parse(status, text, type)
    } catch (e: CancellationException) { throw e }
    catch (_: Unauthorized) { onSignedOut(); AssistantsReply.Failed(AssistantsFailure.unauthorized) }
    catch (_: MaintenanceException) { AssistantsReply.Failed(AssistantsFailure.maintenance) }
    catch (_: Exception) { AssistantsReply.Failed() }

    companion object {
        private const val PAUSE_MS = 2_000L
        internal val json = Json { ignoreUnknownKeys = true; explicitNulls = false; coerceInputValues = true; isLenient = true }

        /** Branches on `kind` and `desktopStatus` only, never on the wording of `message`. */
        internal fun <T> parse(status: Int, text: String, type: KSerializer<T>): AssistantsReply<T> {
            if (status == 404) return AssistantsReply.Disabled
            if (status !in 200..299) return AssistantsReply.Failed()
            val envelope = runCatching { json.parseToJsonElement(text) as? JsonObject }.getOrNull() ?: return AssistantsReply.Failed()
            fun word(o: JsonObject, key: String) = runCatching { o[key]?.jsonPrimitive?.contentOrNull }.getOrNull()
            if (runCatching { envelope["code"]?.jsonPrimitive?.intOrNull }.getOrNull() != 0) return when (word(envelope, "kind")) {
                "ASSISTANTS_DISABLED" -> AssistantsReply.Disabled
                "ASSISTANT_BUSY" -> AssistantsReply.Failed(AssistantsFailure.busy)
                "RATE_LIMITED" -> AssistantsReply.Failed(AssistantsFailure.rateLimited)
                "ASSISTANT_GONE" -> AssistantsReply.Failed(AssistantsFailure.gone)
                "RELAY_BUSY" -> AssistantsReply.Failed(AssistantsFailure.relayBusy)
                "NO_BALANCE" -> AssistantsReply.Failed(AssistantsFailure.noBalance)
                "NOT_SIGNED_IN" -> AssistantsReply.Failed(AssistantsFailure.signedOut)
                else -> AssistantsReply.Failed()
            }
            val data = envelope["data"] as? JsonObject ?: return AssistantsReply.Failed()
            when (word(data, "desktopStatus")) {
                "ONLINE" -> {}
                "NO_DESKTOP" -> return AssistantsReply.Away(AWAY_NO_DESKTOP)
                "UPDATE_REQUIRED" -> return AssistantsReply.Away(AWAY_OUTDATED)
                "OFFLINE", "TIMEOUT" -> return AssistantsReply.Away(AWAY_OFFLINE)
                else -> if (runCatching { data["desktopOnline"]?.jsonPrimitive?.booleanOrNull }.getOrNull() != true) return AssistantsReply.Away(AWAY_OFFLINE)
            }
            return runCatching { json.decodeFromJsonElement(type, data) }.fold({ AssistantsReply.Ok(it) }, { AssistantsReply.Failed() })
        }
    }
}
