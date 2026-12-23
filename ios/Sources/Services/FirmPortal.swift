// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CryptoKit
import Observation
import Security

// Firm review: a lawyer answers and signs off client matters from a firm's intake portal.
// Spec: docs/specs/2026-11-19-firm-review.md. The account session goes only to hosts in
// ContractBrand.firmPortals (host or host/office); a trial code (typed by the lawyer, never bundled) lives in the Keychain.

// MARK: - Wire models (lenient: the portal adds fields over time)

struct FirmMe: Decodable, Equatable {
    let kind: String
    let name: String?
    let status: String?
    let lawyerId: String?
    let trialUntil: String?
    let firm: FirmName?
    /// The firm's catalog name for this lawyer ({ en, zh }), set when the firm approves the account.
    let lawyerName: FirmName?
    /// Catalog title and office of the linked lawyer (null when the account is not linked).
    let lawyerTitle: FirmName?
    let lawyerOffice: FirmName?
    /// "demo" when the account sees demo matters only.
    let scope: String?
}

/// Text in several languages from the portal (`en`, `zh`, and optionally `zht`, `ja`, `ms`, ...).
/// Shown in the app language when present, else English, else Chinese, else anything.
struct FirmName: Decodable, Equatable, Hashable {
    let values: [String: String]
    init(en: String? = nil, zh: String? = nil) {
        values = [("en", en), ("zh", zh)].reduce(into: [:]) { if let v = $1.1 { $0[$1.0] = v } }
    }
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: String?].self)
        values = raw.compactMapValues { $0 }.filter { !$0.value.isEmpty }
    }
    var en: String? { values["en"] }
    var zh: String? { values["zh"] }
    func text(locale: String) -> String {
        let keys: [String]
        switch locale {
        case "zh-Hant": keys = ["zht", "zh"]
        case let l where l.hasPrefix("zh"): keys = ["zh"]
        default: keys = [locale, String(locale.prefix(2))]
        }
        for k in keys + ["en", "zh"] { if let v = values[k] { return v } }
        return values.sorted { $0.key < $1.key }.first?.value ?? ""
    }
    var text: String { text(locale: L10n.locale) }
}

struct FirmConsult: Decodable, Equatable, Hashable {
    let status: String?
    let times: String?
    let note: String?
    let lawyerName: String?
    /// The chosen lawyer's name in several languages; `lawyerName` is the English fallback.
    let lawyerNames: FirmName?
    var lawyerDisplayName: String? {
        if let n = lawyerNames?.text, !n.isEmpty { return n }
        return lawyerName.flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct FirmMatterSummary: Decodable, Identifiable, Equatable, Hashable {
    let id: String
    let status: String
    let updatedAt: String
    let template: FirmName?
    let client: String?
    let company: String?
    let versions: Int?
    let lawyerName: String?
    /// The chosen lawyer's name in several languages; `lawyerName` is the English fallback.
    let lawyerNames: FirmName?
    var lawyerDisplayName: String? {
        if let n = lawyerNames?.text, !n.isEmpty { return n }
        return lawyerName.flatMap { $0.isEmpty ? nil : $0 }
    }
    let consult: FirmConsult?
    let forLawyerCount: Int?
    let wantsCall: Bool?
    /// `review_requested` | `call_requested` | `client_replied`; older portals omit it (derived below).
    let attention: String?
    /// Portal this matter came from; set by the app after loading (never sent by the server).
    var linkID: String?
    /// Unique across linked portals (two firms may reuse a matter id).
    var uid: String { (linkID ?? "") + "#" + id }
}

/// A matter in one linked portal: what the inbox navigates to.
struct FirmMatterRef: Hashable { let portal: String; let id: String }

struct FirmMatterList: Decodable {
    let serverTime: String?
    let matters: [FirmMatterSummary]
}

struct FirmFlag: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let level: String?
    let section: String?
    let title: String?
    let risk: String?
}

struct FirmVersionNotes: Decodable, Equatable, Hashable {
    let changes: [String]?
    let flags: [FirmFlag]?
}

struct FirmVersion: Decodable, Equatable, Hashable, Identifiable {
    let n: Int
    let markdown: String
    let by: String?
    let lawyer: String?
    let signed: Bool?
    let pdfUrl: String?
    let notes: FirmVersionNotes?
    var id: Int { n }
}

struct FirmForLawyer: Decodable, Equatable, Hashable {
    let text: String
    let section: String?
    let flag: String?
    let version: Int?
}

struct FirmTranscriptEntry: Decodable, Equatable, Hashable {
    let role: String
    let content: String
    let name: String?
    let at: String?
    let version: Int?
}

struct FirmSignoff: Decodable, Equatable, Hashable {
    let name: String?
    let version: Int?
    let at: String?
}

struct FirmMatter: Decodable, Equatable {
    let id: String
    let status: String
    let updatedAt: String
    let template: FirmName?
    let client: String?
    let company: String?
    let lawyerName: String?
    /// The chosen lawyer's name in several languages; `lawyerName` is the English fallback.
    let lawyerNames: FirmName?
    var lawyerDisplayName: String? {
        if let n = lawyerNames?.text, !n.isEmpty { return n }
        return lawyerName.flatMap { $0.isEmpty ? nil : $0 }
    }
    let consult: FirmConsult?
    let transcript: [FirmTranscriptEntry]
    let versions: [FirmVersion]
    let flagState: [String: [String: String]]?
    let forLawyer: [FirmForLawyer]?
    let signoff: FirmSignoff?

