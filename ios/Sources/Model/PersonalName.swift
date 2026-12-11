// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// dev-board#2256: what may be shown as a person's name. Same rule as desktop personalName()
/// (aiworkdeck #2206) and miniprogram/utils/identity.ts: emails, phone numbers (masked or not)
/// and the desktop sign-in placeholder are not names. Cases: contract/fixtures/personal-name.json.
enum PersonalName {
    /// Desktop sign-in placeholder ("Local user") in every UI language, from the contract.
    private static let placeholders = Set(ContractStrings.table["identity.desktopLocalUser"]?.values.map { $0 } ?? [])

    static func isContactIdentifier(_ value: String) -> Bool {
        if value.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) != nil { return true }
        let compact = value.replacingOccurrences(of: #"[\s\-()+]"#, with: "", options: .regularExpression)
        return compact.range(of: #"^[\d*]{7,}$"#, options: .regularExpression) != nil
            && compact.filter(\.isNumber).count >= 4
    }

    /// The trimmed value if it can be shown as a name, else "" (caller shows its own fallback).
    static func of(_ value: String?) -> String {
        let v = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty || placeholders.contains(v) || isContactIdentifier(v) ? "" : v
    }
}
