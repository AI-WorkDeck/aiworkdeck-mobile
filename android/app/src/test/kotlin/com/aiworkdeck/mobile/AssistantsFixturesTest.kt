// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.features.assistants.*
import com.aiworkdeck.mobile.model.IsoTime
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import java.util.Locale
import kotlin.coroutines.EmptyCoroutineContext

/** contract/fixtures/assistants.json, every case, through the real Backend and the state the screens draw. */
class AssistantsFixturesTest {
    private lateinit var server: MockWebServer
    private lateinit var api: AssistantsService
    private val fixture = Json.parseToJsonElement(File("../../contract/fixtures/assistants.json").readText()).jsonObject
    private var cases = 0

    @Before fun setUp() {
        server = MockWebServer(); server.start()
        val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("account-a") })
        api = AssistantsService(backend::assistantsCall)
    }
    @After fun tearDown() { server.shutdown() }

    private fun section(name: String) = fixture[name]!!.jsonArray.map { it.jsonObject }
    private fun JsonObject.str(key: String) = this[key]?.takeIf { it !is JsonNull }?.jsonPrimitive?.content
    private fun JsonObject.int(key: String) = this[key]?.takeIf { it !is JsonNull }?.jsonPrimitive?.int
    private fun JsonObject.obj(key: String) = this[key] as? JsonObject
    private fun JsonObject.bool(key: String) = this[key]!!.jsonPrimitive.boolean
    private fun enqueue(c: JsonObject) {
        val status = c.int("httpStatus") ?: 200
        // Asked once more by itself.
        if (c.obj("json")?.str("kind") == "RELAY_BUSY" || c.obj("json")?.obj("data")?.str("kind") == "REQUEST_REUSED") server.enqueue(MockResponse().setBody(c["json"].toString()))
        server.enqueue(if (status == 0) MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AT_START)
            else MockResponse().setResponseCode(status).setBody(c["json"].takeIf { it !is JsonNull }?.toString().orEmpty()))
        cases++
    }
    /** The next request; fails instead of waiting for one that was never made. */
    private fun taken() = server.takeRequest(5, java.util.concurrent.TimeUnit.SECONDS) ?: throw AssertionError("no request")
    private fun home() = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext))
    private fun done(name: String) = assertEquals(section(name).size, cases)

    @Test fun list() = runTest {
        val all = section("list")
        for (c in all) {
            val name = c.str("name")!!; val e = c.obj("expect")!!
            val home = home()
            c.str("known")?.let { from -> enqueue(all.first { it.str("name") == from }); cases--; home.refresh() }
            // A known computer that is away: asked once more for any other, which gets the same answer here.
            if (c.str("known") != null && c.obj("json")?.obj("data")?.str("desktopStatus").let { it != null && it != "ONLINE" }) { enqueue(c); cases-- }
            enqueue(c); home.refresh()
            assertEquals(name, e.str("view"), if (home.hidden) "hidden" else if (home.failed != null) "error" else "list")
            if (!home.hidden) assertEquals(name, e.str("notice"), home.away ?: home.failed)
            assertEquals(name, e.bool("dimmed"), home.dimmed)
            assertEquals(name, e.int("badge"), home.badge)
            assertEquals(name, e["rows"]!!.jsonArray.map { r -> r.jsonObject.let { listOf(it.int("id"), it.str("tone"), it.str("glyph"), it.int("pending")) } },
                home.assistants.map { a -> avatarOf(a).let { (tone, glyph) -> listOf(a.id.toInt(), tone, glyph, home.pendingOf(a)) } })
            for ((row, a) in e["rows"]!!.jsonArray.map { it.jsonObject }.zip(home.assistants)) {
                home.show(a)
                val matter = home.open!!.matterName
                assertEquals(name, line(row.obj("opener")), if (matter == null) Line("assistants.chat.opener.standing") else Line("assistants.chat.opener.newFiles", mapOf("name" to matter)))
            }
        }
        done("list")
    }

    private fun line(o: JsonObject?): Line? = o?.let { l -> Line(l.str("key")!!, l.obj("params")!!.mapValues { (_, v) -> v.jsonPrimitive.let { if (it.isString) it.content else it.int } }) }

    @Test fun tasks() = runTest {
        for (c in section("tasks")) {
            val name = c.str("name")!!; val e = c.obj("expect")!!
            enqueue(c)
            val pane = Pane { api.tasks(DEVICE, 1) }; pane.refresh()
            val items = pane.data?.assignments.orEmpty()
            for (g in TaskGroup.entries) assertEquals(name, e.obj("groups")!![g.name]!!.jsonArray.map { it.jsonPrimitive.long }, items.filter { groupOf(it) == g }.map { it.id })
            for (r in e["rows"]!!.jsonArray.map { it.jsonObject }) {
                val a = items.first { it.id.toInt() == r.int("id") }
                assertEquals("$name ${a.id}", line(r.obj("trigger")), triggerLine(a.trigger))
                assertEquals("$name ${a.id}", r.str("state"), problemKey(a))
                assertEquals("$name ${a.id}", line(r.obj("month")) ?: r.str("state")?.let { Line(it) }, thirdLine(a))
            }
            assertEquals(name, e.str("notice"), pane.away)
            assertEquals(name, e.str("empty"), "assistants.tasks.empty".takeIf { pane.away == null && items.isEmpty() })
        }
        done("tasks")
    }

    private fun assertEntry(name: String, e: JsonObject, got: InboxEntry) {
        assertEquals(name, e.int("id"), got.id.toInt())
        assertEquals(name, e["actions"]!!.jsonArray.map { it.jsonPrimitive.content }, actionsOf(got).map { it.name })
        assertEquals(name, e.str("status"), statusKey(got))
        assertEquals(name, e.obj("cost")?.let { CostLine(it.str("key"), it.str("amount")) }, costLine(got.cost))
        assertEquals(name, e.bool("openOnDesktop"), opensOnDesktop(got))
        assertEquals(name, e.str("failureMessage"), failureText(got))
        assertEquals(name, e.str("heading"), headingOf(got))
    }

    @Test fun inbox() = runTest {
        for (c in section("inbox")) {
            val name = c.str("name")!!; val e = c.obj("expect")!!
            enqueue(c)
            val decisions = AssistantDecisions(1, DEVICE, api, home()); decisions.refresh()
            assertEquals(name, e.int("pending"), decisions.pending)
            val want = e["entries"]!!.jsonArray.map { it.jsonObject }
            assertEquals(name, want.size, decisions.entries.size)
            want.zip(decisions.entries).forEach { (w, g) -> assertEntry(name, w, g) }
            assertEquals(name, e.str("notice"), decisions.pane.away)
            assertEquals(name, e.str("empty"), "assistants.decisions.empty".takeIf { decisions.pane.away == null && decisions.entries.isEmpty() })
        }
        done("inbox")
        assertEquals("/api/mobile/assignments/inbox?status=pending&limit=100&assistantId=1&deviceId=desktop-a", server.takeRequest().path)
    }

    @Test fun entry() = runTest {
        for (c in section("entry")) {
            enqueue(c)
            assertEntry(c.str("name")!!, c.obj("expect")!!, (api.entry(DEVICE, 201) as AssistantsReply.Ok).data.entry!!)
        }
        done("entry")
    }

    @Test fun decision() = runTest {
        for (c in section("decision")) {
            val name = c.str("name")!!; val e = c.obj("expect")!!; val target = c.obj("request")!!.str("decision")!!
            enqueue(c)
            val reply = api.decide(DEVICE, 201, target)
            assertEquals(name, c.obj("request"), Json.parseToJsonElement(server.takeRequest().body.readUtf8()))
            val data = (reply as? AssistantsReply.Ok)?.data
            assertEquals(name, e.bool("ok"), data?.entry?.decision == target)
            assertEquals(name, e.str("decision"), data?.entry?.decision)
            assertEquals(name, e.int("pending"), data?.pendingCount)
            assertEquals(name, e.str("messageKey"), when (reply) { is AssistantsReply.Failed -> failureKey(reply.reason, "assistants.saveFailed"); is AssistantsReply.Away -> reply.key; else -> null })
        }
        done("decision")
    }

    @Test fun chat() = runTest {
        for (c in section("chat")) {
            val name = c.str("name")!!; val e = c.obj("expect")!!
            var gone = false
            val chat = AssistantChat(1, DEVICE, api, onGone = { gone = true })
            c.str("after")?.let { id ->
                // The conversation as it was, up to the user's last message.
                server.enqueue(MockResponse().setBody("""{"code":0,"data":{"desktopStatus":"ONLINE","conversationId":"c1","messages":[{"id":"$id","role":"user","text":"q"}],"running":true}}"""))
                chat.refresh(); server.takeRequest()
            }
            enqueue(c); chat.refresh()
            val path = server.takeRequest().path
            assertEquals(name, "/api/mobile/assistants/1/chat?" + (c.str("after")?.let { "conversationId=c1&after=$it&" } ?: "") + "deviceId=desktop-a", path)
            assertEquals(name, e["messageIds"]!!.jsonArray.map { it.jsonPrimitive.content }, chat.shown.map { it.id }.filter { it != c.str("after") })
            e.str("lastText")?.let { assertEquals(name, it, chat.shown.last().text) }
            assertEquals(name, e["ended"]?.jsonArray?.map { it.jsonObject.str("id") to it.jsonObject.str("key") }.orEmpty(), chat.shown.filter { it.end != null }.map { it.id to it.end })
            assertEquals(name, e.bool("earlier"), chat.earlier)
            assertEquals(name, e.bool("poll"), chat.polling)
            assertEquals(name, e.str("composer"), chat.composer.name)
            assertEquals(name, e.obj("working")?.let { it.str("text") ?: it.str("key") }, if (chat.working) chat.activity ?: "assistants.chat.working" else null)
            assertEquals(name, e.bool("showOpeners"), chat.showOpeners)
            assertEquals(name, e.obj("question")?.str("id"), chat.question?.id)
            assertEquals(name, e.obj("question")?.get("optionIds")?.jsonArray?.map { it.jsonPrimitive.content }, chat.question?.options?.map { it.id })
            assertEquals(name, e["truncatedIds"]!!.jsonArray.map { it.jsonPrimitive.content }, chat.messages.filter { it.truncated }.map { it.id })
            assertEquals(name, e.str("notice"), if (gone) "assistants.gone" else chat.away ?: chat.failed)
            assertEquals(name, e.obj("failure")?.let { FailureLine(it.str("key"), it.str("text")) }, failureLine(chat.lastFailure))
        }
        done("chat")
    }

    /** A time with an offset is shown in the phone's zone, one without as it is written. */
    @Test fun times() {
        for (c in section("times")) {
            val zone = ZoneId.of(c.str("phoneZone")!!)
            val at = IsoTime.parse(c.str("raw")!!, zone)?.atZone(zone)?.toLocalDateTime()?.truncatedTo(ChronoUnit.MINUTES)
            assertEquals(c.str("name"), c.str("expect"), at?.toString())
            // What is drawn is that same clock time.
            assertEquals(c.str("name"), if (at == null) c.str("raw") else finishedText(c.str("expect") + "Z", Locale.US, ZoneId.of("UTC")),
                finishedText(c.str("raw"), Locale.US, zone))
        }
    }

    /** The computer's clock is named only where the phone's will say something else. */
    @Test fun triggerClock() {
        for (c in section("triggerClock")) {
            val item = Json.decodeFromJsonElement<AssignmentItem>(buildJsonObject { put("id", 1); put("trigger", c["trigger"]!!); put("nextFireAt", c["nextFireAt"]!!) })
            assertEquals(c.str("name"), c.bool("expect"), isComputerTime(item, ZoneId.of(c.str("phoneZone")!!)))
        }
    }

    @Test fun send() = runTest {
        for (c in section("send")) {
            val name = c.str("name")!!; val e = c.obj("expect")!!; val request = c.obj("request")!!
            val conversation = request["conversationId"]!!
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"desktopStatus":"ONLINE","conversationId":$conversation,"messages":[],"running":false}}"""))
            val chat = AssistantChat(1, DEVICE, api) { request.str("requestId")!! }
            chat.refresh(); server.takeRequest()
            enqueue(c)
            val reused = name == "request-reused"
            // Not taken the second time either: it looks at once.
            if (reused) server.enqueue(MockResponse().setBody("""{"code":0,"data":{"desktopStatus":"ONLINE","conversationId":"c1","messages":[],"running":false}}"""))
            chat.send(request.str("text")!!)
            if (c.int("httpStatus") != 0) assertEquals(name, JsonObject(request.filterValues { it !is JsonNull }), Json.parseToJsonElement(server.takeRequest().body.readUtf8()))
            if (reused || name == "relay-busy") repeat(if (reused) 2 else 1) { taken() }
            val out = chat.outgoing!!
            assertEquals(name, e.bool("ok"), out.accepted)
            assertEquals(name, e.str("messageKey"), out.failed)
            if (e.bool("keepRequestId")) assertEquals(name, request.str("requestId"), out.requestId)
            if (c.int("httpStatus") == 0) { server.shutdown(); cases = section("send").size; return@runTest }
        }
        done("send")
    }

    @Test fun answerAndStop() = runTest {
        for (c in section("answer")) {
            enqueue(c)
            assertEquals(c.str("name"), c.obj("expect")!!.bool("ok"), (api.answer(DEVICE, 1, "c1", "a7f3c9d1", "approve") as AssistantsReply.Ok).data.accepted)
            assertEquals(c.obj("request"), Json.parseToJsonElement(server.takeRequest().body.readUtf8()))
        }
        for (c in section("stop")) {
            enqueue(c)
            assertEquals(c.str("name"), c.obj("expect")!!.bool("ok"), (api.stop(DEVICE, 1, "c1") as AssistantsReply.Ok).data.stopped)
            assertEquals(c.obj("request"), Json.parseToJsonElement(server.takeRequest().body.readUtf8()))
        }
    }

    /** Everything asked about an assistant goes to the computer it was listed from. */
    @Test fun everyRequestNamesTheComputer() = runTest {
        val replies = listOf("list" to "online-three", "tasks" to "empty", "inbox" to "pending", "chat" to "question-options", "answer" to "accepted",
            "chat" to "running-with-activity", "stop" to "stopped", "entry" to "success-draft", "decision" to "accept", "inbox" to "empty", "list" to "online-three")
        for ((part, name) in replies) enqueue(section(part).first { it.str("name") == name })
        val home = home(); home.refresh()
        home.show(home.assistants.first())
        val area = home.open!!
        area.tasks.refresh(); area.decisions.refresh()
        area.chat.refresh(); area.chat.answer("o1"); area.chat.refresh(); area.chat.stop()
        area.decisions.open(area.decisions.entries.first()); area.decisions.decide(area.decisions.opened!!, EntryAction.accept)
        val requests = replies.map { server.takeRequest() }
        assertEquals("/api/mobile/assistants", requests.first().path)
        assertEquals("The computer that answered is asked again", "/api/mobile/assistants?deviceId=desktop-a", requests.last().path)
        for (r in requests.drop(1).dropLast(1)) {
            val named = if (r.method == "POST") Json.parseToJsonElement(r.body.readUtf8()).jsonObject.str("deviceId") else r.requestUrl!!.queryParameter("deviceId")
            assertEquals(r.path, "desktop-a", named)
        }
        assertEquals(replies.size, server.requestCount)
    }

    /** No room at the relay: the same request once more by itself, then the sentence. What was read stays. */
    @Test fun aBusyRelayIsAskedOnceMore() = runTest {
        val busy = section("send").first { it.str("name") == "relay-busy" }["json"].toString(); val list = section("list").first { it.str("name") == "online-three" }["json"].toString()
        fun say(vararg bodies: String) = bodies.forEach { server.enqueue(MockResponse().setBody(it)) }
        val home = home()
        say(busy, list); home.refresh()
        assertNull(home.failed)
        assertEquals(3, home.badge)
        assertEquals(2, server.requestCount)
        say(busy, busy); home.refresh()
        assertEquals("assistants.relayBusy", home.failed)
        assertEquals(3, home.badge)
        assertEquals(4, server.requestCount)
        repeat(4) { taken() }
        say(busy, section("send").first { it.str("name") == "accepted" }["json"].toString())
        assertTrue((api.send(DEVICE, 1, "r1", "c1", "x") as AssistantsReply.Ok).data.accepted)
        assertEquals(taken().body.readUtf8(), taken().body.readUtf8())
    }

    /** A refusal has no `data`; a null one reads the same. */
    @Test fun aRefusalWithOrWithoutData() {
        for (body in listOf("""{"code":1,"message":"x"}""", """{"code":1,"message":"x","data":null}""", """{"code":1}"""))
            assertEquals(body, AssistantsReply.Failed(), AssistantsService.parse(200, body, EntryData.serializer()))
    }

    /** The app signs out like everywhere else, and the area shows no Retry that cannot work. */
    @Test fun anExpiredSessionSignsOut() = runTest {
        for (answer in listOf(MockResponse().setBody("""{"code":4010,"message":"x"}"""), MockResponse().setResponseCode(401))) {
            var out = 0
            val service = AssistantsService(Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("account-a") })::assistantsCall) { out++ }
            server.enqueue(answer)
            val home = AssistantsHome(service, CoroutineScope(EmptyCoroutineContext)); home.refresh()
            assertEquals(1, out)
            assertNull(home.failed)
        }
    }
}

private const val DEVICE = "desktop-a"
