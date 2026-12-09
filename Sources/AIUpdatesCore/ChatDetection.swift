import Foundation

/// The pure rules behind AI Updates: which buttons mean a chat is answering, what to call the chat, when an
/// answer counts as finished, and which Codex log lines mean a task completed. No accessibility calls here,
/// so `swift test --filter AIUpdatesCoreTests` can check them.
public enum ChatApp: String, CaseIterable, Sendable {
    case chatGPT = "ChatGPT"
    case claude = "Claude"

    /// The app's bundle identifiers. ChatGPT's current Mac app (built on Codex) is com.openai.codex; the
    /// older one was com.openai.chat.
    public var bundleIDs: [String] {
        switch self {
        case .chatGPT: return ["com.openai.codex", "com.openai.chat"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        }
    }

    /// Both apps are built on Chromium, which hides its pages from accessibility until asked.
    public var needsManualAccessibility: Bool { true }

    /// Button labels (lowercased) that show while the app is answering. ChatGPT keeps the exact list it has
    /// always had: a bare "Stop" there can belong to other controls and would leave a chat "running" forever.
    public var stopLabels: Set<String> {
        let shared: Set<String> = ["stop generating", "stop response", "stop streaming", "stop generating response"]
        switch self {
        case .chatGPT: return shared
        case .claude: return shared.union(["stop", "stop claude", "interrupt"])
        }
    }

    public static let sendLabels: Set<String> = ["send", "send message", "send prompt"]

    public func isStop(_ labels: [String]) -> Bool { labels.contains { stopLabels.contains($0.lowercased()) } }
    public static func isSend(_ labels: [String]) -> Bool { labels.contains { sendLabels.contains($0.lowercased()) } }
}

public enum ChatTitle {
    /// The chat's name from Claude's page title ("Plan trip - Claude"), else the window title, else "Chat".
    public static func claude(page: String?, window: String?) -> String {
        for raw in [page, window] {
            guard var title = raw?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { continue }
            if let suffix = [" - Claude Code", " - Claude", " – Claude", " | Claude"].first(where: title.hasSuffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
            if !title.isEmpty, title != "Claude" { return title }
        }
        return "Chat"
    }
}

/// Follows each window from scan to scan and says when an answer has finished.
public struct CompletionTracker<Key: Hashable> {
    public private(set) var running: [Key: String] = [:]
    private var settling: Set<Key> = []

    public init() {}

    /// ChatGPT: running while Stop shows; done when Stop is gone and Send is back, in a window still showing
    /// the same chat. Returns the finished chat's title.
    public mutating func chatGPT(_ key: Key, title: String?, stop: Bool, send: Bool) -> String? {
        guard let title, !title.isEmpty, title != ChatApp.chatGPT.rawValue else { running[key] = nil; return nil }
        if stop { running[key] = title; return nil }
        if send, running[key] == title { running[key] = nil; return title }
        return nil
    }

    /// Claude: its Send button hides while the box is empty and its window title never changes, so a chat is
    /// done once Stop has been gone for two scans in a row. Returns the title to show.
    public mutating func claude(_ key: Key, title: String, stop: Bool) -> String? {
        if stop {
            running[key] = title
            settling.remove(key)
            return nil
        }
        guard let started = running[key] else { return nil }
        if settling.insert(key).inserted { return nil }
        settling.remove(key)
        running[key] = nil
        return title == "Chat" ? started : title
    }

    /// Forgets windows that have closed.
    public mutating func keep(only keys: Set<Key>) {
        running = running.filter { keys.contains($0.key) }
        settling = settling.filter { keys.contains($0) }
    }

    public mutating func reset() {
        running.removeAll()
        settling.removeAll()
    }
}

public enum CodexRollout {
    private static let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Whether one line of a Codex rollout file is a `task_complete` event from `since` or later.
    public static func isTaskComplete(_ line: Data, since: Date) -> Bool {
        guard line.range(of: Data("task_complete".utf8)) != nil,
              let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              row["type"] as? String == "event_msg",
              let payload = row["payload"] as? [String: Any], payload["type"] as? String == "task_complete",
              let raw = row["timestamp"] as? String, let date = timestamp.date(from: raw) else { return false }
        return date >= since
    }
}

/// The red number on an app's Dock icon. It keeps updating while the app is in the background, unlike the
/// app's window contents, so a rise means a reply arrived that you haven't seen.
public struct BadgeWatcher {
    private var last: [ChatApp: Int] = [:]

    public init() {}

    public static func count(_ label: String?) -> Int {
        guard let label = label?.trimmingCharacters(in: .whitespaces), !label.isEmpty else { return 0 }
        if let n = Int(label) { return n }
        return 1   // "•" or other non-number badges count as one
    }

    /// Records the badge and says whether it went up since the last look. The first look only sets the baseline.
    public mutating func rose(_ app: ChatApp, label: String?) -> Bool {
        let now = Self.count(label)
        defer { last[app] = now }
        guard let before = last[app] else { return false }
        return now > before
    }
}

/// A notification banner from ChatGPT or Claude, read from Notification Center's accessibility text.
public enum BannerMatch {
    /// Which app a banner belongs to, and the line to show as the chat's name. `texts` are the banner's
    /// strings (descriptions, titles, values, identifiers) in order.
    public static func match(_ texts: [String]) -> (app: ChatApp, title: String)? {
        let cleaned = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for app in ChatApp.allCases {
            let name = app.rawValue
            let hit = cleaned.contains { text in
                text == name || text.hasPrefix(name + ",") || app.bundleIDs.contains(where: text.contains)
            }
            guard hit else { continue }
            let title = cleaned.first { text in
                text != name && !text.hasPrefix(name + ",") && !app.bundleIDs.contains(where: text.contains)
            } ?? cleaned.first { $0.hasPrefix(name + ",") }.flatMap { combined in
                combined.dropFirst(name.count + 1).split(separator: ",").first.map {
                    String($0).trimmingCharacters(in: .whitespaces)
                }
            } ?? "New reply"
            return (app, String(title.prefix(80)))
        }
        return nil
    }
}

/// Keeps one finished answer from showing twice when two signals (window, badge, banner) catch it.
public struct AlertDeduper {
    private var lastShown: [ChatApp: Date] = [:]
    public let window: TimeInterval

    public init(window: TimeInterval = 10) { self.window = window }

    public mutating func shouldShow(_ app: ChatApp, at date: Date = Date()) -> Bool {
        if let last = lastShown[app], date.timeIntervalSince(last) < window { return false }
        lastShown[app] = date
        return true
    }
}

/// Claude's desktop app log (~/Library/Logs/Claude/main.log). Its main process writes it, so it keeps going
/// while Claude's window is hidden. When the last Claude Code turn on this Mac ends, it logs
/// "[keep-awake] code session hold released (idle, …)".
public enum ClaudeDesktopLog {
    public static func isTurnFinished(_ line: String) -> Bool {
        line.contains("[keep-awake] code session hold released (idle")
    }
}
