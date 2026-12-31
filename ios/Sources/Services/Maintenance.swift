// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// 「正在维护」（dev-board#3198）：状态码 503 且响应体带 `maintenance` 对象才算，不看 message。
struct MaintenanceAnswer: Equatable, Sendable { let until: String? }

/// What the server said about a request, read in one place (`URLSession.answered`): `message` is the sentence to show, in
/// place of the general one for a request that failed.
protocol AnswerError: UserFacingError { var message: String { get } }

/// The request met maintenance: not a failure of what was asked, and `message` is the sentence to show.
struct MaintenanceError: AnswerError {
    let message: String
    var errorDescription: String? { message }
}

/// A 502 that says the request may have been carried out all the same: look at the result first, then decide whether to
/// send it again; never sent again by itself. Not maintenance.
struct MaybeProcessedError: AnswerError {
    var message: String { tr("error.maybeProcessed") }
    var errorDescription: String? { message }
}

func maybeProcessed(status: Int, body: Data) -> Bool {
    status == 502 && (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["reason"] as? String == "maybe_processed"
}

/// The one reader of a maintenance answer; nil for every other answer, including an ordinary 503.
func maintenanceOf(status: Int, body: Data) -> MaintenanceAnswer? {
    guard status == 503, let reply = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let value = reply["maintenance"] as? [String: Any] else { return nil }
    return MaintenanceAnswer(until: value["until"] as? String)
}

private func maintenanceEnd(_ until: String?) -> Date? {
    guard let until, until.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression) != nil else { return nil }
    return ISO8601DateFormatter().date(from: until.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
}

/// The sentence to show, in the phone's time zone. No time, one that cannot be read or one that has passed: "later".
func maintenanceLine(until: String?, now: Date, zone: TimeZone = .current) -> String {
    guard let end = maintenanceEnd(until), end > now else { return tr("maintenance.later") }
    let clock = DateFormatter()
    clock.locale = Locale(identifier: "en_US_POSIX"); clock.timeZone = zone; clock.dateFormat = "HH:mm"
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    if calendar.isDate(end, inSameDayAs: now) { return tr("maintenance.today", ["time": clock.string(from: end)]) }
    let day = DateFormatter()
    day.locale = Locale(identifier: L10n.locale); day.calendar = calendar; day.timeZone = zone
    day.setLocalizedDateFormatFromTemplate("MMMd")
    return tr("maintenance.day", ["date": day.string(from: end), "time": clock.string(from: end)])
}

/// Which server addresses are in maintenance; in memory only. Every answer read through `URLSession.answered` goes
/// through here: a maintenance answer starts it (and reaches the caller as `MaintenanceError`), any other answer except
/// 502 and 504 ends it. No answer at all changes nothing. Meanwhile there is one probe per address.
final class Maintenance: @unchecked Sendable {
    struct Answer: Sendable { let status: Int; let body: Data; let retryAfter: String? }
    private final class Down {
        let session: URLSession
        var until: String?
        var wait: TimeInterval = 60
        var probing: Task<Void, Never>?
        var timer: Task<Void, Never>?
        var untilTimer: Task<Void, Never>?
        init(_ session: URLSession) { self.session = session }
    }

    static let shared = Maintenance(changed: { Task { @MainActor in MaintenanceState.shared.sync() } })

    private let lock = NSRecursiveLock()
    private var downs: [String: Down] = [:]
    private var lines: [String: String] = [:]
    private var shown: Set<String> = []
    private let clock: @Sendable () -> Date
    private let random: @Sendable () -> Double
    private let pause: @Sendable (TimeInterval) async throws -> Void
    /// Asks the address once; nil when there was no answer.
    private let ask: @Sendable (URLSession, String) async -> Answer?
    private let changed: @Sendable () -> Void

    init(clock: @escaping @Sendable () -> Date = { Date() }, random: @escaping @Sendable () -> Double = { .random(in: 0..<1) },
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         ask: @escaping @Sendable (URLSession, String) async -> Answer? = Maintenance.askReady,
         changed: @escaping @Sendable () -> Void = {}) {
        self.clock = clock; self.random = random; self.pause = pause; self.ask = ask; self.changed = changed
    }

    static func origin(_ url: URL?) -> String {
        guard let url, let scheme = url.scheme, let host = url.host else { return "" }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "http" ? 80 : 443))"
    }

    /// The sentence while that address is in maintenance.
    func line(_ url: URL?) -> String? { lock.withLock { lines[Self.origin(url)] } }
    /// The sentence for each address in maintenance.
    var current: [String: String] { lock.withLock { lines } }
    /// Whether a stored error is a maintenance sentence, so a page can keep it current or drop it.
    func isLine(_ text: String?) -> Bool { lock.withLock { text.map(shown.contains) ?? false } }

    /// Throws when this is a maintenance answer.
    func check(_ response: URLResponse, body: Data, session: URLSession) throws {
        guard let http = response as? HTTPURLResponse else { return }
        let answer = Answer(status: http.statusCode, body: body, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        if let line = observe(session, Self.origin(http.url), answer) { throw MaintenanceError(message: line) }
    }

    /// The sentence when this is a maintenance answer, otherwise nil.
    @discardableResult
    private func observe(_ session: URLSession, _ origin: String, _ answer: Answer) -> String? {
        lock.withLock {
            let known = downs[origin]
            guard let found = maintenanceOf(status: answer.status, body: answer.body) else {
                if let known, answer.status != 502, answer.status != 504 {
                    downs[origin] = nil; lines[origin] = nil
                    known.timer?.cancel(); known.untilTimer?.cancel()
                    changed()
                }
                return nil
            }
            let down = known ?? Down(session)
            downs[origin] = down
            down.until = found.until
            let seconds = answer.retryAfter?.trimmingCharacters(in: .whitespaces) ?? ""
            down.wait = seconds.isEmpty || seconds.contains(where: { !("0"..."9").contains($0) }) ? 60 : min(300, max(30, TimeInterval(seconds) ?? 60))
            down.untilTimer?.cancel()
            if let left = maintenanceEnd(found.until)?.timeIntervalSince(clock()), left > 0 {
                down.untilTimer = Task { [weak self] in
                    guard let self, (try? await self.pause(left)) != nil else { return }
                    self.repeatLine(origin, down)
                }
            }
            if known == nil { schedule(origin, down) }
            return say(origin, down)
        }
    }

    private func repeatLine(_ origin: String, _ down: Down) { lock.withLock { if downs[origin] === down { say(origin, down) } } }

    @discardableResult
    private func say(_ origin: String, _ down: Down) -> String {
        let line = maintenanceLine(until: down.until, now: clock())
        shown.insert(line)
        if lines[origin] != line { lines[origin] = line; changed() }
        return line
    }

    private func schedule(_ origin: String, _ down: Down) {
        down.timer?.cancel()
        let wait = down.wait * (0.8 + random() * 0.4)
        down.timer = Task { [weak self] in
            guard let self, (try? await self.pause(wait)) != nil else { return }
            self.probe(origin)
        }
    }

    /// Asks once now (foreground, retry). Nil when that address is not in maintenance; the running probe when there is one.
    @discardableResult
    func probeNow(_ url: URL?) -> Task<Void, Never>? { probe(Self.origin(url)) }

    @discardableResult
    private func probe(_ origin: String) -> Task<Void, Never>? {
        lock.withLock {
            guard let down = downs[origin] else { return nil }
            if let running = down.probing { return running }
            down.timer?.cancel()
            let task = Task { [ask] in
                let answer = await ask(down.session, origin)
                self.finish(origin, down, answer)
            }
            down.probing = task
            return task
        }
    }

    private func finish(_ origin: String, _ down: Down, _ answer: Answer?) {
        lock.withLock {
            down.probing = nil
            guard downs[origin] === down else { return }
            if let answer { observe(down.session, origin, answer) }
            guard downs[origin] === down else { return }
            say(origin, down)   // the day may have changed since
            schedule(origin, down)
        }
    }

    /// No session goes along: only whether the server is back is asked.
    @Sendable static func askReady(_ session: URLSession, _ origin: String) async -> Answer? {
        guard let url = URL(string: origin + "/api/health/ready") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return nil }
        return Answer(status: http.statusCode, body: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    }
}

