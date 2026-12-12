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
    private static let approvedKey = "audioSync.approvedDevices"

    /// Devices the owner allowed to hear this Mac. Anyone else on the Wi-Fi who opens AudioSync is listed but gets
    /// no audio until allowed (before, any phone on the network heard everything, calls included).
    final class Approved: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: Set<String>
        init(_ ids: [String]) { self.ids = Set(ids) }
        func contains(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }
        func set(_ id: String, _ on: Bool) -> [String] {
            lock.lock(); defer { lock.unlock() }
            if on { ids.insert(id) } else { ids.remove(id) }
            return Array(ids)
        }
    }
    private let approved = Approved(UserDefaults.standard.stringArray(forKey: AudioSyncTool.approvedKey) ?? [])
    private var announcedWaiting: Set<String> = []
    private var on: Bool
    private weak var hub: IslandHub?
    private let tap = SystemAudioTap()
    private var server: StreamServer?
    /// Starts streaming again after it fails or stops, for as long as Audio Sync is on.
    private lazy var keepAlive: KeepAlive = {
        let k = KeepAlive(silentMessage: "Lost the Mac\u{2019}s audio. Trying again\u{2026}",
                          open: { [weak self] done in self?.begin(done) },
                          // Silence is fine here (nothing playing); only a stopped capture counts as dead.
                          lastSign: { [weak self] in self?.streaming == true ? Date() : nil })
        k.onState = { [weak self] state in
            guard let self, case .failing(let why) = state else { return }
            self.status = why
            self.publish()
        }
        return k
    }()

    init() {
        on = UserDefaults.standard.bool(forKey: Self.onKey)
        // Switching the Mac's speakers or headphones rebuilds the capture; if that fails, say so.
        tap.onFailure = { [weak self] error in
            Task { @MainActor in
                // `keepAlive` sees it's stopped and starts it again.
                guard let self, self.on else { return }
                self.end()
                self.status = "Lost the Mac\u{2019}s audio (\(error.localizedDescription)). Trying again\u{2026}"
                self.publish()
            }
        }
    }

    var isOn: Bool { on }

    var statusLine: String {
        guard on else { return "Off" }
        guard streaming else { return status }
        if let waiting = listeners.first(where: { !$0.approved }) { return "\(waiting.name) wants to listen" }
        return listeners.isEmpty ? "Waiting for iPhone" : "Streaming to \(listeners.count)"
    }

    func setOn(_ value: Bool) {
        guard value != on else { return }
        on = value
        UserDefaults.standard.set(value, forKey: Self.onKey)
        if value { keepAlive.start() } else { keepAlive.stop(); end() }
        hub?.notify(toolID: id, text: value ? "Audio Sync started" : "Audio Sync stopped")
    }

    func start(hub: IslandHub) {
        self.hub = hub
        if on { keepAlive.start() }
    }

    func stop() {
        keepAlive.stop()
        end()
    }

    func makeSettingsView() -> AnyView { AnyView(AudioSyncSettingsView(tool: self)) }

    // MARK: Streaming (as the original SenderModel)

    private func begin(_ done: (Error?) -> Void) {
        guard !streaming else { return done(nil) }
        let server = StreamServer()
        server.gain = Float(gain)
        let approved = self.approved
        server.isApproved = { approved.contains($0) }
        server.onListenersChanged = { [weak self] list in
            Task { @MainActor in self?.listeners = list; self?.announceWaiting(); self?.publish() }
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
            publish()
            done(nil)
        } catch {
            server.stop()
            done(error)
        }
    }

    /// Lets a device hear this Mac (or stops it). It takes effect at the device's next hello, within a second.
    func setApproved(_ deviceID: String, _ on: Bool) {
        UserDefaults.standard.set(approved.set(deviceID, on), forKey: Self.approvedKey)
        objectWillChange.send()
    }

    func isApproved(_ deviceID: String) -> Bool { approved.contains(deviceID) }

    /// A pop-up the first time a new device asks to listen, pointing at where to allow it.
    private func announceWaiting() {
        for l in listeners where !l.approved && !announcedWaiting.contains(l.deviceID) {
            announcedWaiting.insert(l.deviceID)
            hub?.showAlert(IslandAlert(symbol: symbol, tint: .white, title: "\(l.name) wants to listen",
                                       subtitle: "Allow it in Apps \u{203A} Audio Sync", seconds: 7))
        }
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
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(tool.listeners) { l in
                        HStack(spacing: 8) {
                            Label(l.name, systemImage: "iphone")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            Text(l.approved ? "Listening" : "Waiting for you to allow it")
                                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                            Spacer(minLength: 0)
                            PillButton(title: l.approved ? "Remove" : "Allow",
                                       symbol: l.approved ? "xmark" : "checkmark") {
                                tool.setApproved(l.deviceID, !l.approved)
                            }
                        }
                    }
                }
            }
            Text("Only devices you allow hear this Mac. Audio isn\u{2019}t encrypted, so use it on a network you trust.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
            Text("The iPhone app is in ~/Documents/Claude/AudioSync (install it from Xcode). Needs macOS to allow system audio and local network for Island the first time.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

// MARK: - Settings Island can change by name

extension AudioSyncTool {
    var aliases: [String] { ["stream to iphone"] }

    var settings: [ToolSetting] {
        [.choice(id: "audioSync.gain", path: ["Volume sent"], keywords: ["stream volume", "loudness"],
                 options: [(0.25, "25%", []), (0.5, "50%", ["half"]), (0.75, "75%", []), (1.0, "100%", ["full"])],
                 get: { [unowned self] in gain }, set: { [unowned self] in gain = $0 })
            .anyNumber(0...100, .percent, step: 10, get: { [unowned self] in gain * 100 }, set: { [unowned self] in gain = $0 / 100 })]
    }

    /// Letting a device listen, or not any more, while it's asking or listening.
    var actions: [ToolAction] {
        listeners.map { l in
            ToolAction(id: "audioSync.\(l.deviceID)", title: l.approved ? "Stop \(l.name) listening" : "Let \(l.name) listen",
                       phrases: l.approved ? ["remove \(l.name)", "stop \(l.name) listening"]
                           : ["allow \(l.name)", "let \(l.name) listen", "approve \(l.name)"]) { [unowned self] in
                setApproved(l.deviceID, !l.approved)
                return l.approved ? "\(l.name) can\u{2019}t listen any more" : "\(l.name) can listen"
            }
        }
    }
}
