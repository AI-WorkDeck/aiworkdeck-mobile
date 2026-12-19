// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Letters drawn on the account avatar when there is no photo (visual upgrade spec 2.1).
/// A Chinese name shows its last two characters (a two-character name shows both); any other name shows the first
/// letters of its first and last word. Emails, phone numbers and the desktop placeholder are not names
/// (`PersonalName`), so they give nil and the avatar draws the person glyph.
enum AvatarInitials {
    static func of(_ name: String?) -> String? {
        let name = PersonalName.of(name)
        guard !name.isEmpty else { return nil }
        let han = name.filter(isHan)
        // Chinese names may carry a middle dot or spaces (阿依古丽·买买提); everything else must be Han.
        if !han.isEmpty, name.allSatisfy({ isHan($0) || $0.isWhitespace || nameDots.contains($0) }) {
            return String(han.suffix(2))
        }
        let words = name.split(whereSeparator: { $0.isWhitespace }).compactMap { $0.first(where: \.isLetter) }
        guard let first = words.first else { return nil }
        let letters = words.count > 1 ? [first, words[words.count - 1]] : [first]
        return letters.map { String($0).uppercased() }.joined()
    }

    /// Middle dot, bullet, katakana middle dot, full stop.
    private static let nameDots: Set<Character> = ["\u{00B7}", "\u{2022}", "\u{30FB}", "."]

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { s in
            switch s.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: true
            default: false
            }
        }
    }
}
