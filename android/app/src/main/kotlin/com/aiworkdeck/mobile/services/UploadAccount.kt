// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.services

import com.aiworkdeck.mobile.model.ArchiveMoveAccount
import com.aiworkdeck.mobile.model.CaptureItem
import com.aiworkdeck.mobile.model.TransferState

/**
 * The account the upload queue is sending for (dev-board#2949): [binding] is ArchiveMoveAccount.binding
 * (region + user id, stable across sign-ins), [session] the fingerprint of the session that proved it.
 */
data class UploadAccount(val binding: String, val session: String)

/** What a new capture records about its account. [accountScope] null until the session's account is verified. */
data class CaptureStamp(val accountScope: String?, val captureSession: String?)

/**
 * Why the queue is not sending a capture with a project: taken under another account, with no account recorded,
 * waiting until the signed-in account is verified (not uploading meanwhile), or still being organized by the server.
 */
enum class UploadHold { otherAccount, confirmAccount, verifyingAccount, organizing }

/** The session changed between choosing a capture and sending it: the capture is left waiting, not failed. */
class UploadAccountChanged : Exception()

/** Held, not waiting for its turn: "uploading" would be untrue, the capture rests on the phone. */
fun isHeld(item: CaptureItem, hold: UploadHold?): Boolean = hold != null && item.state == TransferState.waiting

object UploadAccounts {
    /** At capture time: no network, just what this session is already known to be. */
    fun stamp(backend: Backend, prefs: Prefs): CaptureStamp {
        val (url, session) = backend.identity() ?: return CaptureStamp(null, null)
        return CaptureStamp(prefs.stableAccountBinding(session, url), ArchiveMoveAccount.sessionFingerprint(url, session))
    }

    /** For the queue: verifies the session once with /api/auth/me when it was not verified yet. Null = nobody to send for. */
    suspend fun current(backend: Backend, prefs: Prefs): UploadAccount? {
        val (url, session) = backend.identity() ?: return null
        val known = prefs.stableAccountBinding(session, url)
        val binding = known ?: run {
            val userId = try { backend.verifiedUserId() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { return null }
            if (backend.identity() != (url to session)) return null
            prefs.rememberVerifiedUser(userId, session, url)
            prefs.stableAccountBinding(session, url)
        } ?: return null
        return UploadAccount(binding, ArchiveMoveAccount.sessionFingerprint(url, session))
    }

    /** Whether [item] may go out with the session [now] was taken from (the request's own frozen session). */
    fun owns(item: CaptureItem, now: CaptureStamp): Boolean = item.accountScope?.let { it == now.accountScope }
        ?: (item.captureSession != null && item.captureSession == now.captureSession)

    /** For the queue page, without network: [now] is [stamp] of the current session. */
    fun hold(item: CaptureItem, now: CaptureStamp, at: Long = System.currentTimeMillis()): UploadHold? {
        if (item.project == null || item.archiveMove != null || item.state !in setOf(TransferState.waiting, TransferState.failed)) return null
        val scope = item.accountScope
        val organizing = UploadHold.organizing.takeIf { item.state == TransferState.waiting && Organizing.isHeld(item.organizingSince, at) }
        return when {
            scope != null -> when (now.accountScope) { null -> UploadHold.verifyingAccount; scope -> organizing; else -> UploadHold.otherAccount }
            item.captureSession != null && item.captureSession == now.captureSession ->
                if (now.accountScope == null) UploadHold.verifyingAccount else organizing
            else -> UploadHold.confirmAccount
        }
    }
}
