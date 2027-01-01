// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.design.tr
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.TimeUnit

/** 「正在维护」（dev-board#3198）：状态码 503 且响应体带 `maintenance` 对象才算，不看 message。 */
data class MaintenanceAnswer(val until: String?)

/** The request met maintenance: not a failure of what was asked, and [message] is the sentence to show. */
class MaintenanceException(message: String) : IOException(message)

/** The one reader of a maintenance answer; null for every other answer, including an ordinary 503. */
fun maintenanceOf(status: Int, body: String): MaintenanceAnswer? {
    if (status != 503) return null
    val value = (runCatching { Json.parseToJsonElement(body) }.getOrNull() as? JsonObject)?.get("maintenance") as? JsonObject ?: return null
    return MaintenanceAnswer((value["until"] as? JsonPrimitive)?.takeIf { it.isString }?.content)
}

/** A 502 that says the request may have been carried out all the same; not maintenance. */
fun maybeProcessed(status: Int, body: String): Boolean = status == 502 &&
    ((runCatching { Json.parseToJsonElement(body) }.getOrNull() as? JsonObject)?.get("reason") as? JsonPrimitive)
        ?.let { it.isString && it.content == "maybe_processed" } == true

private val UNTIL = Regex("""\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})""")
private fun untilMillis(until: String?): Long? = until?.takeIf { UNTIL.matches(it) }
    ?.let { runCatching { OffsetDateTime.parse(it).toInstant().toEpochMilli() }.getOrNull() }

/** "1月3日" / "Jan 3": the phone's own pattern for the language. */
private fun shortDay(locale: Locale): String = android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMd")

/** The sentence to show, in the phone's time zone. No time, one that cannot be read or one that has passed: "later". */
fun maintenanceLine(
    until: String?, now: Long, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.forLanguageTag(L10n.locale),
    day: (Locale) -> String = ::shortDay,
): String {
    val end = untilMillis(until)?.takeIf { it > now } ?: return tr("maintenance.later")
    val at = Instant.ofEpochMilli(end).atZone(zone)
    val time = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).format(at)
    return if (at.toLocalDate() == Instant.ofEpochMilli(now).atZone(zone).toLocalDate()) tr("maintenance.today", mapOf("time" to time))
        else tr("maintenance.day", mapOf("date" to DateTimeFormatter.ofPattern(day(locale), locale).format(at), "time" to time))
}

/**
 * Which server addresses are in maintenance; in memory only. Every answer to a [wrap]ped client goes through here:
 * a maintenance answer starts it (and reaches the caller as [MaintenanceException]), any other answer except 502 and
 * 504 ends it. No answer at all changes nothing. Meanwhile there is one probe per address.
 */