    var latest: FirmVersion? { versions.max { $0.n < $1.n } }
    var previous: FirmVersion? {
        guard let latest else { return nil }
        return versions.filter { $0.n < latest.n }.max { $0.n < $1.n }
    }
    /// The version whose red flags were discussed with the client: the latest version that has settlements
    /// (flag ids are per version, so a later draft's list cannot inherit them), else the latest version.
    var flagsVersion: FirmVersion? {
        versions.filter { v in !(flagState?[String(v.n)] ?? [:]).isEmpty && !(v.notes?.flags ?? []).isEmpty }
            .max { $0.n < $1.n } ?? latest
    }
    /// Red flags of the latest version that the settled version did not have (by title): they still need a look.
    var newFlags: [FirmFlag] {
        guard let latest, let settled = flagsVersion, settled.n != latest.n else { return [] }
        let known = Set((settled.notes?.flags ?? []).map { FirmDiff.visible($0.title ?? "") })
        return (latest.notes?.flags ?? []).filter { !known.contains(FirmDiff.visible($0.title ?? "")) }
    }
    /// How a red flag of `flagsVersion` was settled: `noted` (changed), `kept`, `lawyer`, or nil (open).
    func settlement(of flag: FirmFlag) -> String? {
        guard let v = flagsVersion else { return nil }
        return flagState?[String(v.n)]?[flag.id]
    }
}

struct FirmSignoffResult: Decodable { let ok: Bool; let finalPdf: String? }
struct FirmVersionResult: Decodable { let ok: Bool; let n: Int }
struct FirmOK: Decodable { let ok: Bool }

// MARK: - Inbox grouping (pure, tested)

enum FirmInbox {
    enum Group: String, CaseIterable { case needsYou, waiting, inProgress, done }

    /// What stands in for the list when it has no rows: a spinner until the first load, "nothing here" after it,
    /// and nothing when the load failed (the error line says why).
    enum Placeholder: Equatable { case loading, empty }
    static func placeholder(hasMatters: Bool, listed: Bool, failed: Bool) -> Placeholder? {
        if hasMatters || failed { return nil }
        return listed ? .empty : .loading
    }

    /// Why a matter needs the lawyer now, or nil.
    static func reason(_ m: FirmMatterSummary) -> String? {
        if let a = m.attention, ["review_requested", "call_requested", "client_replied"].contains(a) { return a }
        if m.attention == nil {
            if m.consult?.status == "requested" { return "call_requested" }
            if m.status == "review" { return "review_requested" }
        }
        return nil
    }

    static func group(_ m: FirmMatterSummary) -> Group {
        if ["signed", "closed"].contains(m.status) { return .done }
        if reason(m) != nil { return .needsYou }
        if m.status == "awaiting_client" { return .waiting }
        return .inProgress
    }

    static func grouped(_ list: [FirmMatterSummary]) -> [(Group, [FirmMatterSummary])] {
        Group.allCases.compactMap { g in
            let items = list.filter { group($0) == g }
            return items.isEmpty ? nil : (g, items)
        }
    }

    static func reasonKey(_ reason: String) -> String {
        switch reason {
        case "call_requested": "firm.reason.call"
        case "client_replied": "firm.reason.reply"
        default: "firm.reason.review"
        }
    }
}

// MARK: - Paragraph diff (pure, tested)

enum FirmDiff {
    enum Change: Equatable { case same(String), added(String), removed(String) }

