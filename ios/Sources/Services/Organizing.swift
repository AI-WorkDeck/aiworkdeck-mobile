// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The server is still organizing an earlier upload of the same capture (dev-board#3198): not a failure, and never a new id.
struct CaptureOrganizingError: UserFacingError {
    var errorDescription: String? { tr("queue.stillOrganizing") }
}

enum Organizing {
    /// Sending again by itself. Off: the capture stays on the phone and says so until the user retries it.
    nonisolated(unsafe) static var autoResend = false

    private static let limit: TimeInterval = 600

    /// Known by its reason, never by its message.
    static func isAnswer(_ body: Data) -> Bool {
        struct Answer: Decodable { let reason: String? }
        return (try? JSONDecoder().decode(Answer.self, from: body))?.reason == "CAPTURE_ORGANIZING"
    }

    /// Not sent by itself any more: the switch is off, or it is 10 minutes since the first such answer.
    static func isHeld(_ since: Date?, at now: Date) -> Bool {
        guard let since else { return false }
        return !autoResend || now.timeIntervalSince(since) >= limit
    }

    /// As long again as it has waited, between 30 seconds and 2 minutes, and not past the 10 minutes.
    static func delay(since: Date, at now: Date) -> TimeInterval {
        let waited = max(0, now.timeIntervalSince(since))
        return min(max(30, min(waited, 120)), max(0, limit - waited))
    }
}
