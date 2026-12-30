// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.design.tr
import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.RetryPlan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** What the user is asked before captures without a recorded account go out; [account] is the name they confirm. */
data class RetryPrompt(val plan: RetryPlan, val account: String, val generation: Int, val title: String, val text: String)

/** The name a person recognises the account by, or null when there is none to show. */
internal fun accountName(user: AccountUser?): String? =
    user?.let { it.displayName.trim().ifEmpty { it.username.trim() } }?.ifEmpty { null }

/**
 * Retries of the upload queue. The user confirms by the account's name where a client's files go (dev-board#2949), so
 * without a name nothing can be confirmed, and a prompt is void once another account signs in or this one signs out.
 * Main thread only.
 */
class RetryGate(
    private val account: () -> AccountUser?,
    private val fetchAccount: suspend () -> AccountUser?,
    private val plan: suspend (Set<String>?) -> RetryPlan,
    private val send: suspend (RetryPlan, Boolean) -> Unit,
) {
    private val _prompt = MutableStateFlow<RetryPrompt?>(null)
    val prompt: StateFlow<RetryPrompt?> = _prompt.asStateFlow()

    /** Which sign-in this is. */
    private var generation = 0
    /** The latest retry; leaving the page or changing the account drops the one that is still being prepared. */
    private var request = 0

    suspend fun retry(ids: Set<String>?, say: (String) -> Unit) {
        val asked = ++request
        try { prepare(asked, ids, say) }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { if (asked == request) throw e } // nobody is waiting for this one any more
    }

    private suspend fun prepare(asked: Int, ids: Set<String>?, say: (String) -> Unit) {
        val plan = plan(ids)
        if (asked != request) return
        if (plan.needsConfirmation.isNotEmpty()) {
            val name = accountName(account()) ?: accountName(fetchAccount())
            if (asked != request) return
            if (name == null) throw ApiError(1, tr("queue.accountUnverified"))
            _prompt.value = ask(plan, name, generation, single = ids != null)
            return
        }
        skippedLines(plan).takeIf { it.isNotEmpty() }?.let { say(it.joinToString("\n")) }
        if (!plan.isEmpty) send(plan, false)
    }

    suspend fun confirm(prompt: RetryPrompt) {
        _prompt.value = null
        if (prompt.account.isBlank()) throw ApiError(1, tr("queue.accountUnverified"))
        if (prompt.generation != generation) throw ApiError(1, tr("queue.retryAccountChanged"))
        send(prompt.plan, true)
    }

    fun dismiss() {
        request++
        _prompt.value = null
    }

    /** Somebody signed in or out. */
    fun accountChanged() {
        generation++
        dismiss()
    }

    private fun skippedLines(plan: RetryPlan): List<String> = listOfNotNull(
        plan.skippedUnassigned.takeIf { it > 0 }?.let { tr("queue.skippedUnassigned", mapOf("count" to it.toString())) },
        plan.skippedOtherAccount.takeIf { it > 0 }?.let { tr("queue.skippedOtherAccount", mapOf("count" to it.toString())) },
    )

    private fun ask(plan: RetryPlan, account: String, generation: Int, single: Boolean): RetryPrompt {
        if (single) {
            val project = plan.projects.firstOrNull()?.first ?: ""
            return RetryPrompt(plan, account, generation, tr("queue.confirmOne.title"),
                tr("queue.confirmOne.text", mapOf("account" to account, "project" to project)))
        }
        val count = plan.ready.size + plan.needsConfirmation.size
        val lines = plan.projects.map { (project, n) -> tr("queue.confirmAll.project", mapOf("project" to project, "count" to n.toString())) } +
            tr("queue.confirmAll.note") + skippedLines(plan)
        return RetryPrompt(plan, account, generation,
            tr("queue.confirmAll.title", mapOf("count" to count.toString(), "account" to account)), lines.joinToString("\n"))
    }
}
