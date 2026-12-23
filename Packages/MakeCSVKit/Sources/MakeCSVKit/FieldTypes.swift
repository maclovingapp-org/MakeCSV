import Foundation

/// What kind of value a column holds. Used to break ties between readings, name unnamed columns and offer cleanup.
public enum FieldType: String, Sendable, Codable, CaseIterable {
    case email, url, phone, dateTime, date, money, percent, number, text, empty

    public var title: String {
        switch self {
        case .email: "Email"
        case .url: "Link"
        case .phone: "Phone"
        case .dateTime: "Date and time"
        case .date: "Date"
        case .money: "Amount"
        case .percent: "Percent"
        case .number: "Number"
        case .text: "Text"
        case .empty: "Empty"
        }
    }

    nonisolated(unsafe) private static let emailRegex = /^[A-Za-z0-9._%+'\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$/
    nonisolated(unsafe) private static let urlRegex = /^(https?:\/\/)?(www\.)?[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}(\/\S*)?$/
    nonisolated(unsafe) private static let phoneRegex = /^\+?[\d\s().\-]{7,}(\s*(ext|x|ext\.)\s*\d+)?$/
    nonisolated(unsafe) private static let moneyRegex = /^[-−(]?\s*[$€£¥₹₩₽₺₫฿]\s?\d[\d,.\s]*\)?$|^[-−]?\d[\d,.\s]*\s?(USD|EUR|GBP|CAD|AUD|JPY|INR|[$€£¥₹])$/
    nonisolated(unsafe) private static let percentRegex = /^[-+]?\d+([.,]\d+)?\s?%$/
    nonisolated(unsafe) private static let numberRegex = /^[-+−]?\d{1,3}([,\s.]\d{3})*([.,]\d+)?$|^[-+−]?\d+([.,]\d+)?$/
    nonisolated(unsafe) private static let dottedPhoneRegex = /^\(?\d{3}\)?[.\-\s]\d{3}[.\-\s]\d{4}$/
    nonisolated(unsafe) private static let timeRegex = /\d{1,2}:\d{2}/
    nonisolated(unsafe) private static let monthRegex = /(?i)\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}|\b\d{1,2}\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)/
    nonisolated(unsafe) private static let numericDateRegex = /\b\d{1,4}[\/.\-]\d{1,2}[\/.\-]\d{1,4}\b/

    public static func classify(_ raw: String) -> FieldType {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "--" || s == "—" || s == "-" { return .empty }
        if s.wholeMatch(of: emailRegex) != nil { return .email }
        if s.wholeMatch(of: percentRegex) != nil { return .percent }
        if s.wholeMatch(of: moneyRegex) != nil { return .money }
        let isDate = s.firstMatch(of: monthRegex) != nil || s.firstMatch(of: numericDateRegex) != nil
        if isDate { return s.firstMatch(of: timeRegex) != nil ? .dateTime : .date }
        // 708.555.0135 is a phone number, not a decimal.
        if s.wholeMatch(of: dottedPhoneRegex) != nil { return .phone }
        if s.wholeMatch(of: numberRegex) != nil { return .number }
        let digits = s.filter(\.isNumber).count
        if digits >= 7, s.wholeMatch(of: phoneRegex) != nil { return .phone }
        if !s.contains(" "), s.wholeMatch(of: urlRegex) != nil { return .url }
        return .text
    }

    /// The type most non-empty values in a column have.
    public static func dominant(_ values: [String]) -> FieldType {
        var counts: [FieldType: Int] = [:]
        for v in values {
            let t = classify(v)
            if t != .empty { counts[t, default: 0] += 1 }
        }
        // Ties go to the earlier case so results never depend on dictionary order.
        let order = FieldType.allCases
        guard let best = counts.max(by: { a, b in
            a.value != b.value ? a.value < b.value : order.firstIndex(of: a.key)! > order.firstIndex(of: b.key)!
        }) else { return .empty }
        let total = counts.values.reduce(0, +)
        return Double(best.value) >= Double(total) * 0.6 ? best.key : .text
    }

    /// Characters that are almost always misreads in UI text (icons read as glyphs).
    static let oddCharacters: Set<Character> = ["¿", "¡", "«", "»", "•", "≥", "≤", "½", "¼", "¾", "§", "¶", "‹", "›", "·", "¬", "¦", "¤", "°", "±", "¯", "¨", "´", "¸"]

    static func oddness(_ s: String) -> Int {
        s.reduce(0) { $0 + (oddCharacters.contains($1) ? 1 : 0) }
    }

    /// Letters and digits outside the Latin ranges.
    static func foreignCount(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { n, u in
            (u.properties.isAlphabetic || u.properties.numericType != nil) && u.value > 0x24F ? n + 1 : n
        }
    }

    /// Higher is more plausible. Used to choose between disagreeing readings.
    static func plausibility(_ s: String, expected: FieldType?) -> Double {
        var score = -Double(oddness(s)) * 2 - Double(foreignCount(s)) * 1.5
        let type = classify(s)
        if let expected, expected != .text, expected != .empty {
            if type == expected { score += 3 }
        } else if type != .text {
            score += 0.5
        }
        return score
    }
}

