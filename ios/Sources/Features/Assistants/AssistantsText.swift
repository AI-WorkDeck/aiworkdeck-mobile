// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Which sentence a trigger, a month's spending or a cost becomes, and the sentence itself.
@MainActor
enum AssistantsText {
    /// A dictionary key and its raw values (dates and times as the server sent them).
    struct Line: Equatable {
        let key: String
        var params: [String: String] = [:]
    }

    static func trigger(_ trigger: AssistantTask.Trigger?) -> Line? {
        guard let trigger else { return nil }
        switch trigger.type {
        case "NEW_FILE":
            return Line(key: "assistants.trigger.newFile")
        case "SCHEDULE":
            guard let time = trigger.timeOfDay else { return nil }
            if trigger.frequency == "DAILY" { return Line(key: "assistants.trigger.daily", params: ["time": time]) }
            guard trigger.frequency == "WEEKLY", let day = trigger.dayOfWeek, (1...7).contains(day) else { return nil }
            return Line(key: "assistants.trigger.weekly.\(day)", params: ["time": time])
        case "DATE_APPROACHING":
            guard let date = trigger.targetDate else { return nil }
            var params = ["date": date]
            if let label = trigger.targetLabel, !label.isEmpty { params["label"] = label }
            let days = trigger.leadDays ?? 0
            if days <= 0 { return Line(key: "assistants.trigger.onDay", params: params) }
            if days == 1 { return Line(key: "assistants.trigger.dayBefore", params: params) }
            params["days"] = String(days)
            return Line(key: "assistants.trigger.daysBefore", params: params)
        default:
            return nil
        }
    }

    /// The rule is the computer's clock, as set there. Where the phone's clock will say something else at that moment, the sentence says whose it is.
    static func trigger(of task: AssistantTask, zone: TimeZone = .current) -> String? {
        guard let line = trigger(task.trigger) else { return nil }
        return text(line) + (isComputerTime(task, zone: zone) ? unbroken(tr("assistants.trigger.computerTime", ["trigger": ""])) : "")
    }

    /// The note goes to the next line whole: a line may end before it, not inside it. Chinese, Japanese, Korean and Thai
    /// could be broken between any letters or words, the others at the spaces.
    private static func unbroken(_ note: String) -> String {
        note.prefix(1) + note.dropFirst().map { letter in
            let code = letter.unicodeScalars.first!.value
            return letter == " " ? "\u{A0}" : code >= 0x2E80 || (0xE00...0xE7F).contains(code) ? "\u{2060}\(letter)" : String(letter)
        }.joined()
    }

    /// Only a sentence that says a time. Nothing to compare with (paused, completed) means no.
    static func isComputerTime(_ task: AssistantTask, zone: TimeZone = .current) -> Bool {
        guard let time = trigger(task.trigger)?.params["time"], let next = instant(task.nextFireAt, zone: zone) else { return false }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = zone
        clock.dateFormat = "HH:mm"
        return clock.string(from: next) != time.prefix(5)
    }

    /// A row's third line: what is wrong, or else the month's spending. A completed one has neither.
    static func third(_ task: AssistantTask) -> Line? {
        if let key = task.problemKey { return Line(key: key) }
        return task.group == .done ? nil : month(task)
    }

    private static func month(_ task: AssistantTask) -> Line? {
        guard let capCents = task.capCents else { return nil }
        let cap = money(capCents, task.capCurrency)
        guard let spent = task.spentMonth else { return Line(key: "assistants.month.cap", params: ["cap": cap]) }
        guard spent.unknown != true, let cents = spent.cents else { return Line(key: "assistants.month.settling", params: ["cap": cap]) }
        return Line(key: spent.pending == true || spent.estimate == true ? "assistants.month.about" : "assistants.month.spent",
                    params: ["spent": money(cents, spent.currency), "cap": cap])
    }

    /// `key == nil`: the amount alone.
    static func cost(_ cost: AssistantEntry.Cost?) -> (key: String?, amount: String?)? {
        let amount = cost?.cents.map { money($0, cost?.currency) }
        switch cost?.state {
        case "SETTLED": return amount.map { (nil, $0) }
        case "ESTIMATE": return amount.map { ("assistants.cost.about", $0) }
        case "PENDING": return ("assistants.cost.settling", nil)
        case "UNKNOWN": return ("assistants.cost.unknown", nil)
        case "NOT_BILLED": return ("assistants.cost.notBilled", nil)
        default: return nil
        }
    }

