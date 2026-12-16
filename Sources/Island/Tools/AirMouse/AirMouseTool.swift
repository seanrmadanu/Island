import AppKit
import SwiftUI

/// AirMouse, inside Island: control the Mac with your hand in front of the webcam.
///
/// AirMouse is a Python app (MediaPipe hand tracking) in ~/Documents/Projects/AirMouse. Island doesn't
/// rewrite it; it runs `python -m airmouse run --headless` from that folder's virtualenv as a child
/// process while the switch is on, and stops it (Ctrl-C, so it shuts the camera down cleanly) when it's off.
/// Because Island starts it, macOS asks for Camera and Accessibility permission under Island's name.
///
/// Off on first launch, so the camera never starts unexpectedly.
@MainActor
final class AirMouseTool: ObservableObject, IslandTool {
    let id = "airMouse"
    let name = "Air Mouse"
    let symbol = "hand.point.up.left.fill"
    let tint = Color(red: 0.35, green: 0.8, blue: 0.95)

    enum State: Equatable { case stopped, starting, running, failed(String) }

    @Published private(set) var on: Bool
    @Published private(set) var state = State.stopped
    /// The live status line AirMouse prints, e.g. "29.8 fps  open palm".
    @Published private(set) var live = ""
    @Published private(set) var log: [String] = []
    @Published private(set) var busy: String?

    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/Projects/AirMouse", isDirectory: true)
    private static var python: URL { folder.appendingPathComponent(".venv/bin/python") }
    private static let onKey = "airMouse.on"

    fileprivate weak var hub: IslandHub?
    private var process: Process?
    private var windowProcess: Process?
    private var stopping = false
    private var pending = ""
    private var lastActivityKey = ""

    init() {
        on = UserDefaults.standard.bool(forKey: Self.onKey)   // off until switched on
    }

    // MARK: IslandTool

    var isOn: Bool { on }

    var statusLine: String {
        switch state {
        case .stopped: return on ? "Starting\u{2026}" : "Off"
        case .starting: return "Starting\u{2026}"
        case .running: return live.isEmpty ? "Running" : live
        case .failed(let why): return why
        }
    }

    func setOn(_ value: Bool) {
        guard value != on else { return }
        on = value
        UserDefaults.standard.set(value, forKey: Self.onKey)
        value ? launch() : terminate()
        hub?.notify(toolID: id, text: value ? "Air Mouse started" : "Air Mouse stopped")
    }

    func start(hub: IslandHub) {
        self.hub = hub
        if on { launch() } else { publishActivity() }
    }

    func stop() {
        terminate()
        windowProcess?.interrupt()
    }

    func makeSettingsView() -> AnyView { AnyView(AirMouseSettingsView(tool: self)) }

    var installed: Bool { FileManager.default.isExecutableFile(atPath: Self.python.path) }

    // MARK: The child process

    private func makeProcess(_ arguments: [String]) -> Process {
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-m", "airmouse"] + arguments
        p.currentDirectoryURL = Self.folder
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        return p
    }

