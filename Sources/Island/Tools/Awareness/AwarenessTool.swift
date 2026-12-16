import AppKit
import AVFoundation
import AwarenessCore
import SwiftUI

/// Awareness: listens for your name or "excuse me" while you wear headphones, and drops an alert
/// out of the notch. It used to be its own menu bar app; now it lives in the island.
@MainActor
final class AwarenessTool: ObservableObject, IslandTool {
    let id = "awareness"
    let name = "Awareness"
    let symbol = "ear.fill"
    let tint = Color.orange

    @Published private(set) var config = ConfigStore.load()
    @Published private(set) var paused = UserDefaults.standard.bool(forKey: "awarenessPaused")
    @Published private(set) var statusText = "Starting\u{2026}"
    @Published private(set) var statusOK = true
    @Published private(set) var lastHeard: String?
    @Published private(set) var inputs: [InputDevice] = []
    @Published private(set) var hasDirection = false
    @Published private(set) var canCalibrate = false

    private weak var hub: IslandHub?
    private var session: ListeningSession?
    /// Opens and closes the microphone, one at a time, away from the main thread.
    private let openQueue = DispatchQueue(label: "awareness.open", qos: .userInitiated)
    /// Goes up with every open or stop, so a session that finishes opening too late is closed instead of used.
    private var opening = 0
    /// Keeps the microphone going: opens it again whenever it stops delivering, for as long as Awareness is on.
    private lazy var keepAlive: KeepAlive = {
        let k = KeepAlive(silentMessage: "No sound is coming from the microphone. Still trying; you can pick another one in Awareness settings.",
                          open: { [weak self] done in self?.open(done) },
                          lastSign: { [weak self] in self?.session?.capture.lastBuffer })
        k.onState = { [weak self] in self?.listeningChanged($0) }
        return k
    }()
    private var heardAudio = false
    /// The Prompter has the recognizer (see `lendSpeech`).
    private var lent = false
    private var wakeObserver: NSObjectProtocol?
    private let dspQueue = DispatchQueue(label: "awareness.dsp", qos: .userInitiated)
    private var lastAlert = Date.distantPast
    /// Last alert per word ("name", "hi", "yo", ...), so a quick "hi ... hello" still alerts twice.
    private var lastAlertByWord: [String: Date] = [:]
    private var calibrating = false

    var statusLine: String {
        if paused { return "Paused" }
        guard statusOK else { return "Needs attention" }
        return keepAlive.state == .working ? "Listening" : lent ? "Paused for Prompter" : "Starting\u{2026}"
    }