class Maintenance(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val clock: () -> Long = System::currentTimeMillis,
    private val random: () -> Double = Math::random,
    /** Asks the address once; null when there was no answer. */
    private val ask: suspend (OkHttpClient, String) -> Answer? = ::askReady,
) {
    class Answer(val status: Int, val body: String, val retryAfter: String?)
    private class Down(val client: OkHttpClient) {
        var until: String? = null
        var waitSeconds = 60L
        var probing: Job? = null
        var timer: Job? = null
        var untilTimer: Job? = null
    }

    private val downs = mutableMapOf<String, Down>()
    private val shown = mutableSetOf<String>()
    private val _lines = MutableStateFlow<Map<String, String>>(emptyMap())
    /** The sentence for each address in maintenance, by [originOf]. */
    val lines: StateFlow<Map<String, String>> = _lines.asStateFlow()

    fun line(origin: String?): String? = _lines.value[origin]
    /** Whether a stored error is a maintenance sentence, so a page can keep it current or drop it. */
    fun isLine(text: String?): Boolean = synchronized(downs) { text in shown }

    /** [client] with every answer reported here. First in line, so nothing can answer without being seen. */
    fun wrap(client: OkHttpClient): OkHttpClient = client.newBuilder().apply {
        interceptors().add(0) { chain ->
            val response = chain.proceed(chain.request())
            val body = if (response.code == 503) try { response.peekBody(MAX_BODY).string() } catch (e: IOException) { response.close(); throw e } else ""
            val line = observe(client, originOf(response.request.url), Answer(response.code, body, response.header("Retry-After")))
            if (line != null) { response.close(); throw MaintenanceException(line) }
            response
        }
    }.build()

    /** The sentence when this is a maintenance answer, otherwise null. */
    private fun observe(client: OkHttpClient, origin: String, answer: Answer): String? = synchronized(downs) {
        val found = maintenanceOf(answer.status, answer.body)
        val known = downs[origin]
        if (found == null) {
            if (known != null && answer.status != 502 && answer.status != 504) {
                downs.remove(origin)
                known.timer?.cancel(); known.untilTimer?.cancel()
                _lines.value -= origin
            }
            return null
        }
        val down = known ?: Down(client).also { downs[origin] = it }
        down.until = found.until
        down.waitSeconds = answer.retryAfter?.trim()?.takeIf { it.isNotEmpty() && it.all { c -> c in '0'..'9' } }
            ?.let { (it.toLongOrNull() ?: 300L).coerceIn(30, 300) } ?: 60
        down.untilTimer?.cancel()
        val left = (untilMillis(found.until) ?: 0) - clock()
        if (left > 0) down.untilTimer = scope.launch { delay(left); synchronized(downs) { if (downs[origin] === down) say(origin, down) } }
        if (known == null) schedule(origin, down)
        say(origin, down)
    }

    private fun say(origin: String, down: Down): String {
        val line = maintenanceLine(down.until, clock())
        shown += line
        _lines.value += origin to line
        return line
    }

    private fun schedule(origin: String, down: Down) {
        down.timer?.cancel()
        down.timer = scope.launch { delay((down.waitSeconds * 1000 * (0.8 + random() * 0.4)).toLong()); probeNow(origin) }
    }

    /** Asks once now (foreground, retry). Null when that address is not in maintenance; the running probe when there is one. */
    fun probeNow(origin: String?): Job? = synchronized(downs) {
        val down = downs[origin] ?: return null
        down.probing?.let { return it }
        down.timer?.cancel()
        scope.launch {
            val answer = ask(down.client, origin!!)
            synchronized(downs) {
                down.probing = null
                if (downs[origin] !== down) return@launch
                if (answer != null) observe(down.client, origin, answer)
                if (downs[origin] !== down) return@launch
                say(origin, down)   // the day may have changed since
                schedule(origin, down)
            }
        }.also { if (it.isActive) down.probing = it }
    }

    /** Before something that must not begin in maintenance. */
    fun refuse(origin: String?) { line(origin)?.let { throw MaintenanceException(it) } }

    /** How long background work waits before it asks again; null when that address is not in maintenance. */
    fun waitSeconds(origin: String?): Long? = synchronized(downs) { downs[origin]?.waitSeconds }

    companion object {
        val shared = Maintenance()
        private const val MAX_BODY = 64L * 1024

        fun originOf(url: HttpUrl): String = "${url.scheme}://${url.host}:${url.port}"
        fun originOf(url: String): String? = url.toHttpUrlOrNull()?.let(::originOf)

        /** No session goes along: only whether the server is back is asked. */
        private suspend fun askReady(client: OkHttpClient, origin: String): Answer? = withContext(Dispatchers.IO) {
            try {
                client.newBuilder().callTimeout(15, TimeUnit.SECONDS).build()
                    .newCall(Request.Builder().url("$origin/api/health/ready").get().build()).execute()
                    .use { Answer(it.code, it.peekBody(MAX_BODY).string(), it.header("Retry-After")) }
            } catch (_: IOException) { null }
        }
    }
}
