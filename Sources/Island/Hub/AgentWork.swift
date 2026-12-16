import Foundation

/// "An AI is working on Island right now." Claude (or another assistant) turns it on with
/// `scripts/island-working.sh on Claude` before it rebuilds, relaunches or tests Island, and off when it's done.
/// While it's on, the closed island shows the "line" loader beside the notch, and hovering says who is using it.
/// It switches itself off if it isn't refreshed for 20 minutes, so a forgotten "on" can't stick.
enum AgentWork {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Island/agent-working.json")
    static let staleAfter: TimeInterval = 20 * 60
    /// `build.sh` drops this just before it quits Island for a new build: Island says it's restarting.
    static let restartNotice = file.deletingLastPathComponent().appendingPathComponent("restart-notice")
    /// Left by the restarting Island; the new one says "updated, ready to use" once nobody is working on it.
    static let updatedFlag = file.deletingLastPathComponent().appendingPathComponent("updated-pending")

    private struct Entry: Decodable {
        let by: String
        let updated: Double
        /// How far along the update is, 0-100, when the assistant says (`island-working.sh progress 40`).
        var progress: Double?
    }

    /// Who is working on Island now, or nil.
    static func current(now: Date = Date(), file: URL = AgentWork.file) -> String? {
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              now.timeIntervalSince1970 - entry.updated < staleAfter else { return nil }
        let name = entry.by.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "an AI assistant" : name
    }

    /// How far along the current update is, 0...100, if the assistant reported it.
    static func progress(now: Date = Date(), file: URL = AgentWork.file) -> Int? {
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              now.timeIntervalSince1970 - entry.updated < staleAfter, let p = entry.progress else { return nil }
        return Int(max(0, min(100, p)).rounded())
    }
}