    func start(hub: IslandHub) {
        self.hub = hub
        Log.write("Awareness starting (in Island)")
        inputs = AudioDevices.inputDevices()
        publishActivity()
        if CommandLine.arguments.contains("--demo") {
            // Shows one test alert without touching the microphone. Handy for checking the animation.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.testAlert() }
            return
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepAlive.retryNow() }
            }
        // Switched off: don't touch the microphone until it's switched back on.
        guard !paused else { setStatus("Paused", ok: true); return }
        requestPermissionsThenStart()
    }

    func stop() {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        stopListening()
    }

    func makeSettingsView() -> AnyView {
        AnyView(AwarenessSettingsView(tool: self))
    }

    // MARK: - Permissions and lifecycle

    /// Asks for the microphone and speech recognition the first time, then starts. If either is off, opening says so
    /// and keeps checking, so allowing it later in System Settings is enough.
    private func requestPermissionsThenStart() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            SpeechListener.requestAuthorization { _ in self.startListening() }
        }
    }

    private func startListening() {
        guard !paused else { setStatus("Paused", ok: true); return }
        guard !lent else { return }   // starts again when the Prompter gives the recognizer back
        heardAudio = false
        keepAlive.start()
    }

    private func stopListening() {
        keepAlive.stop()
        closeSession()
    }

    private func closeSession() {
        opening += 1
        guard let old = session else { return }
        session = nil
        openQueue.async { old.close() }
    }

    /// Opens the microphone for `keepAlive`, closing the last session first.
    private func open(_ done: @escaping (Error?) -> Void) {
        closeSession()
        let mine = opening, config = self.config
        // A mic that stays broken is tried every 30 s; don't fill the log with it.
        let quiet = { if case .failing = keepAlive.state { return true } else { return false } }()
        openQueue.async {
            let result = Result {
                try ListeningSession(config: config,
                    onHit: { [weak self] hit in DispatchQueue.main.async { self?.handle(hit) } },
                    onKnock: { [weak self] label, confidence in
                        DispatchQueue.main.async { self?.handleKnock(label: label, confidence: confidence) }
                    },
                    onDeviceChange: { [weak self] in DispatchQueue.main.async { self?.deviceChanged() } })
            }
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    guard mine == self.opening else { return }
                    self.inputs = AudioDevices.inputDevices()
                    done(error)
                case .success(let new):
                    guard mine == self.opening else {
                        self.openQueue.async { new.close() }
                        return
                    }
                    self.session = new
                    self.inputs = new.inputs
                    self.hasDirection = new.estimator != nil
                    self.canCalibrate = new.estimator.map { !$0.isCollinear } ?? false
                    if !quiet {
                        Log.write("Inputs available: " + new.inputs.map { "\($0.name) (\($0.channels) ch)" }.joined(separator: ", "))
                        Log.write("Listening: \(new.deviceName), \(new.capture.channelCount) ch, \(Int(new.capture.sampleRate)) Hz")
                    }
                    done(nil)
                }
            }
        }
    }

    private func deviceChanged() {
        // Opening the mic can itself post a change; only react to later ones (unplugging and so on).
        guard let session, Date().timeIntervalSince(session.openedAt) > 2 else { return }
        Log.write("Audio configuration changed; restarting")
        keepAlive.retryNow()
    }

    private func listeningChanged(_ state: KeepAlive.State) {
        switch state {
        case .stopped: break   // whoever stopped it says why
        case .starting:
            if heardAudio { Log.write("The microphone went quiet; opening it again") }
            setStatus("Starting the microphone\u{2026}", ok: true)
        case .working:
            heardAudio = true
            setStatus("Listening on \(session?.deviceName ?? "the microphone")", ok: true)
        case .failing(let why):
            setStatus(why, ok: false)
            // It was working and now it can't hear: say so once, instead of looking fine while deaf.
            if heardAudio {
                hub?.showAlert(IslandAlert(symbol: "ear.trianglebadge.exclamationmark", tint: .yellow,
                                           title: "Awareness can\u{2019}t hear right now", subtitle: "It keeps trying by itself", seconds: 5))
                heardAudio = false
            }
        }
    }

    // MARK: - Detection

    private func handle(_ hit: SpeechListener.Hit) {
        let now = Date()
        let key = hit.cooldownKey
        if !calibrating, let last = lastAlertByWord[key], now.timeIntervalSince(last) < config.cooldownSeconds {
            Log.write("Ignored \u{201C}\(hit.phrase)\u{201D}: repeat within \(config.cooldownSeconds) s")
            return
        }
        lastAlertByWord[key] = now
        lastAlert = now
        if let l = hit.latency { Log.write(String(format: "Heard \"%@\" %.2f s after it was said (%@)", hit.phrase, l, session?.speech.engineName ?? "?")) }

        guard let session, let ring = session.capture.ring, let estimator = session.estimator else {
            present(hit: hit, estimate: nil)
            return
        }
        let sr = session.capture.sampleRate
        let mics = session.micChannels
        dspQueue.async {
            let estimate = Self.locate(hit: hit, ring: ring, sampleRate: sr, mics: mics, estimator: estimator)
            DispatchQueue.main.async { self.present(hit: hit, estimate: estimate) }
        }
    }

    nonisolated private static func locate(hit: SpeechListener.Hit, ring: MultiChannelRingBuffer,
                                           sampleRate sr: Double, mics: [Int],
                                           estimator: DirectionEstimator) -> DirectionEstimate? {
        var candidates: [DirectionEstimate] = []
        if let s = hit.startFrame, let e = hit.endFrame, e > s {
            let pad = Int64(0.1 * sr)
            let length = min(Int(1.5 * sr), max(Int(0.4 * sr), Int(e - s + 2 * pad)))
            if let audio = ring.read(from: s - pad, count: length, channels: mics),
               let est = estimator.estimate(channels: audio) {
                candidates.append(est)
            }
        }
        let end = ring.totalFrames
        let length = Int(0.8 * sr)
        if let start = ring.loudestWindow(endingBefore: end, lookback: Int(2.5 * sr), length: length, channels: mics),
           let audio = ring.read(from: start, count: length, channels: mics),
           let est = estimator.estimate(channels: audio) {
            candidates.append(est)
        }
        return candidates.max { $0.confidence < $1.confidence }
    }

    private func present(hit: SpeechListener.Hit, estimate: DirectionEstimate?) {
        if calibrating {
            finishCalibration(estimate)
            return
        }
        var detail = "Heard \u{201C}\(hit.phrase)\u{201D} · look around"
        let time = Self.timeFormatter.string(from: Date())
        if let estimate, estimate.confidence >= config.minConfidence {
            let az = config.userAzimuth(fromArray: estimate.azimuth)
            let where_ = DirectionDescriber.describe(azimuth: az, frontBackAmbiguous: estimate.frontBackAmbiguous).title
            detail = "Heard \u{201C}\(hit.phrase)\u{201D} · \(where_)"
            Log.write(String(format: "Heard \"%@\": array %.0f°, you %.0f°, confidence %.2f", hit.phrase,
                             estimate.azimuth, az, estimate.confidence))
            lastHeard = "\u{201C}\(hit.phrase)\u{201D} at \(time) · \(where_)"
        } else {
            Log.write("Heard \"\(hit.phrase)\"")
            lastHeard = "\u{201C}\(hit.phrase)\u{201D} at \(time)"
        }
        showAlert(subtitle: detail)
        publishActivity()
    }

    private func handleKnock(label: String, confidence: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastAlert) >= config.cooldownSeconds else { return }
        lastAlert = now
        let isBell = label.lowercased().contains("bell") || label.lowercased().contains("ding")
        Log.write(String(format: "Heard %@ (confidence %.2f)", label, confidence))
        lastHeard = (isBell ? "a doorbell" : "knocking") + " at \(Self.timeFormatter.string(from: now))"
        showAlert(title: isBell ? "Someone\u{2019}s at the door" : "Someone\u{2019}s knocking",
                  subtitle: isBell ? "Heard a doorbell · look around" : "Heard knocking · look around",
                  symbol: isBell ? "bell.fill" : "door.left.hand.closed")
        publishActivity()
    }

    private func showAlert(title: String = "Hey, someone\u{2019}s calling you", subtitle: String, symbol: String = "ear.fill") {
        hub?.showAlert(IslandAlert(symbol: symbol, tint: .orange,
                                   title: title, subtitle: subtitle,
                                   seconds: config.overlaySeconds))
        if config.playSound { NSSound(named: NSSound.Name(config.soundName))?.play() }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    // MARK: - Calibration (only with a multi-mic array)

    func startCalibration() {
        calibrating = true
        hub?.showAlert(IslandAlert(symbol: "scope", tint: .orange, title: "Calibrating direction",
                                   subtitle: "Stand in front of your desk and say \u{201C}excuse me\u{201D}", seconds: 15))
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.calibrating else { return }
            self.calibrating = false
            self.hub?.showAlert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .yellow,
                                            title: "Calibration timed out", subtitle: "Nothing was heard. Try again.", seconds: 3))
        }
    }

    private func finishCalibration(_ estimate: DirectionEstimate?) {
        calibrating = false
        guard let estimate, estimate.confidence >= config.minConfidence, !estimate.frontBackAmbiguous else {
            hub?.showAlert(IslandAlert(symbol: "exclamationmark.triangle.fill", tint: .yellow, title: "Couldn\u{2019}t calibrate",
                                       subtitle: "The direction wasn\u{2019}t clear. Try again a bit louder.", seconds: 3))
            return
        }
        config.frontOffsetDegrees = estimate.azimuth
        ConfigStore.save(config)
        hub?.showAlert(IslandAlert(symbol: "checkmark.circle.fill", tint: .green, title: "Calibrated",
                                   subtitle: "That direction is now \u{201C}in front of you\u{201D}", seconds: 3))
    }

    // MARK: - Status shown in the island

    private func setStatus(_ text: String, ok: Bool) {
        statusText = text
        statusOK = ok
        if !ok { Log.write(text) }
        publishActivity()
    }

    private func publishActivity() {
        let activity: IslandActivity
        if paused {
            activity = IslandActivity(id: id, symbol: "ear.badge.waveform", tint: .gray, title: "Awareness paused",
                                      detail: "Click to resume", isLive: false)
        } else if !statusOK {
            activity = IslandActivity(id: id, symbol: "ear.trianglebadge.exclamationmark", tint: .yellow,
                                      title: "Awareness needs attention", detail: statusText, isLive: false)
        } else {
            let working = keepAlive.state == .working
            activity = IslandActivity(id: id, symbol: symbol, tint: tint, title: working ? "Listening" : "Awareness",
                                      detail: working ? lastHeard.map { "Last: \($0)" } ?? "Nothing heard yet" : statusText,
                                      isLive: working)
        }
        hub?.setActivity(activity, for: id)
    }

    // MARK: - Settings actions (called from the settings view)

    private func saveAndRestart() {
        ConfigStore.save(config)
        publishActivity()
        if !paused { startListening() }
    }

    var isOn: Bool { !paused }
    func setOn(_ on: Bool) { if on == paused { setPaused(!on) } }

    /// The Prompter needs the speech recognizer to itself (macOS runs one on-device recognition per app), so
    /// Awareness stops listening while it runs and starts again after. Doesn't change the saved on/off.
    func lendSpeech(_ lend: Bool) {
        lent = lend && !paused
        guard !paused else { return }
        if lend {
            stopListening()
            setStatus("Paused while Prompter listens", ok: true)
        } else {
            requestPermissionsThenStart()
        }
    }

    func setPaused(_ value: Bool) {
        paused = value
        UserDefaults.standard.set(value, forKey: "awarenessPaused")
        if paused {
            stopListening()
            setStatus("Paused", ok: true)
        } else {
            requestPermissionsThenStart()
        }
    }

    func testAlert() {
        showAlert(subtitle: "Heard \u{201C}\(config.triggerPhrases.first ?? "Sean")\u{201D} · look around (test)")
    }

    func setWords(_ text: String) {
        let phrases = text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !phrases.isEmpty, phrases != config.triggerPhrases else { return }
        config.triggerPhrases = phrases
        saveAndRestart()
    }

    func setGreetings(enabled: Bool) {
        guard enabled != config.greetingsEnabled else { return }
        config.greetingsEnabled = enabled
        saveAndRestart()
    }

    func setGreetingWords(_ text: String) {
        let phrases = text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !phrases.isEmpty, phrases != config.greetingPhrases else { return }
        config.greetingPhrases = phrases
        saveAndRestart()
    }

    func setKnocks(enabled: Bool) {
        guard enabled != config.knocksEnabled else { return }
        config.knocksEnabled = enabled
        saveAndRestart()
    }

    func setKnockThreshold(_ value: Double) {
        guard value != config.knockThreshold else { return }
        config.knockThreshold = value
        saveAndRestart()
    }

    func setMic(_ name: String) {
        guard name != config.inputDevice else { return }
        config.inputDevice = name
        saveAndRestart()
    }

    func setSound(_ name: String) {
        config.playSound = !name.isEmpty
        if !name.isEmpty {
            config.soundName = name
            NSSound(named: NSSound.Name(name))?.play()
        }
        ConfigStore.save(config)
    }

    func setAlertSeconds(_ s: Double) {
        config.overlaySeconds = s
        ConfigStore.save(config)
    }

    func setCooldown(_ s: Double) {
        config.cooldownSeconds = s
        ConfigStore.save(config)
    }

    func setLanguage(_ id: String) {
        guard id != config.locale else { return }
        config.locale = id
        saveAndRestart()
    }

    func setMirror(_ on: Bool) {
        config.mirror = on
        ConfigStore.save(config)
    }

    func openConfigFile() {
        ConfigStore.save(config)
        NSWorkspace.shared.open(ConfigStore.fileURL)
    }

    func reloadConfigFile() {
        config = ConfigStore.load()
        saveAndRestart()
    }

    func openLog() {
        NSWorkspace.shared.open(Log.url)
    }
}