/// Optional per-column cleanup. Off by default: values are exported exactly as shown.
public struct Cleanup: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// "--" and "—" placeholders become empty cells.
    public static let emptyPlaceholders = Cleanup(rawValue: 1 << 0)
    /// Phone numbers become +15125557294 style (E.164 when a country code is present).
    public static let phone = Cleanup(rawValue: 1 << 1)
    /// Dates and date-times become ISO 8601.
    public static let isoDate = Cleanup(rawValue: 1 << 2)
    /// Trailing ellipsis on truncated values is removed.
    public static let ellipsis = Cleanup(rawValue: 1 << 3)
    /// Amounts lose currency symbols and thousands separators.
    public static let plainNumber = Cleanup(rawValue: 1 << 4)

    public static func available(for type: FieldType) -> [(Cleanup, String)] {
        var list: [(Cleanup, String)] = [(.emptyPlaceholders, "Empty “--” placeholders"), (.ellipsis, "Remove “…” from cut-off values")]
        switch type {
        case .phone: list.insert((.phone, "Phone numbers as +15551234567"), at: 0)
        case .date, .dateTime: list.insert((.isoDate, "Dates as ISO 8601 (2022-08-13)"), at: 0)
        case .money, .number, .percent: list.insert((.plainNumber, "Plain numbers (1234.50)"), at: 0)
        default: break
        }
        return list
    }

    public func apply(to value: String) -> String {
        var v = value
        if contains(.emptyPlaceholders), ["--", "—", "–", "-", "N/A", "n/a"].contains(v.trimmingCharacters(in: .whitespaces)) { return "" }
        if contains(.ellipsis) { v = Truncation.stripEllipsis(v) }
        if contains(.phone), FieldType.classify(v) == .phone { v = Self.normalizePhone(v) }
        if contains(.isoDate), let d = Self.isoDate(v) { v = d }
        if contains(.plainNumber) { v = Self.plainNumber(v) }
        return v
    }

    static func normalizePhone(_ s: String) -> String {
        var main = s
        var ext = ""
        if let r = s.range(of: #"\s*(ext\.?|x)\s*(\d+)$"#, options: [.regularExpression, .caseInsensitive]) {
            ext = ";ext=" + s[r].filter(\.isNumber)
            main = String(s[..<r.lowerBound])
        }
        let plus = main.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        let digits = main.filter(\.isNumber)
        if plus { return "+" + digits + ext }
        // Ten digits with no country code: North American number.
        if digits.count == 10 { return "+1" + digits + ext }
        return digits + ext
    }

    nonisolated(unsafe) private static let tzRegex = /\s*(GMT|UTC)\s*([+-])(\d{1,2})(?::?(\d{2}))?\s*$/

    static func isoDate(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        var tz: TimeZone?
        if let m = s.firstMatch(of: tzRegex) {
            let sign = m.2 == "-" ? -1 : 1
            let hours = Int(m.3) ?? 0
            let minutes = Int(m.4 ?? "0") ?? 0
            tz = TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
            s.removeSubrange(m.range)
        }
        let formats = [
            "MMM d, yyyy h:mm a", "MMM d, yyyy h:mm:ss a", "MMM d, yyyy HH:mm", "MMMM d, yyyy h:mm a",
            "MMM d, yyyy", "MMMM d, yyyy", "d MMM yyyy", "d MMMM yyyy", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd", "MM/dd/yyyy h:mm a", "MM/dd/yyyy HH:mm", "MM/dd/yyyy", "M/d/yyyy", "M/d/yy", "dd.MM.yyyy",
        ]
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz ?? TimeZone(secondsFromGMT: 0)
        for format in formats {
            f.dateFormat = format
            if let date = f.date(from: s) {
                let hasTime = format.contains("h") || format.contains("H")
                let out = DateFormatter()
                out.locale = Locale(identifier: "en_US_POSIX")
                out.timeZone = f.timeZone
                out.dateFormat = hasTime ? (tz != nil ? "yyyy-MM-dd'T'HH:mm:ssxxx" : "yyyy-MM-dd'T'HH:mm:ss") : "yyyy-MM-dd"
                return out.string(from: date)
            }
        }
        return nil
    }

    static func plainNumber(_ s: String) -> String {
        let t = FieldType.classify(s)
        guard t == .money || t == .number || t == .percent else { return s }
        let negative = s.contains("-") || s.contains("−") || (s.contains("(") && s.contains(")"))
        var body = s.filter { $0.isNumber || $0 == "." || $0 == "," }
        // Decide the decimal separator: the last of "." or "," followed by 1–2 digits.
        if let last = body.lastIndex(where: { $0 == "." || $0 == "," }), body.distance(from: last, to: body.endIndex) - 1 <= 2 {
            let intPart = body[..<last].filter(\.isNumber)
            let frac = body[body.index(after: last)...]
            body = intPart + "." + frac
        } else {
            body = body.filter(\.isNumber)
        }
        return (negative ? "-" : "") + body
    }
}

