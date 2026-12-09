import Foundation

/// Plan usage for the glance's Limits page, read from files on this Mac only (no logins, no tokens, no network).
/// Pure Foundation so `swift test` can check it (Tests/IslandLimitsTests).
///
/// - ChatGPT: the newest rate-limit entry the Codex app writes to its session logs in ~/.codex/sessions
///   (`payload.rate_limits.primary` is the 5-hour window, `secondary` the weekly one). Updates when Codex is used.
/// - Claude: ~/Library/Application Support/Island/claude-usage.json, written by Island's status-line script
///   (scripts/claude-statusline.sh) from the `rate_limits` Claude Code hands its status line. Updates while
///   Claude Code runs. Not set up until that script is Claude Code's status line (see `ClaudeStatusLine`).
public struct UsageLimits: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public var usedPercent: Double
        public var resetsAt: Date?
        public init(usedPercent: Double, resetsAt: Date?) {
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
        }
    }
    public var fiveHour: Window?
    public var weekly: Window?
    /// When the source last wrote these numbers.
    public var updated: Date
    public var plan: String?

    public init(fiveHour: Window?, weekly: Window?, updated: Date, plan: String?) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.updated = updated
        self.plan = plan
    }

    public static let claudeFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Island/claude-usage.json")
    public static let codexRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")

    // MARK: Claude

    /// nil when the file isn't there yet (the status-line script isn't set up, or Claude Code hasn't answered since).
    public static func readClaude(file: URL = claudeFile) -> UsageLimits? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return parseClaude(data, fileDate: modified)
    }

    /// Parses the file the status-line script writes: `{"rate_limits": {"five_hour": {...}, "seven_day": {...}}, "updated_at": epoch}`.
    /// It also takes Claude Code's own status-line input as is (same `rate_limits` shape). nil when there is no window at all.
    public static func parseClaude(_ data: Data, fileDate: Date? = nil) -> UsageLimits? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = j["rate_limits"] as? [String: Any] else { return nil }
        let five = window(limits["five_hour"], percentKey: "used_percentage")
        let week = window(limits["seven_day"], percentKey: "used_percentage")
        guard five != nil || week != nil else { return nil }
        let updated = date(j["updated_at"]) ?? fileDate ?? .distantPast
        return UsageLimits(fiveHour: five, weekly: week, updated: updated, plan: nil)
    }

    // MARK: ChatGPT (Codex)

    /// nil when there are no Codex logs, or none with limits.
    public static func readCodex(root: URL = codexRoot) -> UsageLimits? {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return nil }
        var files: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            files.append((url, d))
        }
        // Newest log first; the newest entry with limits wins.
        for (url, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(5) {
            if let text = tail(of: url), let found = parseCodexLog(text) { return found }
        }
        return nil
    }

    /// The newest line in a Codex session log (JSON Lines) that carries rate limits.
    public static func parseCodexLog(_ text: String) -> UsageLimits? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let payload = j["payload"] as? [String: Any],
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            let primary = window(limits["primary"], percentKey: "used_percent")
            let secondary = window(limits["secondary"], percentKey: "used_percent")
            guard primary != nil || secondary != nil else { continue }
            let updated = (j["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? .distantPast
            return UsageLimits(fiveHour: primary, weekly: secondary, updated: updated, plan: limits["plan_type"] as? String)
        }
        return nil
    }

    // MARK: Helpers

    private static func window(_ any: Any?, percentKey: String) -> Window? {
        guard let w = any as? [String: Any], let used = (w[percentKey] as? NSNumber)?.doubleValue else { return nil }
        return Window(usedPercent: used, resetsAt: date(w["resets_at"]))
    }

    /// Epoch seconds as a number (what both sources write), or as an ISO 8601 string just in case.
    private static func date(_ any: Any?) -> Date? {
        if let n = any as? NSNumber { return Date(timeIntervalSince1970: n.doubleValue) }
        if let s = any as? String {
            if let n = Double(s) { return Date(timeIntervalSince1970: n) }
            let iso = ISO8601DateFormatter()
            if let d = iso.date(from: s) { return d }
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return iso.date(from: s)
        }
        return nil
    }

    /// The last ~1 MB of a log; the newest entries are at the end.
    private static func tail(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let chunk: UInt64 = 1_000_000
        try? h.seek(toOffset: size > chunk ? size - chunk : 0)
        guard let data = try? h.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// How the Limits page should describe a window: the reset time passing puts it back at 0 until the source writes again.
public extension UsageLimits.Window {
    func shownPercent(now: Date = Date()) -> Double {
        if let r = resetsAt, r < now { return 0 }
        return min(100, max(0, usedPercent))
    }
    func isExpired(now: Date = Date()) -> Bool { resetsAt.map { $0 < now } ?? false }
}
