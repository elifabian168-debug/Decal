import Foundation
import IOKit.ps

/// The Mac's battery level, for the "{battery}" word.
enum Battery {
    private static var cached: (value: Int?, at: TimeInterval)?

    /// 0...100, or nil on a Mac with no battery. Read at most every 20 seconds.
    static var percent: Int? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cached, now - cached.at < 20 { return cached.value }
        let value = read()
        cached = (value, now)
        return value
    }

    private static func read() -> Int? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = (info[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
                  let full = (info[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue, full > 0 else { continue }
            return Int((current / full * 100).rounded())
        }
        return nil
    }
}

/// Fills in the live words of a widget's text: "{time}" becomes "9:41", "{weekday}" becomes "Monday".
/// Pure apart from its defaults, so the self-test can check it against a fixed moment.
enum LiveText {
    /// How often a text has to be redrawn to stay right.
    enum Cadence: Int, Comparable {
        case never, minute, second
        static func < (a: Cadence, b: Cadence) -> Bool { a.rawValue < b.rawValue }
    }

    struct Context {
        var date = Date()
        var locale = Locale.current
        var timeZone = TimeZone.current
        var battery: Int? = Battery.percent

        var calendar: Calendar {
            var calendar = Calendar.current
            calendar.locale = locale
            calendar.timeZone = timeZone
            return calendar
        }
    }

    /// The words offered in the editor's Insert menu, in order.
    static let menu: [(token: String, title: String)] = [
        ("{time}", "Time"),
        ("{time ampm}", "Time with AM/PM"),
        ("{seconds}", "Seconds"),
        ("{weekday}", "Weekday"),
        ("{weekday short}", "Weekday, short"),
        ("{day}", "Day of the month"),
        ("{month}", "Month"),
        ("{month short}", "Month, short"),
        ("{year}", "Year"),
        ("{date}", "Date"),
        ("{greeting}", "Greeting"),
        ("{battery}", "Battery level"),
    ]

    private static let fixedTokens: Set<String> = [
        "time", "time ampm", "ampm", "hour", "minute", "seconds", "second", "weekday", "weekday short",
        "day", "month", "month short", "year", "date", "greeting", "battery",
    ]
    private static let dayCountPrefixes = ["days until ", "days since "]

    /// A "{days until …}" word for a date, as the Insert menu adds it. Dates in these words are always
    /// written in the Gregorian calendar, whatever calendar the Mac is set to.
    static func daysUntilToken(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "{days until %04d-%02d-%02d}", parts.year ?? 2000, parts.month ?? 1, parts.day ?? 1)
    }

    // MARK: Rendering

    static func render(_ template: String, _ context: Context = Context()) -> String {
        guard template.contains("{") else { return template }
        var out = ""
        forEachPiece(of: template) { piece, token in
            if let token = token, let value = value(of: token, context) {
                out += value
            } else {
                out += piece // plain text, or braces around something that isn't a known word
            }
        }
        return out
    }

    static func cadence(of template: String) -> Cadence {
        var result = Cadence.never
        guard template.contains("{") else { return result }
        forEachPiece(of: template) { _, token in
            guard let token = token else { return }
            if token == "seconds" || token == "second" {
                result = .second
            } else if result < .minute, fixedTokens.contains(token) || dayCountPrefixes.contains(where: token.hasPrefix) {
                result = .minute
            }
        }
        return result
    }

    /// Walks the template: each call gets a piece of it and, when that piece is "{…}", the word inside
    /// (lower-cased, with single spaces).
    private static func forEachPiece(of template: String, _ body: (Substring, String?) -> Void) {
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            if open > rest.startIndex { body(rest[..<open], nil) }
            guard let close = rest[open...].firstIndex(of: "}") else {
                rest = rest[open...]
                break
            }
            let inner = rest[rest.index(after: open)..<close]
            let token = inner.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            body(rest[open...close], token)
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty { body(rest, nil) }
    }

    private static func value(of token: String, _ c: Context) -> String? {
        switch token {
        case "time": return format(pattern: withoutDayPeriod(localized("jmm", c)), c)
        case "time ampm": return format(pattern: localized("jmm", c), c)
        case "ampm": return localized("j", c).contains("a") ? format(pattern: "a", c) : ""
        case "hour": return format(pattern: withoutDayPeriod(localized("j", c)), c)
        case "minute": return format(pattern: "mm", c)
        case "seconds", "second": return format(pattern: "ss", c)
        case "weekday": return format(pattern: "EEEE", c)
        case "weekday short": return format(pattern: "EEE", c)
        case "day": return format(pattern: "d", c)
        case "month": return format(pattern: "LLLL", c)
        case "month short": return format(pattern: "LLL", c)
        case "year": return format(pattern: "y", c)
        case "date": return format(pattern: localized("MMMMd", c), c)
        case "battery": return c.battery.map { "\($0)%" } ?? "–"
        case "greeting":
            switch c.calendar.component(.hour, from: c.date) {
            case 5..<12: return "Good morning"
            case 12..<18: return "Good afternoon"
            case 18..<22: return "Good evening"
            default: return "Good night"
            }
        default:
            for (index, prefix) in dayCountPrefixes.enumerated() where token.hasPrefix(prefix) {
                guard let target = day(String(token.dropFirst(prefix.count)), c) else { return nil }
                let calendar = c.calendar
                let today = calendar.startOfDay(for: c.date)
                let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
                return String(max(0, index == 0 ? days : -days))
            }
            return nil
        }
    }

    /// "2026-12-25" → the start of that day.
    private static func day(_ text: String, _ c: Context) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = c.timeZone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    // MARK: Date formatting

    private static var formatters: [String: DateFormatter] = [:]

    private static func localized(_ template: String, _ c: Context) -> String {
        DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: c.locale) ?? template
    }

    /// "h:mm a" → "h:mm": a big clock reads better without the AM/PM mark.
    private static func withoutDayPeriod(_ pattern: String) -> String {
        String(pattern.filter { !"abB".contains($0) })
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{202F}\u{00A0}")))
    }

    private static func format(pattern: String, _ c: Context) -> String {
        let key = pattern + "|" + c.locale.identifier + "|" + c.timeZone.identifier
        let formatter: DateFormatter
        if let known = formatters[key] {
            formatter = known
        } else {
            formatter = DateFormatter()
            formatter.locale = c.locale
            formatter.timeZone = c.timeZone
            formatter.dateFormat = pattern
            formatters[key] = formatter
        }
        return formatter.string(from: c.date)
    }
}