    static func paragraphs(_ markdown: String) -> [String] {
        markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Non-empty lines as the reader sees them: legal drafts change a clause line, not a whole article, and a
    /// heading mark or bold (`**`) added to the same words is not a change of text.
    static func lines(_ markdown: String) -> [String] {
        markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map(visible).filter { !$0.isEmpty }
    }
    static func visible(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix("#") { s.removeFirst() }
        s = s.replacingOccurrences(of: "**", with: "")  // "__" stays: underscore blanks are content in drafts
        return s.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    /// LCS over lines; returns the full edit script in document order.
    static func changes(from old: String, to new: String) -> [Change] {
        let a = lines(old), b = lines(new)
        let n = a.count, m = b.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }
        var out: [Change] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { out.append(.same(a[i])); i += 1; j += 1 }
            else if lcs[i + 1][j] >= lcs[i][j + 1] { out.append(.removed(a[i])); i += 1 }
            else { out.append(.added(b[j])); j += 1 }
        }
        while i < n { out.append(.removed(a[i])); i += 1 }
        while j < m { out.append(.added(b[j])); j += 1 }
        return out
    }

    /// Only what changed, with no unchanged paragraphs.
    static func edits(from old: String, to new: String) -> [Change] {
        changes(from: old, to: new).filter { if case .same = $0 { false } else { true } }
    }

    /// A run of words inside a changed sentence; `changed` marks what differs from the other version.
    struct Piece: Equatable { var text: String; var changed: Bool }
    /// What the screen shows: a reworded sentence is one row holding both versions, so they always sit together.
    enum Row: Equatable { case changed(old: [Piece], new: [Piece]), added(String), removed(String) }

    /// The edits as rows in document order, at most `limit`. Within one block of edits, `pairs` decides which
    /// removed line is the earlier version of which added line.
    static func rows(from old: String, to new: String, limit: Int = 12) -> [Row] {
        var out: [Row] = [], removed: [String] = [], added: [String] = []
        func flush() {
            let a = removed.map { tokens($0) }, b = added.map { tokens($0) }
            var i = 0, j = 0
            for p in pairs(a, b) {
                out += removed[i..<p.old].map(Row.removed) + added[j..<p.new].map(Row.added)
                if out.count >= limit { break }
                let words = pieces(a[p.old], b[p.new])
                out.append(.changed(old: words.old, new: words.new))
                i = p.old + 1; j = p.new + 1
            }
            out += removed[i...].map(Row.removed) + added[j...].map(Row.added)
            removed = []; added = []
        }
        for c in changes(from: old, to: new) {
            switch c {
            case .removed(let t): removed.append(t)
            case .added(let t): added.append(t)
            case .same: flush()
            }
            if out.count >= limit { break }
        }
        flush()
        return Array(out.prefix(limit))
    }

