// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

// An answer's Markdown as blocks (spec docs/specs/2026-12-22-assistants-area.md, section 7), checked against
// contract/fixtures/markdown.json. The same rules as android/.../features/assistants/AnswerMarkdown.kt. No views here.

/// Words drawn one way.
struct MarkdownRun: Equatable, Sendable {
    var text: String
    var bold = false
    var italic = false
    var code = false
    var link: String? = nil

    func sameStyle(_ other: Self) -> Bool { bold == other.bold && italic == other.italic && code == other.code && link == other.link }
}

enum MarkdownBlock: Equatable, Sendable {
    struct Cell: Equatable, Sendable { let label: [MarkdownRun]; let value: [MarkdownRun] }
    case paragraph([MarkdownRun])
    case heading([MarkdownRun])
    case item(depth: Int, marker: String, [MarkdownRun])
    case quote([MarkdownBlock])
    case code(String)
    /// A phone is too narrow for columns: each row is a few lines of "column: value".
    case table([[Cell]])
    case rule

    var isItem: Bool { if case .item = self { true } else { false } }
}

enum AnswerMarkdown {
    private typealias Block = MarkdownBlock
    private typealias Run = MarkdownRun

    /// Longer texts end in one plain paragraph: nothing an assistant writes comes near this, and drawing it would freeze the page.
    private static let maxCharacters = 40_000
    private static let maxBlocks = 400
    /// A longer line is drawn as it is written.
    private static let maxLine = 5_000
    private static let maxQuotes = 3
    /// Styles inside styles go this deep; what is inside the last one is drawn as it is written.
    private static let maxDepth = 8
    /// The rows of a table a phone draws; the copy has them all.
    static let maxRows = 60

    private static let fence = try! NSRegularExpression(pattern: #"^\s*(`{3,}|~{3,})[^`]*$"#)
    private static let heading = try! NSRegularExpression(pattern: #"^\s{0,3}#{1,6}\s+(.*)$"#)
    private static let quoted = try! NSRegularExpression(pattern: #"^\s{0,3}>\s?(.*)$"#)
    private static let listed = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$"#)
    private static let dashes = try! NSRegularExpression(pattern: "^:?-+:?$")
    private static let lineBreak = try! NSRegularExpression(pattern: #"(?i)<br\s*/?>"#)

    static func blocks(_ source: String) -> [MarkdownBlock] {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n") as NSString
        if text.length <= maxCharacters { return blocks((text as String).components(separatedBy: "\n"), quotes: 0) }
        let cut = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: maxCharacters + 1)).location
        if cut == NSNotFound { return plainParagraph(text as String) }
        return blocks(text.substring(to: cut).components(separatedBy: "\n"), quotes: 0) + plainParagraph(text.substring(from: cut + 1))
    }

    private static func blocks(_ lines: [String], quotes: Int) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        /// The lines of the paragraph being read, or of the list item when there is one.
        var open: [String] = []
        var item: (depth: Int, marker: String)?
        /// Where the list items around this line start, outermost first.
        var indents: [Int] = []
        func flush() {
            if !open.isEmpty { out.append(item.map { .item(depth: $0.depth, marker: $0.marker, runs(open)) } ?? .paragraph(runs(open))) }
            open = []; item = nil
        }
        var i = 0
        while i < lines.count {
            if out.count >= maxBlocks - 1 { flush(); return out + plainParagraph(lines[i...].joined(separator: "\n")) }
            let line = lines[i], indent = indent(line)
            // What follows an item after an empty line may still belong to it.
            if trimmed(line).isEmpty { if item == nil { flush() }; i += 1; continue }
            if let found = match(fence, line) {
                flush()
                let mark = found[1]
                var body: [String] = []
                i += 1
                while i < lines.count, !(trimmed(lines[i]).hasPrefix(mark) && trimmed(lines[i]).allSatisfy { $0 == mark.first }) {
                    body.append(String(lines[i].dropFirst(lines[i].prefix(indent).prefix { $0.isWhitespace }.count))); i += 1
                }
                out.append(.code(body.joined(separator: "\n"))); i += 1; continue
            }
            if isRule(line) { flush(); out.append(.rule); i += 1; continue }
            if let found = match(heading, line) {
                flush(); indents = []
                var title = trimmed(found[1])
                while title.hasSuffix("#") { title.removeLast() }
                out.append(.heading(inline(trimmed(title)))); i += 1; continue
            }
            if quotes < maxQuotes, match(quoted, line) != nil {
                flush()
                var body: [String] = []
                while i < lines.count, let found = match(quoted, lines[i]) { body.append(found[1]); i += 1 }
                out.append(.quote(blocks(body, quotes: quotes + 1))); continue
            }
            if line.contains("|"), i + 1 < lines.count, isDivider(lines[i + 1]) {
                flush()
                let names = cells(line)
                i += 2
                var rows: [[MarkdownBlock.Cell]] = []
                while i < lines.count, lines[i].contains("|") { rows.append(row(names, cells(lines[i]))); i += 1 }
                out.append(rows.isEmpty ? .paragraph([MarkdownRun(text: names.filter { !$0.isEmpty }.joined(separator: " · "), bold: true)]) : .table(rows))
                continue
            }
            if let found = match(listed, line) {
                flush()
                // Two more spaces than the item above belong to it.
                while let last = indents.last, last > indent - 2 { indents.removeLast() }
                indents.append(indent)
                item = (min(indents.count - 1, 2), found[2].first!.isNumber ? found[2] : "•")
                open = [trimmed(found[3])]; i += 1; continue
            }
            if item != nil, indent >= 2 { open.append(trimmed(line)) } else {
                if item != nil { flush() }
                if open.isEmpty { indents = [] }
                open.append(withoutTrailingSpace(line))
            }
            i += 1
        }
        flush()
        return out
    }

    private static func plainParagraph(_ text: String) -> [MarkdownBlock] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? [] : [.paragraph([MarkdownRun(text: text)])]
    }

