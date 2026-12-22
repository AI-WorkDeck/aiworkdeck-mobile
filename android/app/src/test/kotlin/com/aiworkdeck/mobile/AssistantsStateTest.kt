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
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.*
import org.junit.Test
import java.util.Locale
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
        override suspend fun list() = list.invoke()
        override suspend fun tasks(device: String?, assistantId: Long) = tasks
        override suspend fun inbox(device: String?, assistantId: Long) = inbox.invoke()
        override suspend fun entry(device: String?, id: Long) = entry.invoke(id)
        override suspend fun decide(device: String?, id: Long, decision: String) = decide.invoke(id, decision)
        override suspend fun chat(device: String?, assistantId: Long, conversationId: String?, after: String?): AssistantsReply<ChatData> { asked += conversationId to after; beforeChat(); return chats.removeFirst() }
        override suspend fun send(device: String?, assistantId: Long, requestId: String, conversationId: String?, text: String): AssistantsReply<ChatSent> { sent += Triple(requestId, conversationId, text); return sends.removeFirst() }
        override suspend fun answer(device: String?, assistantId: Long, conversationId: String, questionId: String, optionId: String) = answer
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
        d.decide(entry(2), EntryAction.ignore); d.refresh()
        assertEquals(listOf(2L), d.entries.map { it.id })
        api.inbox = { AssistantsReply.Ok(InboxData(1, listOf(entry(2)))) }
        api.list = { AssistantsReply.Ok(AssistantsData("pc", listOf(AssistantSummary(1, "A", null, 1)), 2)) }
        answer.complete(AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"), 2))); work.join()
        assertEquals("ACCEPTED", d.opened?.decision)
        assertNull(d.error)
        assertEquals(emptyList<EntryAction>(), actionsOf(d.opened!!))
        assertEquals(1, d.pending)
        assertEquals(2, home.badge)
    }

    @Test fun aRejectedAcceptIsPutBack() = runTest {
        val (d, home) = decisions(*arrayOf(entry(1), entry(2)))
        api.entry = { AssistantsReply.Ok(EntryData(entry(1))) }
        d.open(d.entries.first()); d.decide(d.opened!!, EntryAction.accept)
        assertEquals("PENDING", d.opened?.decision)
        assertEquals("assistants.saveFailed", d.error)
        assertEquals(listOf(1L, 2L), d.entries.map { it.id })
        assertEquals(2, d.pending)
        assertEquals(3, home.badge)
        assertNull(d.deciding)
    }

    @Test fun anAcceptWhoseAnswerWasLostStandsIfTheComputerTookIt() = runTest {
        val (d, _) = decisions(*arrayOf(entry(1)))
        api.entry = { AssistantsReply.Ok(EntryData(entry(1, "ACCEPTED"))) }
        api.decide = { _, _ -> api.inbox = { AssistantsReply.Ok(InboxData(0)) }; AssistantsReply.Failed() }
        d.decide(d.entries.first(), EntryAction.accept)
        assertNull(d.error)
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
        assertNull(d.error)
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
        assertNull(d.error); assertNull(d.pane.away)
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
}