    static func costText(_ value: AssistantEntry.Cost?) -> String? {
        guard let line = cost(value) else { return nil }
        let amount = line.amount.map(ltr)
        guard let key = line.key else { return amount }
        return tr(key, ["amount": amount ?? ""])
    }

    /// An amount keeps its own order inside a right-to-left sentence (the symbol would move behind the number).
    private static func ltr(_ amount: String) -> String { L10n.isRTL ? "\u{2066}\(amount)\u{2069}" : amount }

    /// The one line an answered question ends with.
    static func chosen(_ option: AssistantQuestion.Option) -> String {
        switch option.id {
        case "approve": tr("assistants.chat.confirmed")
        case "cancel": tr("assistants.chat.cancelled")
        default: option.label
        }
    }

    /// Why the last turn came to nothing: a sentence of ours, or the computer's own words.
    static func failure(_ failure: AssistantChat.Failure?, region: AccountRegion = .current) -> (key: String?, text: String?)? {
        guard let failure else { return nil }
        switch failure.kind {
        case "NO_BALANCE": return (AssistantsProblem.noBalance.key("", region: region), nil)
        case "NOT_SIGNED_IN": return ("assistants.chat.signedOut", nil)
        default:
            let message = (failure.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? ("assistants.entry.failed", nil) : (nil, message)
        }
    }

    /// The sentence with its dates and times written the way the interface language writes them.
    static func text(_ line: Line) -> String {
        var params = line.params
        if let time = params["time"] { params["time"] = self.time(time) }
        if let raw = params["date"] {
            let date = day(raw)
            params["date"] = params["label"].map { tr("assistants.trigger.labeled", ["date": date, "label": $0]) } ?? date
        }
        for name in ["spent", "cap"] { params[name] = params[name].map(ltr) }
        return tr(line.key, params)
    }

    private static func money(_ cents: Int64, _ currency: String?) -> String {
        SettingsView.formatAmount(cents: cents, currency: currency ?? "CNY")
    }

    /// The server sends UTC ("…Z"), shown in the phone's zone. An older computer sends its own clock time without
    /// a zone ("2026-12-22T09:32:10", "2026-12-22 09:32"), shown as it is.
    static func moment(_ raw: String?, zone: TimeZone = .current) -> String? {
        instant(raw, zone: zone)?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone).locale(L10n.formatLocale))
    }

    /// To the minute: the seconds are left out when they are zero, and may have a fraction.
    static func instant(_ raw: String?, zone: TimeZone = .current) -> Date? {
        guard let raw else { return nil }
        let minute = raw.prefix(16).replacingOccurrences(of: " ", with: "T"), rest = raw.dropFirst(16)
        guard let at = rest.firstIndex(where: { "Z+-".contains($0) }) else { return parse(minute, "yyyy-MM-dd'T'HH:mm", zone) }
        return parse(minute + rest[at...], "yyyy-MM-dd'T'HH:mmXXXXX", zone)
    }

    private static func time(_ raw: String) -> String {
        parse(String(raw.prefix(5)), "HH:mm")?.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.formatLocale)) ?? raw
    }

    /// A date is not a moment: the same day in every zone. Read at noon, because midnight is skipped where the clocks change then.
    static func day(_ raw: String, zone: TimeZone = .current) -> String {
        guard let date = parse(raw + " 12", "yyyy-MM-dd HH", zone) else { return raw }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day(), calendar = Calendar.current
        style.timeZone = zone; calendar.timeZone = zone
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted((sameYear ? style : style.year()).locale(L10n.formatLocale))
    }

    private static func parse(_ raw: String, _ format: String, _ zone: TimeZone = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter.date(from: raw)
    }
}

/// `"<tone>:<letter>"`. An unknown tone is pine; a missing letter is the first of the name.
struct AssistantBadge: Equatable {
    enum Tone: String { case pine, slate, sand, plum, ink }
    let tone: Tone
    let glyph: String

    init(_ assistant: Assistant) {
        let parts = (assistant.avatar ?? "").split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        tone = Tone(rawValue: parts.first ?? "") ?? .pine
        let letter = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        glyph = letter.isEmpty ? assistant.name.trimmingCharacters(in: .whitespaces).prefix(1).uppercased() : String(letter.prefix(1))
    }
}