    /// The in-order pairing of removed and added lines that fits the whole block best. A pair needs half of its words
    /// in common and counts by the square of what it has above that, so one clear match beats several doubtful ones
    /// (a deleted clause must not take the next clause's new wording). Same rule as Android.
    static func pairs(_ a: [[String]], _ b: [[String]]) -> [(old: Int, new: Int)] {
        // A rewritten document: list it as removed and added rather than guess at pairs.
        guard !a.isEmpty, !b.isEmpty, a.count * b.count <= 10_000,
              a.reduce(0, { $0 + $1.count }) * b.reduce(0, { $0 + $1.count }) <= 2_000_000_000 else { return [] }
        let n = a.count, m = b.count
        let fit = a.map { x in b.map { y -> Double in let s = similarity(x, y) - 0.5; return s >= 0 ? s * s + 0.0001 : -1 } }
        var best = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                best[i][j] = max(best[i + 1][j], best[i][j + 1], fit[i][j] < 0 ? 0 : fit[i][j] + best[i + 1][j + 1])
            }
        }
        var out: [(old: Int, new: Int)] = [], i = 0, j = 0
        while i < n, j < m {
            if fit[i][j] >= 0, best[i][j] == fit[i][j] + best[i + 1][j + 1] { out.append((i, j)); i += 1; j += 1 }
            else if best[i][j] == best[i + 1][j] { i += 1 }
            else { j += 1 }
        }
        return out
    }

    /// Words and amounts ("$10M", "1,000", "post-money") stay whole; CJK characters, spaces and punctuation stand alone.
    static func tokens(_ text: String) -> [String] {
        let chars = Array(text)
        func word(_ i: Int) -> Bool {
            guard chars.indices.contains(i), let u = chars[i].unicodeScalars.first else { return false }
            if "$€£¥%".contains(chars[i]) { return true }
            return (chars[i].isLetter || chars[i].isNumber) && !(0x2E80...0x9FFF).contains(u.value) && !(0xAC00...0xD7AF).contains(u.value)
        }
        var out: [String] = [], current = ""
        for i in chars.indices {
            if word(i) || (".,'’-".contains(chars[i]) && word(i - 1) && word(i + 1)) { current.append(chars[i]); continue }
            if !current.isEmpty { out.append(current); current = "" }
            out.append(String(chars[i]))
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Share of the characters the two lines have in common, in the same word order (spaces ignored): a clause with
    /// the parties swapped is a different clause. Lines that cannot reach one half count as 0.
    static func similarity(_ a: [String], _ b: [String]) -> Double {
        let a = a.filter { $0 != " " }, b = b.filter { $0 != " " }
        let total = (a + b).reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        // Word counts alone are an upper bound and cheap: skip the ordered comparison when even that is too low.
        var left: [String: Int] = [:], shared = 0
        for t in a { left[t, default: 0] += 1 }
        for t in b { if let n = left[t], n > 0 { left[t] = n - 1; shared += t.count } }
        guard 4 * shared >= total else { return 0 }
        let size = b.map(\.count)
        var row = Array(repeating: 0, count: b.count + 1)
        for t in a {
            var diagonal = 0
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = t == b[j] ? diagonal + size[j] : max(above, row[j])
                diagonal = above
            }
        }
        return Double(2 * row[b.count]) / Double(total)
    }

    static func pieces(_ a: [String], _ b: [String]) -> (old: [Piece], new: [Piece]) {
        // Very long lines: show both in full without marking words rather than spend O(n²) on them.
        guard a.count * b.count <= 1_000_000 else { return ([Piece(text: a.joined(), changed: false)], [Piece(text: b.joined(), changed: false)]) }
        let n = a.count, m = b.count
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var old: [Piece] = [], new: [Piece] = []
        func add(_ t: String, _ changed: Bool, to list: inout [Piece]) {
            if list.last?.changed == changed { list[list.count - 1].text += t } else { list.append(Piece(text: t, changed: changed)) }
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { add(a[i], false, to: &old); add(b[j], false, to: &new); i += 1; j += 1 }
            else if j >= m || (i < n && lcs[i + 1][j] >= lcs[i][j + 1]) { add(a[i], true, to: &old); i += 1 }
            else { add(b[j], true, to: &new); j += 1 }
        }
        return (old, new)
    }
}

// MARK: - Portal link

enum FirmPortalLink {
    /// A firm link (`https://host/office/...`) or a bare `host/office` → the allowlisted portal id (`host/office`).
    /// Only https; the office is the whole first path segment. A link to the site root resolves to `host/all`
    /// (all offices) when listed; any other unlisted segment (an event page, say) is refused.
    static func portal(from input: String, allowed: [String] = ContractBrand.firmPortals) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        if let first = url.path.split(separator: "/").first.map({ String($0).lowercased() }) {
            return allowed.contains(host + "/" + first) ? host + "/" + first : nil
        }
        if allowed.contains(host + "/all") { return host + "/all" }
        return allowed.contains(host) ? host : nil
    }

    /// Splits a portal id into its host and path prefix ("" or "/office").
    static func parts(_ portal: String) -> (host: String, prefix: String) {
        let p = portal.split(separator: "/", maxSplits: 1).map(String.init)
        return (p.first ?? "", p.count > 1 ? "/" + p[1] : "")
    }
}

extension FirmPortalLink {
    /// PDFs and other links from the portal open only when they point at an allowlisted https host.
    static func isPortalURL(_ url: URL, allowed: [String] = ContractBrand.firmPortals) -> Bool {
#if DEBUG
        if let base = FirmUITestSeed.base, url.host == base.host, url.port == base.port { return true }
#endif
        return url.scheme == "https" && allowed.map { parts($0).host }.contains(url.host ?? "")
    }
}

/// Keychain storage for a typed trial code, scoped per account. Never synced to iCloud.
enum FirmTrialStore {
    private static let service = ContractBrand.firmTrialKeychainService
#if DEBUG
    /// UI-test builds run unsigned, without a usable Keychain.
    nonisolated(unsafe) private static var memory: [String: String] = [:]
#endif
    static func read(scope: String) -> String? {
#if DEBUG
        if FirmUITestSeed.isOn { return memory[scope] }
#endif
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: scope, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ value: String, scope: String) -> Bool {
#if DEBUG
        if FirmUITestSeed.isOn { memory[scope] = value; return true }
#endif
        clear(scope: scope)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: scope, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { return false }
        AccountCarry.setFirmTrial(value, scope: scope)
        return true
    }
    static func clear(scope: String) {
#if DEBUG
        if FirmUITestSeed.isOn { memory[scope] = nil; return }
#endif
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: scope]
        SecItemDelete(q as CFDictionary)
        AccountCarry.setFirmTrial(nil, scope: scope)
    }
}

