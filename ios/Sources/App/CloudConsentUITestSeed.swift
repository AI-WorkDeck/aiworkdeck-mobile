// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
#if DEBUG
import Foundation

/// UI checks of the separate consent (dev-board#2650) answer in memory; nothing is sent to a server.
/// `-AWDCloudConsentSorting` starts with automatic sorting on, as for people who used it before the question existed.
enum CloudConsentUITestSeed {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-AWDCloudConsentUITest")
    static let sortingOn = isOn && ProcessInfo.processInfo.arguments.contains("-AWDCloudConsentSorting")
    @MainActor private static var consent = API.CloudConsent(state: .ask, answer: .none)

    @MainActor static func reply(to method: String) -> API.CloudConsent {
        if method == "POST" { consent = API.CloudConsent(state: .ok, answer: .yes) }
        if method == "DELETE" { consent = API.CloudConsent(state: .blocked, answer: .no) }
        return consent
    }
}
#endif
