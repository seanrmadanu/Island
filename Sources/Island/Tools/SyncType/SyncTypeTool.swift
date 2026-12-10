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
    private var session: SyncTypeSession?

    init() {
        isOn = UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }

    var statusLine: String {
        if session != nil { return "Typing in \(session?.count ?? 0) fields" }
        return isOn ? "Right ⌘ + right ⇧, double-tap left ⌘" : "Off"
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
    }

    func stop() {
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
        guard AXIsProcessTrusted() else {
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
}