// MARK: - Portal client

struct FirmPortalError: UserFacingError, Equatable {
    let code: String
    let status: Int
    var errorDescription: String? {
        switch code {
        case "version_changed": tr("firm.error.versionChanged")
        case "already_signed": tr("firm.error.alreadySigned")
        case "access_pending", "access_revoked", "unauthorized", "trial_expired": tr("firm.error.access")
        default: tr("firm.error.network")
        }
    }
}

/// Transport, injectable for tests and UI fixtures.
protocol FirmTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}
struct URLSessionFirmTransport: FirmTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

struct FirmPortalClient: Sendable {
    /// Portal id from the contract: `host` or `host/office`.
    let portal: String
    let credential: String
    var transport: any FirmTransport = URLSessionFirmTransport()
    var allowed: [String] = ContractBrand.firmPortals

    func request<T: Decodable>(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        guard allowed.contains(portal) else { throw FirmPortalError(code: "host_not_allowed", status: 0) }
        let (host, prefix) = FirmPortalLink.parts(portal)
        var comps = URLComponents()
        comps.scheme = "https"; comps.host = host; comps.path = prefix + "/api/portal/" + path
#if DEBUG
        if let base = FirmUITestSeed.base { comps.scheme = base.scheme; comps.host = base.host; comps.port = base.port }
#endif
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw FirmPortalError(code: "bad_url", status: 0) }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status): (Data, Int)
        do { (data, status) = try await transport.send(req) }
        catch { throw FirmPortalError(code: "network", status: 0) }
        guard (200..<300).contains(status) else {
            let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw FirmPortalError(code: code ?? "http_\(status)", status: status)
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw FirmPortalError(code: "bad_response", status: status) }
    }

    func me() async throws -> FirmMe { try await request("me") }
    func matters() async throws -> FirmMatterList { try await request("matters") }
    func matter(_ id: String) async throws -> FirmMatter { try await request("matter", query: [URLQueryItem(name: "id", value: id)]) }
    func message(_ id: String, text: String, lawyer: String) async throws {
        let _: FirmOK = try await request("matter/message", method: "POST", body: ["id": id, "text": text, "lawyer": lawyer])
    }
    func consult(_ id: String, status: String) async throws {
        let _: FirmOK = try await request("matter/consult", method: "POST", body: ["id": id, "status": status])
    }
    func setStatus(_ id: String, status: String) async throws {
        let _: FirmOK = try await request("matter/update", method: "POST", body: ["id": id, "status": status])
    }
    func saveVersion(_ id: String, markdown: String, note: String, lawyer: String) async throws -> Int {
        let r: FirmVersionResult = try await request("matter/version", method: "POST", body: ["id": id, "markdown": markdown, "note": note, "lawyer": lawyer])
        return r.n
    }
    /// `details`: the lawyer's own `firm`, `title` and `admission`, for portals without a roster (printed on the
    /// final PDF's review line); empty values are omitted.
    func signoff(_ id: String, version: Int, name: String, details: [String: String] = [:]) async throws -> String? {
        var body: [String: Any] = ["id": id, "version": version, "name": name,
                                   "checks": ["conflicts": true, "engagement": true, "reviewed": true]]
        for (k, v) in details where !v.isEmpty { body[k] = v }
        let r: FirmSignoffResult = try await request("matter/signoff", method: "POST", body: body)
        return r.finalPdf
    }
}

// MARK: - Connection state

/// One linked portal for the signed-in account: its access, identity and matters.
@MainActor @Observable
final class FirmLink {
    let portalID: String
    private(set) var me: FirmMe?
    private(set) var matters: [FirmMatterSummary] = []
    private(set) var access: FirmPortal.Access = .none
    private(set) var loadError: String?
    /// True once the matter list has loaded at least once, so an empty list means "nothing here" rather than "not loaded yet".
    private(set) var listed = false
    /// Portal error code of the last failed access check (e.g. `unauthorized`, `network`).
    private(set) var lastErrorCode: String?
    /// Unnamed matters (no client, company or template): the draft's first heading by matter id, as the matter screen shows.
    private(set) var headings: [String: String] = [:]
    /// Trial code for this portal, read from the Keychain once rather than per request.
    let trialCode: String?
    private let session: () -> String?
    private let transport: () -> any FirmTransport
    /// Prefix under which this account's own review details for this portal are remembered (nil: not remembered).
    private let detailsKey: String?

