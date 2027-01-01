// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile
import com.aiworkdeck.mobile.services.*
import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.personal.PersonalWorkspaceState
import com.aiworkdeck.mobile.features.personal.assistantConsentSections
import com.aiworkdeck.mobile.features.personal.sendFailureReason
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class PersonalWorkspaceTest {
    /** dev-board#3076: four parts, and the processor of the account's own site. */
    @Test fun consentNamesTheProcessorOfTheAccountSite() {
        val key = "personal.assistantConsent"
        val table = com.aiworkdeck.contract.ContractStrings.table
        for (region in AccountRegion.entries) {
            val sections = assistantConsentSections(region)
            assertEquals(listOf("$key.content", "$key.processor.${region.raw}", "$key.billing", "$key.off"), sections.map { it.second })
            for (name in sections.flatMap { listOf(it.first, it.second) }) assertEquals(name, 20, table.getValue(name).size)
        }
        assertTrue(table.getValue("$key.processor.intl").values.all { "OpenRouter" in it })
        assertTrue(table.getValue("$key.processor.cn").values.none { "OpenRouter" in it })
    }

    @Test fun nothingIsSentBeforeTheUserAgrees() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"enabled":false,"consentEnabled":false,"subscriptionActive":true,"backupEnabled":true,"summaryCount":0}}"""))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"enabled":false,"subscriptionActive":true,"events":[]}}"""))
            val state = PersonalWorkspaceState(backend)
            state.read({}, {})
            assertEquals(false, state.status?.enabled)
            state.send("Private question")
            assertEquals(2, server.requestCount)
            repeat(2) { assertEquals("GET", server.takeRequest().method) }
        } finally { server.shutdown() }
    }

    private fun assistant(on: Boolean) =
        MockResponse().setBody("""{"code":0,"data":{"enabled":$on,"consentEnabled":$on,"subscriptionActive":true,"backupEnabled":true,"summaryCount":${if (on) 5 else 0}}}""")

    @Test fun assistantStaysOffWhenTurningItOnFails() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            val state = PersonalWorkspaceState(backend)
            server.enqueue(assistant(false)); server.enqueue(MockResponse().setResponseCode(500))
            state.read({}, {})
            server.enqueue(MockResponse().setResponseCode(500))
            assertTrue(runCatching { state.save("assistant", true) {} }.isFailure)
            assertEquals(false, state.status?.enabled)
        } finally { server.shutdown() }
    }

    /** The server answers a saved setting with the whole state, so a failed refresh cannot leave the old one on screen. */
    @Test fun assistantShowsWhatWasSavedWhenTheRefreshFails() = runTest {
        for (on in listOf(true, false)) {
            val server = MockWebServer(); server.start()
            try {
                val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
                val state = PersonalWorkspaceState(backend)
                server.enqueue(assistant(!on)); server.enqueue(MockResponse().setResponseCode(500))
                state.read({}, {})
                assertEquals(!on, state.status?.enabled)
                server.enqueue(assistant(on)); repeat(2) { server.enqueue(MockResponse().setResponseCode(500)) }
                state.save("assistant", on) {}
                state.read({}, {})
                assertEquals(on, state.status?.enabled)
                assertEquals(if (on) 5 else 0, state.status?.summaryCount)
                assertEquals(tr("error.network"), state.error)
            } finally { server.shutdown() }
        }
    }

    /** Turned on while the refresh fails: the page shows the field, so a question typed there has to be sent. */
    @Test fun aQuestionIsSentAfterTurningOnWhenTheRefreshFails() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val state = PersonalWorkspaceState(backend)
            // What load() does around its two requests, with a store that needs no Android.
            suspend fun refresh() { if (state.read({}, {})) state.restoreConversation(PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })) }
            val posts = mutableListOf<String>()
            var written = false
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse = when {
                    request.method == "PUT" -> { written = true; assistant(true) }
                    request.method == "POST" -> {
                        posts += request.path.orEmpty()
                        chat(Regex("\"requestId\":\"([^\"]+)\"").find(request.body.readUtf8())!!.groupValues[1])
                    }
                    !written && request.path.orEmpty().endsWith("/assistant/status") -> assistant(false)
                    else -> MockResponse().setResponseCode(500)
                }
            }
            refresh()
            state.save("assistant", true) {}
            refresh()
            assertEquals(true, state.status?.enabled)
            assertEquals(tr("error.network"), state.error)
            state.send("What is due?")
            assertEquals(listOf("/api/mobile/assistant/chat"), posts)
            assertEquals(listOf("user" to "What is due?", "assistant" to "Answer"), state.messages.toList())
        } finally { server.shutdown() }
    }

    /** R1 D8: truncated:true shows the line; false, absent, null or a wrong type do not, and never fail the calendar. */
    @Test fun calendarTruncatedFlag() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            val cases = listOf(",\"truncated\":true" to true, ",\"truncated\":false" to false, "" to false,
                ",\"truncated\":null" to false, ",\"truncated\":\"true\"" to false, ",\"truncated\":1" to false)
            for ((tail, expected) in cases) {
                server.enqueue(MockResponse().setBody("""{"code":0,"data":{"enabled":true,"subscriptionActive":true,"events":[],"syncedAt":null$tail}}"""))
                assertEquals(tail, expected, backend.personalCalendar().isTruncated)
            }
        } finally { server.shutdown() }
    }

    @Test fun calendarTruncatedWording() {
        val table = com.aiworkdeck.contract.ContractStrings.table.getValue("personal.calendarTruncated")
        assertEquals("电脑端事项超过 5000 条，只同步了其中 5000 条（有提醒和未完成的优先），这里可能缺少部分事项。", table["zh-Hans"])
        assertEquals("Your desktop has more than 5,000 tasks; only 5,000 were synced (reminders and open tasks first), so some may be missing here.", table["en"])
        assertEquals(20, table.size)
    }

    /** dev-board#2911: a balance that cannot be read must not undo a BQT account that was recognised. */
    @Test fun failedBalanceReadKeepsRecognisedBqtAccount() = runTest {
        val bqt = """{"balanceCents":0,"currency":"CNY","billingLine":"bqt"}"""
        val cases = listOf(
            Triple("BQT, then failed", listOf(bqt, null), 1),
            Triple("failed, then BQT", listOf(null, bqt), 1),
            Triple("BQT, then a second load that fails", listOf(bqt, null, null, null), 2),
        )
        for ((name, answers, loads) in cases) {
            val left = ArrayDeque(answers)
            val server = MockWebServer()
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    val path = request.path.orEmpty()
                    if (path.endsWith("/billing/balance")) return left.removeFirstOrNull()?.let { MockResponse().setBody(it) } ?: MockResponse().setResponseCode(500)
                    val rest = if (path.endsWith("/status")) "\"backupEnabled\":false,\"summaryCount\":0" else "\"events\":[]"
                    return MockResponse().setBody("""{"code":0,"data":{"enabled":false,"subscriptionActive":false,"billing":{"accepted":false,"acceptEnabled":true,"egressPrice":{"cashCentsPerGiB":60}},$rest}}""")
                }
            }
            server.start()
            try {
                val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
                val state = PersonalWorkspaceState(backend)
                repeat(loads) { state.read({}, {}) }
                val status = state.status!!; val calendar = state.calendar!!
                for ((tab, access, billing) in listOf(Triple("assistant", status.cloudAccess, status.billing), Triple("calendar", calendar.cloudAccess, calendar.billing))) {
                    assertEquals("$name: $tab", "personal.subscription.intl",
                        cloudNoticeKey("personal.subscription", access, billing, state.postpaidEntry, "cn", AccountRegion.cn, "external"))
                    assertFalse("$name: Pro button, $tab", offersPro(access, state.postpaidEntry, sold = true))
                }
                assertEquals("another account starts over", PostpaidEntry.unknown, PersonalWorkspaceState(backend).postpaidEntry)
            } finally { server.shutdown() }
        }
        assertTrue(offersPro(null, PostpaidEntry.available, sold = true)); assertTrue(offersPro(null, PostpaidEntry.unknown, sold = true))
        assertFalse(offersPro(null, PostpaidEntry.available, sold = false))
    }

    @Test fun transcriptCopyUsesCloudIdAndRetainsOriginalHistory() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            val id = "de85ec55-9f97-4a16-9d59-4e6dbab64112"
            state.conversationId = id; state.messages.add("user" to "Keep original")
            val target = com.aiworkdeck.mobile.model.RelayProject("desktop", null, "999", "Target", locations = listOf(
                com.aiworkdeck.mobile.model.ProjectLocation("desktop", "desktop", "999"),
                com.aiworkdeck.mobile.model.ProjectLocation("cloud", "cloud", "71")))
            assertEquals(71L, personalCopyTarget(target))
            assertNull(personalCopyTarget(target.copy(projectType = "SCRATCH")))
            assertNull(personalCopyTarget(target.copy(locations = listOf(com.aiworkdeck.mobile.model.ProjectLocation("cloud", "cloud", "71", archiveOnly = true)))))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"mode":"copy","sourcePreserved":true,"filesCopied":false,"sourceConversationId":"$id","conversationId":"new-id","targetProjectId":71,"messageCount":1}}"""))
            state.copyTo(target)
            val request = server.takeRequest()
            assertEquals("/api/mobile/assistant/conversations/$id/copy-to-project", request.path)
            assertEquals("{\"targetProjectId\":71}", request.body.readUtf8())
            assertTrue(state.copySuccess)
            assertEquals(id, state.conversationId); assertEquals(listOf("user" to "Keep original"), state.messages.toList())
        } finally { server.shutdown() }
    }

    @Test fun restoresRunningRequestBeforeHistoryWithoutPostingAndPersistsCompletion() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val session = MemorySessionStore().also { it.save("synthetic-account") }
            val backend = Backend(server.url("/").toString().trimEnd('/'), session).accountSnapshot()
            var saved: String? = null
            fun store() = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val requestId = "a8cd2df0-1eec-43f2-8d5b-a76aed02c4b8"
            val conversationId = "de85ec55-9f97-4a16-9d59-4e6dbab64112"
            store().save(PersonalConversation(pending = PersonalQuestion(message = "Synthetic", requestId = requestId)))
            fun reply(status: String) = MockResponse().setBody("""{"code":0,"data":{"status":"$status","conversationId":"$conversationId","requestId":"$requestId","answer":"Answer","sources":[]}}""")
            server.enqueue(reply("running")); server.enqueue(reply("completed"))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"conversationId":"$conversationId","messages":[{"role":"user","content":"Synthetic","requestId":"$requestId"},{"role":"assistant","content":"Answer","sources":[{"deviceId":"desktop","projectKey":"alpha","projectName":"Synthetic"}]}]}}"""))
            val reopened = store()
            val state = PersonalWorkspaceState(backend, reopened)
            state.restoreConversation(reopened)
            assertEquals(listOf("user" to "Synthetic", "assistant" to "Answer"), state.messages.toList())
            assertEquals("alpha", state.sources.single().projectKey)
            assertNull(state.pending); assertEquals("", state.draft)
            assertEquals(PersonalConversation(conversationId), store().load())
            val calls = List(3) { server.takeRequest() }
            assertTrue(calls.all { it.method == "GET" })
            assertEquals(listOf("/api/mobile/assistant/requests/$requestId", "/api/mobile/assistant/requests/$requestId", "/api/mobile/assistant/conversations/$conversationId"), calls.map { it.path })
        } finally { server.shutdown() }
    }
    @Test fun failedRestoreRetainsOriginalRequestAndExplicitRetryDoesNotChangeBody() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val original = PersonalQuestion(message = "Synthetic", requestId = "a8cd2df0-1eec-43f2-8d5b-a76aed02c4b8")
            val conversationId = "de85ec55-9f97-4a16-9d59-4e6dbab64112"
            store.save(PersonalConversation(pending = original))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"status":"failed","conversationId":"$conversationId","requestId":"${original.requestId}","answer":""}}"""))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"conversationId":"$conversationId","messages":[{"role":"user","content":"Synthetic"}]}}"""))
            val state = PersonalWorkspaceState(backend, store)
            state.restoreConversation(store)
            assertEquals(original, state.pending); assertEquals(original, store.load().pending)
            assertEquals(2, server.requestCount)
            assertEquals("GET", server.takeRequest().method); assertEquals("GET", server.takeRequest().method)
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"status":"completed","conversationId":"$conversationId","requestId":"${original.requestId}","answer":"Answer"}}"""))
            state.status = PersonalStatus(true, true, true, 1)
            // A relaunch shows the unanswered question as its bubble with Retry, not as text in the field.
            assertTrue(state.sendFailed); assertEquals("", state.draft)
            assertEquals("user" to "Synthetic", state.messages.last())
            state.retry()
            val retry = server.takeRequest()
            assertEquals("POST", retry.method)
            val body = kotlinx.serialization.json.Json.parseToJsonElement(retry.body.readUtf8()).toString()
            assertTrue(body.contains(original.requestId)); assertFalse(body.contains("conversationId"))
            assertEquals(2, state.messages.size)
            assertNull(store.load().pending)
        } finally { server.shutdown() }
    }
    private fun chat(id: String, answer: String = "Answer", status: String = "completed") =
        MockResponse().setBody("""{"code":0,"data":{"status":"$status","conversationId":"conversation","requestId":"$id","answer":"$answer","sources":[]}}""")

    /** Spec 3 C7: on send the field clears and the bubble is there before the answer; the answer follows it. */
    @Test fun sendIsOptimisticAndAppendsTheAnswer() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            state.status = PersonalStatus(true, true, true, 1)
            var during: Triple<String, List<Pair<String, String>>, Boolean>? = null
            var pendingOnDisk: PersonalQuestion? = null
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    during = Triple(state.draft, state.messages.toList(), state.busy); pendingOnDisk = store.load().pending
                    val id = Regex("\"requestId\":\"([^\"]+)\"").find(request.body.readUtf8())!!.groupValues[1]
                    return chat(id)
                }
            }
            state.draft = "  What is due?  "
            state.send()
            assertEquals(Triple("", listOf("user" to "What is due?"), true), during)
            assertEquals("What is due?", pendingOnDisk?.message)
            assertEquals(listOf("user" to "What is due?", "assistant" to "Answer"), state.messages.toList())
            assertNull(state.pending); assertNull(store.load().pending); assertFalse(state.sendFailed); assertFalse(state.busy)
        } finally { server.shutdown() }
    }

    /** A failed send keeps the bubble and the pending request; Retry posts the same request id; the field stays empty. */
    @Test fun failedSendThenRetryKeepsTheRequestId() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            state.status = PersonalStatus(true, true, true, 1)
            server.enqueue(MockResponse().setResponseCode(503))
            state.draft = "Synthetic"
            state.send()
            assertTrue(state.sendFailed); assertEquals("", state.draft)
            assertEquals(listOf("user" to "Synthetic"), state.messages.toList())
            val id = state.pending!!.requestId
            assertEquals(id, store.load().pending?.requestId)
            val first = server.takeRequest().body.readUtf8()
            server.enqueue(chat(id))
            state.retry()
            val second = server.takeRequest().body.readUtf8()
            assertEquals(first, second); assertTrue(second.contains(id))
            assertEquals(listOf("user" to "Synthetic", "assistant" to "Answer"), state.messages.toList())
            assertFalse(state.sendFailed); assertNull(state.pending); assertNull(store.load().pending)
        } finally { server.shutdown() }
    }

    /** The server finished the question and the connection broke before its answer: the state says so, sends nothing
     *  again, and the next refresh finds the one that was done. */
    @Test fun aQuestionDoneBeforeTheConnectionBrokeIsFoundByARefresh() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            val done = java.util.concurrent.CopyOnWriteArrayList<Pair<String, String>>()
            val conversation = java.util.UUID.randomUUID().toString()
            val posts = java.util.concurrent.atomic.AtomicInteger()
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    val path = request.path!!
                    fun ok(data: String) = MockResponse().setBody("""{"code":0,"data":$data}""")
                    if (request.method == "POST") {
                        posts.incrementAndGet()
                        val body = request.body.readUtf8()
                        fun field(name: String) = Regex("\"$name\":\"([^\"]+)\"").find(body)!!.groupValues[1]
                        done += field("requestId") to field("message")
                        return MockResponse().setResponseCode(502).setBody("""{"code":502,"reason":"maybe_processed","message":"server text"}""")
                    }
                    if (path.endsWith("/assistant/status")) return ok("""{"enabled":true,"subscriptionActive":true,"backupEnabled":true,"summaryCount":1}""")
                    if (path.endsWith("/calendar/events")) return ok("""{"enabled":false,"subscriptionActive":true,"events":[]}""")
                    done.find { path.endsWith("/requests/" + it.first) }?.let { return ok("""{"status":"completed","conversationId":"$conversation","requestId":"${it.first}","answer":"Answer","sources":[]}""") }
                    if (path.endsWith("/conversations/$conversation")) return ok("""{"conversationId":"$conversation","messages":[${
                        done.joinToString(",") { """{"role":"user","content":"${it.second}"},{"role":"assistant","content":"Answer"}""" }}]}""")
                    return MockResponse().setResponseCode(404)
                }
            }
            suspend fun refresh() { if (state.read({}, {})) state.restoreConversation(store) }
            refresh()
            state.draft = "Synthetic"
            state.send()
            assertTrue(state.sendFailed); assertEquals(tr("error.maybeProcessed"), state.sendFailedReason)
            assertEquals(listOf("user" to "Synthetic"), state.messages.toList())
            assertEquals(done.single().first, store.load().pending?.requestId)
            Thread.sleep(100)
            assertEquals("nothing is sent again by itself", 1, posts.get())
            refresh()
            assertEquals(listOf("user" to "Synthetic", "assistant" to "Answer"), state.messages.toList())
            assertFalse(state.sendFailed); assertNull(state.sendFailedReason); assertNull(state.pending); assertNull(store.load().pending)
            assertEquals(1, posts.get()); assertEquals(1, done.size)
        } finally { server.shutdown() }
    }

    /** Refresh beside Retry: it only reads; anything but the answer leaves everything as it was; one read per tap. */
    @Test fun refreshAfterA502OnlyReadsAndKeepsEverythingUntilTheAnswerIsThere() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            state.status = PersonalStatus(true, true, true, 1)
            val conversation = java.util.UUID.randomUUID().toString()
            val posts = java.util.concurrent.atomic.AtomicInteger(); val reads = java.util.concurrent.CopyOnWriteArrayList<String>()
            var answer = "missing"
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    val path = request.path!!
                    if (request.method == "POST") { posts.incrementAndGet(); return MockResponse().setResponseCode(502).setBody("""{"code":502,"reason":"maybe_processed","message":"server text"}""") }
                    if (path.contains("/conversations/")) return MockResponse().setBody("""{"code":0,"data":{"conversationId":"$conversation","messages":[{"role":"user","content":"Synthetic"},{"role":"assistant","content":"Answer"}]}}""")
                    val id = path.substringAfter("/requests/"); reads += id
                    return when (answer) {
                        "done" -> MockResponse().setBody("""{"code":0,"data":{"status":"completed","conversationId":"$conversation","requestId":"$id","answer":"Answer","sources":[]}}""")
                        "failed" -> MockResponse().setBody("""{"code":0,"data":{"status":"failed","conversationId":"$conversation","requestId":"$id","answer":"","sources":[]}}""")
                        "down" -> MockResponse().setResponseCode(503)
                        "offline" -> MockResponse().setSocketPolicy(okhttp3.mockwebserver.SocketPolicy.DISCONNECT_AFTER_REQUEST)
                        else -> MockResponse().setResponseCode(404)
                    }
                }
            }
            state.draft = "Synthetic"
            state.send()
            assertEquals(tr("error.maybeProcessed"), state.sendFailedReason)
            val question = state.pending!!; val sent = posts.get()
            state.draft = "Something typed since"
            for (next in listOf("missing", "failed", "down", "offline")) {
                answer = next; reads.clear()
                kotlinx.coroutines.coroutineScope { repeat(3) { launch { state.checkAgain() } } }
                assertEquals(next, question.requestId, reads.distinct().single())
                if (next != "offline") assertEquals(next, 1, reads.size) // the client itself may read twice after a cut connection
                assertEquals(next, listOf("user" to "Synthetic"), state.messages.toList())
                assertTrue(next, state.sendFailed); assertEquals(next, tr("error.maybeProcessed"), state.sendFailedReason)
                assertEquals(next, question, state.pending); assertEquals(next, "Something typed since", state.draft); assertFalse(next, state.busy)
            }
            answer = "done"
            state.checkAgain()
            assertEquals(listOf("user" to "Synthetic", "assistant" to "Answer"), state.messages.toList())
            assertFalse(state.sendFailed); assertNull(state.sendFailedReason); assertNull(state.pending); assertNull(store.load().pending)
            assertEquals("Something typed since", state.draft)
            assertEquals("refresh sends no question", 0, posts.get() - sent)
        } finally { server.shutdown() }
    }

    /** A relaunch with a pending first question (no conversation yet) shows its bubble with Retry; Retry keeps its id. */
    @Test fun relaunchWithPendingQuestionShowsItsBubble() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            fun store() = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val question = PersonalQuestion(message = "Synthetic", requestId = "a8cd2df0-1eec-43f2-8d5b-a76aed02c4b8")
            store().save(PersonalConversation(pending = question))
            server.enqueue(MockResponse().setResponseCode(503))
            val reopened = store()
            val state = PersonalWorkspaceState(backend, reopened)
            state.restoreConversation(reopened)
            assertEquals(listOf("user" to "Synthetic"), state.messages.toList())
            assertTrue(state.sendFailed); assertFalse(state.busy); assertEquals("", state.draft)
            assertEquals(question, state.pending); assertEquals(question, store().load().pending)
            server.takeRequest()
            state.status = PersonalStatus(true, true, true, 1)
            server.enqueue(chat(question.requestId))
            state.retry()
            assertTrue(server.takeRequest().body.readUtf8().contains(question.requestId))
            assertEquals(listOf("user" to "Synthetic", "assistant" to "Answer"), state.messages.toList())
        } finally { server.shutdown() }
    }

    /** Review fix 3: the server's own reason shows under Retry; network failures and bare HTTP errors show nothing. */
    @Test fun failedSendKeepsOnlyAUserFacingReason() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val state = PersonalWorkspaceState(backend, store)
            state.status = PersonalStatus(true, true, true, 1)
            server.enqueue(MockResponse().setBody("""{"code":1,"message":"Weekly limit reached. It resets on Monday."}"""))
            state.send("Synthetic")
            assertTrue(state.sendFailed); assertEquals("Weekly limit reached. It resets on Monday.", state.sendFailedReason)
            server.enqueue(MockResponse().setResponseCode(503))
            state.retry()
            assertTrue(state.sendFailed); assertNull(state.sendFailedReason)
            val id = state.pending!!.requestId
            server.enqueue(chat(id, status = "failed"))
            state.retry()
            assertTrue(state.sendFailed); assertNull(state.sendFailedReason)
            assertEquals(tr("error.unauthorized"), sendFailureReason(Unauthorized()))
            assertNull(sendFailureReason(java.io.IOException("timeout")))
        } finally { server.shutdown() }
    }

    @Test fun accountRegionChangeAndRevocationInvalidateOldWriters() {
        var scope: String? = "account-a-cn"; var saved: String? = null
        fun store() = PersonalConversationStore({ scope }, { saved }, { saved = it })
        val old = store(); old.save(PersonalConversation("conversation"))
        scope = "account-a-intl"
        assertFalse(old.save(PersonalConversation("late-answer")))
        assertEquals(PersonalConversation(), store().load())
        assertNull(saved)
        val next = store(); next.save(PersonalConversation("new-conversation"))
        PersonalConversationStore.invalidate(); saved = null
        assertFalse(next.save(PersonalConversation("late-answer"))); assertNull(saved)
        scope = null
        assertFalse(store().save(PersonalConversation("signed-out")))
    }
    @Test fun responseAfterRevocationDoesNotRecreateConversation() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val backend = Backend(server.url("/").toString().trimEnd('/'), MemorySessionStore().also { it.save("synthetic") }).accountSnapshot()
            var saved: String? = null
            val store = PersonalConversationStore(backend::personalAccountScope, { saved }, { saved = it })
            val question = PersonalQuestion(message = "Synthetic", requestId = "a8cd2df0-1eec-43f2-8d5b-a76aed02c4b8")
            store.save(PersonalConversation(pending = question))
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    PersonalConversationStore.invalidate(); saved = null
                    return MockResponse().setBody("""{"code":0,"data":{"status":"completed","conversationId":"de85ec55-9f97-4a16-9d59-4e6dbab64112","requestId":"${question.requestId}","answer":"Late answer"}}""")
                }
            }
            val state = PersonalWorkspaceState(backend, store)
            state.restoreConversation(store)
            assertNull(saved); assertTrue(state.messages.isEmpty()); assertEquals(1, server.requestCount)
        } finally { server.shutdown() }
    }
    @Test fun reminderNotificationNamesTheEventProjectAndDueTime() {
        val event = PersonalCalendarEvent("1", "desktop", "alpha", projectName = "Acme diligence", title = "File the reply", dueDate = "2026-11-28", dueTime = "14:00", timeZone = "Asia/Shanghai", remindAt = "2026-11-28T05:00:00Z", status = "OPEN")
        assertEquals("File the reply" to "Acme diligence · 2026-11-28 14:00", reminderText(event))
        assertEquals("Acme diligence · 2026-11-28", reminderText(event.copy(dueTime = null)).second)
        assertEquals(tr("personal.reminders"), reminderText(event.copy(title = " ")).first)
    }

    @Test fun remindersExcludeDonePastAndMissingDatesAndLimitNext50() {
        val now = Instant.parse("2026-10-27T20:00:00Z")
        val event = PersonalCalendarEvent("1", "desktop", "alpha", projectName = "Synthetic", title = "Event", dueDate = "2026-10-28", timeZone = "Asia/Shanghai", remindAt = "2026-10-28T00:00:00Z", status = "OPEN")
        assertTrue(event.within(1, now))
        assertFalse(event.copy(timeZone = "America/Los_Angeles").within(1, now))
        val items = (1..60).map { event.copy(id = "$it", remindAt = now.plusSeconds(it.toLong()).toString()) }
        val reminders = reminderEvents(items.reversed() + event.copy(status = "DONE") + event.copy(remindAt = null), now)
        assertEquals(50, reminders.size)
        assertEquals("1", reminders.first().id)
        assertEquals("50", reminders.last().id)
    }
    @Test fun failedRequestCanRetrySameUuidAndRunningPollOnlyReturnsCompletedAnswer() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val session = MemorySessionStore().also { it.save("synthetic-account") }
            val backend = Backend(server.url("/").toString().trimEnd('/'), session).accountSnapshot()
            val question = PersonalQuestion(message = "Synthetic question", requestId = "a8cd2df0-1eec-43f2-8d5b-a76aed02c4b8")
            fun reply(status: String, answer: String = "") = MockResponse().setBody("""{"code":0,"data":{"status":"$status","conversationId":"conversation","requestId":"${question.requestId}","answer":"$answer","sources":[]}}""")
            server.enqueue(reply("failed"))
            var failed = false
            try { backend.personalChat(question) } catch (_: Exception) { failed = true }
            assertTrue(failed)
            server.enqueue(reply("running")); server.enqueue(reply("completed", "Answer"))
            assertEquals("Answer", backend.personalChat(question).answer)
            val original = server.takeRequest(); val retry = server.takeRequest(); val poll = server.takeRequest()
            assertEquals(original.body.readUtf8(), retry.body.readUtf8())
            assertEquals("synthetic-account", retry.getHeader("X-Session-Id"))
            assertEquals("GET", poll.method)
            assertEquals("/api/mobile/assistant/requests/${question.requestId}", poll.path)
            session.save("other-account")
            try { backend.personalStatus(); fail("A frozen account must not use new credentials") } catch (_: IllegalStateException) { }
            assertEquals(3, server.requestCount)
        } finally { server.shutdown() }
    }
}
