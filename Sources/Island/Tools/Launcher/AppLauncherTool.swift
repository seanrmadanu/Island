import AppKit
import SwiftUI

/// A tool that is its own Mac app (Usage Checker, Nova): Island opens it in the background when switched on and
/// quits it when switched off. The app keeps its own permissions (Accessibility, microphone...), because macOS
/// grants them to the app, not to Island. The switch follows the app: quitting it elsewhere turns the switch off.
/// Off on first launch.
@MainActor
final class AppLauncherTool: ObservableObject, IslandTool {
    let id: String
    let name: String
    let symbol: String
    let tint: Color
    let blurb: String
    let appURL: URL
    let bundleID: String
    let projectFolder: URL?

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    private var wanted: Bool
    private weak var hub: IslandHub?
    private var observers: [NSObjectProtocol] = []

    init(id: String, name: String, symbol: String, tint: Color, blurb: String, appPath: String, bundleID: String,
         projectFolder: String?) {
        self.id = id; self.name = name; self.symbol = symbol; self.tint = tint; self.blurb = blurb
        appURL = URL(fileURLWithPath: (appPath as NSString).expandingTildeInPath)
        self.bundleID = bundleID
        self.projectFolder = projectFolder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        wanted = UserDefaults.standard.bool(forKey: "\(id).on")
    }

    var installed: Bool { FileManager.default.fileExists(atPath: appURL.path) }
    var isOn: Bool { running || wanted }

    var statusLine: String {
        if !installed { return "App not found" }
        if let problem { return problem }
        if running { return "Running" }
        return wanted ? "Opening\u{2026}" : "Off"
    }

    func setOn(_ value: Bool) {
        wanted = value
        UserDefaults.standard.set(value, forKey: "\(id).on")
        problem = nil
        value ? open() : quit()
        hub?.notify(toolID: id, text: value ? "\(name) opened" : "\(name) quit")
        publish()
    }

    func start(hub: IslandHub) {
        self.hub = hub
        running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let launched = note.name == NSWorkspace.didLaunchApplicationNotification
                Task { @MainActor in
                    guard let self, app?.bundleIdentifier == self.bundleID else { return }
                    self.running = launched
                    if !launched, self.wanted {   // quit from its own menu: the switch follows
                        self.wanted = false
                        UserDefaults.standard.set(false, forKey: "\(self.id).on")
                    }
                    self.publish()
                }
            })
        }
        if wanted && !running { open() }
        publish()
    }

    /// Island quitting leaves the app running; it's a separate app.
    func stop() {}

    func makeSettingsView() -> AnyView { AnyView(AppLauncherSettingsView(tool: self)) }

    private func open() {
        guard installed else { problem = "App not found"; return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { [weak self] _, error in
            Task { @MainActor in
                if let error { self?.problem = "Couldn\u{2019}t open: \(error.localizedDescription)"; self?.publish() }
            }
        }
    }

    private func quit() {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }

    private func publish() {
        objectWillChange.send()
        hub?.objectWillChange.send()
        hub?.setActivity(running ? IslandActivity(id: id, symbol: symbol, tint: tint, title: name,
                                                  detail: "Running", isLive: true) : nil, for: id)
    }

    func revealApp() { NSWorkspace.shared.activateFileViewerSelecting([appURL]) }
    func openProject() { if let projectFolder { NSWorkspace.shared.open(projectFolder) } }
}

struct AppLauncherSettingsView: View {
    @ObservedObject var tool: AppLauncherTool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(tool.blurb)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            SettingRow(label: "Run \(tool.name)") {
                Toggle("", isOn: Binding(get: { tool.isOn }, set: { tool.setOn($0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(!tool.installed)
                Text(tool.statusLine).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                PillButton(title: "Show app in Finder") { tool.revealApp() }
                if tool.projectFolder != nil { PillButton(title: "Open project folder") { tool.openProject() } }
            }
            Text(tool.appURL.path)
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4)).textSelection(.enabled)
            Text("Runs as its own app, with its own permissions. Island opens it in the background and quits it when you switch it off.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
        }
    }
}