    private func launch() {
        guard process == nil else { return }
        guard installed else {
            fail("AirMouse isn\u{2019}t set up. Run ./airmouse.command once in Terminal.")
            return
        }
        if windowProcess?.isRunning == true {
            fail("Close the AirMouse window first; both can\u{2019}t use the camera at once.")
            return
        }
        let p = makeProcess(["run", "--headless"])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.received(text) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.ended(code: code) }
        }
        stopping = false
        state = .starting
        live = ""
        append("— Starting AirMouse (headless) —")
        do {
            try p.run()
            process = p
        } catch {
            fail("Couldn\u{2019}t start AirMouse: \(error.localizedDescription)")
        }
        publishActivity()
    }

    private func terminate() {
        guard let p = process else {
            state = .stopped
            publishActivity()
            return
        }
        stopping = true
        p.interrupt()   // SIGINT: AirMouse stops its camera and exits
        // If it hasn't gone after a few seconds, make sure it does.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { p.terminate() } }
    }

    private func ended(code: Int32) {
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        if !pending.isEmpty { append(pending); pending = "" }
        live = ""
        if stopping || !on {
            state = .stopped
            append("— Stopped —")
        } else {
            // It quit on its own: switch off and say why.
            let why = log.last(where: { !$0.hasPrefix("—") && !$0.isEmpty }) ?? "AirMouse stopped (exit \(code))"
            on = false
            UserDefaults.standard.set(false, forKey: Self.onKey)
            fail(why)
            hub?.showAlert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .yellow,
                                       title: "Air Mouse stopped", subtitle: why, seconds: 5))
        }
        stopping = false
        publishActivity()
    }

    /// AirMouse rewrites one status line with "\r"; full lines end in "\n".
    private func received(_ text: String) {
        pending += text
        while let i = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let piece = String(pending[..<i]).trimmingCharacters(in: .whitespaces)
            let wasCR = pending[i] == "\r"
            pending = String(pending[pending.index(after: i)...])
            guard !piece.isEmpty else { continue }
            if wasCR || piece.contains(" fps ") {
                live = piece.replacingOccurrences(of: #"\s{2,}"#, with: "  ", options: .regularExpression)
                if state != .running { state = .running }
            } else {
                append(piece)
                if piece.hasPrefix("AirMouse running") { state = .running }
            }
        }
        publishActivity()
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 60 { log.removeFirst(log.count - 60) }
    }

    private func fail(_ why: String) {
        state = .failed(why)
        append(why)
        publishActivity()
    }

    // MARK: Settings actions

    /// AirMouse's own window: setup, permissions, gesture recorder. Stops the headless run first,
    /// since only one of them can have the camera.
    func openWindow() {
        if on { setOn(false) }
        guard installed else { fail("AirMouse isn\u{2019}t set up. Run ./airmouse.command once in Terminal."); return }
        guard windowProcess?.isRunning != true else { return }
        let p = makeProcess(["run"])
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in Task { @MainActor in self?.windowProcess = nil } }
        do {
            try p.run()
            windowProcess = p
            append("— Opened the AirMouse window —")
        } catch {
            fail("Couldn\u{2019}t open AirMouse: \(error.localizedDescription)")
        }
    }

    /// Runs `airmouse doctor` (permissions and hand model check) and shows its output in the log.
    func runDoctor() { runOnce(["doctor"], title: "Checking permissions") }

    private func runOnce(_ arguments: [String], title: String) {
        guard installed else { fail("AirMouse isn\u{2019}t set up. Run ./airmouse.command once in Terminal."); return }
        guard busy == nil else { return }
        busy = title
        append("— \(title) —")
        let p = makeProcess(arguments)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        DispatchQueue.global(qos: .userInitiated).async {
            var text = ""
            do {
                try p.run()
                text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                p.waitUntilExit()
            } catch {
                text = "Couldn\u{2019}t run AirMouse: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                for line in text.split(whereSeparator: \.isNewline) { self.append(String(line)) }
                self.busy = nil
            }
        }
    }

    func openFolder() { NSWorkspace.shared.open(Self.folder) }

    // MARK: Active column

    private func publishActivity() {
        let activity: IslandActivity
        switch state {
        case .stopped:
            activity = IslandActivity(id: id, symbol: symbol, tint: .gray, title: name, detail: "Off", isLive: false)
        case .starting:
            activity = IslandActivity(id: id, symbol: symbol, tint: tint, title: name,
                                      detail: "Starting\u{2026}", isLive: true)
        case .running:
            activity = IslandActivity(id: id, symbol: symbol, tint: tint, title: "Air Mouse on",
                                      detail: live.isEmpty ? "Running" : live, isLive: true)
        case .failed(let why):
            activity = IslandActivity(id: id, symbol: "exclamationmark.triangle.fill", tint: .yellow,
                                      title: "Air Mouse stopped", detail: why, isLive: false)
        }
        let key = "\(activity.title)|\(activity.detail)"
        guard key != lastActivityKey else { return }
        lastActivityKey = key
        hub?.setActivity(activity, for: id)
    }
}

// MARK: - Settings, shown inside the island

struct AirMouseSettingsView: View {
    @ObservedObject var tool: AirMouseTool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                Text(tool.statusLine)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                Spacer()
                PillButton(title: tool.isOn ? "Stop" : "Start", symbol: tool.isOn ? "stop.fill" : "hand.raised.fill",
                           prominent: !tool.isOn) {
                    tool.setOn(!tool.isOn)
                }
            }
            Text("Pinch thumb and index to click, pinch twice to double-click, pinch and move to drag, "
                 + "thumb and middle to right-click, two fingers up to scroll, a fist to park the cursor.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                PillButton(title: "Open AirMouse window", symbol: "macwindow") { tool.openWindow() }
                PillButton(title: tool.busy ?? "Run doctor", symbol: "stethoscope") { tool.runDoctor() }
                PillButton(title: "Folder", symbol: "folder") { tool.openFolder() }
            }
            if !tool.installed {
                Text("Not set up yet: open ~/Documents/Projects/AirMouse and run ./airmouse.command once in Terminal.")
                    .font(.system(size: 11))
                    .foregroundStyle(.yellow.opacity(0.85))
            }
            if !tool.log.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(tool.log.suffix(8).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
            }
        }
    }

    private var dotColor: Color {
        switch tool.state {
        case .stopped: return .gray
        case .starting: return .yellow
        case .running: return .green
        case .failed: return .orange
        }
    }
}

// MARK: - What Island can do by name

extension AirMouseTool {
    var actions: [ToolAction] {
        [ToolAction(id: "airMouse.window", title: "Open the AirMouse window", phrases: ["air mouse window", "airmouse window", "open air mouse window", "open airmouse window"]) { [unowned self] in
            openWindow()
            return nil
         },
         ToolAction(id: "airMouse.doctor", title: "Run the Air Mouse doctor", phrases: ["air mouse doctor", "airmouse doctor", "check air mouse"]) { [unowned self] in
            runDoctor()
            hub?.openTool(fromBrowse: id)   // its answer shows in the log there
            return nil
         }]
    }
}
