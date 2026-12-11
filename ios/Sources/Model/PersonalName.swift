// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// dev-board#2256: what may be shown as a person's name. From desktop personalName() (digits wider here: dev-board#2267)
/// (aiworkdeck #2206) and miniprogram/utils/identity.ts: emails, phone numbers (masked or not)
/// and the desktop sign-in placeholder are not names. Cases: contract/fixtures/personal-name.json.
enum PersonalName {
    /// Desktop sign-in placeholder ("Local user") in every UI language, from the contract.
    private static let placeholders = Set(ContractStrings.table["identity.desktopLocalUser"]?.values.map { $0 } ?? [])

    // One explicit character set per class, identical on mini program, iOS and Android, so no regex engine
    // decides (Java's \s is ASCII-only, ICU's \d is all of Unicode). SPACE is JavaScript's \s plus U+0085;
    // ends are anchored with \z because ICU's $ also matches before a final U+0085, JavaScript's does not.
    // DIGIT is ASCII plus the digit sets of the shipped locales (full-width, Arabic-Indic, Persian, Devanagari, Thai).
    private static let space = #"\t\n\x{0B}\f\r \x{85}\x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
    private static let digit = #"0-9\x{FF10}-\x{FF19}\x{0660}-\x{0669}\x{06F0}-\x{06F9}\x{0966}-\x{096F}\x{0E50}-\x{0E59}"#
    private static let email = try! NSRegularExpression(pattern: #"^[^\#(space)@]+@[^\#(space)@]+\z"#)
    private static let separators = try! NSRegularExpression(pattern: "[\(space)\\-()+]")
    private static let phoneLike = try! NSRegularExpression(pattern: #"^[\#(digit)*]{7,}\z"#)
    private static let digits = try! NSRegularExpression(pattern: "[\(digit)]")
    private static let edgeSpace = try! NSRegularExpression(pattern: #"^[\#(space)]+|[\#(space)]+\z"#)

    private static func range(_ s: String) -> NSRange { NSRange(s.startIndex..., in: s) }
    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: range(s)) != nil }

    static func isContactIdentifier(_ value: String) -> Bool {
        if matches(email, value) { return true }
        let compact = separators.stringByReplacingMatches(in: value, range: range(value), withTemplate: "")
        return matches(phoneLike, compact) && digits.numberOfMatches(in: compact, range: range(compact)) >= 4
    }

    /// The trimmed value if it can be shown as a name, else "" (caller shows its own fallback).
    static func of(_ value: String?) -> String {
        let raw = value ?? ""
        let v = edgeSpace.stringByReplacingMatches(in: raw, range: range(raw), withTemplate: "")
        return v.isEmpty || placeholders.contains(v) || isContactIdentifier(v) ? "" : v
    }
}
