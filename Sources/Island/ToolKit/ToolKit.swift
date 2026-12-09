import AppKit
import SwiftUI

/// Finds custom tools in ~/Library/Application Support/Island/Tools and keeps the hub's list in step with the
/// folder: new folders appear, removed ones go, and a changed tool.json is read again.
@MainActor
final class ToolKit: ObservableObject, IslandTool {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Island/Tools")

    let id = "toolKit"
    let name = "Make a tool"
    let symbol = "plus"
    let tint = Color.white
    var statusLine: String { "" }
    var isOn: Bool { true }
    func setOn(_ on: Bool) {}

    private weak var hub: IslandHub?
    private var tools: [String: CustomTool] = [:]
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?

    func start(hub: IslandHub) {
        self.hub = hub
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        writeGuide()
        scan()
        // Look again every few seconds (cheap: one folder listing), so a tool an AI just wrote shows up.
        let t = Timer(timeInterval: 4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.scan() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        tools.values.forEach { $0.stop() }
    }

    private var stamps: [String: Date] = [:]

    func scan() {
        let folders = ((try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                      options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        var changed = false
        var seen = Set<String>()
        for folder in folders {
            let key = folder.lastPathComponent
            seen.insert(key)
            let stamp = Self.newest(in: folder)
            if let tool = tools[key] {
                if stamps[key] != stamp { stamps[key] = stamp; tool.reload(); changed = true }
            } else {
                let tool = CustomTool(folder: folder)
                tools[key] = tool
                stamps[key] = stamp
                if let hub { tool.start(hub: hub) }
                changed = true
            }
        }
        for key in tools.keys where !seen.contains(key) {
            tools[key]?.stop()
            tools[key] = nil
            changed = true
        }
        if changed {
            hub?.setCustomTools(tools.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }

    /// The latest change to any file in the folder (to notice edits without hashing every time).
    private static func newest(in folder: URL) -> Date {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                   options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        return files.prefix(500).compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            .max() ?? .distantPast
    }

    // MARK: Helping people (and their AIs) make tools

    /// The guide, next to the tools, so an AI working in that folder finds it.
    private func writeGuide() {
        guard let url = Bundle.main.url(forResource: "TOOLS", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let dest = Self.folder.appendingPathComponent("AGENTS.md")
        if (try? String(contentsOf: dest, encoding: .utf8)) != text { try? text.write(to: dest, atomically: true, encoding: .utf8) }
    }

    static var aiPrompt: String {
        """
        I want a custom tool for Island, the Dynamic Island app on my Mac. Tools live in \
        ~/Library/Application Support/Island/Tools, one folder per tool, and the format is described in \
        ~/Library/Application Support/Island/Tools/AGENTS.md. Read that file first, then make a new folder there \
        with tool.json and the program. Keep it small, use only what macOS already has (bash, python3 or swift), and \
        don't ask for my passwords or keys inside the code; use a setting for anything I need to type in.

        The tool I want: 
        """
    }

    func addExample() {
        let dest = Self.folder.appendingPathComponent("battery")
        guard !FileManager.default.fileExists(atPath: dest.path),
              let src = Bundle.main.url(forResource: "battery", withExtension: nil, subdirectory: "ExampleTools") else { scan(); return }
        try? FileManager.default.copyItem(at: src, to: dest)
        scan()
    }

    func makeSettingsView() -> AnyView { AnyView(ToolKitPage(kit: self)) }
}

private struct ToolKitPage: View {
    let kit: ToolKit
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Make your own tool with your AI")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 6) {
                step(1, "Copy the prompt below and paste it into Claude Code, Codex or any AI that can write files on your Mac.")
                step(2, "Finish the last line with what you want, like \u{201C}tell me when my battery is under 20%\u{201D}.")
                step(3, "Your tool shows up in Apps. Open it, check what it runs, and press Allow.")
            }
            HStack(spacing: 8) {
                PillButton(title: copied ? "Copied" : "Copy the prompt", symbol: copied ? "checkmark" : "doc.on.doc", prominent: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ToolKit.aiPrompt, forType: .string)
                    copied = true
                }
                PillButton(title: "Open the Tools folder", symbol: "folder") { NSWorkspace.shared.open(ToolKit.folder) }
                PillButton(title: "Add an example", symbol: "battery.75percent") { kit.addExample() }
            }
            Text("Tools run on your Mac with your permissions, like any program you start, and can use what Island is allowed to (such as the microphone). Island asks before running a new or changed tool, and stops one that floods it or keeps crashing.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                .frame(width: 16, height: 16).background(Circle().fill(.white))
            Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
        }
    }
}

struct CustomToolSettings: View {
    @ObservedObject var tool: CustomTool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let d = tool.manifest?.description {
                Text(d).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            }
            if let problem = tool.loadProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            } else if !tool.isApproved {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow this tool to run?").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    Text("It runs \u{201C}\(tool.manifest?.run ?? "")\u{201D} from \(tool.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) with your permissions. Only allow tools you or your AI made, or that you trust. If any of its files change, Island asks again.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 8) {
                        PillButton(title: "Allow and turn on", symbol: "checkmark", prominent: true) { tool.approve() }
                        PillButton(title: "Show files", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([tool.folder]) }
                    }
                }
            } else {
                if case .stopped(let why) = tool.state {
                    Label(why, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange)
                }
                ForEach(tool.manifest?.settings ?? [], id: \.key) { s in
                    SettingRow(label: s.label) { control(s) }
                }
                if let buttons = tool.manifest?.buttons, !buttons.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(buttons, id: \.id) { b in PillButton(title: b.label) { tool.press(b.id) } }
                    }
                }
            }
            if !tool.log.isEmpty {
                Text(tool.log.suffix(6).joined(separator: "\n"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func control(_ s: ToolManifest.Setting) -> some View {
        switch s.type {
        case .toggle:
            Toggle("", isOn: Binding(get: { tool.values[s.key] == .bool(true) }, set: { tool.set(s.key, .bool($0)) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        case .choice:
            ChipPicker(options: (s.options ?? []).map { ($0, $0) },
                       selection: { if case .string(let v) = tool.values[s.key] { return v } else { return "" } }()) {
                tool.set(s.key, .string($0))
            }
        case .text:
            TextField("", text: Binding(get: { if case .string(let v) = tool.values[s.key] { return v } else { return "" } },
                                        set: { tool.set(s.key, .string($0)) }))
                .textFieldStyle(.roundedBorder).font(.system(size: 11)).frame(maxWidth: 220)
        }
    }
}
