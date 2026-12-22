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

    static func blocks(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MarkdownBlock] = [], paragraph: [String] = []
        /// Where the list items around this line start, outermost first.
        var indents: [Int] = []
        func flush() { if !paragraph.isEmpty { out.append(.paragraph(runs(paragraph))); paragraph = [] } }
        var i = 0
        while i < lines.count {
            let line = lines[i], indent = indent(line)
            if trimmed(line).isEmpty { flush(); i += 1; continue }
            if let fence = match(#"^\s*(`{3,}|~{3,})[^`]*$"#, line) {
                flush()
                let mark = fence[1]
                var body: [String] = []
                i += 1
                while i < lines.count, !(trimmed(lines[i]).hasPrefix(mark) && trimmed(lines[i]).allSatisfy { $0 == mark.first }) {
                    body.append(String(lines[i].dropFirst(lines[i].prefix(indent).prefix { $0.isWhitespace }.count))); i += 1
                }
                out.append(.code(body.joined(separator: "\n"))); i += 1; continue
            }
            if match(#"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#, line) != nil { flush(); out.append(.rule); i += 1; continue }
            if let heading = match(#"^\s{0,3}#{1,6}\s+(.*)$"#, line) {
                flush(); indents = []
                var title = trimmed(heading[1])
                while title.hasSuffix("#") { title.removeLast() }
                out.append(.heading(inline(trimmed(title)))); i += 1; continue
            }
            if match(quoted, line) != nil {
                flush()
                var body: [String] = []
                while i < lines.count, let quote = match(quoted, lines[i]) { body.append(quote[1]); i += 1 }
                out.append(.quote(blocks(body.joined(separator: "\n")))); continue
            }
            if line.contains("|"), i + 1 < lines.count, lines[i + 1].contains("|"),
               match(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#, lines[i + 1]) != nil {
                flush()
                let names = cells(line)
                i += 2
                var rows: [[MarkdownBlock.Cell]] = []
                while i < lines.count, lines[i].contains("|") { rows.append(row(names, cells(lines[i]))); i += 1 }
                out.append(rows.isEmpty ? .paragraph([MarkdownRun(text: names.filter { !$0.isEmpty }.joined(separator: " · "), bold: true)]) : .table(rows))
                continue
            }
            if let item = match(#"^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$"#, line) {
                flush()
                // Two more spaces than the item above belong to it.
                while let last = indents.last, last > indent - 2 { indents.removeLast() }
                indents.append(indent)
                out.append(.item(depth: min(indents.count - 1, 2), marker: item[2].first!.isNumber ? item[2] : "•", inline(trimmed(item[3])))); i += 1; continue
            }
            if case .item(let depth, let marker, let above)? = out.last, paragraph.isEmpty, indent >= 2 {
                // More of the item above.
                out[out.count - 1] = .item(depth: depth, marker: marker, joined(above, inline(trimmed(line))))
            } else {
                if paragraph.isEmpty { indents = [] }
                paragraph.append(line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression))
            }
            i += 1
        }
        flush()
        return out
    }
    private static let quoted = #"^\s{0,3}>\s?(.*)$"#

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
    private static func indent(_ line: String) -> Int { line.prefix { $0.isWhitespace }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

    /// The groups of a match, the whole of it first.
    private static func match(_ pattern: String, _ line: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let found = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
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
            let lines = value.replacingOccurrences(of: #"(?i)\s*<br\s*/?>\s*"#, with: "\n", options: .regularExpression)
            return .init(label: i < names.count ? inline(names[i]) : [], value: runs(lines.components(separatedBy: "\n")))
        }
    }

    // MARK: Runs

    private static func runs(_ lines: [String]) -> [MarkdownRun] {
        lines.dropFirst().reduce(inline(lines.first ?? "")) { joined($0, inline($1)) }
    }
    private static func joined(_ a: [MarkdownRun], _ b: [MarkdownRun]) -> [MarkdownRun] { merged(a + [MarkdownRun(text: "\n")] + b) }
    private static func merged(_ runs: [MarkdownRun]) -> [MarkdownRun] {
        var out: [MarkdownRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.sameStyle(run) { out[out.count - 1].text += run.text } else { out.append(run) }
        }
        return out
    }

    /// Bold, italic, code and links of one line. Anything unclosed stays as it is written.
    static func inline(_ line: String) -> [MarkdownRun] {
        var out: [MarkdownRun] = []
        parse(Array(line), MarkdownRun(text: ""), &out)
        return merged(out)
    }

    private static func parse(_ s: [Character], _ style: MarkdownRun, _ out: inout [MarkdownRun]) {
        func add(_ text: some Sequence<Character>, code: Bool = false) {
            var run = style
            run.text = String(text); run.code = code
            out.append(run)
        }
        func find(_ mark: String, from: Int) -> Int? {
            let mark = Array(mark)
            return from <= s.count - mark.count ? (from...(s.count - mark.count)).first { Array(s[$0..<($0 + mark.count)]) == mark } : nil
        }
        /// Underscores need something other than a word outside both of them; asterisks do not.
        func stands(_ start: Int, _ after: Int, _ c: Character) -> Bool {
            c != "_" || !((start > 0 && isWord(s[start - 1])) || (after < s.count && isWord(s[after])))
        }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var i = 0
        while i < s.count {
            let c = s[i]
            // Escaped punctuation: \*
            if c == "\\", i + 1 < s.count, "\\`*_{}[]()#+-.!|>~".contains(s[i + 1]) { add([s[i + 1]]); i += 2; continue }
            // Code span: `code`
            if c == "`", let end = find("`", from: i + 1), end > i + 1 { add(s[(i + 1)..<end], code: true); i = end + 1; continue }
            // Link: [label](address "title"). Only web addresses open; of anything else the label is what there is to read.
            // A picture is not fetched: its description is a link to it.
            let open = c == "!" && i + 1 < s.count && s[i + 1] == "[" ? i + 1 : i
            if s[open] == "[", style.link == nil, let close = find("](", from: open + 1), close > open + 1, let end = closing(s, close + 2) {
                let url = trimmed(String(s[(close + 2)..<end])).components(separatedBy: " ")[0]
                var inner = style
                inner.link = url.hasPrefix("https://") || url.hasPrefix("http://") ? url : nil
                parse(Array(s[(open + 1)..<close]), inner, &out)
                i = end + 1; continue
            }
            if c == "*" || c == "_" {
                // Bold: **text** or __text__
                if i + 1 < s.count, s[i + 1] == c, var end = find(String([c, c]), from: i + 2) {
                    // ***both***: the last two of the closing three are the bold ones.
                    while end + 2 < s.count, s[end + 2] == c { end += 1 }
                    if end > i + 2, stands(i, end + 2, c) {
                        var inner = style
                        inner.bold = true
                        parse(Array(s[(i + 2)..<end]), inner, &out); i = end + 2; continue
                    }
                }
                // Italic: *text* or _text_ (an underscore inside a word, as in snake_case, is literal)
                if i + 1 < s.count, !s[i + 1].isWhitespace, s[i + 1] != c {
                    var end = find(String(c), from: i + 1)
                    while let at = end, at + 1 < s.count, s[at + 1] == c { end = find(String(c), from: at + 2) }
                    if let end, end > i + 1, !s[end - 1].isWhitespace, stands(i, end + 1, c) {
                        var inner = style
                        inner.italic = true
                        parse(Array(s[(i + 1)..<end]), inner, &out); i = end + 1; continue
                    }
                }
            }
            add([c]); i += 1
        }
    }

    /// The bracket that ends an address starting at `from`; an address may have brackets of its own.
    private static func closing(_ s: [Character], _ from: Int) -> Int? {
        var depth = 0
        for i in from..<max(from, s.count) {
            if s[i] == "(" { depth += 1 }
            if s[i] == ")" { if depth == 0 { return i }; depth -= 1 }
        }
        return nil
    }
}
