import AppKit
import SwiftUI

/// A tool someone made (often with their AI): a folder with tool.json and a program. Island runs the program
/// while the tool is on and turns the JSON lines it prints into the island's status, activity and alerts.
///
/// Safety: a new or changed tool is off until its owner allows it (allowing is tied to a hash of every file
/// in the folder), a tool that floods Island or keeps crashing is stopped, and every tool's process ends
/// with Island.
@MainActor
final class CustomTool: ObservableObject, IslandTool {
    let id: String
    let folder: URL
    @Published private(set) var manifest: ToolManifest?
    @Published private(set) var loadProblem: String?
    @Published private(set) var state: State = .off
    @Published private(set) var status = ""
    @Published private(set) var log: [String] = []
    @Published private(set) var values: [String: SettingValue] = [:]

    enum State: Equatable { case off, needsApproval, running, stopped(String) }

    private weak var hub: IslandHub?
    private var runner: ToolProcess?
    private var crashes: [Date] = []
    private var lastAlert = Date.distantPast
    private var fingerprint = ""

    private var onKey: String { "\(id).on" }
    private var valuesKey: String { "\(id).settings" }
    private static let approvedKey = "customTools.approved"

    init(folder: URL) {
        self.folder = folder
        id = "custom." + folder.lastPathComponent
        reload()
    }

    // MARK: IslandTool

    var name: String { manifest?.name ?? folder.lastPathComponent }
    var symbol: String {
        let s = manifest?.symbol ?? "puzzlepiece.extension.fill"
        return NSImage(systemSymbolName: s, accessibilityDescription: nil) == nil ? "puzzlepiece.extension.fill" : s
    }
    var tint: Color { .white }
    var isOn: Bool { UserDefaults.standard.bool(forKey: onKey) }

    var statusLine: String {
        if loadProblem != nil { return "Needs fixing" }
        switch state {
        case .off: return "Off"
        case .needsApproval: return "Needs your OK"
        case .running: return status.isEmpty ? "Running" : status
        case .stopped: return "Stopped"
        }
    }

    func start(hub: IslandHub) {
        self.hub = hub
        if isOn { launch() }
    }

    func stop() {
        runner?.terminate()
        runner = nil
        hub?.setActivity(nil, for: id)
        if state == .running { state = .off }
    }

