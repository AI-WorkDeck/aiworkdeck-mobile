package com.aiworkdeck.mobile.model

import com.aiworkdeck.mobile.services.UploadHold
import com.aiworkdeck.mobile.services.isHeld

data class TransferTally(val uploading: Int, val failed: Int, val staged: Int, val landed: Int, val unassigned: Int = 0, val held: Int = 0) {
    val total: Int get() = uploading + staged + landed + unassigned + held
    companion object {
        val zero = TransferTally(0, 0, 0, 0)
        /** [hold]: why the queue is not sending a capture; those rest on the phone and are not "uploading" (dev-board#2949). */
        fun of(items: List<CaptureItem>, hold: (CaptureItem) -> UploadHold? = { null }): TransferTally {
            var u = 0; var f = 0; var s = 0; var l = 0; var unassigned = 0; var held = 0
            for (i in items) {
                if (i.isUnassignedWaiting) { unassigned++; continue }
                if (i.restsOnPhone) continue // filed as a copy: the copy is counted
                if (i.state == TransferState.waiting && isHeld(i, hold(i))) { held++; continue }
                when (i.state.phase) { TransferPhase.uploading -> u++; TransferPhase.staged -> s++; TransferPhase.landed -> l++ }
                if (i.state == TransferState.failed) f++
            }
            return TransferTally(u, f, s, l, unassigned, held)
        }
    }
}
