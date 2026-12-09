import Foundation

/// Island's Claude Code status line (scripts/claude-statusline.sh) in ~/.claude/settings.json.
/// Claude Code only hands plan usage (`rate_limits`) to its status-line command, so that script is the one local
/// source for Claude's limits. Island adds it only when the owner presses "Set up" in AI Limits; it keeps every
/// other setting, keeps an existing status line running after Island's (ISLAND_STATUSLINE_NEXT), and saves a backup.
public enum ClaudeStatusLine {
    public static let settingsFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
    /// The script in Island's source folder when there is one (a developer's Mac), else Island's own copy in
    /// Application Support (see `ensureScript`), so a packaged Island works on anyone's Mac.
    public static let defaultScript: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let source = home.appendingPathComponent("Documents/Island/scripts/claude-statusline.sh").path
        if FileManager.default.fileExists(atPath: source) { return source }
        return home.appendingPathComponent("Library/Application Support/Island/claude-statusline.sh").path
    }()

    /// Puts the script at `defaultScript` from the app bundle when it isn't there yet (or is out of date).
    public static func ensureScript() {
        guard let bundled = Bundle.main.url(forResource: "claude-statusline", withExtension: "sh"),
              let data = try? Data(contentsOf: bundled) else { return }
        let dest = URL(fileURLWithPath: defaultScript)
        guard (try? Data(contentsOf: dest)) != data else { return }
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: dest, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
    }

    public enum State: Equatable, Sendable {
        /// No status line, or no settings file yet.
        case notSetUp
        /// Island's script is the status line (alone or with another one chained after it).
        case installed
        /// Another status line is set; setting up keeps it, chained after Island's.
        case otherStatusLine(String)
        /// settings.json isn't valid JSON: Island leaves it alone.
        case unreadable
    }

    public enum SetupError: Error, Equatable {
        case unreadableSettings
    }

    public static func state(of settings: Data?, script: String = defaultScript) -> State {
        guard let settings, !settings.isEmpty else { return .notSetUp }
        guard let j = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else { return .unreadable }
        guard let sl = j["statusLine"] as? [String: Any], let cmd = sl["command"] as? String,
              !cmd.trimmingCharacters(in: .whitespaces).isEmpty else { return .notSetUp }
        return cmd.contains(script) ? .installed : .otherStatusLine(cmd)
    }

    /// The command for settings.json: Island's script, with the previous status line (if any) run after it.
    public static func command(script: String = defaultScript, keeping previous: String? = nil) -> String {
        guard let previous, !previous.isEmpty else { return shellQuote(script) }
        return "ISLAND_STATUSLINE_NEXT=\(shellQuote(previous)) \(shellQuote(script))"
    }

    /// settings.json with Island's status line added and everything else kept. Unchanged when it is already there.
    public static func install(into settings: Data?, script: String = defaultScript) throws -> Data {
        var j: [String: Any] = [:]
        if let settings, !settings.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: settings) as? [String: Any] else {
                throw SetupError.unreadableSettings
            }
            j = obj
        }
        switch state(of: settings, script: script) {
        case .installed: return settings ?? Data()
        case .unreadable: throw SetupError.unreadableSettings
        case .otherStatusLine(let previous):
            var sl = j["statusLine"] as? [String: Any] ?? [:]
            sl["type"] = "command"
            sl["command"] = command(script: script, keeping: previous)
            j["statusLine"] = sl
        case .notSetUp:
            var sl = j["statusLine"] as? [String: Any] ?? [:]
            sl["type"] = "command"
            sl["command"] = command(script: script)
            j["statusLine"] = sl
        }
        return try JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Adds the status line to ~/.claude/settings.json, after copying the old file to settings.json.island-backup.
    @discardableResult
    public static func installInSettingsFile(_ file: URL = settingsFile, script: String = defaultScript) throws -> State {
        let fm = FileManager.default
        let old = try? Data(contentsOf: file)
        let new = try install(into: old, script: script)
        if let old, old == new { return .installed }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let old {
            try old.write(to: file.appendingPathExtension("island-backup"), options: .atomic)
        }
        try new.write(to: file, options: .atomic)
        return state(of: new, script: script)
    }

    /// Single-quotes a string for /bin/sh.
    public static func shellQuote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isLetter || $0.isNumber || "/._-+:@%".contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