    init(portalID: String, trialCode: String?, detailsKey: String? = nil, session: @escaping () -> String?, transport: @escaping () -> any FirmTransport) {
        self.portalID = portalID; self.trialCode = trialCode; self.detailsKey = detailsKey; self.session = session; self.transport = transport
    }

    /// What a lawyer on a portal without a roster may add to the review line: "<name>, <title>, <firm> (admitted in <admission>)".
    static let detailFields = ["title", "firm", "admission"]

    /// A portal without a roster (a partner network) knows the lawyer only by account name, so the lawyer
    /// may add their title, firm and admission to the review line on the final PDF.
    var asksDetails: Bool { me?.kind == "lawyer" && (me?.lawyerName?.text ?? "").isEmpty }
    var savedDetails: [String: String] {
        get {
            guard let detailsKey else { return [:] }
            return Self.detailFields.reduce(into: [:]) { $0[$1] = UserDefaults.standard.string(forKey: detailsKey + $1) ?? "" }
        }
        set { if let detailsKey { for f in Self.detailFields { UserDefaults.standard.set(newValue[f] ?? "", forKey: detailsKey + f) } } }
    }

    var firmName: String { me?.firm.map(\.text).flatMap { $0.isEmpty ? nil : $0 } ?? portalID }
    var lawyerName: String {
        guard me?.kind == "lawyer" else { return "" }
        if let n = me?.lawyerName?.text, !n.isEmpty { return n }
        return me?.name ?? ""
    }
    var needsYouCount: Int { matters.filter { FirmInbox.group($0) == .needsYou }.count }
    var isTrial: Bool { me?.kind == "trial" }

    var client: FirmPortalClient? {
        guard let session = session() else { return nil }
        return FirmPortalClient(portal: portalID, credential: trialCode ?? session, transport: transport())
    }

    func signer(for m: FirmMatter) -> FirmPortal.Signer? {
        FirmPortal.signer(kind: me?.kind, demo: me?.scope == "demo", rosterName: me?.lawyerName?.text, title: me?.lawyerTitle?.text,
                          office: me?.lawyerOffice?.text, accountName: me?.name, matterLawyer: m.lawyerDisplayName, firmName: firmName)
    }

    /// Set when the link is dropped; a late reply for it is ignored.
    var closed = false

    func check() async {
        guard !closed, let client else { access = .none; return }
        let previous = access
        if access != .approved { access = .checking }
        do {
            let me = try await client.me()
            guard !closed else { return }
            self.me = me
            access = FirmPortal.access(forStatus: me.status)
            if access == .approved { await refresh() } else { matters = [] }
        } catch let e as FirmPortalError {
            guard !closed else { return }
            lastErrorCode = e.code
            access = FirmPortal.access(after: e, previous: previous)
            if access != .approved { matters = [] }
            loadError = e.errorDescription
        } catch {
            guard !closed else { return }
            access = FirmPortal.access(after: FirmPortalError(code: "network", status: 0), previous: previous)
        }
    }

    /// The list carries no draft text, so unnamed rows would read "—": fetch those few matters once for their heading.
    private func fillHeadings(_ client: FirmPortalClient, _ list: [FirmMatterSummary]) async {
        let missing = list.filter { FirmText.unnamed($0.client, $0.company, $0.template?.text) && headings[$0.id] == nil }.prefix(12)
        for m in missing {
            let heading = FirmMarkdown.firstHeading((try? await client.matter(m.id))?.latest?.markdown)
            guard !closed else { return }
            if let heading { headings[m.id] = heading }
        }
    }

    func refresh() async {
        guard !closed, access == .approved, let client else { return }
        do {
            var list = try await client.matters().matters
            guard !closed else { return }
            for i in list.indices { list[i].linkID = portalID }
            matters = list
            listed = true
            loadError = nil
            await fillHeadings(client, list)
        } catch let e as FirmPortalError {
            guard !closed else { return }
            access = FirmPortal.access(after: e, previous: access)
            if access != .approved { matters = [] }
            loadError = e.errorDescription
        } catch {
            guard !closed else { return }
            loadError = tr("firm.error.network")
        }
    }
}

/// All portals the signed-in account has linked. The Reviews tab merges their matters; each action goes to
/// the matter's own portal.
@MainActor @Observable
final class FirmPortal {
    static let shared = FirmPortal()

    enum Access: Equatable { case none, checking, pending, approved, revoked, failed }
    private(set) var links: [FirmLink] = []
    var transport: any FirmTransport = {
#if DEBUG
        if FirmUITestFixture.isOn { return FirmUITestFixture() }
#endif
        return URLSessionFirmTransport()
    }()

