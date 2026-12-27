// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct CloudAccess: Decodable, Sendable {
    let canUse: Bool
    let canWrite: Bool
    let canRead: Bool
    let reason: String
    let epoch: Int64?
    let includedStorageBytes: Int64?
    let caseId: String?
    let cleanupEligible: Bool?
    let notificationStatus: String?
    let frozen: Bool?
    let cleanupState: String?
}

/// The part of `billing` that says whether pay as you go can be turned on. Never fails: anything strange means "not offered".
struct CloudBilling: Decodable, Sendable {
    let accepted: Bool?
    let canAccept: Bool
    private enum CodingKeys: String, CodingKey { case accepted, acceptEnabled, egressPrice }
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        accepted = try? values?.decode(Bool.self, forKey: .accepted)
        let enabled = try? values?.decode(Bool.self, forKey: .acceptEnabled)
        let price = try? values?.decode(PostpaidBilling.EgressPrice.self, forKey: .egressPrice)
        canAccept = accepted == false && enabled == true && price != nil
    }
}

/// Text key for "no cloud access" (`base`: backup.subscriptionRequired or personal.subscription). Pay as you go is named
/// only where Settings of this app can turn it on, because the server has a switch for it.
func cloudNoticeKey(_ base: String, access: CloudAccess?, billing: CloudBilling?, region: AccountRegion = .current) -> String {
    if access?.frozen == true || billing?.accepted == true { return "postpaid.restricted" }
    guard region.billingEnabled else { return base + ".intl" }
    return billing?.canAccept == true ? base + ".postpaid" : base
}