/// Recognizes values that are cut off on screen.
public enum Truncation {
    nonisolated(unsafe) private static let clear = /(\.{2,}|…|_+|\.\s?_)[\^'`]?$/
    nonisolated(unsafe) private static let ambiguous = /[A-Za-z0-9][\-,•·.^_]{1,4}$/

    /// True when the text clearly ends in an ellipsis (or an OCR reading of one).
    public static func isClearlyTruncated(_ s: String) -> Bool {
        s.count > 1 && s.firstMatch(of: clear) != nil
    }

    /// Endings that are an ellipsis only when other cells in the column show one ("Non-", "Apr 9,-").
    public static func isPossiblyTruncated(_ s: String) -> Bool {
        isClearlyTruncated(s) || s.firstMatch(of: ambiguous) != nil
    }

    /// Replaces the OCR reading of an ellipsis with "…", as it appears on screen.
    public static func normalize(_ s: String) -> String {
        var v = s
        while true {
            let before = v
            while let last = v.last, ".…_•·^'`".contains(last) { v.removeLast() }
            // A dash right after a digit, comma or dot is a misread dot ("Apr 9,-"); after a letter it is real ("Non-").
            if v.hasSuffix("-"), let prev = v.dropLast().last, !prev.isLetter { v.removeLast() }
            if v == before { break }
        }
        v = v.trimmingCharacters(in: .whitespaces)
        return v.isEmpty ? s : v + "…"
    }

    public static func stripEllipsis(_ s: String) -> String {
        s.hasSuffix("…") ? String(s.dropLast()).trimmingCharacters(in: .whitespaces) : s
    }

    /// The visible part of a truncated value, for matching against full values.
    public static func prefix(_ s: String) -> String {
        stripEllipsis(s)
    }
}
