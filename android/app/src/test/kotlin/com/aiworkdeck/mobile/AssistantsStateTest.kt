// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.L10n
import com.aiworkdeck.mobile.features.assistants.*
import com.aiworkdeck.mobile.services.*
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.time.ZoneId
import java.util.Locale
import java.util.TimeZone
import kotlin.coroutines.EmptyCoroutineContext

/** The screens' behaviour over time: resend, polling, decisions and their way back. */
@OptIn(ExperimentalCoroutinesApi::class)
class AssistantsStateTest {
    private class FakeApi : AssistantsApi {
        var list: suspend () -> AssistantsReply<AssistantsData> = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "A", "pine:A", 2), AssistantSummary(2, "B", "ink:B", 1)), 3)) }
        var tasks: AssistantsReply<AssignmentsData> = AssistantsReply.Ok(AssignmentsData())
        var inbox: suspend () -> AssistantsReply<InboxData> = { AssistantsReply.Ok(InboxData(0)) }
        var entry: suspend (Long) -> AssistantsReply<EntryData> = { AssistantsReply.Failed() }
        var decide: suspend (Long, String) -> AssistantsReply<EntryData> = { _, _ -> AssistantsReply.Failed() }
        val chats = ArrayDeque<AssistantsReply<ChatData>>()
        var beforeChat: suspend () -> Unit = {}
        val asked = mutableListOf<Pair<String?, String?>>()
        val sends = ArrayDeque<AssistantsReply<ChatSent>>()
        val sent = mutableListOf<Triple<String, String?, String>>()
        var answer: AssistantsReply<ChatDone> = AssistantsReply.Ok(ChatDone(accepted = true))
        var stop: AssistantsReply<ChatDone> = AssistantsReply.Ok(ChatDone(stopped = true))
        /** The computers the list was asked of. */
        val listed = mutableListOf<String?>()
        override suspend fun list(device: String?): AssistantsReply<AssistantsData> { listed += device; return list.invoke() }
        override suspend fun tasks(device: String?, assistantId: Long) = tasks
        override suspend fun inbox(device: String?, assistantId: Long) = inbox.invoke()
        override suspend fun entry(device: String?, id: Long) = entry.invoke(id)
        override suspend fun decide(device: String?, id: Long, decision: String) = decide.invoke(id, decision)
        override suspend fun chat(device: String?, assistantId: Long, conversationId: String?, after: String?): AssistantsReply<ChatData> { asked += conversationId to after; beforeChat(); return chats.removeFirst() }
        override suspend fun send(device: String?, assistantId: Long, requestId: String, conversationId: String?, text: String): AssistantsReply<ChatSent> { sent += Triple(requestId, conversationId, text); return sends.removeFirst() }
        override suspend fun answer(device: String?, assistantId: Long, conversationId: String, questionId: String, optionId: String): AssistantsReply<ChatDone> { answered = optionId; return answer }
        var answered: String? = null
        override suspend fun stop(device: String?, assistantId: Long, conversationId: String) = stop
    }

    private val api = FakeApi()
    private fun user(id: String, text: String) = ChatMessage(id, "user", text)
    private fun reply(id: String, text: String) = ChatMessage(id, "assistant", text)
    private fun chat(vararg m: ChatMessage, running: Boolean = false, question: ChatQuestion? = null, id: String? = "c1") =
        AssistantsReply.Ok(ChatData(id, m.toList(), running, null, question))
    private val accepted = AssistantsReply.Ok(ChatSent("c1", true))
    private var ids = 0
    private fun newChat() = AssistantChat(1, "pc", api) { "r${++ids}" }

    @After fun tearDown() { L10n.locale = "zh-Hans" }

    // MARK: chat

    @Test fun pollsUntilTheTurnEndsAndNotAfter() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += accepted; c.draft = " q1 "; c.send()
        assertEquals("", c.draft)
        assertEquals(AssistantChat.Composer.busy, c.composer)
        assertTrue(c.polling)
        api.chats += chat(user("m3", "q1"), running = true)
        api.chats += chat(user("m3", "q1"), reply("m4", "hal"), running = true)
        api.chats += chat(reply("m4", "half, and the rest"))
        c.poll()
        assertEquals(6_000L, currentTime)
        assertTrue(api.chats.isEmpty())
        assertFalse(c.polling)
        assertNull(c.outgoing)
        assertEquals(listOf("q0", "a0", "q1", "half, and the rest"), c.messages.map { it.text })
        // An answer still growing is asked for again: always from the last question on.
        assertEquals(listOf(null to null, "c1" to "m1", "c1" to "m3", "c1" to "m3"), api.asked)
        assertEquals(AssistantChat.Composer.enabled, c.composer)
    }

    @Test fun keepsAskingShortlyWhenTheTurnHasNotStartedYet() = runTest {
        val c = newChat()
        api.chats += chat(id = null); c.refresh()
        assertTrue(c.showOpeners)
        api.sends += accepted; c.send("q1")
        api.chats += chat(); api.chats += chat(user("m1", "q1"), reply("m2", "a1"))
        c.poll()
        assertEquals(listOf("m1", "m2"), c.messages.map { it.id })
        assertFalse(c.polling)
    }

    @Test fun retryKeepsTheRequestId() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += AssistantsReply.Failed(); api.sends += accepted
        c.send("q1")
        assertEquals("personal.notSent", c.outgoing?.failed)
        assertFalse(c.polling)
        c.retry()
        assertEquals(listOf(Triple("r1", "c1", "q1"), Triple("r1", "c1", "q1")), api.sent)
        assertTrue(c.outgoing!!.accepted)
        assertNull(c.outgoing!!.failed)
    }

    @Test fun typingTheSameTextAgainIsARetryAndANewOneIsNot() = runTest {
        val c = newChat()
        api.chats += chat(id = null); c.refresh()
        repeat(3) { api.sends += AssistantsReply.Failed() }
        c.send("q1"); c.send("q1"); c.send("q2")
        assertEquals(listOf("r1", "r1", "r2"), api.sent.map { it.first })
    }

    @Test fun aSendWhoseAnswerWasLostIsNotShownTwice() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += AssistantsReply.Failed(); c.send("q1")
        api.chats += chat(user("m3", "q1"), running = true); c.refresh()
        assertNull(c.outgoing)
        assertEquals(listOf("m1", "m2", "m3"), c.messages.map { it.id })
        assertTrue(c.polling)
    }

    @Test fun busyFollowsTheRunningTurnThenAllowsTheSameMessage() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += AssistantsReply.Failed(AssistantsFailure.busy); c.send("q1")
        assertEquals("assistants.chat.busy", c.outgoing?.failed)
        assertEquals(AssistantChat.Composer.busy, c.composer)
        c.retry()
        assertEquals(1, api.sent.size)
        api.chats += chat(); c.poll()
        assertEquals(AssistantChat.Composer.enabled, c.composer)
        api.sends += accepted; c.retry()
        assertEquals(listOf("r1", "r1"), api.sent.map { it.first })
    }

    @Test fun rateLimitedStaysReadyToSendAgain() = runTest {
        val c = newChat()
        api.chats += chat(id = null); c.refresh()
        api.sends += AssistantsReply.Failed(AssistantsFailure.rateLimited); c.send("q1")
        assertEquals("error.rateLimited", c.outgoing?.failed)
        assertEquals(AssistantChat.Composer.enabled, c.composer)
        assertFalse(c.polling)
    }

    @Test fun anAnsweredQuestionGoesAwayAndPollingResumes() = runTest {
        val q = ChatQuestion("q1", "?", listOf(ChatOption("yes", "Y"), ChatOption("no", "N")))
        val c = newChat()
        api.chats += chat(user("m1", "q0"), question = q); c.refresh()
        assertFalse(c.polling)
        assertEquals(AssistantChat.Composer.enabled, c.composer)
        // Not taken: it looks at once whether the question still stands.
        api.chats += chat(user("m1", "q0"), question = q)
        api.answer = AssistantsReply.Ok(ChatDone(accepted = false)); c.answer("yes")
        assertTrue(api.chats.isEmpty())
        assertEquals("personal.notSent", c.answerFailed)
        assertEquals("q1", c.question?.id)
        api.answer = AssistantsReply.Ok(ChatDone(accepted = true)); c.answer("yes")
        assertNull(c.question)
        assertTrue(c.polling)
        // The computer may still list the question once; it is not shown again.
        api.chats += chat(user("m1", "q0"), running = true, question = q)
        api.chats += chat(user("m1", "q0"), reply("m2", "a0"))
        c.poll()
        assertNull(c.question)
        assertFalse(c.polling)
    }

    /** The card stays where it is, with what was chosen; the message that asked it slides in behind it without a repeat. */
    @Test fun anAnsweredCardStaysInPlace() = runTest {
        val text = "Every Monday.\nUp to $5.00 a month."
        val q = ChatQuestion("k1", text, listOf(ChatOption("approve", "Confirm"), ChatOption("cancel", "Cancel")))
        val c = newChat()
        api.chats += chat(user("5", "from now on"), question = q); c.refresh()
        assertEquals(listOf("5", "q-k1"), c.rows.map { it.id })
        assertNull((c.rows.last() as ChatRow.Question).chosen)
        c.answer("approve")
        assertEquals(listOf("5", "q-k1"), c.rows.map { it.id })
        assertEquals("approve", (c.rows.last() as ChatRow.Question).chosen?.id)
        // The computer has not written anything yet.
        api.chats += chat(running = true); c.refresh()
        assertEquals("5", api.asked.last().second)
        assertEquals(listOf("5", "q-k1"), c.rows.map { it.id })
        // As the walk showed it: the question comes back as a message of its own, then the result.
        api.chats += chat(reply("6", text), reply("7", "Set up.")); c.refresh()
        assertEquals(listOf("5", "q-k1", "7"), c.rows.map { it.id })
        // From now on it is history like the rest.
        api.chats += chat(user("8", "ok"), reply("9", "fine")); c.refresh()
        assertEquals("7", api.asked.last().second)
        assertEquals(listOf("5", "q-k1", "7", "8", "9"), c.rows.map { it.id })
        c.startNew()
        assertTrue(c.rows.isEmpty())
        L10n.locale = "zh-Hans"
        assertEquals(listOf("已确认", "已取消", "两份补充协议"), listOf(ChatOption("approve", "x"), ChatOption("cancel", "x"), ChatOption("o2", "两份补充协议")).map(::chosenText))
    }

    @Test fun aQuestionAfterSomeTextKeepsTheText() = runTest {
        val q = ChatQuestion("k1", "Which two?", listOf(ChatOption("o1", "A"), ChatOption("o2", "B")))
        val c = newChat()
        api.chats += chat(user("5", "compare"), reply("6", "There are three."), question = q); c.refresh()
        c.answer("o2")
        api.chats += chat(reply("6", "There are three.\n\n\nWhich two?"), user("7", "B"), running = true); c.refresh()
        assertEquals(listOf("5", "6", "q-k1", "7"), c.rows.map { it.id })
        assertEquals("There are three.", (c.rows[1] as ChatRow.Message).message.text)
    }

    /** The computer tells it differently: its own words stand, and the card goes. */
    @Test fun aCardTheHistoryDoesNotKnowGoesAway() = runTest {
        val c = newChat()
        api.chats += chat(user("5", "x"), question = ChatQuestion("k1", "Sure?", listOf(ChatOption("approve", "Y")))); c.refresh()
        c.answer("approve")
        api.chats += chat(reply("6", "Something else.")); c.refresh()
        assertEquals(listOf("5", "6"), c.rows.map { it.id })
    }

    /** What was said on the computer or another phone shows up while this page is only being looked at. */
    @Test fun looksForNewMessagesEveryFifteenSeconds() = runTest {
        val c = newChat()
        api.chats += chat(user("1", "q0"), reply("2", "a0")); c.refresh()
        val page = launch { c.watch() }
        api.chats += chat(user("3", "from the computer"), running = true)
        advanceTimeBy(14_999); runCurrent()
        assertEquals(1, api.asked.size)
        advanceTimeBy(1); runCurrent()
        assertEquals("c1" to "2", api.asked.last())
        assertEquals(listOf("1", "2", "3"), c.messages.map { it.id })
        assertTrue(c.running)
        // A turn is going on: every two seconds, then every fifteen again.
        api.chats += chat(reply("4", "a1"))
        advanceTimeBy(2_000); runCurrent()
        assertEquals("c1" to "3", api.asked.last())
        api.chats += chat()
        advanceTimeBy(14_999); runCurrent()
        assertEquals(3, api.asked.size)
        advanceTimeBy(1); runCurrent()
        assertEquals("c1" to "4", api.asked.last())
        page.cancel()
    }

    @Test fun anOpenQuestionSurvivesAMissedLook() = runTest {
        val c = newChat()
        api.chats += chat(user("1", "q0"), question = ChatQuestion("k1", "?", listOf(ChatOption("o1", "A")))); c.refresh()
        api.chats += AssistantsReply.Away(AWAY_OFFLINE); c.refresh()
        assertEquals("k1", c.question?.id)
        assertEquals(AWAY_OFFLINE, c.away)
    }

    @Test fun whatIsBeingReadIsShownWhileItWorks() = runTest {
        val c = newChat()
        api.chats += AssistantsReply.Ok(ChatData("c1", listOf(user("1", "q0")), running = true, activity = "正在读〈付款凭证.pdf〉")); c.refresh()
        assertTrue(c.working)
        assertEquals("正在读〈付款凭证.pdf〉", c.activity)
        api.chats += chat(user("1", "q0"), reply("2", "a0")); c.refresh()
        assertFalse(c.working); assertNull(c.activity)
    }

    /** Confirming in the conversation: the instruction is there when the other tab is read. */
    @Test fun aConfirmedInstructionIsListed() = runTest {
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); home.refresh()
        home.show(home.assistants.first())
        val area = home.open!!
        area.tasks.refresh()
        assertTrue(area.tasks.data!!.assignments.isEmpty())
        api.chats += chat(user("5", "from now on"), question = ChatQuestion("k1", "Sure?", listOf(ChatOption("approve", "Y"), ChatOption("cancel", "N")))); area.chat.refresh()
        area.chat.answer("approve")
        assertEquals("approve", api.answered)
        api.tasks = AssistantsReply.Ok(AssignmentsData(listOf(AssignmentItem(1, "List the key points"))))
        api.chats += chat(reply("6", "Sure?"), reply("7", "Set up.")); area.chat.refresh()
        area.tasks.refresh()
        assertEquals(listOf("List the key points"), area.tasks.data!!.assignments.map { it.title })
        assertFalse(area.chat.polling)
    }

    @Test fun stopEndsWhenTheComputerSaysSo() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), running = true); c.refresh()
        api.stop = AssistantsReply.Failed(AssistantsFailure.relayBusy); c.stop()
        assertEquals("assistants.relayBusy", c.stopFailed)
        assertFalse(c.stopping)
        api.stop = AssistantsReply.Ok(ChatDone(stopped = true)); c.stop()
        assertTrue(c.stopping)
        api.chats += chat(user("m1", "q0")); c.poll()
        assertFalse(c.stopping)
        assertFalse(c.polling)
        assertEquals(2_000L, currentTime)
    }

    @Test fun stoppingWhatJustFinishedIsNotAFailure() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), running = true); c.refresh()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0"))
        api.stop = AssistantsReply.Ok(ChatDone(stopped = false)); c.stop()
        assertNull(c.stopFailed); assertFalse(c.stopping); assertFalse(c.running)
        assertEquals(listOf("m1", "m2"), c.messages.map { it.id })
    }

    @Test fun aMessageThatWasNotTakenLooksAtOnce() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += AssistantsReply.Ok(ChatSent("c1", false)); api.chats += chat(user("m3", "q2"), running = true)
        c.send("q1")
        assertEquals("personal.notSent", c.outgoing?.failed)
        assertEquals("m3", c.messages.last().id)
        assertTrue(c.running)
    }

    /** The computer knows the id from another text: sent once more under a new one, and not a third time. */
    @Test fun aReusedRequestIdIsSentAgainUnderANewOne() = runTest {
        val reused = AssistantsReply.Ok(ChatSent("c0", false, "REQUEST_REUSED"))
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += reused; api.sends += accepted; c.send("q1")
        assertEquals(listOf(Triple("r1", "c1", "q1"), Triple("r2", "c1", "q1")), api.sent)
        assertEquals("r2", c.outgoing!!.requestId)
        assertTrue(c.outgoing!!.accepted)
        val d = newChat()
        api.chats += chat(user("m1", "q0")); d.refresh()
        api.sends += reused; api.sends += reused; api.chats += chat(user("m1", "q0")); d.send("q1")
        assertEquals(4, api.sent.size)
        assertEquals("personal.notSent", d.outgoing?.failed)
    }

    /** Taken, but the turn never started: the message says so after a minute and goes out again under the same id. */
    @Test fun aTakenMessageThatNeverArrivesCanBeSentAgain() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        api.sends += accepted; c.send("q1")
        repeat(30) { api.chats += chat() }; c.poll()
        assertEquals(60_000L, currentTime)
        assertEquals("personal.notSent", c.outgoing?.failed)
        assertEquals(AssistantChat.Composer.enabled, c.composer)
        api.sends += accepted; c.retry()
        assertEquals(listOf("r1", "r1"), api.sent.map { it.first })
    }

    /** Known from a full reading; a partial one does not take it back. */
    @Test fun earlierMessagesLeftOut() = runTest {
        val c = newChat()
        api.chats += AssistantsReply.Ok(ChatData("c1", listOf(user("m1", "q0"), reply("m2", "a0")), truncated = true)); c.refresh()
        assertTrue(c.earlier)
        api.chats += chat(); c.refresh()
        assertTrue(c.earlier)
        c.startNew()
        assertFalse(c.earlier)
    }

    @Test fun aNewMessageClearsTheLastFailure() = runTest {
        val c = newChat()
        val failed = AssistantsReply.Ok(ChatData("c1", listOf(user("m1", "q0")), failure = ChatFailure("NO_BALANCE", "x")))
        api.chats += failed; c.refresh()
        assertEquals(FailureLine("assistants.chat.noBalance", null), failureLine(c.lastFailure))
        api.sends += accepted; c.send("q1")
        assertNull(c.lastFailure)
        // The computer may still report the turn before.
        api.chats += failed; c.refresh()
        assertNull(c.lastFailure)
    }

    @Test fun oneMissedAnswerDoesNotEndTheTurnButFiveDo() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), running = true); c.refresh()
        api.chats += AssistantsReply.Away(AWAY_OFFLINE); c.refresh()
        assertNull(c.away)
        assertTrue(c.polling)
        api.chats += chat(user("m1", "q0"), running = true); c.refresh()
        repeat(5) { api.chats += AssistantsReply.Away(AWAY_OFFLINE) }
        c.poll()
        assertEquals(AWAY_OFFLINE, c.away)
        assertEquals(AssistantChat.Composer.disabled, c.composer)
        assertEquals(listOf("m1"), c.messages.map { it.id })
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        assertNull(c.away)
        assertEquals(AssistantChat.Composer.enabled, c.composer)
    }

    @Test fun aNewChatDoesNotBringTheLastOneBack() = runTest {
        val c = newChat()
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); c.refresh()
        c.startNew()
        assertTrue(c.showOpeners)
        c.refresh()
        assertEquals(1, api.asked.size)
        api.sends += AssistantsReply.Ok(ChatSent("c2", true)); c.send("q1")
        assertEquals(Triple("r1", null, "q1"), api.sent.single())
        api.chats += chat(user("n1", "q1"), reply("n2", "a1"), id = "c2"); c.poll()
        assertEquals("c2" to null, api.asked.last())
        assertEquals(listOf("n1", "n2"), c.messages.map { it.id })
    }

    @Test fun nothingIsSentBeforeTheConversationIsKnown() = runTest {
        val c = newChat()
        api.chats += AssistantsReply.Failed(); c.refresh()
        assertEquals("assistants.loadFailed", c.failed)
        c.send("q1")
        assertTrue(api.sent.isEmpty())
    }

    // MARK: decisions

    private fun entry(id: Long, decision: String = "PENDING", revision: JsonObject? = null) = InboxEntry(id, 1, "P", "T$id", decision = decision, revisionProposal = revision, did = "secret")
    private suspend fun decisions(vararg entries: InboxEntry): Pair<AssistantDecisions, AssistantsHome> {
        api.inbox = { AssistantsReply.Ok(InboxData(entries.size, entries.toList())) }
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); home.refresh()
        return AssistantDecisions(1, "pc", api, home).also { it.refresh() } to home
    }

    @Test fun acceptShowsAtOnceAndLeavesTheList() = runTest {
        val (d, home) = decisions(*arrayOf(entry(1), entry(2)))
        val answer = CompletableDeferred<AssistantsReply<EntryData>>()
        api.decide = { _, _ -> answer.await() }
        api.entry = { AssistantsReply.Ok(EntryData(entry(1))) }
        d.open(d.entries.first())
        val work = launch { d.decide(d.opened!!, EntryAction.accept) }
        runCurrent()
        assertEquals("ACCEPTED", d.opened?.decision)
        assertEquals(listOf(2L), d.entries.map { it.id })
        assertEquals(1, d.pending)
        assertEquals(2, home.badge)
        // A second tap, and a refresh with the old list, change nothing meanwhile.
        d.decide(entry(1), EntryAction.ignore); d.refresh()
        assertEquals(listOf(2L), d.entries.map { it.id })
        api.inbox = { AssistantsReply.Ok(InboxData(1, listOf(entry(2)))) }
        api.list = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "A", null, 1)), 2)) }
        answer.complete(AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"), 2))); work.join()
        assertEquals("ACCEPTED", d.opened?.decision)
        assertEquals(emptyMap<Long, String>(), d.errors)
        assertEquals(emptyList<EntryAction>(), actionsOf(d.opened!!))
        assertEquals(1, d.pending)
        assertEquals(2, home.badge)
    }

    /** Two at once: the one that fails comes back, the one that went through stays decided, and no count jumps meanwhile. */
    @Test fun oneOnItsWayLeavesTheOthersToBeDecided() = runTest {
        val (d, home) = decisions(*arrayOf(entry(1), entry(2), entry(3)))
        val answers = mapOf(1L to CompletableDeferred<AssistantsReply<EntryData>>(), 2L to CompletableDeferred())
        api.decide = { id, _ -> answers.getValue(id).await() }
        val one = launch { d.decide(d.entries[0], EntryAction.accept) }; runCurrent()
        val two = launch { d.decide(d.entries.first { it.id == 2L }, EntryAction.accept) }; runCurrent()
        assertEquals(setOf(1L, 2L), d.deciding)
        assertEquals(listOf(3L), d.entries.map { it.id })
        assertEquals(1, home.badge)
        // The computer still has the old counts.
        home.refresh()
        assertEquals(1, home.badge)
        answers.getValue(2).complete(AssistantsReply.Ok(EntryData(entry(2, "ACCEPTED"), 1))); two.join()
        assertEquals(setOf(1L), d.deciding)
        assertEquals(listOf(3L), d.entries.map { it.id })
        assertEquals(1, home.badge)
        api.inbox = { AssistantsReply.Ok(InboxData(2, listOf(entry(1), entry(3)))) }
        api.list = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "A", null, 2)), 2)) }
        answers.getValue(1).complete(AssistantsReply.Failed()); one.join()
        assertEquals(listOf(1L, 3L), d.entries.map { it.id })
        assertEquals(mapOf(1L to "assistants.saveFailed"), d.errors)
        assertEquals(emptySet<Long>(), d.deciding)
        assertEquals(2, home.badge)
    }

    @Test fun aRejectedAcceptIsPutBack() = runTest {
        val (d, home) = decisions(*arrayOf(entry(1), entry(2)))
        api.entry = { AssistantsReply.Ok(EntryData(entry(1))) }
        d.open(d.entries.first()); d.decide(d.opened!!, EntryAction.accept)
        assertEquals("PENDING", d.opened?.decision)
        assertEquals(mapOf(1L to "assistants.saveFailed"), d.errors)
        assertEquals(listOf(1L, 2L), d.entries.map { it.id })
        assertEquals(2, d.pending)
        assertEquals(3, home.badge)
        assertEquals(emptySet<Long>(), d.deciding)
    }

    @Test fun anAcceptWhoseAnswerWasLostStandsIfTheComputerTookIt() = runTest {
        val (d, _) = decisions(*arrayOf(entry(1)))
        api.entry = { AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"))) }
        api.decide = { _, _ -> api.inbox = { AssistantsReply.Ok(InboxData(0)) }; AssistantsReply.Failed() }
        d.decide(d.entries.first(), EntryAction.accept)
        assertEquals(emptyMap<Long, String>(), d.errors)
        assertTrue(d.entries.isEmpty())
        assertNull(d.pending)
    }

    @Test fun ignoredStaysInPlaceAndComesBack() = runTest {
        val (d, home) = decisions(*arrayOf(entry(1), entry(2), entry(3)))
        api.decide = { id, to ->
            api.inbox = { AssistantsReply.Ok(if (to == "IGNORED") InboxData(2, listOf(entry(1), entry(3))) else InboxData(3, listOf(entry(1), entry(2), entry(3)))) }
            AssistantsReply.Ok(EntryData(entry(id, to), if (to == "IGNORED") 2 else 3))
        }
        d.decide(d.entries[1], EntryAction.ignore)
        assertEquals(listOf(1L, 2L, 3L), d.entries.map { it.id })
        assertEquals("assistants.entry.ignored", statusKey(d.entries[1]))
        assertEquals(2, d.pending)
        d.decide(d.entries[1], EntryAction.undo)
        assertEquals("PENDING", d.entries[1].decision)
        assertEquals(3, d.pending)
        assertEquals(3, home.badge)
    }

    @Test fun aProposedRevisionCannotBeAcceptedHere() = runTest {
        val (d, _) = decisions(*arrayOf(entry(1, revision = buildJsonObject { put("editCount", 1) })))
        var called = false
        api.decide = { _, _ -> called = true; AssistantsReply.Failed() }
        assertTrue(opensOnDesktop(d.entries.first()))
        d.decide(d.entries.first(), EntryAction.accept)
        assertFalse(called)
        assertEquals("PENDING", d.entries.first().decision)
    }

    /** The instruction's mode alone does not keep Accept off: this run may have written a draft all the same. */
    @Test fun aDraftFromARevisionInstructionCanBeAccepted() {
        val e = AssistantsService.json.decodeFromString(InboxEntry.serializer(), """{"id":1,"outputMode":"PROPOSE_REVISION","revisionProposal":null}""")
        assertEquals(listOf(EntryAction.accept, EntryAction.ignore), actionsOf(e))
        assertFalse(opensOnDesktop(e))
    }

    /** Ids are only unique on one computer. */
    @Test fun anotherComputersCountsAndPagesAreLeftAlone() = runTest {
        val (d, home) = decisions(entry(1))
        home.show(home.assistants.first()); val first = home.open; home.close()
        api.list = { AssistantsReply.Ok(AssistantsData("laptop", listOf(AssistantSummary(1, "L", null, 5)), 5)) }
        home.refresh()
        val seen = mutableListOf<Int?>()
        api.decide = { _, _ -> seen += home.badge; AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"), 0)) }
        api.inbox = { AssistantsReply.Ok(InboxData(0)) }
        d.decide(d.entries.first(), EntryAction.accept)
        assertEquals(listOf<Int?>(5), seen)
        assertEquals(5, home.badge)
        home.show(home.assistants.first())
        assertEquals("laptop", home.open!!.device)
        assertNotSame(first, home.open)
        assertEquals("The open page keeps its own name", "A", first!!.name)
    }

    /** With the computer away that is what there is to say, not that the decision "wasn't saved". */
    @Test fun aDecisionWhileTheComputerIsAwaySaysSo() = runTest {
        val (d, home) = decisions(entry(1), entry(2))
        api.decide = { _, _ -> AssistantsReply.Away(AWAY_OFFLINE) }
        api.entry = { AssistantsReply.Away(AWAY_OFFLINE) }; api.inbox = { AssistantsReply.Away(AWAY_OFFLINE) }; api.list = { AssistantsReply.Away(AWAY_OFFLINE) }
        d.decide(d.entries.first(), EntryAction.accept)
        assertEquals(emptyMap<Long, String>(), d.errors)
        assertEquals(AWAY_OFFLINE, d.pane.away)
        assertEquals(listOf("PENDING", "PENDING"), d.entries.map { it.decision })
        assertTrue(home.dimmed)
    }

    @Test fun aDecisionThatTimedOutStandsIfTheComputerTookIt() = runTest {
        val (d, home) = decisions(entry(1), entry(2))
        api.decide = { _, _ ->
            api.inbox = { AssistantsReply.Ok(InboxData(1, listOf(entry(2)))) }
            api.list = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "A", null, 1)), 2)) }
            AssistantsReply.Away(AWAY_OFFLINE)
        }
        api.entry = { AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"))) }
        d.decide(d.entries.first(), EntryAction.accept)
        assertEquals(emptyMap<Long, String>(), d.errors); assertNull(d.pane.away)
        assertEquals(listOf(2L), d.entries.map { it.id })
        assertEquals(2, home.badge)
    }

    @Test fun otherAssistantsEntriesAreLeftOut() = runTest {
        val (d, _) = decisions(*arrayOf(entry(1), entry(2).copy(assistantId = 9)))
        assertEquals(listOf(1L), d.entries.map { it.id })
    }

    // MARK: list, badge, pages

    @Test fun offlineGreysWhatIsKnownWithoutCounts() = runTest {
        val (d, home) = decisions(entry(1))
        api.list = { AssistantsReply.Away(AWAY_OFFLINE) }; api.inbox = { AssistantsReply.Away(AWAY_OFFLINE) }
        home.refresh(); d.refresh()
        assertTrue(home.dimmed)
        assertEquals(listOf("A", "B"), home.assistants.map { it.name })
        assertNull(home.badge)
        assertNull(d.pending)
        var called = false
        api.decide = { _, _ -> called = true; AssistantsReply.Failed() }
        d.decide(d.entries.first(), EntryAction.accept)
        assertFalse(called)
        // A new process knows nothing: only the sentence.
        val next = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); next.refresh()
        assertTrue(next.assistants.isEmpty())
        assertFalse(next.dimmed)
        assertEquals(AWAY_OFFLINE, next.away)
    }

    /** With two computers on, the one that worked is asked again; when it is away, whichever the cloud finds. */
    @Test fun theListAsksTheSameComputerAgain() = runTest {
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); home.refresh(); home.refresh()
        assertEquals(listOf(null, "pc"), api.listed)
        val replies = ArrayDeque<AssistantsReply<AssistantsData>>(); api.list = { replies.removeFirst() }
        fun laptop() = AssistantsReply.Ok(AssistantsData("laptop", listOf(AssistantSummary(1, "L")), 0))
        // Neither answers: what is said is about the computer on screen, which stays, dimmed.
        api.listed.clear(); replies += AssistantsReply.Away(AWAY_OFFLINE); replies += AssistantsReply.Away(AWAY_OUTDATED); home.refresh()
        assertEquals(listOf("pc", null), api.listed)
        assertEquals(AWAY_OFFLINE, home.away)
        assertTrue(home.dimmed)
        replies += AssistantsReply.Away(AWAY_OFFLINE); replies += laptop(); home.refresh()
        assertEquals(listOf("L"), home.assistants.map { it.name })
        assertNull(home.away)
        // The account no longer has that computer.
        api.listed.clear(); replies += AssistantsReply.Away(AWAY_NO_DESKTOP); replies += AssistantsReply.Away(AWAY_OFFLINE); home.refresh()
        assertEquals(listOf("laptop", null), api.listed)
        assertEquals(AWAY_OFFLINE, home.away)
        // A failed request says nothing about where the computer is.
        api.listed.clear(); replies += AssistantsReply.Failed(); home.refresh()
        assertEquals(listOf("laptop"), api.listed)
    }

    @Test fun aComputerThatIsTooOldLeavesOnlyTheSentence() = runTest {
        val (d, home) = decisions(entry(1))
        api.list = { AssistantsReply.Away(AWAY_OUTDATED) }; api.inbox = { AssistantsReply.Away(AWAY_OUTDATED) }
        home.refresh(); d.refresh()
        assertTrue(home.assistants.isEmpty()); assertTrue(d.entries.isEmpty())
        assertEquals(AWAY_OUTDATED, home.away)
    }

    @Test fun switchedOffHidesTheAreaAndAFailureDoesNotBringItBack() = runTest {
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); home.refresh()
        home.show(home.assistants.first())
        api.list = { AssistantsReply.Disabled }; home.refresh()
        assertTrue(home.hidden)
        assertNull(home.open)
        assertNull(home.badge)
        api.list = { AssistantsReply.Failed() }; home.refresh()
        assertTrue(home.hidden)
        api.list = { AssistantsReply.Ok(AssistantsData()) }; home.refresh()
        assertFalse(home.hidden)
    }

    /** Going back, or to another tab, keeps the draft, the message that was not sent, and the tab of the page. */
    @Test fun aPageIsKeptWhileTheSessionLasts() = runTest {
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext)); home.refresh()
        home.show(home.assistants.first())
        val area = home.open!!
        api.chats += chat(user("m1", "q0"), reply("m2", "a0")); area.chat.refresh()
        api.sends += AssistantsReply.Failed(); area.chat.send("q1")
        area.chat.draft = "half a sent"
        area.tab = AssistantTab.decisions
        area.decisions.open(entry(1))
        home.close()
        assertNull(home.open)
        home.show(home.assistants.first())
        assertSame(area, home.open)
        assertEquals("half a sent", home.open!!.chat.draft)
        assertEquals("personal.notSent", home.open!!.chat.outgoing?.failed)
        assertEquals(AssistantTab.decisions, home.open!!.tab)
        assertNull("The page opens, not the report that was over it", home.open!!.decisions.opened)
        home.show(home.assistants.last())
        assertEquals("", home.open!!.chat.draft)
        // Renamed on the computer: the kept page follows.
        api.list = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "New")), 0)) }; home.refresh()
        assertEquals("New", area.name)
    }

    @Test fun aDeletedAssistantReturnsToTheList() = runTest {
        val gone = AssistantsReply.Failed(AssistantsFailure.gone)
        val asks = listOf<suspend (AssistantArea) -> Unit>({ api.chats += gone; it.chat.refresh() }, { api.tasks = gone; it.tasks.refresh() }, { api.inbox = { gone }; it.decisions.refresh() })
        val list = api.list
        for (ask in asks) {
            api.list = list
            val home = AssistantsHome(api, this); home.refresh()
            var asked = false
            api.list = { asked = true; AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(2, "B", "ink:B", 1)), 1)) }
            home.show(home.assistants.first())
            ask(home.open!!)
            assertNull(home.open)
            assertTrue(home.gone)
            assertEquals("Without waiting for the list", listOf("B"), home.assistants.map { it.name })
            runCurrent()
            assertTrue(asked)
            assertEquals(1, home.badge)
            home.show(home.assistants.first())
            assertFalse(home.gone)
        }
    }

    @Test fun onlyOneRequestAtATime() = runTest {
        var lists = 0; val answer = CompletableDeferred<Unit>(); val list = api.list
        api.list = { lists++; answer.await(); list() }
        val home = AssistantsHome(api, CoroutineScope(EmptyCoroutineContext))
        val both = listOf(launch { home.refresh() }, launch { home.refresh() })
        runCurrent(); answer.complete(Unit); both.forEach { it.join() }
        assertEquals(1, lists)
        assertEquals(2, home.assistants.size)
        home.refresh()
        assertEquals("The next one asks again", 2, lists)
        val c = newChat()
        api.chats += chat(user("m1", "q0")); val hold = CompletableDeferred<Unit>(); api.beforeChat = { hold.await() }
        val two = listOf(launch { c.refresh() }, launch { c.refresh() })
        runCurrent(); hold.complete(Unit); two.forEach { it.join() }
        assertEquals(1, api.asked.size)
        assertTrue(c.loaded)
    }

    // MARK: text

    @Test fun datesAndTimesFollowTheLanguage() {
        val t = AssignmentTrigger("DATE_APPROACHING", targetDate = "2027-01-15", leadDays = 3, targetLabel = "X")
        L10n.locale = "en"
        assertEquals("3 days before Jan 15, 2027 (X)", triggerLine(t)!!.text(Locale.US))
        assertEquals("On Jan 15, 2027", triggerLine(t.copy(leadDays = 0, targetLabel = null))!!.text(Locale.US))
        assertEquals("Every Monday at 9:00 AM", triggerLine(AssignmentTrigger("SCHEDULE", "WEEKLY", 1, "09:00"))!!.text(Locale.US).replace('\u202f', ' '))
        assertNull(triggerLine(AssignmentTrigger("SOMETHING_NEW")))
        L10n.locale = "ar"
        assertTrue(CostLine("assistants.cost.about", "¥0.48").text().contains("\u2066¥0.48\u2069"))
        assertEquals("\u2066¥0.21\u2069", CostLine(null, "¥0.21").text())
        // A report's date is written like a trigger's.
        assertEquals("Jan 15, 2027, 9:32 AM", finishedText("2027-01-15T09:32:10.482913", Locale.US)!!.replace('\u202f', ' '))
        assertEquals("2027年1月15日 09:32", finishedText("2027-01-15T09:32", Locale.SIMPLIFIED_CHINESE))
    }

    /** The rule as set, then whose clock it is; no second time and no zone. */
    @Test fun aTriggerSaysWhenItsTimeIsTheComputers() {
        val weekly = AssignmentItem(1, trigger = AssignmentTrigger("SCHEDULE", "WEEKLY", 1, "09:00"), nextFireAt = "2026-12-28T01:00:00Z")
        fun said(a: AssignmentItem, zone: String, locale: Locale) = triggerText(a, locale, ZoneId.of(zone))!!.replace('\u202f', ' ')
        fun whole(note: String) = note.toList().joinToString("\u2060")
        L10n.locale = "en"
        assertEquals("Every Monday at 9:00 AM", said(weekly, "Asia/Shanghai", Locale.US))
        assertEquals("Every Monday at 9:00 AM (time\u00a0on\u00a0your\u00a0computer)", said(weekly, "America/Los_Angeles", Locale.US))
        assertEquals("Every Monday at 9:00 AM", said(weekly.copy(nextFireAt = null), "Asia/Tokyo", Locale.US))
        L10n.locale = "zh-Hans"
        assertEquals("每周一 09:00", said(weekly, "Asia/Shanghai", Locale.SIMPLIFIED_CHINESE))
        assertEquals("每周一 09:00" + whole("（电脑上的时间）"), said(weekly, "Asia/Tokyo", Locale.SIMPLIFIED_CHINESE))
        val date = weekly.copy(trigger = AssignmentTrigger("DATE_APPROACHING", targetDate = "2027-01-15", leadDays = 3), nextFireAt = "2027-01-12T01:00:00Z")
        assertEquals("2027年1月15日前 3 天", said(date, "Asia/Shanghai", Locale.SIMPLIFIED_CHINESE))
        assertEquals("2027年1月15日前 3 天", said(date, "Asia/Tokyo", Locale.SIMPLIFIED_CHINESE))
        // A letter keeps its marks.
        L10n.locale = "th"
        assertTrue(said(weekly, "Asia/Tokyo", Locale.US).endsWith(" (" + "เวลาบนคอม".toList().joinToString("") { "\u2060$it" } + "\u2060พิ\u2060ว\u2060เ\u2060ต\u2060อ\u2060ร์)"))
    }

    /** The day on the phone, not the day in UTC. */
    @Test fun finishedTimeIsDrawnInThePhonesZone() {
        for ((zone, want) in mapOf("Asia/Shanghai" to "Dec 18, 2026, 9:00 AM", "America/Los_Angeles" to "Dec 17, 2026, 5:00 PM", "Asia/Kolkata" to "Dec 18, 2026, 6:30 AM"))
            assertEquals(zone, want, finishedText("2026-12-18T01:00:00Z", Locale.US, ZoneId.of(zone))!!.replace('\u202f', ' '))
    }

    /** A date without a time is the same day everywhere, also where that day has no midnight (Cairo, 30 April 2027). */
    @Test fun datesDoNotMoveWithTheZone() {
        val before = TimeZone.getDefault()
        L10n.locale = "en"
        try {
            for (zone in listOf("Asia/Shanghai", "America/Los_Angeles", "Asia/Kolkata", "Pacific/Kiritimati", "Pacific/Pago_Pago", "Africa/Cairo")) {
                TimeZone.setDefault(TimeZone.getTimeZone(zone))
                for ((raw, day) in mapOf("2027-01-15" to "Jan 15, 2027", "2027-04-30" to "Apr 30, 2027"))
                    assertEquals(zone, "On $day", triggerLine(AssignmentTrigger("DATE_APPROACHING", targetDate = raw))!!.text(Locale.US))
            }
        } finally { TimeZone.setDefault(before) }
    }
}
