import Foundation
import XCTest
@testable import IslandLimits

/// AI Limits: Claude's usage file, Codex logs, the status-line script, and the settings.json setup.
final class ClaudeUsageTests: XCTestCase {
    func testParsesStatusLineScriptFile() throws {
        let json = #"{"rate_limits": {"five_hour": {"used_percentage": 42.5, "resets_at": 1765000000}, "seven_day": {"used_percentage": 12, "resets_at": 1765500000}}, "updated_at": 1764990000.5}"#
        let l = try XCTUnwrap(UsageLimits.parseClaude(Data(json.utf8)))
        XCTAssertEqual(l.fiveHour?.usedPercent, 42.5)
        XCTAssertEqual(l.fiveHour?.resetsAt, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(l.weekly?.usedPercent, 12)
        XCTAssertEqual(l.weekly?.resetsAt, Date(timeIntervalSince1970: 1_765_500_000))
        XCTAssertEqual(l.updated, Date(timeIntervalSince1970: 1_764_990_000.5))
    }

    func testOneWindowIsEnough() throws {
        let json = #"{"rate_limits": {"seven_day": {"used_percentage": 80}}}"#
        let fileDate = Date(timeIntervalSince1970: 1_700_000_000)
        let l = try XCTUnwrap(UsageLimits.parseClaude(Data(json.utf8), fileDate: fileDate))
        XCTAssertNil(l.fiveHour)
        XCTAssertEqual(l.weekly?.usedPercent, 80)
        XCTAssertNil(l.weekly?.resetsAt)
        XCTAssertEqual(l.updated, fileDate, "falls back to the file's date without updated_at")
    }

    func testTakesClaudeCodeStatusLineInputAsIs() throws {
        // The JSON Claude Code pipes to a status line has many more fields; only rate_limits matters.
        let json = #"{"session_id": "x", "model": {"id": "m"}, "context_window": {"used_percentage": 50}, "rate_limits": {"five_hour": {"used_percentage": 7, "resets_at": 1765000000}}}"#
        XCTAssertEqual(UsageLimits.parseClaude(Data(json.utf8))?.fiveHour?.usedPercent, 7)
    }

    func testNoWindowsOrBadFileIsNil() {
        XCTAssertNil(UsageLimits.parseClaude(Data(#"{"rate_limits": {}}"#.utf8)))
        XCTAssertNil(UsageLimits.parseClaude(Data(#"{"rate_limits": {"five_hour": {"resets_at": 1}}}"#.utf8)))
        XCTAssertNil(UsageLimits.parseClaude(Data(#"{"other": 1}"#.utf8)))
        XCTAssertNil(UsageLimits.parseClaude(Data("not json".utf8)))
        XCTAssertNil(UsageLimits.parseClaude(Data()))
    }

    func testMissingFileIsNil() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID()).json")
        XCTAssertNil(UsageLimits.readClaude(file: missing))
    }

    func testReadsFileFromDisk() throws {
        let dir = try tempDir()
        let f = dir.appendingPathComponent("claude-usage.json")
        try Data(#"{"rate_limits": {"five_hour": {"used_percentage": 3}}, "updated_at": 1764990000}"#.utf8).write(to: f)
        XCTAssertEqual(UsageLimits.readClaude(file: f)?.fiveHour?.usedPercent, 3)
    }

    func testShownPercentClampsAndResets() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(UsageLimits.Window(usedPercent: 140, resetsAt: nil).shownPercent(now: now), 100)
        XCTAssertEqual(UsageLimits.Window(usedPercent: -3, resetsAt: nil).shownPercent(now: now), 0)
        let past = UsageLimits.Window(usedPercent: 60, resetsAt: Date(timeIntervalSince1970: 999))
        XCTAssertTrue(past.isExpired(now: now))
        XCTAssertEqual(past.shownPercent(now: now), 0, "a window past its reset is back to 0")
        let future = UsageLimits.Window(usedPercent: 60, resetsAt: Date(timeIntervalSince1970: 2_000))
        XCTAssertFalse(future.isExpired(now: now))
        XCTAssertEqual(future.shownPercent(now: now), 60)
    }
}

final class CodexUsageTests: XCTestCase {
    private let line = #"{"timestamp":"2026-12-07T18:00:00.123Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":25.0,"window_minutes":300,"resets_at":1765000000},"secondary":{"used_percent":5.0,"resets_at":1765500000},"plan_type":"plus"}}}"#

    func testNewestLineWithLimitsWins() throws {
        let older = line.replacingOccurrences(of: "25.0", with: "10.0")
        let log = [older, line, #"{"timestamp":"2026-12-07T18:01:00Z","payload":{"type":"message"}}"#].joined(separator: "\n")
        let l = try XCTUnwrap(UsageLimits.parseCodexLog(log))
        XCTAssertEqual(l.fiveHour?.usedPercent, 25)
        XCTAssertEqual(l.weekly?.usedPercent, 5)
        XCTAssertEqual(l.plan, "plus")
        XCTAssertEqual(l.fiveHour?.resetsAt, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(l.updated.timeIntervalSince1970, 1_796_666_400.123, accuracy: 0.001)
    }

    func testSkipsEmptyLimits() {
        XCTAssertNil(UsageLimits.parseCodexLog(#"{"payload":{"rate_limits":{"primary":null}}}"#))
        XCTAssertNil(UsageLimits.parseCodexLog(""))
    }

    func testReadsNewestLogEvenWhenTailStartsMidCharacter() throws {
        // A log over 1 MB is read from its last 1 MB, which can start in the middle of a multi-byte character.
        let root = try tempDir()
        let day = root.appendingPathComponent("2026/12/07")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let filler = String(repeating: "é", count: 600_000) // 1.2 MB of 2-byte characters
        let log = #"{"payload":{"text":"\#(filler)x"}}"# + "\n" + line + "\n"
        try Data(log.utf8).write(to: day.appendingPathComponent("rollout.jsonl"))
        XCTAssertEqual(UsageLimits.readCodex(root: root)?.fiveHour?.usedPercent, 25)
    }

    func testNoLogsIsNil() throws {
        XCTAssertNil(UsageLimits.readCodex(root: try tempDir()))
        XCTAssertNil(UsageLimits.readCodex(root: URL(fileURLWithPath: "/no/such/codex/dir")))
    }
}

final class ClaudeStatusLineTests: XCTestCase {
    private let script = "/Users/me/Documents/Island/scripts/claude-statusline.sh"

    func testStates() {
        XCTAssertEqual(ClaudeStatusLine.state(of: nil, script: script), .notSetUp)
        XCTAssertEqual(ClaudeStatusLine.state(of: Data(#"{"model":"opus"}"#.utf8), script: script), .notSetUp)
        XCTAssertEqual(ClaudeStatusLine.state(of: Data("{oops".utf8), script: script), .unreadable)
        XCTAssertEqual(ClaudeStatusLine.state(of: Data(#"{"statusLine":{"type":"command","command":"\#(script)"}}"#.utf8), script: script), .installed)
        XCTAssertEqual(ClaudeStatusLine.state(of: Data(#"{"statusLine":{"type":"command","command":"~/bin/mine.sh"}}"#.utf8), script: script),
                       .otherStatusLine("~/bin/mine.sh"))
    }

    func testInstallKeepsOtherSettings() throws {
        let before = Data(#"{"model":"opus","permissions":{"allow":["Bash(ls:*)"]},"env":{"A":"1"}}"#.utf8)
        let after = try ClaudeStatusLine.install(into: before, script: script)
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: after) as? [String: Any])
        XCTAssertEqual(j["model"] as? String, "opus")
        XCTAssertEqual((j["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash(ls:*)"])
        XCTAssertEqual((j["env"] as? [String: String]), ["A": "1"])
        let sl = try XCTUnwrap(j["statusLine"] as? [String: Any])
        XCTAssertEqual(sl["type"] as? String, "command")
        XCTAssertEqual(sl["command"] as? String, script)
        XCTAssertEqual(ClaudeStatusLine.state(of: after, script: script), .installed)
    }

    func testInstallIntoNoFile() throws {
        let after = try ClaudeStatusLine.install(into: nil, script: script)
        XCTAssertEqual(ClaudeStatusLine.state(of: after, script: script), .installed)
    }

    func testInstallIsIdempotent() throws {
        let once = try ClaudeStatusLine.install(into: Data(#"{"a":1}"#.utf8), script: script)
        let twice = try ClaudeStatusLine.install(into: once, script: script)
        XCTAssertEqual(once, twice)
    }

    func testInstallKeepsExistingStatusLineChained() throws {
        let before = Data(#"{"statusLine":{"type":"command","command":"echo 'hi there'","padding":1}}"#.utf8)
        let after = try ClaudeStatusLine.install(into: before, script: script)
        let sl = try XCTUnwrap((JSONSerialization.jsonObject(with: after) as? [String: Any])?["statusLine"] as? [String: Any])
        XCTAssertEqual(sl["command"] as? String, #"ISLAND_STATUSLINE_NEXT='echo '\''hi there'\''' \#(script)"#)
        XCTAssertEqual(sl["padding"] as? Int, 1)
        XCTAssertEqual(ClaudeStatusLine.state(of: after, script: script), .installed)
    }

    func testRefusesBrokenSettings() {
        XCTAssertThrowsError(try ClaudeStatusLine.install(into: Data("{not json".utf8), script: script))
        XCTAssertThrowsError(try ClaudeStatusLine.install(into: Data("[1,2]".utf8), script: script))
    }

    func testShellQuote() {
        XCTAssertEqual(ClaudeStatusLine.shellQuote("/a/b-c_d.sh"), "/a/b-c_d.sh")
        XCTAssertEqual(ClaudeStatusLine.shellQuote("/a b/c.sh"), "'/a b/c.sh'")
        XCTAssertEqual(ClaudeStatusLine.shellQuote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(ClaudeStatusLine.shellQuote(""), "''")
    }

    func testInstallInSettingsFileWritesBackup() throws {
        let dir = try tempDir()
        let f = dir.appendingPathComponent("settings.json")
        let original = Data(#"{"model":"opus"}"#.utf8)
        try original.write(to: f)
        XCTAssertEqual(try ClaudeStatusLine.installInSettingsFile(f, script: script), .installed)
        XCTAssertEqual(try Data(contentsOf: f.appendingPathExtension("island-backup")), original)
        XCTAssertEqual(ClaudeStatusLine.state(of: try Data(contentsOf: f), script: script), .installed)
        // Again: nothing changes.
        let written = try Data(contentsOf: f)
        XCTAssertEqual(try ClaudeStatusLine.installInSettingsFile(f, script: script), .installed)
        XCTAssertEqual(try Data(contentsOf: f), written)
    }

    func testInstallInSettingsFileLeavesBrokenFileAlone() throws {
        let dir = try tempDir()
        let f = dir.appendingPathComponent("settings.json")
        try Data("{broken".utf8).write(to: f)
        XCTAssertThrowsError(try ClaudeStatusLine.installInSettingsFile(f, script: script))
        XCTAssertEqual(try Data(contentsOf: f), Data("{broken".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.appendingPathExtension("island-backup").path))
    }
}

/// Runs the real scripts/claude-statusline.sh with a temporary HOME, the way Claude Code would.
final class StatusLineScriptTests: XCTestCase {
    private var scriptPath: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/claude-statusline.sh").path
    }

    private func run(_ input: String, home: URL, env extra: [String: String] = [:]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scriptPath]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"].merging(extra) { $1 }
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        try p.run()
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
        return String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func usageFile(_ home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Island/claude-usage.json")
    }

    func testWritesUsageFileTheAppCanRead() throws {
        let home = try tempDir()
        let input = #"{"model":{"id":"x"},"rate_limits":{"five_hour":{"used_percentage":33.4,"resets_at":1765000000},"seven_day":{"used_percentage":71.6,"resets_at":1765500000}}}"#
        let out = try run(input, home: home)
        XCTAssertEqual(out, "Claude 5h 33% \u{00B7} week 72%\n")
        let l = try XCTUnwrap(UsageLimits.readClaude(file: usageFile(home)))
        XCTAssertEqual(l.fiveHour?.usedPercent, 33.4)
        XCTAssertEqual(l.weekly?.usedPercent, 71.6)
        XCTAssertEqual(l.updated.timeIntervalSinceNow, 0, accuracy: 60)
    }

    func testKeepsLastNumbersWhenInputHasNoLimits() throws {
        let home = try tempDir()
        _ = try run(#"{"rate_limits":{"five_hour":{"used_percentage":10}}}"#, home: home)
        let out = try run(#"{"model":{"id":"x"}}"#, home: home)
        XCTAssertEqual(out, "")
        XCTAssertEqual(UsageLimits.readClaude(file: usageFile(home))?.fiveHour?.usedPercent, 10)
    }

    func testChainsTheNextStatusLine() throws {
        let home = try tempDir()
        let out = try run(#"{"rate_limits":{"five_hour":{"used_percentage":1}}}"#, home: home,
                          env: ["ISLAND_STATUSLINE_NEXT": "echo mine"])
        XCTAssertEqual(out, "mine\n")
        XCTAssertNotNil(UsageLimits.readClaude(file: usageFile(home)))
    }

    func testIgnoresGarbage() throws {
        let home = try tempDir()
        XCTAssertEqual(try run("not json", home: home), "")
        XCTAssertNil(UsageLimits.readClaude(file: usageFile(home)))
    }
}

private func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("IslandLimitsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
