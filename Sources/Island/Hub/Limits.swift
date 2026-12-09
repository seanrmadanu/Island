import Foundation
import SwiftUI
import AppKit

// The reading (UsageLimits) and the Claude Code status-line setup live in the IslandLimits module, which has unit tests.
@_exported import IslandLimits

extension UsageLimits {
    /// What the Limits page says when there are no Claude numbers yet, depending on whether the status line is set up.
    static func claudeMissingText(_ state: ClaudeStatusLine.State) -> String {
        switch state {
        case .installed: return "Set up. Numbers appear after Claude Code\u{2019}s next reply"
        case .unreadable: return "~/.claude/settings.json isn\u{2019}t valid JSON"
        case .notSetUp, .otherStatusLine: return "Not set up: turn it on in AI Limits settings"
        }
    }

    static func claudeSetupState() -> ClaudeStatusLine.State {
        ClaudeStatusLine.state(of: try? Data(contentsOf: ClaudeStatusLine.settingsFile))
    }
}

/// The AI apps on the Limits page, shown by logo. The logo is the app's own monochrome menu-bar (template) image,
/// read from the installed app, so Island ships no logo files; an SF Symbol stands in if the app isn't installed.
enum AILogo {
    case claude, chatGPT

    var name: String { self == .claude ? "Claude" : "ChatGPT" }
    /// Claude's tray image has more empty margin than ChatGPT's, so it is drawn a little larger to match.
    private var logoScale: CGFloat { self == .claude ? 1.3 : 1 }
    private var fallbackSymbol: String { self == .claude ? "sparkle" : "bubble.left.and.bubble.right" }
    private var bundleIDs: [String] {
        self == .claude ? ["com.anthropic.claudefordesktop"] : ["com.openai.codex", "com.openai.chat"]
    }
    private var files: [String] {
        self == .claude ? ["TrayIconTemplate.png"] : ["chatgptTemplate.png"]
    }

    @MainActor private static var cache: [AILogo: NSImage] = [:]

    @MainActor var image: NSImage? {
        if let hit = Self.cache[self] { return hit }
        let apps = bundleIDs.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            + [URL(fileURLWithPath: "/Applications/\(name).app")]
        for app in apps {
            for file in files {
                // NSImage(contentsOf:) on the 1x file also picks up its @2x/@3x siblings.
                let url = app.appendingPathComponent("Contents/Resources/\(file)")
                if let img = NSImage(contentsOf: url) {
                    img.isTemplate = true
                    Self.cache[self] = img
                    return img
                }
            }
        }
        return nil
    }

    @MainActor @ViewBuilder func view(size: CGFloat) -> some View {
        if let img = image {
            Image(nsImage: img).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                .scaleEffect(logoScale)
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallbackSymbol).font(.system(size: size * 0.75, weight: .semibold))
                .frame(width: size, height: size)
        }
    }
}

/// One service's row: its logo beside a bar for each window. No heading line: the name, plan and
/// "updated X ago" are in the logo's tooltip.
struct LimitsRow: View {
    let app: AILogo
    let limits: UsageLimits?
    let missing: String

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            app.view(size: 15)
                .foregroundStyle(.white.opacity(0.9))
                .help(tooltip)
            if let l = limits {
                VStack(alignment: .leading, spacing: 3) {
                    bar("5h", l.fiveHour)
                    bar("Week", l.weekly)
                }
            } else {
                Text(missing).font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .help(tooltip)
    }

    private var tooltip: String {
        let title = app.name + (limits?.plan.map { " \($0.capitalized)" } ?? "")
        guard let l = limits else { return title }
        let ago = Self.ago(l.updated)
        return ago.isEmpty ? title : "\(title) \u{00B7} \(ago)"
    }

    private func bar(_ label: String, _ w: UsageLimits.Window?) -> some View {
        // A window whose reset time has passed is back to 0 until the source writes again.
        let expired = w?.isExpired() ?? false
        let used = w?.shownPercent()
        return HStack(spacing: 5) {
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                .frame(width: 26, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(Self.color(used ?? 0))
                        .frame(width: g.size.width * CGFloat((used ?? 0) / 100))
                }
            }
            .frame(height: 4)
            Text(used.map { "\(Int($0.rounded()))%" } ?? "–")
                .font(.system(size: 9, weight: .semibold)).monospacedDigit().foregroundStyle(.white.opacity(0.8))
                .frame(width: 28, alignment: .trailing)
            Text(expired ? "reset" : (w?.resetsAt).map(Self.reset) ?? "")
                .font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                .frame(width: 52, alignment: .leading)
                .lineLimit(1)
        }
    }

    private static func color(_ used: Double) -> Color {
        used >= 90 ? .red : used >= 70 ? .orange : .green
    }

    /// "9:40 PM" today, otherwise "Tue 9 PM".
    private static func reset(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        return d.formatted(.dateTime.weekday(.abbreviated).hour())
    }

    private static func ago(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if d == .distantPast { return "" }
        if s < 60 { return "updated now" }
        if s < 3600 { return "updated \(Int(s / 60)) min ago" }
        if s < 86_400 { return "updated \(Int(s / 3600)) h ago" }
        return "updated \(Int(s / 86_400)) d ago"
    }
}
