import AppKit
import SwiftUI

/// AI Limits: Claude and ChatGPT plan usage on the glance's Limits page (under the clock).
/// The reading itself lives in the IslandLimits module; this tool turns the page on or off, sets how often it re-reads,
/// and sets up the Claude Code status line that feeds Claude's numbers (only when the owner presses "Set up").
/// On by default: it only reads two local files, no network, no tokens.
@MainActor
final class AILimitsTool: ObservableObject, IslandTool {
    let id = "aiLimits"
    let name = "AI Limits"
    let symbol = "gauge.with.dots.needle.33percent"
    let tint = Color(red: 0.2, green: 0.75, blue: 0.55)

    static let onKey = "aiLimits.on"
    static let intervalKey = "aiLimits.refreshMinutes"
    static let resetAlertKey = "aiLimits.resetAlerts"
    /// Resets already announced ("Claude.5h.<time>"), so a relaunch doesn't announce them again.
    static let announcedKey = "aiLimits.announcedResets"
    /// A reset is only worth a pop-up when the limit was nearly used up.
    nonisolated static let alertFrom: Double = 80
    static let intervals: [Double] = [1, 5, 15, 30]
    static let script = ClaudeStatusLine.defaultScript
    static var settingsLine: String {
        "\"statusLine\": {\"type\": \"command\", \"command\": \"\(script)\"}"
    }

    fileprivate weak var hub: IslandHub?
    @Published private(set) var on: Bool
    @Published private(set) var minutes: Double
    /// Drop a pop-up out of the notch when a 5-hour or weekly limit you'd nearly used up resets
    /// (what the old Usage Checker launcher was for, without it taking over ChatGPT).
    @Published private(set) var resetAlerts: Bool
    private var resetTimer: Timer?

    init() {
        resetAlerts = UserDefaults.standard.object(forKey: Self.resetAlertKey) as? Bool ?? true
        on = UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true
        let m = UserDefaults.standard.double(forKey: Self.intervalKey)
        minutes = m > 0 ? m : 5
    }

    var isOn: Bool { on }

    var statusLine: String {
        guard on else { return "Off" }
        let g = hub?.glance
        let c = g?.codexLimits?.fiveHour.map { "GPT \(Int($0.usedPercent.rounded()))%" }
        let a = g?.claudeLimits?.fiveHour.map { "Claude \(Int($0.usedPercent.rounded()))%" }
        let parts = [a, c].compactMap { $0 }
        return parts.isEmpty ? "On" : parts.joined(separator: " · ")
    }

    func setOn(_ value: Bool) {
        guard value != on else { return }
        on = value
        UserDefaults.standard.set(value, forKey: Self.onKey)
        hub?.glance.setLimitsShown(value)
        hub?.objectWillChange.send()
    }

    func setMinutes(_ m: Double) {
        minutes = m
        UserDefaults.standard.set(m, forKey: Self.intervalKey)
        hub?.glance.setLimitsInterval(minutes: m)
    }

    func setResetAlerts(_ value: Bool) {
        resetAlerts = value
        UserDefaults.standard.set(value, forKey: Self.resetAlertKey)
    }

    func start(hub: IslandHub) {
        self.hub = hub
        hub.glance.setLimitsShown(on)
        hub.glance.setLimitsInterval(minutes: minutes)
        // The reset time is in the last reading, so this needs no new data: just a clock check every 20 s.
        resetTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkResets() }
        }
    }

    func stop() { resetTimer?.invalidate(); resetTimer = nil }

    /// Announces each window that has just reset after being at least `alertFrom`% used. Only resets in the last
    /// 30 minutes count, so a stale reading from days ago doesn't pop up.
    private func checkResets() {
        guard on, resetAlerts, let hub else { return }
        var announced = UserDefaults.standard.stringArray(forKey: Self.announcedKey) ?? []
        let due = Self.dueResets(apps: [("Claude", hub.glance.claudeLimits), ("ChatGPT", hub.glance.codexLimits)],
                                 announced: Set(announced))
        guard !due.isEmpty else { return }
        for r in due {
            announced.append(r.id)
            hub.showAlert(IslandAlert(symbol: symbol, tint: .white, title: "\(r.app) limit reset",
                                      subtitle: "Your \(r.label) limit is back to full", seconds: 7))
        }
        UserDefaults.standard.set(Array(announced.suffix(40)), forKey: Self.announcedKey)
    }

    struct DueReset: Equatable { let id: String; let app: String; let label: String }

    /// Windows that reset in the last 30 minutes after being at least `alertFrom`% used, and weren't announced yet.
    nonisolated static func dueResets(apps: [(String, UsageLimits?)], announced: Set<String>, now: Date = Date()) -> [DueReset] {
        var due: [DueReset] = []
        for (app, limits) in apps {
            let windows: [(String, String, UsageLimits.Window?)] = [("5h", "5-hour", limits?.fiveHour), ("week", "weekly", limits?.weekly)]
            for (key, label, w) in windows {
                guard let w, let reset = w.resetsAt, reset < now, now.timeIntervalSince(reset) < 30 * 60,
                      w.usedPercent >= alertFrom else { continue }
                let id = "\(app).\(key).\(Int(reset.timeIntervalSince1970))"
                if !announced.contains(id) { due.append(DueReset(id: id, app: app, label: label)) }
            }
        }
        return due
    }

    func makeSettingsView() -> AnyView { AnyView(AILimitsSettingsView(tool: self, glance: hub?.glance)) }

    /// Claude Code status line in ~/.claude/settings.json: set up, missing, or someone else's.
    @Published private(set) var claudeSetup: ClaudeStatusLine.State = .notSetUp
    @Published private(set) var setupError: String?

    func checkClaudeSetup() {
        claudeSetup = UsageLimits.claudeSetupState()
    }

    /// Pressed by the owner: adds Island's status line (keeping any other one, with a backup), then re-reads.
    func setUpClaude() {
        do {
            ClaudeStatusLine.ensureScript()
            claudeSetup = try ClaudeStatusLine.installInSettingsFile(script: Self.script)
            setupError = nil
            NSLog("[AILimits] Claude Code status line set up in ~/.claude/settings.json")
        } catch {
            setupError = "Couldn\u{2019}t change ~/.claude/settings.json (is it valid JSON?)"
            checkClaudeSetup()
        }
        hub?.glance.refreshLimits()
    }

    func copyLine() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.settingsLine, forType: .string)
    }
}

