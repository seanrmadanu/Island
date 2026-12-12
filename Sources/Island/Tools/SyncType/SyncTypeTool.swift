import AppKit
import ApplicationServices
import SwiftUI
import SyncTypeCore

/// syncType: type once, and the text goes into several text fields in Mac apps at the same time.
/// Hold right ⌘ + right ⇧ and double-tap left ⌘. Click the fields you want (each gets a number and a glow, the
/// rest of the screen dims), then type in the box under the notch. Esc or Return finishes. Web pages and
/// password fields are left alone.
@MainActor
final class SyncTypeTool: IslandTool {
    let id = "syncType"
    let name = "syncType"
    let symbol = "character.cursor.ibeam"
    let tint = Color.white

    private let preferenceKey = "syncType.on"
    private(set) var isOn: Bool
    private weak var hub: IslandHub?
    private var monitors: [Any] = []
    private var chord = ChordDetector()
    fileprivate var session: SyncTypeSession?
    /// Whether Island has Accessibility access. Without it macOS never sends the hotkey.
    private let trusted: () -> Bool
    private var trustTimer: Timer?

    init(trusted: @escaping () -> Bool = AXIsProcessTrusted) {
        self.trusted = trusted
        isOn = UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }

    var statusLine: String {
        if session != nil { return "Typing in \(session?.count ?? 0) fields" }
        guard isOn else { return "Off" }
        return trusted() ? "Right ⌘ + right ⇧, double-tap left ⌘" : "Needs Accessibility access"
    }

    func start(hub: IslandHub) {
        self.hub = hub
        guard isOn, monitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] event in
            let flags = UInt(event.modifierFlags.rawValue)
            let code = event.keyCode
            let time = event.timestamp
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.chord.handle(flags: flags, keyCode: code, time: time) { self.toggleSession() }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { handler($0); return $0 }) {
            monitors.append(local)
        }
        if !trusted() { waitForTrust() }
    }

    /// A hotkey set up before Accessibility was allowed stays deaf, so set it up again once it is.
    private func waitForTrust() {
        trustTimer?.invalidate()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.trusted(), let hub = self.hub else { return }
                self.stop()
                self.start(hub: hub)
                hub.objectWillChange.send()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    func stop() {
        trustTimer?.invalidate()
        trustTimer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        session?.end()
        session = nil
    }

    func setOn(_ on: Bool) {
        guard isOn != on else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: preferenceKey)
        if on, let hub { start(hub: hub) } else { stop() }
        hub?.objectWillChange.send()
    }

    func toggleSession() {
        if let session {
            session.end()
            return
        }
        guard trusted() else {
            hub?.showAlert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "syncType",
                                       subtitle: "Island needs Accessibility access", seconds: 4))
            return
        }
        hub?.collapse()
        let session = SyncTypeSession { [weak self] in
            self?.session = nil
            self?.hub?.objectWillChange.send()
        }
        self.session = session
        session.begin()
        hub?.objectWillChange.send()
    }

    func makeSettingsView() -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            Toggle("syncType hotkey", isOn: Binding(get: { self.isOn }, set: self.setOn))
                .toggleStyle(.switch)
                .controlSize(.small)
            Text("Hold right ⌘ + right ⇧, then double-tap left ⌘. Click the text fields you want, then type in the box under the notch: the text goes into all of them. Esc or Return finishes.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Works in Mac apps (Notes, Mail, Messages, Xcode…). Password fields and web pages are skipped.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PillButton(title: "Start now") { self.toggleSession() }
        })
    }
}

extension SyncTypeTool {
    var aliases: [String] { ["sync type"] }

    var actions: [ToolAction] {
        [ToolAction(id: "syncType.now", title: "Type in several fields now", phrases: ["sync type now", "synctype now", "type in several fields"]) { [unowned self] in
            if session == nil { toggleSession() }
            return nil
        }]
    }
}
