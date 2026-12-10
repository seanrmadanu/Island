import AppKit
import AVFoundation
import SwiftUI

/// Behind Me, inside Island: watches the webcam and warns when someone you don't know is behind you.
/// Ported from ~/Documents/Projects/BehindMe. Watcher.swift, Faces.swift and CameraView.swift are
/// copied from it unchanged; this file replaces its menu bar app. Known faces stay in
/// ~/Library/Application Support/Behind Me/People, shared with the original app.
///
/// - Unknown person in view: yellow alert. Within 2.5 m: orange. Within 1 m: red, plus a red glow
///   around the screen.
/// - People you know: a calm blue alert when they show up behind you.
/// - Off on first launch, so the camera never starts unexpectedly.
@MainActor
final class BehindMeTool: ObservableObject, IslandTool {
    let id = "behindMe"
    let name = "Behind Me"
    let symbol = "person.fill.viewfinder"
    let tint = Color(red: 1.0, green: 0.5, blue: 0.1)

    @Published private(set) var watching: Bool
    @Published private(set) var status = "Off"
    @Published private(set) var cameraProblem: String?
    @Published private(set) var capturing: String?
    @Published private(set) var notice: String?
    @Published private(set) var level = BehindMeLevel.none
    @Published private(set) var people: [(name: String, photos: Int)] = []

    private weak var hub: IslandHub?
    private let faces = FaceLibrary()
    private lazy var watcher = Watcher(faces: faces)
    private let announcer = BehindMeAnnouncer()
    private let glow = BehindMeGlow()
    private let cameraModel = CameraViewModel()
    private var cameraWindow: NSWindow?
    private var latest: Frame?
    private var lastAlert = Date.distantPast
    private var friendsShown = Set<String>()
    private var lastActivityKey = ""

    // MARK: Settings (Island's own defaults, prefixed so they never mix with other tools)

    private let defaults = UserDefaults.standard
    private static let onKey = "behindMe.watching"