struct AILimitsSettingsView: View {
    @ObservedObject var tool: AILimitsTool
    let glance: GlanceModel?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Shows how much of your Claude and ChatGPT 5-hour and weekly limits you\u{2019}ve used, on the Limits page under the clock. Read from files on this Mac only. When a limit you\u{2019}d used at least 80% of resets, a pop-up drops from the notch.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            SettingRow(label: "Limits page") {
                Toggle("", isOn: Binding(get: { tool.isOn }, set: { tool.setOn($0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            SettingRow(label: "Alert when a limit resets") {
                Toggle("", isOn: Binding(get: { tool.resetAlerts }, set: { tool.setResetAlerts($0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            SettingRow(label: "Re-read every") {
                ChipPicker(options: AILimitsTool.intervals.map { ($0, "\(Int($0)) min") },
                           selection: tool.minutes) { tool.setMinutes($0) }
            }
            if let glance {
                AILimitsSources(glance: glance)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Claude Code status line")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                Text(setupText)
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                if tool.claudeSetup != .installed && tool.claudeSetup != .unreadable {
                    PillButton(title: "Set up", symbol: "wand.and.stars") { tool.setUpClaude() }
                }
                if let e = tool.setupError {
                    Text(e).font(.system(size: 10)).foregroundStyle(.orange)
                }
                Text("Or add this line yourself:")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                Text(AILimitsTool.settingsLine)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .textSelection(.enabled)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.08)))
                PillButton(title: copied ? "Copied" : "Copy line", symbol: "doc.on.doc") {
                    tool.copyLine(); copied = true
                }
            }
        }
        .onAppear { tool.checkClaudeSetup() }
    }

    private var setupText: String {
        switch tool.claudeSetup {
        case .installed:
            return "Set up. Claude Code saves your limits each time it updates its status line (in the terminal and the desktop Code tab), so numbers appear after its next reply."
        case .otherStatusLine:
            return "Claude Code already has a status line. \u{201C}Set up\u{201D} keeps it and runs Island\u{2019}s first (settings.json is backed up)."
        case .unreadable:
            return "~/.claude/settings.json isn\u{2019}t valid JSON, so Island won\u{2019}t touch it. Fix it or add the line below by hand."
        case .notSetUp:
            return "Claude only shares your plan usage with Claude Code\u{2019}s status line. \u{201C}Set up\u{201D} adds Island\u{2019}s to ~/.claude/settings.json (backed up first)."
        }
    }
}

private struct AILimitsSources: View {
    @ObservedObject var glance: GlanceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            source("ChatGPT", glance.codexLimits,
                   missing: "No limits in the Codex logs yet (~/.codex/sessions). Use Codex once.",
                   from: "Codex app logs")
            source("Claude", glance.claudeLimits,
                   missing: UsageLimits.claudeMissingText(UsageLimits.claudeSetupState()) + ".",
                   from: "Claude Code status line")
        }
        .onAppear { glance.refreshLimits() }
    }

    private func source(_ name: String, _ l: UsageLimits?, missing: String, from: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(l == nil ? Color.orange : Color.green).frame(width: 6, height: 6)
            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            Text(l.map { "\(from), last entry \($0.updated.formatted(date: .abbreviated, time: .shortened))" } ?? missing)
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
        }
    }
}

// MARK: - Settings Island can change by name

extension AILimitsTool {
    var aliases: [String] { ["limits", "usage"] }

    var settings: [ToolSetting] {
        [
            ToolSetting(id: "aiLimits.resetAlerts", path: ["Alert when a limit resets"], keywords: ["reset alerts"],
                        kind: .toggle(get: { [unowned self] in resetAlerts }, set: { [unowned self] in setResetAlerts($0) })),
            .choice(id: "aiLimits.interval", path: ["Re-read every"], keywords: ["refresh", "check every"],
                    options: AILimitsTool.intervals.map { ($0, "\(Int($0)) min") },
                    get: { [unowned self] in minutes }, set: { [unowned self] in setMinutes($0) })
                .anyNumber(1...180, .minutes, get: { [unowned self] in minutes }, set: { [unowned self] in setMinutes($0) }),
        ]
    }

    var actions: [ToolAction] {
        [ToolAction(id: "aiLimits.refresh", title: "Re-read the AI limits", phrases: ["refresh limits", "update limits", "check limits", "read limits"]) { [unowned self] in
            hub?.glance.refreshLimits()
            return "AI limits re-read"
        }]
    }
}
