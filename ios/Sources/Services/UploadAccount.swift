// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The account the upload queue is sending for (dev-board#2949): `binding` is WatchAccountScope.stableBinding
/// (region + user id, stable across sign-ins), `session` the fingerprint of the session that proved it.
struct UploadAccount: Equatable, Sendable {
    let binding: String
    let session: String
}

/// What a new capture records about its account. `accountScope` is nil until the session's account is verified.
struct CaptureStamp: Equatable, Sendable {
    let accountScope: String?
    let captureSession: String?

    /// At capture time: no network, just what this session is already known to be.
    static var current: CaptureStamp { of(session: SessionStore.current, baseURL: Backend.baseURL) }

    static func of(session: String?, baseURL: URL) -> CaptureStamp {
        guard let session, !session.isEmpty else { return CaptureStamp(accountScope: nil, captureSession: nil) }
        return CaptureStamp(accountScope: WatchAccountScope.stableBinding(session: session, baseURL: baseURL),
                            captureSession: WatchAccountScope.sessionFingerprint(session: session, baseURL: baseURL))
    }
}

extension CaptureItem {
    /// The one ownership rule (dev-board#2949): a watch-bound capture (watch recording, remote move) belongs to the
    /// account of its `watchAccountBinding` and never carries an `accountScope`; any other capture belongs to its
    /// `accountScope`, or, with none recorded yet, to the session it was taken in.
    func belongs(to account: UploadAccount, watchBinding: String?) -> Bool {
        if let bound = watchAccountBinding { return bound == watchBinding }
        return accountScope == account.binding || (accountScope == nil && captureSession == account.session)
    }
}

/// Why the queue is not sending a capture with a project: taken under another account, with no account recorded,
/// waiting until the signed-in account is verified (not uploading meanwhile), or still being organized by the server.
enum UploadHold: Sendable {
    case otherAccount, confirmAccount, verifyingAccount, organizing
    var messageKey: String {
        switch self {
        case .otherAccount: "queue.otherAccount"
        case .confirmAccount: "queue.confirmAccount"
        case .verifyingAccount: "queue.accountVerifying"
        case .organizing: "queue.stillOrganizing"
        }
    }

    /// For the queue page, without network: `now` is the stamp of the current session.
    static func of(_ item: CaptureItem, now: CaptureStamp, at time: Date = Date()) -> UploadHold? {
        guard item.project != nil, item.archiveMove == nil,
              item.state == .waiting || item.state == .failed else { return nil }
        let organizing: UploadHold? = item.state == .waiting && Organizing.isHeld(item.organizingSince, at: time) ? .organizing : nil
        if item.watchAccountBinding != nil { return organizing }
        if let scope = item.accountScope {
            guard let current = now.accountScope else { return .verifyingAccount }
            return scope != current ? .otherAccount : organizing
        }
        if let session = item.captureSession, session == now.captureSession {
            return now.accountScope == nil ? .verifyingAccount : organizing
        }
        return .confirmAccount
    }
}

/// What a retry will do. `ready` belong to `account`; `needsConfirmation` have no recorded account and go out only
/// after the user confirms `account`; `projects` counts both by project name, in queue order.
struct RetryPlan: Sendable {
    let account: UploadAccount?
    let ready: [UUID]
    let needsConfirmation: [UUID]
    let projects: [(name: String, count: Int)]
    let skippedUnassigned: Int
    let skippedOtherAccount: Int
    var isEmpty: Bool { ready.isEmpty && needsConfirmation.isEmpty }
}

enum UploadAccounts {
    /// For the queue: verifies the session once with /api/auth/me when it was not verified yet.
    /// Nil = nobody to send for (signed out, offline before the first verification, or the session changed meanwhile).
    static func current() async -> UploadAccount? {
        let baseURL = Backend.baseURL
        guard let session = SessionStore.current, !session.isEmpty else { return nil }
        var binding = WatchAccountScope.stableBinding(session: session, baseURL: baseURL)
        if binding == nil {
            guard let user = try? await API.shared.verifiedAccount(sessionID: session, baseURL: baseURL),
                  SessionStore.current == session, Backend.baseURL == baseURL else { return nil }
            WatchAccountScope.rememberVerifiedUser(user.id, session: session, baseURL: baseURL)
            binding = WatchAccountScope.stableBinding(session: session, baseURL: baseURL)
        }
        guard let binding else { return nil }
        return UploadAccount(binding: binding, session: WatchAccountScope.sessionFingerprint(session: session, baseURL: baseURL))
    }
}