    /// Three or more of the same mark, and nothing else.
    private static func isRule(_ line: String) -> Bool {
        guard let mark = line.first(where: { !$0.isWhitespace }), "-*_".contains(mark), line.prefix(while: { $0.isWhitespace }).count <= 3 else { return false }
        var count = 0
        for c in line where !c.isWhitespace { if c != mark { return false }; count += 1 }
        return count >= 3
    }

    /// `|---|:-:|`: the line under a table's column names.
    private static func isDivider(_ line: String) -> Bool {
        guard line.contains("|") else { return false }
        var text = trimmed(line)[...]
        if text.first == "|" { text.removeFirst() }
        if text.last == "|" { text.removeLast() }
        return text.split(separator: "|", omittingEmptySubsequences: false).allSatisfy { match(dashes, trimmed(String($0))) != nil }
    }

    /// What is copied: the words without the marks.
    static func plain(_ blocks: [MarkdownBlock]) -> String {
        var out = ""
        for (i, block) in blocks.enumerated() {
            if i > 0 { out += block.isItem && blocks[i - 1].isItem ? "\n" : "\n\n" }
            switch block {
            case .paragraph(let runs), .heading(let runs): out += plain(runs)
            case .item(let depth, let marker, let runs): out += String(repeating: "  ", count: depth) + marker + " " + plain(runs)
            case .quote(let inner): out += plain(inner)
            case .code(let text): out += text
            case .table(let rows):
                out += rows.map { $0.map { plain($0.label) + separator($0.label) + plain($0.value) }.joined(separator: "\n") }.joined(separator: "\n\n")
            case .rule: out += "---"
            }
        }
        return out
    }

    /// Between a column's name and the value: as the name's own script writes it.
    static func separator(_ label: [MarkdownRun]) -> String {
        guard let last = plain(label).unicodeScalars.last else { return "" }
        switch last.value {
        case 0xFF1A: return ""
        case 0x3A: return " "
        case 0x3000...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF: return "\u{FF1A}"
        default: return ": "
        }
    }