/// Every request to the account's server is read through these.
extension URLSession {
    func answered(for request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil, maintenance: Maintenance = .shared) async throws -> (Data, URLResponse) {
        let (data, response) = try await data(for: request, delegate: delegate)
        try maintenance.check(response, body: data, session: self)
        if (request.httpMethod ?? "GET") != "GET", maybeProcessed(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data) {
            throw MaybeProcessedError()
        }
        return (data, response)
    }

    func answeredUpload(for request: URLRequest, fromFile file: URL, maintenance: Maintenance = .shared) async throws -> (Data, URLResponse) {
        let (data, response) = try await upload(for: request, fromFile: file)
        try maintenance.check(response, body: data, session: self)
        return (data, response)
    }

    func answeredBytes(for request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil, maintenance: Maintenance = .shared) async throws -> (AsyncBytes, URLResponse) {
        let (stream, response) = try await bytes(for: request, delegate: delegate)
        var body = Data()
        if (response as? HTTPURLResponse)?.statusCode == 503 {
            for try await byte in stream { body.append(byte); if body.count == 65_536 { break } }
        }
        do { try maintenance.check(response, body: body, session: self) } catch { stream.task.cancel(); throw error }
        return (stream, response)
    }
}

/// What the screens read: the sentences on the main actor.
@MainActor @Observable
final class MaintenanceState {
    static let shared = MaintenanceState()
    private(set) var lines: [String: String] = [:]
    func sync() { let now = Maintenance.shared.current; if now != lines { lines = now } }

    /// The sentence of the signed-in server while it lasts.
    var line: String? {
        _ = lines   // observed here, read at the source: `lines` follows a moment later
        return Maintenance.shared.line(Backend.baseURL)
    }

    /// `error` as it reads now: a maintenance sentence follows the current one and goes away with it; everything else stays.
    func text(_ error: String?) -> String? { Maintenance.shared.isLine(error) ? line : error }

    /// The words for a dictionary key; the one for maintenance is the current sentence, and nothing once it is over.
    func words(_ key: String) -> String? { key == "maintenance.later" ? line : tr(key) }
}

/// A page's own sentence for a request that failed, unless maintenance or "may already be done" was the reason.
func maintenanceOr(_ error: Error, _ key: String) -> String { (error as? any AnswerError)?.message ?? tr(key) }
