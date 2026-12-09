import AppKit
import SwiftUI

/// Audio Sync, inside Island: streams everything the Mac plays to the AudioSync iPhone app over Wi-Fi.
/// Ported from ~/Documents/Claude/AudioSync. SystemAudioTap.swift, StreamServer.swift and
/// AudioSyncProtocol.swift (its Shared/Protocol.swift) are copied from it unchanged; this file replaces its
/// menu bar app. The iPhone app finds the Mac by itself (Bonjour, `_audiosync._udp`).
///
/// Off on first launch. Turning it on asks macOS for system-audio and local-network permission under Island's name.
@MainActor
final class AudioSyncTool: ObservableObject, IslandTool {
    let id = "audioSync"
    let name = "Audio Sync"
    let symbol = "hifispeaker.2.fill"
    let tint = Color(red: 0.55, green: 0.45, blue: 1.0)

    @Published private(set) var streaming = false
    @Published private(set) var status = "Off"
    @Published private(set) var listeners: [StreamServer.ListenerInfo] = []
    @Published var gain: Double = UserDefaults.standard.object(forKey: "audioSync.gain") as? Double ?? 1.0 {
        didSet {
            server?.gain = Float(gain)
            UserDefaults.standard.set(gain, forKey: "audioSync.gain")
        }
    }

    private static let onKey = "audioSync.on"
    private var on: Bool
    private weak var hub: IslandHub?
    private let tap = SystemAudioTap()
    private var server: StreamServer?

    init() {
        on = UserDefaults.standard.bool(forKey: Self.onKey)
        // Switching the Mac's speakers or headphones rebuilds the capture; if that fails, say so.
        tap.onFailure = { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.end()
                self.status = "Lost the Mac\u{2019}s audio: \(error.localizedDescription)"
                self.publish()
            }
        }
    }

    var isOn: Bool { on }

    var statusLine: String {
        guard on else { return "Off" }
        guard streaming else { return status }
        return listeners.isEmpty ? "Waiting for iPhone" : "Streaming to \(listeners.count)"
    }

    func setOn(_ value: Bool) {
        guard value != on else { return }
        on = value
        UserDefaults.standard.set(value, forKey: Self.onKey)
        value ? begin() : end()
        hub?.notify(toolID: id, text: value ? "Audio Sync started" : "Audio Sync stopped")
    }

    func start(hub: IslandHub) {
        self.hub = hub
        if on { begin() }
    }

    func stop() { end() }

    func makeSettingsView() -> AnyView { AnyView(AudioSyncSettingsView(tool: self)) }

    // MARK: Streaming (as the original SenderModel)

    private func begin() {
        guard !streaming else { return }
        let server = StreamServer()
        server.gain = Float(gain)
        server.onListenersChanged = { [weak self] list in
            Task { @MainActor in self?.listeners = list; self?.publish() }
        }
        server.onStateChanged = { [weak self] s in
            Task { @MainActor in self?.status = s; self?.publish() }
        }
        do {
            try server.start(name: Host.current().localizedName ?? "Mac")
            try tap.start { samples, frames, channels, sampleRate in
                server.push(samples: samples, frames: frames, channels: channels, sampleRate: sampleRate)
            }
            self.server = server
            streaming = true
            status = "Streaming"
        } catch {
            server.stop()
            status = error.localizedDescription
        }
        publish()
    }

    private func end() {
        tap.stop()
        server?.stop()
        server = nil
        streaming = false
        listeners = []
        status = "Off"
        publish()
    }

    private func publish() {
        objectWillChange.send()
        hub?.objectWillChange.send()
        guard on else { hub?.setActivity(nil, for: id); return }
        hub?.setActivity(IslandActivity(id: id, symbol: symbol, tint: tint, title: "Audio Sync",
                                        detail: statusLine, isLive: streaming), for: id)
    }
}

struct AudioSyncSettingsView: View {
    @ObservedObject var tool: AudioSyncTool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Plays your Mac\u{2019}s sound on your iPhone over Wi-Fi. Open the AudioSync app on the iPhone (same Wi-Fi); it finds this Mac by itself.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            SettingRow(label: "Stream") {
                Toggle("", isOn: Binding(get: { tool.isOn }, set: { tool.setOn($0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                Text(tool.statusLine).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            SettingRow(label: "Volume sent") {
                Slider(value: $tool.gain, in: 0...1).controlSize(.mini).frame(width: 140)
                Text("\(Int(tool.gain * 100))%").font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.6))
            }
            if !tool.listeners.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(tool.listeners) { l in
                        Label("\(l.name)  \(l.endpoint)", systemImage: "iphone")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                    }
                }
            }
            Text("The iPhone app is in ~/Documents/Claude/AudioSync (install it from Xcode). Needs macOS to allow system audio and local network for Island the first time.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}
