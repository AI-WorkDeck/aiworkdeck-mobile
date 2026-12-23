// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import StoreKit
import XCTest
@testable import Workdeck

final class SubscriptionPurchaseTests: XCTestCase {
    func testProductsRouteSeparatelyFromConsumableCredits() {
        XCTAssertTrue(IAP.isSubscription(productId: "pro.monthly.cny.149"))
        XCTAssertFalse(IAP.isSubscription(productId: "credits.cny.50"))
        XCTAssertFalse(IAP.isSubscription(productId: "unknown.subscription"))
        XCTAssertFalse(ContractProducts.appstore.contains { IAP.isSubscription(productId: $0.productId) })
    }

    /// A paid purchase goes to the server by its kind. Today's product list has no say: an update may have removed or
    /// renamed the product since it was bought.
    func testUnfinishedPurchasesGoToTheServerWhateverIsSoldToday() async {
        for (type, expected) in [(Product.ProductType.autoRenewable, "subscription"), (.consumable, "topUp")] {
            for credited in [true, false] {
                var seen: [String] = []
                let done = await IAP.deliver(type, subscription: { seen.append("subscription"); return credited },
                                             topUp: { seen.append("topUp"); return credited }, finish: { seen.append("finish") })
                XCTAssertEqual(done, credited)
                XCTAssertEqual(seen, credited ? [expected, "finish"] : [expected], "finished only after the server credited it")
            }
        }
        var finished = false
        let failed = await IAP.deliver(.consumable, subscription: { true }, topUp: { throw URLError(.timedOut) }, finish: { finished = true })
        XCTAssertFalse(failed || finished, "a network error leaves the purchase for the next start")
    }

    func testPrepareRequiresValidAccountToken() throws {
        let valid = Data(#"{"productId":"pro.monthly.cny.149","appAccountToken":"1D495761-A5F1-4DE4-9EB0-197225A06ABB"}"#.utf8)
        XCTAssertEqual(try API.decodeSubscriptionPurchase(status: 200, data: valid).productId, "pro.monthly.cny.149")
        XCTAssertThrowsError(try API.decodeSubscriptionPurchase(status: 200, data: Data(#"{"productId":"pro.monthly.cny.149","appAccountToken":"invalid"}"#.utf8)))
        XCTAssertThrowsError(try API.decodeSubscriptionPurchase(status: 200, data: Data(#"{"code":1,"message":"disabled"}"#.utf8)))
        XCTAssertThrowsError(try API.decodeSubscriptionPurchase(status: 401, data: valid))
    }

    func testOnlyExplicitConfirmationAllowsFinishing() throws {
        for status in ["PENDING", "REJECTED", "PAID", ""] {
            let data = try JSONSerialization.data(withJSONObject: ["status": status])
            XCTAssertFalse(try API.decodeSubscriptionConfirmation(status: 200, data: data).confirmed)
        }
        XCTAssertTrue(try API.decodeSubscriptionConfirmation(status: 200, data: Data(#"{"status":"CONFIRMED","subscription":{"active":true}}"#.utf8)).confirmed)
        XCTAssertThrowsError(try API.decodeSubscriptionConfirmation(status: 200, data: Data(#"{"code":1,"message":"not connected"}"#.utf8)))
        XCTAssertThrowsError(try API.decodeSubscriptionConfirmation(status: 503, data: Data(#"{"status":"CONFIRMED"}"#.utf8)))
    }
}