    /// Approved when any linked portal is: that is what shows the Reviews tab.
    var access: Access { Self.combined(links.map(\.access)) }
    nonisolated static func combined(_ all: [Access]) -> Access {
        for a in [Access.approved, .checking, .pending, .revoked, .failed] where all.contains(a) { return a }
        return .none
    }
    var approved: [FirmLink] { links.filter { $0.access == .approved } }
    var matters: [FirmMatterSummary] { approved.flatMap(\.matters) }
    var loadError: String? { approved.lazy.compactMap(\.loadError).first }
    var listed: Bool { approved.allSatisfy(\.listed) }
    var needsYouCount: Int { approved.reduce(0) { $0 + $1.needsYouCount } }
    func link(_ portal: String?) -> FirmLink? { links.first { $0.portalID == portal } }

    /// Who signs a matter. A signature comes from the signed-in identity, never from typing.
    /// A trial code has no person behind it, so a demo signs as the matter's lawyer (and says so).
    nonisolated struct Signer: Equatable, Sendable { let name: String; var detail: String? = nil; let demo: Bool }
    /// Mirrors the portal: a lawyer linked to the firm's roster signs as that lawyer; an unlinked full account
    /// signs under its account name; a trial code or an unlinked demo account signs as the matter's lawyer.
    nonisolated static func signer(kind: String?, demo: Bool, rosterName: String?, title: String?, office: String?,
                                   accountName: String?, matterLawyer: String?, firmName: String) -> Signer? {
        func nonEmpty(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
        if kind == "lawyer", let n = nonEmpty(rosterName) {
            let detail = [nonEmpty(title), nonEmpty(office)].compactMap { $0 }.joined(separator: " · ")
            return Signer(name: n, detail: detail.isEmpty ? nil : detail, demo: false)
        }
        if kind == "lawyer", !demo { return nonEmpty(accountName).map { Signer(name: $0, demo: false) } }
        return nonEmpty(nonEmpty(matterLawyer) ?? firmName).map { Signer(name: $0, demo: true) }
    }

    /// Account scope (region host + user id): a link or trial code saved by one account is never used by another.
    private(set) var scope: String?
    nonisolated static func accountScope(userID: Int, base: URL) -> String {
        SHA256.hash(data: Data((base.absoluteString + "#" + String(userID)).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private var linksKey: String? { scope.map { "firm.links." + $0 } }
    /// Before 1.13.1 an account kept one link here, its trial code under the bare scope.
    private var legacyKey: String? { scope.map { "firm.link." + $0 } }
    nonisolated static func trialAccount(scope: String, portal: String) -> String { scope + "|" + portal }
    nonisolated static func detailsKey(scope: String, portal: String) -> String { "firm.own." + trialAccount(scope: scope, portal: portal) + "." }

    private var session: String? {
#if DEBUG
        if FirmUITestSeed.isOn { return FirmUITestSeed.session }
#endif
        return SessionStore.current
    }

    private func makeLink(_ portal: String, trialCode: String?) -> FirmLink {
        FirmLink(portalID: portal, trialCode: trialCode, detailsKey: scope.map { Self.detailsKey(scope: $0, portal: portal) }, session: { [weak self] in self?.session },
                 transport: { [weak self] in self?.transport ?? URLSessionFirmTransport() })
    }

    private func save() {
        guard let key = linksKey else { return }
        if links.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(links.map(\.portalID), forKey: key) }
    }

    /// Restores the saved links for the current account and checks access. Offline at launch: stays hidden,
    /// retried on the next foreground.
    func restore(userID: Int?) async {
        reset()
        guard let session else { return }
        let base = Backend.baseURL
        var id = userID ?? 0
#if DEBUG
        if FirmUITestSeed.isOn { id = FirmUITestSeed.userID }
#endif
        // A restored session starts with a placeholder id 0, which must never become a scope
        // (it would be shared by every account on the device): ask the account server who this is.
        if id <= 0 { id = (try? await API.shared.verifiedAccount(sessionID: session, baseURL: base).id) ?? 0 }
        guard id > 0, self.session == session, Backend.baseURL == base else { return }
        let scope = Self.accountScope(userID: id, base: base)
        self.scope = scope
        migrateLegacyLink(scope: scope)
        let saved = (linksKey.flatMap { UserDefaults.standard.stringArray(forKey: $0) } ?? [])
            .filter { ContractBrand.firmPortals.contains($0) }
        links = saved.map { makeLink($0, trialCode: FirmTrialStore.read(scope: Self.trialAccount(scope: scope, portal: $0))) }
        await checkAll()
    }

    private func migrateLegacyLink(scope: String) {
        guard let old = legacyKey, let portal = UserDefaults.standard.string(forKey: old), let key = linksKey else { return }
        if let code = FirmTrialStore.read(scope: scope) {
            if FirmTrialStore.save(code, scope: Self.trialAccount(scope: scope, portal: portal)) { FirmTrialStore.clear(scope: scope) }
        }
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(portal) { list.append(portal) }
        UserDefaults.standard.set(list, forKey: key)
        UserDefaults.standard.removeObject(forKey: old)
    }

    /// Links a portal (or re-links one already listed, e.g. with a new trial code). Returns nil on success,
    /// otherwise the message to show; a link that could not be established is not kept.
    func connect(portal: String, trialCode: String? = nil) async -> String? {
        guard let scope else { return tr("firm.error.network") }
        let account = Self.trialAccount(scope: scope, portal: portal)
        let code = trialCode?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let code {
            // Never fall back to sending the account session when the code could not be stored.
            guard FirmTrialStore.save(code, scope: account) else { return tr("error.sessionSaveFailed") }
        } else {
            FirmTrialStore.clear(scope: account)
        }
        drop(portal)
        let link = makeLink(portal, trialCode: code)
        links.append(link)
        save()
        await link.check()
        guard self.scope == scope else { return nil }
        if let message = Self.joinRefusal(access: link.access, lastErrorCode: link.lastErrorCode, withCode: code != nil, loadError: link.loadError) {
            disconnect(portal)
            return message
        }
        return nil
    }

    /// Why a just-made link is not kept, or nil to keep it. A rejected trial code ends as `.revoked` on its first
    /// check; it is refused as an invalid code rather than kept as a dead link (same as Android).
    static func joinRefusal(access: Access, lastErrorCode: String?, withCode: Bool, loadError: String?) -> String? {
        if withCode, ["unauthorized", "trial_expired"].contains(lastErrorCode ?? "") { return tr("firm.trial.invalid") }
        if access == .failed || access == .none { return loadError ?? tr("firm.error.network") }
        return nil
    }

    private func drop(_ portal: String) {
        links.filter { $0.portalID == portal }.forEach { $0.closed = true }
        links.removeAll { $0.portalID == portal }
    }

    /// Unlinks one portal and forgets its trial code.
    func disconnect(_ portal: String) {
        drop(portal)
        if let scope {
            FirmTrialStore.clear(scope: Self.trialAccount(scope: scope, portal: portal))
            for f in FirmLink.detailFields { UserDefaults.standard.removeObject(forKey: Self.detailsKey(scope: scope, portal: portal) + f) }
        }
        save()
    }

    /// Unlinks every portal (account deletion): links and trial codes leave the device.
    func disconnectAll() {
        for l in links { disconnect(l.portalID) }
        if let scope { FirmTrialStore.clear(scope: scope) }
        if let old = legacyKey { UserDefaults.standard.removeObject(forKey: old) }
    }

    /// Error codes meaning the credential no longer opens this portal.
    static let lostAccessCodes: Set<String> = ["access_revoked", "unauthorized", "trial_expired"]

    /// Status from `me` → access. Only an explicit "approved" opens the Reviews tab; anything unknown waits.
    static func access(forStatus status: String?) -> Access {
        switch status {
        case "approved": .approved
        case "revoked": .revoked
        default: .pending
        }
    }

    /// Access after a failed check: the portal's verdict when it gave one; on a network or server error the
    /// last known state stands (never upgraded), and a first check that could not complete is `.failed`.
    static func access(after error: FirmPortalError, previous: Access) -> Access {
        if lostAccessCodes.contains(error.code) { return .revoked }
        if error.code == "access_pending" { return .pending }
        return [.none, .checking, .failed].contains(previous) ? .failed : previous
    }

    func checkAll() async {
        await withTaskGroup(of: Void.self) { g in for l in links { g.addTask { await l.check() } } }
    }

    /// Re-checks links that could not be established (offline launch, portal error).
    func retry() async {
        let stale = links.filter { [.failed, .checking].contains($0.access) }
        await withTaskGroup(of: Void.self) { g in for l in stale { g.addTask { await l.check() } } }
    }

    func refresh() async {
        await withTaskGroup(of: Void.self) { g in for l in approved { g.addTask { await l.refresh() } } }
    }

    /// Called on sign-out and account switch: forget in-memory state (stored links are account-scoped).
    func reset() {
        links.forEach { $0.closed = true }
        scope = nil; links = []
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