    var voiceOn: Bool {
        get { defaults.object(forKey: "behindMe.voice") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "behindMe.voice"); objectWillChange.send() }
    }
    var soundOn: Bool {
        get { defaults.object(forKey: "behindMe.sound") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "behindMe.sound"); objectWillChange.send() }
    }
    var showKnown: Bool {
        get { defaults.object(forKey: "behindMe.showKnown") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "behindMe.showKnown"); objectWillChange.send() }
    }
    var useFeet: Bool {
        get { defaults.object(forKey: "behindMe.feet") as? Bool ?? (Locale.current.measurementSystem == .us) }
        set { defaults.set(newValue, forKey: "behindMe.feet"); objectWillChange.send() }
    }
    /// Only alert for people within this many metres of you. 0 means anywhere in view.
    var alertRange: Double {
        get { defaults.double(forKey: "behindMe.range") }
        set { defaults.set(newValue, forKey: "behindMe.range"); objectWillChange.send() }
    }
    var testMode: Bool {
        get { defaults.bool(forKey: "behindMe.testMode") }
        set { defaults.set(newValue, forKey: "behindMe.testMode"); sendOptions(); objectWillChange.send() }
    }
    var tolerance: Double {
        get { defaults.object(forKey: "behindMe.tolerance") as? Double ?? 1.6 }
        set { defaults.set(newValue, forKey: "behindMe.tolerance"); sendOptions(); objectWillChange.send() }
    }
    var ignoredBoxes: [CGRect] {
        get {
            (defaults.array(forKey: "behindMe.ignored") as? [[Double]] ?? []).compactMap {
                $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil
            }
        }
        set {
            defaults.set(newValue.map { [$0.minX, $0.minY, $0.width, $0.height] }, forKey: "behindMe.ignored")
            sendOptions()
            objectWillChange.send()
        }
    }
    var knowsOwner: Bool { faces.knowsOwner }
    var portraitBlurOn: Bool { watching && watcher.portraitBlurOn }

    init() {
        watching = UserDefaults.standard.bool(forKey: Self.onKey)   // off until switched on
    }

    // MARK: IslandTool

    var statusLine: String { cameraProblem ?? (watching ? status : "Off") }
    var isOn: Bool { watching }

    func setOn(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        defaults.set(on, forKey: Self.onKey)
        on ? startWatching() : stopWatching()
    }

    func start(hub: IslandHub) {
        self.hub = hub
        faces.onChange = { [weak self] in self?.people = self?.faces.summary ?? [] }
        faces.start()
        people = faces.summary
        watcher.onFrame = { [weak self] frame in self?.handle(frame) }
        sendOptions()
        if watching { startWatching() } else { publishActivity() }
    }

    func stop() {
        if watcher.isRunning { watcher.stop() }
        glow.show(false)
    }

    func makeSettingsView() -> AnyView { AnyView(BehindMeSettingsView(tool: self)) }

    // MARK: Camera

    private func sendOptions() {
        watcher.setOptions(WatchOptions(ignored: ignoredBoxes, testMode: testMode, tolerance: tolerance))
    }

    private func startWatching() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            do {
                try watcher.start()
                cameraProblem = nil
                status = "Watching · all clear"
            } catch {
                cameraProblem = error.localizedDescription
            }
        case .notDetermined:
            status = "Asking for camera access\u{2026}"
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    guard self.watching else { return }
                    if granted { self.startWatching() } else { self.cameraProblem = "Camera access is off" }
                    self.publishActivity()
                }
            }
        default:
            cameraProblem = "Camera access is off"
        }
        publishActivity()
    }

    private func stopWatching() {
        watcher.stop()
        level = .none
        latest = nil
        capturing = nil
        friendsShown = []
        glow.show(false)
        status = "Off"
        cameraProblem = nil
        publishActivity()
    }

    func openCameraSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }

    // MARK: Frames

    private func handle(_ frame: Frame) {
        guard watching else { return }
        latest = frame

        let you = frame.people.first { $0.atDesk }
        let yourDistance = you?.distance ?? Watcher.assumedUserDistance
        func behind(_ person: Person) -> Double { max(0.1, person.distance - yourDistance) }
        // Where they'll be in about half a second, so someone rushing in is flagged before they arrive.
        func soon(_ person: Person) -> Double { max(0.1, behind(person) - max(0, person.speed) * 0.6) }

        let range = alertRange
        let threats = frame.people
            .filter { !$0.atDesk && $0.identity == .unknown }
            .filter { range == 0 || soon($0) <= range }
            .sorted { soon($0) < soon($1) }
        let friends = frame.people.filter { if case .known = $0.identity { return !$0.atDesk } else { return false } }

        let next = nextLevel(for: threats.first.map(soon))
        if let nearest = threats.first, next > level, capturing == nil {
            alert(next, distance: behind(nearest), count: threats.count, fast: nearest.speed > 1.2)
        }
        level = next
        glow.show(level == .close && capturing == nil)

        // A calm blue note the first time each person you know shows up behind you.
        if showKnown, threats.isEmpty, capturing == nil {
            for friend in friends {
                guard case .known(let who) = friend.identity, !friendsShown.contains(who) else { continue }
                friendsShown.insert(who)
                hub?.showAlert(IslandAlert(symbol: "person.fill.checkmark", tint: BehindMeLevel.knownColor,
                                           title: "\(who) behind you", subtitle: "About \(short(behind(friend))) away",
                                           seconds: 3))
            }
        }
        let present = Set(friends.compactMap { if case .known(let n) = $0.identity { return n } else { return nil } })
        friendsShown.formIntersection(present)

        if let nearest = threats.first {
            status = threatText(level, distance: behind(nearest), count: threats.count, fast: nearest.speed > 1.2)
        } else if let friend = friends.min(by: { $0.distance < $1.distance }), case .known(let who) = friend.identity {
            status = "\(who)\(friends.count > 1 ? " +\(friends.count - 1)" : "") behind you · ~\(short(behind(friend)))"
        } else {
            status = "Watching · all clear"
        }
        publishActivity()

        if cameraWindow?.isVisible == true { updateCameraView(frame, behind: behind) }
    }

    private func nextLevel(for distance: Double?) -> BehindMeLevel {
        guard let distance else { return .none }
        let raw = BehindMeLevel(behind: distance)
        // Only step down once they're clearly past the boundary, so it doesn't flicker.
        if raw < level, BehindMeLevel(behind: distance - 0.3) >= level { return level }
        return raw
    }

    private func alert(_ level: BehindMeLevel, distance: Double, count: Int, fast: Bool) {
        // Don't repeat a warning that went out a moment ago, unless they've come right up behind you.
        guard level == .close || Date().timeIntervalSince(lastAlert) > 5 else { return }
        lastAlert = Date()
        let who = count > 1 ? "\(count) unknown people" : "Unknown person"
        let spokenText: String
        let title: String
        switch level {
        case .close:
            spokenText = "\(who) right behind you"
            title = "\(who) right behind you"
        case .near:
            spokenText = "\(who) behind you, about \(spoken(distance))"
            title = "\(who) behind you"
        case .far, .none:
            spokenText = "\(who) in the room, about \(spoken(distance))"
            title = "\(who) in the room"
        }
        hub?.showAlert(IslandAlert(symbol: "person.fill.viewfinder", tint: level.color, title: title,
                                   subtitle: "About \(short(distance)) away\(fast ? " · coming fast" : "")",
                                   seconds: level == .close ? 6 : 4))
        announcer.alert(spokenText, speak: voiceOn, sound: soundOn, urgent: level == .close)
    }

    private func threatText(_ level: BehindMeLevel, distance: Double, count: Int, fast: Bool) -> String {
        let who = count > 1 ? "\(count) unknown people" : "Unknown person"
        let rush = fast ? " · coming fast" : ""
        switch level {
        case .close: return "\(who) right behind you · \(short(distance))\(rush)"
        case .near: return "\(who) behind you · ~\(short(distance))\(rush)"
        case .far, .none: return "\(who) in the room · ~\(short(distance))\(rush)"
        }
    }

    func short(_ metres: Double) -> String {
        useFeet ? "\(max(1, Int((metres * 3.281).rounded()))) ft" : String(format: "%.1f m", metres)
    }

    private func spoken(_ metres: Double) -> String {
        if useFeet {
            let feet = max(1, Int((metres * 3.281).rounded()))
            return feet == 1 ? "1 foot" : "\(feet) feet"
        }
        let half = max(0.5, (metres * 2).rounded() / 2)
        return half == 1 ? "1 meter" : "\(half.formatted()) meters"
    }

    // MARK: Active column

    private func publishActivity() {
        let activity: IslandActivity
        if !watching {
            activity = IslandActivity(id: id, symbol: "eye.slash", tint: .gray, title: "Behind Me",
                                      detail: "Off", isLive: false)
        } else if let cameraProblem {
            activity = IslandActivity(id: id, symbol: "exclamationmark.triangle.fill", tint: .yellow,
                                      title: "Behind Me needs attention", detail: cameraProblem, isLive: false)
        } else if let capturing {
            activity = IslandActivity(id: id, symbol: "camera.viewfinder", tint: .white, title: "Learning a face",
                                      detail: capturing, isLive: true)
        } else if level != .none {
            activity = IslandActivity(id: id, symbol: "person.fill.viewfinder", tint: level.color,
                                      title: "Someone behind you", detail: status, isLive: true)
        } else {
            activity = IslandActivity(id: id, symbol: "eye", tint: tint, title: "Watching",
                                      detail: status == "Watching · all clear" ? "Nobody behind you" : status,
                                      isLive: true)
        }
        // Frames arrive ~30 times a second; only touch the hub when something visible changed.
        let key = "\(activity.title)|\(activity.detail)|\(activity.symbol)"
        guard key != lastActivityKey else { return }
        lastActivityKey = key
        hub?.setActivity(activity, for: id)
    }

    // MARK: Faces

    func learnMyFace() {
        startCapture(name: FaceLibrary.ownerName, owner: true, prompt: "Learning your face… look around slowly")
    }

    func addSomeone(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !name.isEmpty, name.caseInsensitiveCompare(FaceLibrary.ownerName) != .orderedSame else { return }
        startCapture(name: name, owner: false, prompt: "Adding \(name)… have them face the camera")
    }

    private func startCapture(name: String, owner: Bool, prompt: String) {
        if !watching { setOn(true) }
        capturing = "\(prompt) · 0/20"
        notice = nil
        publishActivity()
        watcher.startCapture(FaceCapture(name: name, owner: owner) { [weak self] saved, total, finished in
            guard let self else { return }
            guard finished else {
                capturing = "\(prompt) · \(saved)/\(total)"
                publishActivity()
                return
            }
            capturing = nil
            faces.reload()
            let who = owner ? "your face" : name
            notice = saved == 0 ? "Couldn't see a face. Try again closer to the camera."
                : saved < total ? "Saved \(saved) photos of \(who). Add more any time."
                : "Got it. Learned \(who)."
            publishActivity()
        })
    }

    func openPeopleFolder() {
        try? FileManager.default.createDirectory(at: FaceLibrary.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(FaceLibrary.folder)
    }

    func ignoreEveryoneInView() {
        ignoredBoxes += latest?.people.filter { !$0.atDesk && $0.identity == .unknown }.map(\.rect) ?? []
    }

    func testAlert() {
        hub?.showAlert(IslandAlert(symbol: "person.fill.viewfinder", tint: BehindMeLevel.near.color,
                                   title: "Unknown person behind you", subtitle: "About \(short(1.8)) away (test)",
                                   seconds: 4))
        announcer.alert("Unknown person behind you, about \(spoken(1.8))", speak: voiceOn, sound: soundOn, urgent: false)
    }

    // MARK: Camera view window

    func showCameraWindow() {
        if cameraWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 450),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Behind Me: Camera View"
            window.contentView = NSHostingView(rootView: CameraView(session: watcher.session, model: cameraModel))
            window.contentAspectRatio = NSSize(width: 16, height: 9)
            window.isReleasedWhenClosed = false
            window.center()
            cameraWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        cameraWindow?.makeKeyAndOrderFront(nil)
    }

    private func updateCameraView(_ frame: Frame, behind: (Person) -> Double) {
        var boxes: [CameraViewModel.Box] = frame.people.map { person in
            let label: String
            let color: Color
            if person.atDesk {
                (label, color) = ("You · \(short(person.distance)) from camera", .green)
            } else {
                switch person.identity {
                case .owner: (label, color) = ("You · \(short(behind(person))) back", .green)
                case .known(let name): (label, color) = ("\(name) · \(short(behind(person))) behind", BehindMeLevel.knownColor)
                case .unknown: (label, color) = ("Unknown · \(short(behind(person))) behind", BehindMeLevel(behind: behind(person)).color)
                }
            }
            return .init(id: person.id, rect: person.rect, label: label, detail: person.match, color: color)
        }
        for (i, rect) in ignoredBoxes.enumerated() {
            boxes.append(.init(id: -1 - i, rect: rect, label: "Ignored", detail: "", color: .gray))
        }
        cameraModel.boxes = boxes
        cameraModel.stats = String(format: "%.0f fps · %.0f ms per frame · %d %@", frame.fps, frame.milliseconds,
                                   frame.people.count, frame.people.count == 1 ? "person" : "people")
    }
}

