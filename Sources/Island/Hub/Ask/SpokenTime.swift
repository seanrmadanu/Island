import Foundation

/// Reads lengths of time the way people type them ("23 mins", "1h 15m", "an hour and a half", "1:30"), and writes
/// them back ("23 min", "1 h 30 min").
enum SpokenTime {
    private static let units: [String: Double] = {
        var u: [String: Double] = [:]
        for w in ["h", "hr", "hrs", "hour", "hours"] { u[w] = 3600 }
        for w in ["m", "min", "mins", "minute", "minutes"] { u[w] = 60 }
        for w in ["s", "sec", "secs", "second", "seconds"] { u[w] = 1 }
        return u
    }()
    private static let small: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17,
        "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Double] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    /// The whole text as seconds, or nil if it's anything else. `bareNumbersAreMinutes`: "23" means 23 minutes.
    static func parse(_ text: String, bareNumbersAreMinutes: Bool = false) -> TimeInterval? {
        let t = tokens(text)
        if let found = find(in: t), found.range == t.indices { return found.seconds > 0 ? found.seconds : nil }
        if bareNumbersAreMinutes, let n = number(t, at: 0), n.next == t.count, n.value > 0 { return n.value * 60 }
        return nil
    }

    /// Lowercased words, with numbers split from letters ("23min" → "23", "min"). "1:30" and "1.5" stay whole.
    static func tokens(_ text: String) -> [String] {
        let pattern = #"-?\d+(?::\d{2}){1,2}|-?\d+(?:\.\d+)?|\p{L}+"#
        let s = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range, in: s).map { String(s[$0]) }
        }
    }

    /// The first length of time in the words, and which words say it.
    static func find(in t: [String]) -> (seconds: TimeInterval, range: Range<Int>)? {
        for i in t.indices {
            if let clock = clock(t[i]) { return (clock, i..<i + 1) }
            if let (seconds, end) = length(t, at: i) { return (seconds, i..<end) }
        }
        return nil
    }

    /// "1:30" is a minute and a half; "1:05:00" is an hour and five minutes.
    private static func clock(_ word: String) -> TimeInterval? {
        let parts = word.split(separator: ":").compactMap { Double($0) }
        guard word.contains(":"), parts.count >= 2, parts.allSatisfy({ $0 >= 0 }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// A number at `i`: digits, or words ("twenty three").
    static func number(_ t: [String], at i: Int) -> (value: Double, next: Int)? {
        guard t.indices.contains(i) else { return nil }
        if let n = Double(t[i]), n.isFinite { return n >= 0 ? (n, i + 1) : nil }
        if let n = small[t[i]] { return (n, i + 1) }
        if let n = tens[t[i]] {
            if i + 1 < t.count, let ones = small[t[i + 1]], ones < 10 { return (n + ones, i + 2) }
            return (n, i + 1)
        }
        return nil
    }

    private static func length(_ t: [String], at start: Int) -> (TimeInterval, Int)? {
        var total = 0.0, end = start, lastUnit: Double?
        var i = start
        func word(_ k: Int) -> String? { t.indices.contains(k) ? t[k] : nil }
        func half(_ k: Int) -> Bool { word(k) == "and" && word(k + 1) == "a" && word(k + 2) == "half" }
        while true {
            if lastUnit != nil, word(i) == "and" { i += 1 }
            var amount: Double, next: Int
            if word(i) == "half" {
                amount = 0.5
                next = ["a", "an"].contains(word(i + 1) ?? "") ? i + 2 : i + 1
            } else if ["a", "an"].contains(word(i) ?? "") {
                (amount, next) = (1, i + 1)
            } else if let n = number(t, at: i) {
                (amount, next) = (n.value, n.next)
                if half(next) { amount += 0.5; next += 3 }
            } else { break }

            if let unit = word(next).flatMap({ units[$0] }), lastUnit.map({ unit < $0 }) ?? true {
                total += amount * unit
                next += 1
                if half(next) { total += 0.5 * unit; next += 3 }
                lastUnit = unit
                (i, end) = (next, next)
            } else {
                // "1 hour 30": a number left over counts in the next unit down.
                if let last = lastUnit, last > 1, amount >= 1, amount < 60, number(t, at: i) != nil,
                   word(next).flatMap({ units[$0] }) == nil {
                    total += amount * last / 60
                    end = next
                }
                break
            }
        }
        return lastUnit == nil ? nil : (total, end)
    }

    /// "23 min", "1 min 30 s", "1 h 30 min".
    static func label(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        let parts = [(s / 3600, "h"), (s / 60 % 60, "min"), (s % 60, "s")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "0 s" : parts.joined(separator: " ")
    }
}
