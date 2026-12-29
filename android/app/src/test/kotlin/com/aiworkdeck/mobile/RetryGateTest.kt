// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.features.queue.queueDetailLines
import com.aiworkdeck.mobile.features.queue.queueTitle
import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.RetryPlan
import com.aiworkdeck.mobile.services.UploadAccount
import com.aiworkdeck.mobile.services.UploadHold
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** dev-board#2949: the user confirms where a client's file goes by the account's name, so there is no confirming without one. */
class RetryGateTest {
    private val legacy = RetryPlan(UploadAccount("binding-a", "session-a"), listOf("mine"), listOf("old"), listOf("Matter" to 2), 0, 0)
    private val own = legacy.copy(needsConfirmation = emptyList())
    private fun user(displayName: String, username: String = "") = AccountUser(7, username, displayName)

    private var account: AccountUser? = null
    private var answer: suspend () -> AccountUser? = { null }
    private var fetches = 0
    private var next = legacy
    private var planning: suspend () -> RetryPlan = { next }
    private val sent = mutableListOf<Pair<RetryPlan, Boolean>>()
    private val said = mutableListOf<String>()
    private val gate = RetryGate({ account }, { fetches++; answer() }, { planning() }, { plan, confirmed -> sent += plan to confirmed })

    private suspend fun retry(ids: Set<String>? = setOf("old")): Throwable? =
        runCatching { gate.retry(ids) { said += it } }.exceptionOrNull()
    private suspend fun confirm(prompt: RetryPrompt): Throwable? = runCatching { gate.confirm(prompt) }.exceptionOrNull()

    @Test fun theNameIsFetchedBeforeAsking() = runBlocking {
        answer = { user("林嘉禾") }
        assertNull(retry())
        val prompt = gate.prompt.value!!
        assertEquals(tr("queue.confirmOne.text", mapOf("account" to "林嘉禾", "project" to "Matter")), prompt.text)
        assertTrue(sent.isEmpty())
        assertNull(confirm(prompt))
        assertEquals(listOf(legacy to true), sent)
        assertNull(gate.prompt.value)
    }

    @Test fun retryAllNamesTheFetchedAccountToo() = runBlocking {
        answer = { user("林嘉禾") }
        retry(null)
        assertEquals(tr("queue.confirmAll.title", mapOf("count" to "2", "account" to "林嘉禾")), gate.prompt.value?.title)
    }

    @Test fun withoutANameThereIsNothingToConfirmAndTheUserIsTold() = runBlocking {
        for (unnamed in listOf(null, user(" ", " "))) {
            answer = { unnamed }
            val e = retry()
            assertTrue("$e", e is ApiError)
            assertEquals(tr("queue.accountUnverified"), e!!.message)
            assertNull(gate.prompt.value)
        }
        assertTrue(sent.isEmpty())
    }

    @Test fun anEmptyDisplayNameFallsBackToTheUsername() = runBlocking {
        account = user("  ", " 13800007301 ")
        retry()
        assertEquals("13800007301", gate.prompt.value?.account)
        assertEquals("a name that is already here is not asked for again", 0, fetches)
    }

    @Test fun confirmingRefusesAPromptWithoutAName() = runBlocking {
        account = user("林嘉禾")
        retry()
        assertTrue(confirm(gate.prompt.value!!.copy(account = " ")) is ApiError)
        assertTrue(sent.isEmpty())
    }

    @Test fun anotherAccountVoidsTheOpenPrompt() = runBlocking {
        account = user("林嘉禾")
        retry()
        val old = gate.prompt.value!!
        account = user("另一人")
        gate.accountChanged()
        assertNull(gate.prompt.value)
        assertEquals(tr("queue.retryAccountChanged"), confirm(old)?.message)
        assertTrue(sent.isEmpty())
        // Asking again names the new account.
        retry()
        assertEquals("另一人", gate.prompt.value?.account)
    }