/// How close the nearest unknown person behind you is.
enum BehindMeLevel: Int, Comparable {
    case none, far, near, close

    init(behind metres: Double) {
        self = metres < 1.0 ? .close : metres < 2.5 ? .near : .far
    }

    static func < (a: BehindMeLevel, b: BehindMeLevel) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .none, .far: return Color(red: 1.0, green: 0.78, blue: 0.1)
        case .near: return Color(red: 1.0, green: 0.5, blue: 0.1)
        case .close: return Color(red: 0.95, green: 0.2, blue: 0.2)
        }
    }

    static let knownColor = Color(red: 0.2, green: 0.55, blue: 0.95)
}

/// Plays the alert sound and reads the warning out loud.
final class BehindMeAnnouncer {
    private let voice = AVSpeechSynthesizer()

    func alert(_ text: String, speak: Bool, sound: Bool, urgent: Bool) {
        if sound { NSSound(named: urgent ? "Sosumi" : "Tink")?.play() }
        if speak {
            voice.stopSpeaking(at: .immediate)
            voice.speak(AVSpeechUtterance(string: text))
        }
    }
}

/// A click-through red glow around the whole screen while someone is right behind you.
/// Floats above full-screen apps and games too.
@MainActor
final class BehindMeGlow {
    private var panel: NSPanel?
    private var shown = false

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if on {
            guard let screen = NSScreen.main else { return }
            let panel = self.panel ?? makePanel()
            self.panel = panel
            panel.setFrame(screen.frame, display: false)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        } else if let panel {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel.animator().alphaValue = 0 }) {
                Task { @MainActor in if !self.shown { panel.orderOut(nil) } }
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView:
            Rectangle()
                .strokeBorder(BehindMeLevel.close.color, lineWidth: 22)
                .blur(radius: 18)
                .ignoresSafeArea())
        return panel
    }
}

