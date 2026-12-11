// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// The username line under the account name in Settings: same cases as the mini program's maskPhone.
final class MaskedPhoneTests: XCTestCase {
    func testElevenDigitsAreMasked() {
        XCTAssertEqual(maskedPhone("13800001234"), "138****1234")
    }

    func testEverythingElseIsUnchanged() {
        for v in ["", "alice", "1380000123", "138000012345", "138 0000 1234", "+8613800001234",
                  "１３８００００１２３４", "zhang@example.com", "张三13800001234"] {
            XCTAssertEqual(maskedPhone(v), v, v)
        }
    }
}