    private static func plain(_ runs: [MarkdownRun]) -> String { runs.map(\.text).joined() }
    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces) }
    private static func withoutTrailingSpace(_ line: String) -> String {
        guard let last = line.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(line[...last])
    }
    private static func indent(_ line: String) -> Int { line.prefix { $0.isWhitespace }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// The groups of a match, the whole of it first.
    private static func match(_ expression: NSRegularExpression, _ line: String) -> [String]? {
        guard let found = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (0..<found.numberOfRanges).map { Range(found.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
    }

    /// `\|` is a bar inside a cell, not the end of it.
    private static func cells(_ line: String) -> [String] {
        var out = [""], text = Substring(trimmed(line))
        if text.first == "|" { text.removeFirst() }
        while let c = text.popFirst() {
            if c == "\\", text.first == "|" { out[out.count - 1].append(text.removeFirst()) }
            else if c == "|" { out.append("") }
            else { out[out.count - 1].append(c) }
        }
        if out.count > 1, trimmed(out[out.count - 1]).isEmpty { out.removeLast() }
        return out.map(trimmed)
    }

    /// Empty cells are left out; one without a column keeps its value.
    private static func row(_ names: [String], _ values: [String]) -> [MarkdownBlock.Cell] {
        values.enumerated().compactMap { i, value in
            guard !value.isEmpty else { return nil }
            let lines = lineBreak.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "\n")
            return .init(label: i < names.count ? inline(names[i]) : [], value: runs(lines.components(separatedBy: "\n").map(trimmed)))
        }
    }

    // MARK: Runs

    private static func runs(_ lines: [String]) -> [MarkdownRun] {
        var all: [MarkdownRun] = []
        for (i, line) in lines.enumerated() {
            if i > 0 { all.append(MarkdownRun(text: "\n")) }
            all += inline(line)
        }
        return merged(all)
    }
    private static func merged(_ runs: [MarkdownRun]) -> [MarkdownRun] {
        var out: [MarkdownRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.sameStyle(run) { out[out.count - 1].text += run.text } else { out.append(run) }
        }
        return out
    }

    /// Bold, italic, code and links of one line. Anything unclosed stays as it is written.
    static func inline(_ line: String) -> [MarkdownRun] {
        if line.utf16.count > maxLine { return [MarkdownRun(text: line)] }
        var out: [MarkdownRun] = []
        parse(Array(line)[...], MarkdownRun(text: ""), 0, &out)
        return merged(out)
    }

    private static let escapable = Set<Character>("\\`*_{}[]()#+-.!|>~")

    private static func parse(_ s: ArraySlice<Character>, _ style: MarkdownRun, _ depth: Int, _ out: inout [MarkdownRun]) {
        func run(_ text: String) -> MarkdownRun { var run = style; run.text = text; return run }
        if depth >= maxDepth { out.append(run(String(s))); return }
        var plain = ""
        func flush() { if !plain.isEmpty { out.append(run(plain)); plain = "" } }
        /// The next `c` from there on, or the next `cd`.
        func find(_ c: Character, _ d: Character? = nil, from: Int) -> Int? {
            var i = from
            while i < s.endIndex {
                if s[i] == c {
                    guard let d else { return i }
                    if i + 1 < s.endIndex, s[i + 1] == d { return i }
                }
                i += 1
            }
            return nil
        }
        /// Underscores need something other than a word outside both of them; asterisks do not.
        func stands(_ start: Int, _ after: Int, _ c: Character) -> Bool {
            c != "_" || !((start > s.startIndex && isWord(s[start - 1])) || (after < s.endIndex && isWord(s[after])))
        }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        /// The next `](`, looked for again only once it is behind; the end when there is none.
        var close = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            // Escaped punctuation: \*
            if c == "\\", i + 1 < s.endIndex, escapable.contains(s[i + 1]) { plain.append(s[i + 1]); i += 2; continue }
            // Code span: `code`
            if c == "`", let end = find("`", from: i + 1), end > i + 1 {
                flush()
                var code = run(String(s[(i + 1)..<end]))
                code.code = true
                out.append(code); i = end + 1; continue
            }
            // Link: [label](address "title"). Only web addresses open; of anything else the label is what there is to read.
            // A picture is not fetched: its description is a link to it.
            let open = c == "!" && i + 1 < s.endIndex && s[i + 1] == "[" ? i + 1 : i
            if s[open] == "[", style.link == nil {
                if close <= open { close = find("]", "(", from: open + 1) ?? s.endIndex }
                if close > open + 1, close < s.endIndex, let end = closing(s, close + 2) {
                    let url = trimmed(String(s[(close + 2)..<end])).components(separatedBy: " ")[0]
                    var inner = style
                    inner.link = url.hasPrefix("https://") || url.hasPrefix("http://") ? url : nil
                    flush(); parse(s[(open + 1)..<close], inner, depth + 1, &out)
                    i = end + 1; continue
                }
            }
            if c == "*" || c == "_" {
                // Bold: **text** or __text__
                if i + 1 < s.endIndex, s[i + 1] == c, var end = find(c, c, from: i + 2) {
                    // ***both***: the last two of the closing three are the bold ones.
                    while end + 2 < s.endIndex, s[end + 2] == c { end += 1 }
                    if end > i + 2, stands(i, end + 2, c) {
                        var inner = style
                        inner.bold = true
                        flush(); parse(s[(i + 2)..<end], inner, depth + 1, &out); i = end + 2; continue
                    }
                }
                // Italic: *text* or _text_ (an underscore inside a word, as in snake_case, is literal)
                if i + 1 < s.endIndex, !s[i + 1].isWhitespace, s[i + 1] != c {
                    var end = find(c, from: i + 1)
                    while let at = end, at + 1 < s.endIndex, s[at + 1] == c { end = find(c, from: at + 2) }
                    if let end, end > i + 1, !s[end - 1].isWhitespace, stands(i, end + 1, c) {
                        var inner = style
                        inner.italic = true
                        flush(); parse(s[(i + 1)..<end], inner, depth + 1, &out); i = end + 1; continue
                    }
                }
            }
            plain.append(c); i += 1
        }
        flush()
    }

    /// The bracket that ends an address starting at `from`; an address may have brackets of its own.
    private static func closing(_ s: ArraySlice<Character>, _ from: Int) -> Int? {
        var depth = 0
        for i in from..<max(from, s.endIndex) {
            if s[i] == "(" { depth += 1 }
            if s[i] == ")" { if depth == 0 { return i }; depth -= 1 }
        }
        return nil
    }
}