// MARK: - Settings, shown inside the island

struct BehindMeSettingsView: View {
    @ObservedObject var tool: BehindMeTool
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Circle()
                    .fill(!tool.watching ? Color.gray : tool.cameraProblem != nil ? Color.yellow
                          : tool.level == .none ? Color.green : tool.level.color)
                    .frame(width: 8, height: 8)
                Text(tool.capturing ?? tool.statusLine)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                Spacer()
                PillButton(title: tool.watching ? "Stop" : "Start watching",
                           symbol: tool.watching ? "stop.fill" : "eye.fill", prominent: !tool.watching) {
                    tool.setOn(!tool.watching)
                }
                PillButton(title: "Test alert", symbol: "bell.fill") { tool.testAlert() }
            }
            if tool.cameraProblem == "Camera access is off" {
                PillButton(title: "Open Camera privacy settings", symbol: "gearshape") { tool.openCameraSettings() }
            }
            if tool.portraitBlurOn {
                note("Portrait blur is on, which hides the room. Turn it off in Control Center → Video Effects.")
            }
            if let notice = tool.notice { note(notice) }
            if tool.testMode { note("Test mode: you count as a stranger.") }

            SettingRow(label: "Alert when a stranger is") {
                ChipPicker(options: [(0.0, "Anywhere"), (3.0, tool.useFeet ? "10 ft" : "3 m"),
                                     (2.0, tool.useFeet ? "7 ft" : "2 m"), (1.2, tool.useFeet ? "4 ft" : "1.2 m")],
                           selection: tool.alertRange) { tool.alertRange = $0 }
            }
            SettingRow(label: "Speak warnings") { toggle(tool.voiceOn) { tool.voiceOn = $0 } }
            SettingRow(label: "Play sound") { toggle(tool.soundOn) { tool.soundOn = $0 } }
            SettingRow(label: "Use feet") { toggle(tool.useFeet) { tool.useFeet = $0 } }
            SettingRow(label: "Test mode (I'm a stranger)") { toggle(tool.testMode) { tool.testMode = $0 } }

            Divider().overlay(Color.white.opacity(0.08))
            SettingRow(label: "My face") {
                PillButton(title: tool.knowsOwner ? "Add more photos of me" : "Learn my face", symbol: "face.smiling") {
                    tool.learnMyFace()
                }
            }
            SettingRow(label: "Someone you know") {
                TextField("Name", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .frame(width: 110)
                    .onSubmit(add)
                PillButton(title: "Add", symbol: "person.badge.plus", action: add)
            }
            SettingRow(label: "Known people") {
                Text(tool.people.isEmpty ? "Nobody yet"
                     : tool.people.map { "\($0.name == FaceLibrary.ownerName ? "You" : $0.name) (\($0.photos))" }
                        .joined(separator: ", "))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2)
            }
            SettingRow(label: "Show them in blue") { toggle(tool.showKnown) { tool.showKnown = $0 } }
            SettingRow(label: "Face matching") {
                ChipPicker(options: [(1.3, "Strict"), (1.6, "Normal"), (2.0, "Loose")],
                           selection: tool.tolerance) { tool.tolerance = $0 }
            }

            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 6) {
                PillButton(title: "Camera view", symbol: "video") { tool.showCameraWindow() }
                PillButton(title: "People folder", symbol: "folder") { tool.openPeopleFolder() }
                PillButton(title: "Ignore everyone in view", symbol: "eye.slash") { tool.ignoreEveryoneInView() }
                if !tool.ignoredBoxes.isEmpty {
                    PillButton(title: "Stop ignoring (\(tool.ignoredBoxes.count))") { tool.ignoredBoxes = [] }
                }
            }
        }
    }

    private func add() {
        tool.addSomeone(newName)
        newName = ""
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ value: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle("", isOn: Binding(get: { value }, set: set))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
    }
}

