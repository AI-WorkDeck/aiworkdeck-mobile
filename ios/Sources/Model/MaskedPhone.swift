// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// 138****0000, same rule as the mini program's maskPhone (miniprogram/utils/api.ts): exactly 11 ASCII digits
/// are masked, anything else is returned unchanged (no half-masking).
func maskedPhone(_ value: String) -> String {
    guard value.count == 11, value.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return value }
    return String(value.prefix(3)) + "****" + String(value.suffix(4))
}