// MARK: - Settings, shown inside the island

struct AwarenessSettingsView: View {
    @ObservedObject var tool: AwarenessTool
    @State private var words = ""
    @State private var greetings = ""
    @FocusState private var editingWords: Bool
    @FocusState private var editingGreetings: Bool

    static let sounds = ["Glass", "Ping", "Pop", "Purr", "Tink", "Submarine", "Hero", "Funk"]
    static let languages = [("en-US", "US"), ("en-GB", "UK"), ("en-IN", "India"),
                                    ("en-AU", "Australia"), ("en-CA", "Canada")]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Circle()
                    .fill(tool.paused ? Color.gray : (tool.statusOK ? Color.green : Color.yellow))
                    .frame(width: 8, height: 8)
                Text(tool.paused ? "Paused" : tool.statusText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                Spacer()
                PillButton(title: tool.paused ? "Resume" : "Pause",
                           symbol: tool.paused ? "play.fill" : "pause.fill", prominent: tool.paused) {
                    tool.setPaused(!tool.paused)
                }
                PillButton(title: "Test alert", symbol: "bell.fill") { tool.testAlert() }
            }
            if let last = tool.lastHeard {
                Text("Last heard \(last)")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Divider().overlay(Color.white.opacity(0.08))

            SettingRow(label: "Listen for") {
                TextField("Sean, excuse me", text: $words)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($editingWords)
                    .onSubmit { tool.setWords(words) }
                PillButton(title: "Save", prominent: words != tool.config.triggerPhrases.joined(separator: ", ")) {
                    tool.setWords(words)
                    editingWords = false
                }
            }
            SettingRow(label: "Casual call-outs") {
                Toggle("", isOn: Binding(get: { tool.config.greetingsEnabled }, set: { tool.setGreetings(enabled: $0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                TextField("hey, yo, bro", text: $greetings)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($editingGreetings)
                    .onSubmit { tool.setGreetingWords(greetings) }
                    .disabled(!tool.config.greetingsEnabled)
                PillButton(title: "Save", prominent: greetings != tool.config.greetingPhrases.joined(separator: ", ")) {
                    tool.setGreetingWords(greetings)
                    editingGreetings = false
                }
            }
            Text("Call-outs only count when said on their own after a pause, like \u{201C}Yo!\u{201D}, not in the middle of a sentence.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
                .padding(.leading, 130)
            SettingRow(label: "Knocks & doorbells") {
                Toggle("", isOn: Binding(get: { tool.config.knocksEnabled }, set: { tool.setKnocks(enabled: $0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                if tool.config.knocksEnabled {
                    ChipPicker(options: [(0.85, "Fewer false alarms"), (0.7, "Balanced"), (0.55, "Catch quiet knocks")],
                               selection: tool.config.knockThreshold) { tool.setKnockThreshold($0) }
                }
            }
            SettingRow(label: "Microphone") {
                ChipPicker(options: [("", "Automatic")] + tool.inputs.filter { !$0.isVirtual }.map { ($0.name, $0.name) },
                           selection: tool.config.inputDevice) { tool.setMic($0) }
            }
            SettingRow(label: "Alert sound") {
                ChipPicker(options: [("", "None")] + Self.sounds.map { ($0, $0) },
                           selection: tool.config.playSound ? tool.config.soundName : "") { tool.setSound($0) }
            }
            SettingRow(label: "Show alert for") {
                ChipPicker(options: [3.0, 5.0, 8.0, 12.0].map { ($0, "\(Int($0)) s") },
                           selection: tool.config.overlaySeconds) { tool.setAlertSeconds($0) }
            }
            SettingRow(label: "Ignore repeats for") {
                ChipPicker(options: [1.5, 2.0, 3.0, 5.0, 10.0].map { ($0, $0 == 1.5 ? "1.5 s" : "\(Int($0)) s") },
                           selection: tool.config.cooldownSeconds) { tool.setCooldown($0) }
            }
            SettingRow(label: "Speech language") {
                ChipPicker(options: Self.languages, selection: tool.config.locale) { tool.setLanguage($0) }
            }
            if tool.hasDirection {
                SettingRow(label: "Direction") {
                    if tool.canCalibrate { PillButton(title: "Calibrate front", symbol: "scope") { tool.startCalibration() } }
                    PillButton(title: tool.config.mirror ? "Left/right swapped" : "Swap left and right") {
                        tool.setMirror(!tool.config.mirror)
                    }
                }
            }
            SettingRow(label: "Advanced") {
                PillButton(title: "Settings file") { tool.openConfigFile() }
                PillButton(title: "Reload file") { tool.reloadConfigFile() }
                PillButton(title: "Log") { tool.openLog() }
            }
            Text("Your Mac\u{2019}s built-in mic gives one channel, so alerts can\u{2019}t tell which direction the voice came from. Everything stays on this Mac.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            words = tool.config.triggerPhrases.joined(separator: ", ")
            greetings = tool.config.greetingPhrases.joined(separator: ", ")
        }
    }
}

// MARK: - Settings Island can change by name

extension AwarenessTool {
    var aliases: [String] { ["name alerts", "listening"] }

    var settings: [ToolSetting] {
        [
            ToolSetting(id: "awareness.callOuts", path: ["Casual call-outs"], keywords: ["callouts", "greetings", "hey yo bro"],
                        kind: .toggle(get: { [unowned self] in config.greetingsEnabled },
                                      set: { [unowned self] in setGreetings(enabled: $0) })),
            ToolSetting(id: "awareness.knocks", path: ["Knocks & doorbells"],
                        keywords: ["knock alerts", "doorbell alerts", "door"],
                        kind: .toggle(get: { [unowned self] in config.knocksEnabled },
                                      set: { [unowned self] in setKnocks(enabled: $0) })),
            // Least to most sensitive, so "more sensitive" steps up.
            .choice(id: "awareness.knockSensitivity", path: ["Knocks & doorbells", "Sensitivity"],
                    keywords: ["knock sensitivity", "sensitive"],
                    options: [(0.85, "Fewer false alarms", ["strict", "less sensitive", "least sensitive"]),
                              (0.7, "Balanced", ["normal", "medium", "default"]),
                              (0.55, "Catch quiet knocks", ["quiet", "quieter", "more sensitive", "most sensitive"])],
                    get: { [unowned self] in config.knockThreshold }, set: { [unowned self] in setKnockThreshold($0) }),
            .choice(id: "awareness.alertSound", path: ["Alert sound"], keywords: ["chime"], ordered: false,
                    options: [("", "None", ["silent", "no sound"])] + AwarenessSettingsView.sounds.map { ($0, $0, []) },
                    get: { [unowned self] in config.playSound ? config.soundName : "" },
                    set: { [unowned self] in setSound($0) }),
            .choice(id: "awareness.alertSeconds", path: ["Show alert for"], keywords: ["alert length", "alert duration"],
                    options: [3.0, 5.0, 8.0, 12.0].map { ($0, "\(Int($0)) s") },
                    get: { [unowned self] in config.overlaySeconds }, set: { [unowned self] in setAlertSeconds($0) })
                .anyNumber(1...60, .seconds, step: 2, get: { [unowned self] in config.overlaySeconds }, set: { [unowned self] in setAlertSeconds($0) }),
            .choice(id: "awareness.cooldown", path: ["Ignore repeats for"], keywords: ["cooldown", "repeat alerts"],
                    options: [1.5, 2.0, 3.0, 5.0, 10.0].map { ($0, $0 == 1.5 ? "1.5 s" : "\(Int($0)) s") },
                    get: { [unowned self] in config.cooldownSeconds }, set: { [unowned self] in setCooldown($0) })
                .anyNumber(0...300, .seconds, step: 2, get: { [unowned self] in config.cooldownSeconds }, set: { [unowned self] in setCooldown($0) }),
            .choice(id: "awareness.language", path: ["Speech language"], keywords: ["language", "accent", "english"],
                    ordered: false,
                    options: AwarenessSettingsView.languages.map { id, label in
                        (id, label, Self.languageAliases[id] ?? [])
                    },
                    get: { [unowned self] in config.locale }, set: { [unowned self] in setLanguage($0) }),
            .choice(id: "awareness.mic", path: ["Microphone"], keywords: ["mic", "input"], ordered: false,
                    options: [("", "Automatic", ["default"])] + inputs.filter { !$0.isVirtual }.map { ($0.name, $0.name, []) },
                    get: { [unowned self] in config.inputDevice }, set: { [unowned self] in setMic($0) }),
            ToolSetting(id: "awareness.words", path: ["Listen for"], keywords: ["trigger words", "my name"],
                        kind: .text(get: { [unowned self] in config.triggerPhrases.joined(separator: ", ") },
                                    set: { [unowned self] in setWords($0) }),
                        phrases: ["listen for", "awareness words", "trigger words"], saying: "Listening for %@"),
            ToolSetting(id: "awareness.callOutWords", path: ["Call-out words"], keywords: ["greeting words"],
                        kind: .text(get: { [unowned self] in config.greetingPhrases.joined(separator: ", ") },
                                    set: { [unowned self] in setGreetingWords($0) }),
                        phrases: ["call-out words", "call out words", "callout words", "greeting words"]),
            ToolSetting(id: "awareness.mirror", path: ["Swap left and right"], keywords: ["mirror directions"],
                        kind: .toggle(get: { [unowned self] in config.mirror }, set: { [unowned self] in setMirror($0) })),
        ]
    }

    var actions: [ToolAction] {
        [ToolAction(id: "awareness.test", title: "Show a test alert", phrases: ["test awareness", "awareness test alert"]) { [unowned self] in
            testAlert()
            return nil
        }]
    }

    private static let languageAliases: [String: [String]] = [
        "en-US": ["american", "united states", "usa"], "en-GB": ["british", "united kingdom", "england"],
        "en-IN": ["indian"], "en-AU": ["australian", "aussie"], "en-CA": ["canadian"],
    ]
}
