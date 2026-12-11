// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2256: the shared fixture contract/fixtures/personal-name.json (same cases as the mini program and desktop).
final class PersonalNameTests: XCTestCase {
    private func fixture() throws -> [String: Any] {
        let url = Bundle(for: Self.self).resourceURL!.appendingPathComponent("fixtures/personal-name.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func testFixtureCases() throws {
        for k in try fixture()["cases"] as! [[String: Any]] {
            XCTAssertEqual(PersonalName.of(k["input"] as? String), k["expected"] as! String, k["why"] as! String)
        }
    }

    func testEveryPlaceholderIsNotAName() throws {
        let placeholders = try fixture()["placeholders"] as! [String]
        XCTAssertEqual(placeholders.count, 20)
        for p in placeholders { XCTAssertEqual(PersonalName.of(p), "", p) }
    }
}