// MARK: - Settings Island can change by name

extension BehindMeTool {
    var aliases: [String] { ["stranger alerts", "someone behind me"] }

    var settings: [ToolSetting] {
        [
            .choice(id: "behindMe.range", path: ["Alert when a stranger is"], keywords: ["distance", "range", "how close"],
                    ordered: false,
                    options: [(0.0, "Anywhere", ["any distance", "anywhere in view"]),
                              (3.0, useFeet ? "10 ft" : "3 m", []), (2.0, useFeet ? "7 ft" : "2 m", []),
                              (1.2, useFeet ? "4 ft" : "1.2 m", [])],
                    get: { [unowned self] in alertRange }, set: { [unowned self] in alertRange = $0 }),
            ToolSetting(id: "behindMe.voice", path: ["Speak warnings"], keywords: ["voice", "spoken warnings", "talk"],
                        kind: .toggle(get: { [unowned self] in voiceOn }, set: { [unowned self] in voiceOn = $0 })),
            ToolSetting(id: "behindMe.sound", path: ["Play sound"], keywords: ["beep"],
                        kind: .toggle(get: { [unowned self] in soundOn }, set: { [unowned self] in soundOn = $0 })),
            ToolSetting(id: "behindMe.feet", path: ["Use feet"], keywords: ["imperial units"],
                        kind: .toggle(get: { [unowned self] in useFeet }, set: { [unowned self] in useFeet = $0 })),
            ToolSetting(id: "behindMe.testMode", path: ["Test mode (I'm a stranger)"], keywords: ["test mode"],
                        kind: .toggle(get: { [unowned self] in testMode }, set: { [unowned self] in testMode = $0 })),
            ToolSetting(id: "behindMe.showKnown", path: ["Show them in blue"], keywords: ["known people", "friends"],
                        kind: .toggle(get: { [unowned self] in showKnown }, set: { [unowned self] in showKnown = $0 })),
            // Strict to loose.
            .choice(id: "behindMe.tolerance", path: ["Face matching"], keywords: ["face recognition", "face match"],
                    options: [(1.3, "Strict", ["stricter"]), (1.6, "Normal", ["default"]), (2.0, "Loose", ["looser"])],
                    get: { [unowned self] in tolerance }, set: { [unowned self] in tolerance = $0 }),
        ]
    }
}