    @Test fun anAccountChangeWhileTheNameIsFetchedShowsNothing() = runBlocking {
        val name = CompletableDeferred<AccountUser?>()
        answer = { name.await() }
        val asking = launch(start = CoroutineStart.UNDISPATCHED) { retry() }
        gate.accountChanged()
        name.complete(user("林嘉禾"))
        asking.join()
        assertNull(gate.prompt.value)
        assertTrue(sent.isEmpty() && said.isEmpty())
    }

    @Test fun leavingThePageWhileTheNameIsFetchedShowsNothingLater() = runBlocking {
        val name = CompletableDeferred<AccountUser?>()
        answer = { name.await() }
        val asking = launch(start = CoroutineStart.UNDISPATCHED) { retry() }
        gate.dismiss()
        name.complete(user("林嘉禾"))
        asking.join()
        assertNull(gate.prompt.value)
    }

    /** Review S1: the account changed, or the page closed, while the captures were being chosen. */
    @Test fun aPlanThatArrivesAfterTheAccountOrThePageIsGoneSaysAndSendsNothing() = runBlocking {
        for (gone in listOf<() -> Unit>({ gate.accountChanged() }, { gate.dismiss() })) for (late in listOf(own.copy(skippedOtherAccount = 1), legacy)) {
            account = user("林嘉禾")
            val chosen = CompletableDeferred<RetryPlan>()
            planning = { chosen.await() }
            var error: Throwable? = null
            val asking = launch(start = CoroutineStart.UNDISPATCHED) { error = retry(null) }
            gone()
            chosen.complete(late)
            asking.join()
            assertEquals(emptyList<String>(), said)
            assertTrue("sent $sent", sent.isEmpty())
            assertNull(gate.prompt.value)
            assertNull(error)
        }
    }

    @Test fun aFailureNobodyWaitsForIsNotReported() = runBlocking {
        val chosen = CompletableDeferred<RetryPlan>()
        planning = { chosen.await() }
        var error: Throwable? = null
        val asking = launch(start = CoroutineStart.UNDISPATCHED) { error = retry(null) }
        gate.dismiss()
        chosen.completeExceptionally(ApiError(1, "offline"))
        asking.join()
        assertNull(error)
    }

    @Test fun twoTapsAskOnce() = runBlocking {
        account = user("林嘉禾")
        val first = CompletableDeferred<RetryPlan>()
        planning = { first.await() }
        val asking = launch(start = CoroutineStart.UNDISPATCHED) { retry(null) }
        planning = { own }
        retry(null)
        first.complete(legacy)
        asking.join()
        assertNull(gate.prompt.value)
        assertEquals(listOf(own to false), sent)
    }

    @Test fun ownCapturesGoOutWithoutAsking() = runBlocking {
        next = own
        assertNull(retry())
        assertEquals(listOf(own to false), sent)
        assertEquals(0, fetches)
        assertNull(gate.prompt.value)
    }

    /** The detail page and the row said "uploading" about a capture that was not being sent. */
    @Test fun aHeldCaptureIsNotTitledUploading() {
        val item = TestItems.make(TransferState.waiting, RelayProject(deviceId = "dev-1", deviceName = null, key = "7", name = "Matter"))
        for (hold in UploadHold.entries) {
            assertEquals(listOf(tr("where.waiting")), queueDetailLines(item, hold))
            assertEquals(tr("where.waiting"), queueTitle(item, hold))
        }
        assertEquals(listOf(TransferState.waiting.detail, TransferState.waiting.whereItIs), queueDetailLines(item, null))
        assertEquals(TransferState.waiting.caption, queueTitle(item, null))
        val failed = TestItems.make(TransferState.failed, item.project)
        assertEquals(TransferState.failed.detail, queueDetailLines(failed, UploadHold.confirmAccount).first())
        assertFalse(TransferState.waiting.detail == tr("where.waiting"))
        assertNotNull(item.project)
    }
}
