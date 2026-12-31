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

/// Whether Settings offers pay as you go to this account: Settings hides the entry, and every sentence naming it, by this
/// one answer. BQT accounts have no entry, when the brand sends them to the BQT app. `unknown`: the balance has not been read, so nothing is promised.
enum PostpaidEntry: Sendable { case open, bqt, unknown }

func postpaidEntry(_ balance: API.BillingBalance?) -> PostpaidEntry {
    guard let balance else { return .unknown }
    return ContractBrand.bqtRechargeHint && balance.billingLine == "bqt" ? .bqt : .open
}

/// Whether an account without cloud access gets the Pro button next to that sentence.
func offersPro(access: CloudAccess?, entry: PostpaidEntry, region: AccountRegion = .current) -> Bool {
    region.sellsPlan && access?.frozen != true && entry != .bqt
}

/// The notice links to the account settings only where the account site sells something that opens cloud access.
func subscriptionNoticeLinksAccount(_ site: ContractBrand.Site = AccountRegion.current.site) -> Bool { site.plan || site.topUp }

/// How this account can turn cloud storage on right now, or nil when it cannot (or already has it, or nothing is known yet).
enum CloudOpening: String, Identifiable, Sendable { case postpaid, pro; var id: String { rawValue } }

func cloudOpening(_ consent: BackupConsent?, entry: PostpaidEntry, region: AccountRegion = .current) -> CloudOpening? {
    guard let consent, !consent.canWriteCloud, entry == .open else { return nil }
    let notice = cloudNoticeKey("backup.subscriptionRequired", access: consent.cloudAccess, billing: consent.billing, entry: entry, region: region)
    if notice == "postpaid.restricted" { return nil }
    if notice.hasSuffix(".postpaid") { return .postpaid }
    return offersPro(access: consent.cloudAccess, entry: entry, region: region) ? .pro : nil
}

/// Text key for "no cloud access" (`base`: backup.subscriptionRequired or personal.subscription). Pay as you go is named
/// only where Settings of this app can turn it on: this account has the entry and the server has a switch for it.
/// `.intl` names no way to pay; it also serves BQT accounts, who cannot buy Pro here.
func cloudNoticeKey(_ base: String, access: CloudAccess?, billing: CloudBilling?, entry: PostpaidEntry, region: AccountRegion = .current) -> String {
    if access?.frozen == true || billing?.accepted == true { return "postpaid.restricted" }
    guard entry != .bqt, region.billingEnabled else { return base + ".intl" }
    return entry == .open && region.showsPostpaid && billing?.canAccept == true ? base + ".postpaid" : base
}
