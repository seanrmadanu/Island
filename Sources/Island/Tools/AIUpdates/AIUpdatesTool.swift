import ApplicationServices
import SwiftUI

@MainActor
final class AIUpdatesTool: IslandTool {
    let id = "aiUpdates"
    let name = "AI Updates"
    let symbol = "bubble.left.and.bubble.right.fill"
    let tint = Color.indigo

    private let preferenceKey = "aiUpdates.on"
    private weak var hub: IslandHub?
    private var monitor: ChatCompletionMonitor?
    private(set) var isOn: Bool
    /// Whether Island has Accessibility access, which reading the Claude app needs (ChatGPT doesn't).
    private let trusted: () -> Bool

    init(trusted: @escaping () -> Bool = AXIsProcessTrusted) {
        self.trusted = trusted
        isOn = UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }

    var statusLine: String {
        guard isOn else { return "Off" }
        return trusted() ? "Watching chats" : "Claude needs Accessibility access"
    }

    func start(hub: IslandHub) {
        self.hub = hub
        if isOn && monitor == nil {
            let monitor = ChatCompletionMonitor()
            self.monitor = monitor
            monitor.start(hub: hub)
        }
    }

    func stop() {
        monitor?.stop()
        monitor = nil
    }

    func setOn(_ enabled: Bool) {
        guard isOn != enabled else { return }
        isOn = enabled
        UserDefaults.standard.set(enabled, forKey: preferenceKey)
        if enabled, let hub {
            start(hub: hub)
        } else {
            stop()
        }
        hub?.objectWillChange.send()
    }

    func makeSettingsView() -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 10) {
            Toggle("Chat completion alerts", isOn: Binding(get: { self.isOn }, set: self.setOn))
                .toggleStyle(.switch)
                .controlSize(.small)
            Text("See finished ChatGPT and Claude chats in the notch and in Island’s notification history.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Claude needs Island enabled in System Settings → Privacy & Security → Accessibility.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        })
    }
}