    func setOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: onKey)
        if on { crashes = []; launch() } else { stop(); state = .off }
        hub?.objectWillChange.send()
    }

    func makeSettingsView() -> AnyView { AnyView(CustomToolSettings(tool: self)) }

    // MARK: Loading and approval

    /// Reads tool.json again (after it changed on disk). A running tool whose files changed stops until allowed again.
    func reload() {
        do {
            manifest = try ToolManifest.load(folder: folder)
            loadProblem = nil
        } catch {
            manifest = nil
            loadProblem = error.localizedDescription
        }
        let saved = UserDefaults.standard.dictionary(forKey: valuesKey) ?? [:]
        var v: [String: SettingValue] = [:]
        for s in manifest?.settings ?? [] {
            if let b = saved[s.key] as? Bool { v[s.key] = .bool(b) }
            else if let t = saved[s.key] as? String { v[s.key] = .string(t) }
            else if let d = s.default { v[s.key] = d }
            else { v[s.key] = s.type == .toggle ? .bool(false) : .string(s.options?.first ?? "") }
        }
        values = v
        let now = ToolManifest.fingerprint(folder: folder)
        if now != fingerprint, runner != nil, !isApproved(now) {
            stop()
            state = .needsApproval
        }
        fingerprint = now
    }

    private func isApproved(_ print: String) -> Bool {
        (UserDefaults.standard.dictionary(forKey: Self.approvedKey) as? [String: String])?[id] == print
    }

    var isApproved: Bool { isApproved(fingerprint) }

    /// The owner allows the tool's files as they are now, and it starts.
    func approve() {
        var all = UserDefaults.standard.dictionary(forKey: Self.approvedKey) as? [String: String] ?? [:]
        all[id] = fingerprint
        UserDefaults.standard.set(all, forKey: Self.approvedKey)
        setOn(true)
    }

    // MARK: Running

    private func launch() {
        guard let manifest, loadProblem == nil else { return }
        guard isApproved else { state = .needsApproval; hub?.objectWillChange.send(); return }
        guard runner == nil else { return }
        let program: (executable: URL, arguments: [String])
        do { program = try manifest.program(in: folder) } catch {
            state = .stopped(error.localizedDescription); return
        }
        let data = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Island/ToolData/\(folder.lastPathComponent)")
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let p = ToolProcess(executable: program.executable, arguments: program.arguments, folder: folder, dataFolder: data,
                            settings: settingsJSON())
        p.onLine = { [weak self] line in self?.handle(line) }
        p.onStderr = { [weak self] line in self?.addLog(line) }
        p.onExit = { [weak self] code, reason in self?.exited(code: code, reason: reason) }
        do {
            try p.start()
            runner = p
            state = .running
            addLog("Started")
        } catch {
            state = .stopped("Couldn\u{2019}t start: \(error.localizedDescription)")
        }
        hub?.objectWillChange.send()
    }

    private func handle(_ line: String) {
        guard let messages = ToolMessage.parse(line) else {
            addLog(String(line.prefix(200)))
            return
        }
        for m in messages {
            switch m {
            case .status(let s): status = s
            case .activity(let title, let detail, let live):
                hub?.setActivity(IslandActivity(id: id, symbol: symbol, tint: .white, title: title, detail: detail, isLive: live), for: id)
            case .clearActivity: hub?.setActivity(nil, for: id)
            case .alert(let title, let subtitle, let sym, let seconds):
                // At most one pop-up every 3 seconds per tool; the rest go to the notification list.
                if Date().timeIntervalSince(lastAlert) >= 3 {
                    lastAlert = Date()
                    let s = sym.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? symbol
                    hub?.showAlert(IslandAlert(symbol: s, tint: .white, title: title, subtitle: subtitle, seconds: seconds),
                                   historyText: "\(name) · \(title)")
                } else {
                    hub?.notify(symbol: symbol, tint: .white, text: "\(name) · \(title)")
                }
            case .notify(let text): hub?.notify(symbol: symbol, tint: .white, text: "\(name) · \(text)")
            case .log(let text): addLog(text)
            }
        }
        hub?.objectWillChange.send()
    }

    private func exited(code: Int32, reason: String?) {
        runner = nil
        hub?.setActivity(nil, for: id)
        if let reason {   // Island stopped it
            state = .stopped(reason)
            addLog(reason)
        } else if isOn, state == .running {
            // Crashed or quit by itself: start again, up to 3 times in 2 minutes.
            crashes = crashes.filter { Date().timeIntervalSince($0) < 120 } + [Date()]
            addLog("Exited (code \(code))")
            if crashes.count <= 3 {
                let delay = pow(2, Double(crashes.count))
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.isOn, self.runner == nil else { return }
                    self.launch()
                }
            } else {
                state = .stopped("Kept stopping (code \(code)). See the log below.")
            }
        }
        hub?.objectWillChange.send()
    }

    private func addLog(_ line: String) {
        log.append(line)
        if log.count > 40 { log.removeFirst(log.count - 40) }
    }

    // MARK: Settings and buttons

    func set(_ key: String, _ value: SettingValue) {
        values[key] = value
        var saved = UserDefaults.standard.dictionary(forKey: valuesKey) ?? [:]
        switch value {
        case .bool(let b): saved[key] = b
        case .string(let s): saved[key] = s
        }
        UserDefaults.standard.set(saved, forKey: valuesKey)
        runner?.send(#"{"event":"settings","settings":"# + settingsJSON() + "}")
    }

    func press(_ button: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["event": "button", "id": button]),
              let line = String(data: data, encoding: .utf8) else { return }
        runner?.send(line)
    }

    private func settingsJSON() -> String {
        let data = (try? JSONEncoder().encode(values)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

// MARK: - Settings and buttons Island can use by name

extension CustomTool {
    var settings: [ToolSetting] {
        (manifest?.settings ?? []).map { s in
            let settingID = "\(id).\(s.key)"
            switch s.type {
            case .toggle:
                return ToolSetting(id: settingID, path: [s.label], keywords: ["\(name) \(s.label)"],
                                   kind: .toggle(get: { [unowned self] in values[s.key] == .bool(true) },
                                                 set: { [unowned self] in set(s.key, .bool($0)) }))
            case .choice:
                return .choice(id: settingID, path: [s.label], keywords: ["\(name) \(s.label)"], ordered: false,
                               options: (s.options ?? []).map { (SettingValue.string($0), $0) },
                               get: { [unowned self] in values[s.key] ?? .string("") }, set: { [unowned self] in set(s.key, $0) })
            case .text:
                return ToolSetting(id: settingID, path: [s.label],
                                   kind: .text(get: { [unowned self] in if case .string(let t)? = values[s.key] { t } else { "" } },
                                               set: { [unowned self] in set(s.key, .string($0)) }),
                                   phrases: ["\(name) \(s.label)", s.label])
            }
        }
    }

    var actions: [ToolAction] {
        (manifest?.buttons ?? []).map { b in
            ToolAction(id: "\(id).button.\(b.id)", title: b.label, phrases: ["\(name) \(b.label)", b.label]) { [unowned self] in
                guard state == .running else { return "\(name) isn\u{2019}t running" }
                press(b.id)
                return b.label
            }
        }
    }
}

/// One running tool program. Reads its output off the main thread and stops it if it floods Island.
final class ToolProcess: @unchecked Sendable {
    var onLine: (@MainActor (String) -> Void)?
    var onStderr: (@MainActor (String) -> Void)?
    var onExit: (@MainActor (Int32, String?) -> Void)?

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let queue = DispatchQueue(label: "island.customtool")
    private var buffer = Data()
    private var errorBuffer = Data()
    private var stopReason: String?
    /// Lines read in the current second, and how many seconds in a row were too busy.
    private var windowStart = Date()
    private var windowLines = 0
    private var busySeconds = 0

    /// More than this many lines a second, three seconds running, and the tool is stopped.
    static let maxLinesPerSecond = 50

    init(executable: URL, arguments: [String], folder: URL, dataFolder: URL, settings: String) {
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ISLAND_") }
        env["ISLAND_TOOL_DIR"] = folder.path
        env["ISLAND_DATA_DIR"] = dataFolder.path
        env["ISLAND_SETTINGS"] = settings
        env["PYTHONUNBUFFERED"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    func start() throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            self?.queue.async { self?.take(data, stderr: false) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            self?.queue.async { self?.take(data, stderr: true) }
        }
        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.output.fileHandleForReading.readabilityHandler = nil
            self.errors.fileHandleForReading.readabilityHandler = nil
            let code = p.terminationStatus
            self.queue.async {
                let reason = self.stopReason
                Task { @MainActor in self.onExit?(code, reason) }
            }
        }
        try process.run()
    }

    func send(_ line: String) {
        guard process.isRunning else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Asks the program to stop ({"event":"stop"}), then ends it if it hasn't within two seconds.
    func terminate(reason: String? = nil) {
        queue.async { if self.stopReason == nil { self.stopReason = reason } }
        send(#"{"event":"stop"}"#)
        try? input.fileHandleForWriting.close()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
    }

    private func take(_ data: Data, stderr: Bool) {
        guard !data.isEmpty, stopReason == nil else { return }
        if stderr { errorBuffer.append(data) } else { buffer.append(data) }
        var buf = stderr ? errorBuffer : buffer
        var lines: [String] = []
        while let nl = buf.firstIndex(of: 10) {
            lines.append(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self))
            buf.removeSubrange(buf.startIndex...nl)
        }
        if buf.count > ToolMessage.maxLine { buf.removeAll() }   // a line that never ends
        if stderr { errorBuffer = buf } else { buffer = buf }
        if !stderr { countLines(lines.count) }
        guard stopReason == nil else { return }
        let send = stderr ? onStderr : onLine
        for line in lines where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            Task { @MainActor in send?(line) }
        }
    }

    private func countLines(_ n: Int) {
        let now = Date()
        if now.timeIntervalSince(windowStart) >= 1 {
            busySeconds = windowLines > Self.maxLinesPerSecond ? busySeconds + 1 : 0
            windowStart = now
            windowLines = 0
        }
        windowLines += n
        if busySeconds >= 3 || windowLines > Self.maxLinesPerSecond * 10 {
            stopReason = "Stopped: it sent too many messages (over \(Self.maxLinesPerSecond) a second)"
            let p = process
            DispatchQueue.global().async { if p.isRunning { p.terminate() } }
        }
    }
}
