// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// What the signed-in account does not see of the captures on this phone (dev-board#3091). Screens show only how many,
/// never a picture or a project name. Nothing here is deleted: a capture shows again once its account is back.
struct HiddenCaptures: Equatable, Sendable {
    /// Taken with another account.
    var otherAccount = 0
    /// The signed-in account is not verified yet, so nobody knows whose these are.
    var verifying = 0
    /// No recorded account (taken before captures recorded one). The user may ask to see exactly these.
    var unrecorded: Set<UUID> = []
    /// The account these were hidden from.
    var accountScope: String?

    var isEmpty: Bool { otherAccount == 0 && verifying == 0 && unrecorded.isEmpty }
}

enum CaptureVisibility {
    /// Whether the session `now` took this capture, or its account did.
    static func owns(_ item: CaptureItem, now: CaptureStamp, watchBinding: String?) -> Bool {
        if let bound = item.watchAccountBinding {
            // The watch got the session's own mark while the account was not verified yet.
            return !bound.isEmpty && (bound == watchBinding || bound == now.captureSession)
        }
        if let scope = item.accountScope { return scope == now.accountScope }
        guard let session = item.captureSession, !session.isEmpty else { return false }
        return session == now.captureSession
    }

    static func hasRecordedAccount(_ item: CaptureItem) -> Bool {
        item.watchAccountBinding.map { !$0.isEmpty } ?? (item.accountScope != nil)
    }

    /// Splits every capture on the phone into what the session `now` may see and what it may not. `viewed` are the
    /// captures without a recorded account that this account asked to see. The only place that decides this.
    static func split(_ all: [CaptureItem], now: CaptureStamp, watchBinding: String?,
                      viewed: Set<UUID>) -> (visible: [CaptureItem], hidden: HiddenCaptures) {
        var hidden = HiddenCaptures(accountScope: now.accountScope)
        let visible = all.filter { item in
            if owns(item, now: now, watchBinding: watchBinding) { return true }
            if now.accountScope == nil { hidden.verifying += 1 }
            else if hasRecordedAccount(item) { hidden.otherAccount += 1 }
            else if viewed.contains(item.id) { return true }
            else { hidden.unrecorded.insert(item.id) }
            return false
        }
        return (visible, hidden)
    }
}
