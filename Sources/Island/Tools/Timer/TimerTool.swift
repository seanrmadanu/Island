import AppKit
import SwiftUI

/// Timers, Pomodoro and break reminders. A running timer shows beside the notch (a ring on the left, time left
/// on the right) and says so when it ends.
@MainActor
final class TimerTool: ObservableObject, IslandTool {
    let id = "timer"
    let name = "Timer"
    let symbol = "timer"
    let tint = Color.orange

    private static let onKey = "timer.on"
    private static let stateKey = "timer.state"
    private static let planKey = "timer.plan"
    private static let breaksKey = "timer.breakEvery"
    private static let soundKey = "timer.sound"

    private weak var hub: IslandHub?
    private(set) var isOn: Bool
    @Published private(set) var timer: FocusTimer?
    @Published private(set) var plan: FocusTimer.Plan
    /// Minutes of use between break reminders; 0 is off.
    @Published private(set) var breakEvery: Double
    @Published private(set) var sound: String
    private var ticker: Timer?
    private var breakTicker: Timer?
    private var usedSince = Date()

    static let sounds = ["Glass", "Hero", "Ping", "Purr", "Submarine"]

    init() {
        let d = UserDefaults.standard
        isOn = d.object(forKey: Self.onKey) as? Bool ?? true
        plan = d.data(forKey: Self.planKey).flatMap { try? JSONDecoder().decode(FocusTimer.Plan.self, from: $0) } ?? .init()
        timer = d.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(FocusTimer.self, from: $0) }
        breakEvery = d.object(forKey: Self.breaksKey) as? Double ?? 0
        sound = d.string(forKey: Self.soundKey) ?? "Glass"
    }

    var statusLine: String {
        guard isOn else { return "Off" }
        if let timer { return timer.isPaused ? "\(timer.title), paused" : "\(timer.title), \(FocusTimer.clock(timer.left())) left" }
        return breakEvery > 0 ? "Break every \(Int(breakEvery)) min" : "Ready"
    }

    func start(hub: IslandHub) {
        self.hub = hub
        guard isOn else { return }
        // A timer that ran out while Island was closed ends now (and doesn't start the next stretch late).
        if let t = timer, t.isDone() { timer = nil; save() }
        publish()
        scheduleBreaks()
    }

    func stop() {
        ticker?.invalidate(); ticker = nil
        breakTicker?.invalidate(); breakTicker = nil
        hub?.setCountdown(nil)
        hub?.setActivity(nil, for: id)
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.onKey)
        if on, let hub { start(hub: hub) } else { stop() }
        hub?.objectWillChange.send()
    }

    // MARK: Actions

    func startPlain(minutes: Double) { run(.plain(minutes: minutes)) }
    func startPomodoro() { run(.pomodoro(plan)) }

    func togglePause() {
        guard var t = timer else { return }
        if t.isPaused { t.resume() } else { t.pause() }
        run(t)
    }

    func addMinute() {
        guard var t = timer else { return }
        t.add(60)
        run(t)
    }

    func skip() {
        guard let t = timer else { return }
        run(t.next())
    }

    func cancel() { run(nil) }

    func setPlan(_ change: (inout FocusTimer.Plan) -> Void) {
        change(&plan)
        UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: Self.planKey)
        if var t = timer, t.phase != .plain { t.plan = plan; timer = t; save() }
    }

    func setBreakEvery(_ minutes: Double) {
        breakEvery = minutes
        UserDefaults.standard.set(minutes, forKey: Self.breaksKey)
        usedSince = Date()
        scheduleBreaks()
        hub?.objectWillChange.send()
    }

    func setSound(_ name: String) {
        sound = name
        UserDefaults.standard.set(name, forKey: Self.soundKey)
        if !name.isEmpty { NSSound(named: NSSound.Name(name))?.play() }
    }

    // MARK: Running

    private func run(_ t: FocusTimer?) {
        timer = t
        save()
        publish()
    }

    private func save() {
        UserDefaults.standard.set(timer.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.stateKey)
    }

    /// Shows the timer beside the notch and in Active, and checks once a second (only while one runs)
    /// whether it has ended.
    private func publish() {
        guard isOn, let timer else {
            ticker?.invalidate(); ticker = nil
            hub?.setCountdown(nil)
            hub?.setActivity(nil, for: id)
            hub?.objectWillChange.send()
            return
        }
        let isBreak = timer.phase == .shortBreak || timer.phase == .longBreak
        hub?.setCountdown(IslandCountdown(symbol: isBreak ? "cup.and.saucer.fill" : "timer",
                                          tint: isBreak ? .green : .orange,
                                          length: timer.length, endsAt: timer.endsAt, pausedLeft: timer.pausedLeft))
        let detail = timer.isPaused ? "Paused, \(FocusTimer.clock(timer.left())) left"
            : "Ends at " + timer.endsAt!.formatted(date: .omitted, time: .shortened)
        hub?.setActivity(IslandActivity(id: id, symbol: isBreak ? "cup.and.saucer.fill" : symbol,
                                        tint: isBreak ? .green : tint, title: timer.title, detail: detail,
                                        isLive: !timer.isPaused), for: id)
        hub?.objectWillChange.send()
        if ticker == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            t.tolerance = 0.2
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
    }

    private func check() {
        guard let t = timer, t.isDone() else { return }
        let next = t.next()
        let (title, subtitle): (String, String) = switch t.phase {
        case .plain: ("Time\u{2019}s up", Int(t.length) % 60 == 0 ? "Your \(Int(t.length) / 60)-minute timer ended"
                                                                 : "Your \(FocusTimer.clock(t.length)) timer ended")
        case .focus: (next?.phase == .longBreak ? "Long break" : "Break time",
                      "Focus \(t.round) done. \(FocusTimer.clock(next?.length ?? 0)) to rest" + (t.plan.autoContinue ? "" : ", press start"))
        case .shortBreak, .longBreak: ("Back to focus", "Round \(next?.round ?? 1) of \(t.plan.rounds)" + (t.plan.autoContinue ? "" : ", press start"))
        }
        hub?.showAlert(IslandAlert(symbol: next?.phase == .focus || t.phase == .plain ? "timer" : "cup.and.saucer.fill",
                                   tint: next?.phase == .focus || t.phase == .plain ? .orange : .green,
                                   title: title, subtitle: subtitle, seconds: 8),
                       historyText: "\(title) · \(subtitle)")
        if !sound.isEmpty { NSSound(named: NSSound.Name(sound))?.play() }
        run(next)
    }

    // MARK: Break reminders

    /// Every `breakEvery` minutes of using the Mac, a reminder to look away and stretch. Five minutes away from
    /// the keyboard and mouse counts as a break and starts the count again. Off during a Pomodoro, which has its own.
    private func scheduleBreaks() {
        breakTicker?.invalidate(); breakTicker = nil
        guard isOn, breakEvery > 0 else { return }
        usedSince = Date()
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBreak() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        breakTicker = t
    }

    private func checkBreak() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let now = Date()
        if idle >= 300 { usedSince = now; return }
        guard timer?.phase != .focus, timer?.phase != .shortBreak, timer?.phase != .longBreak else { usedSince = now; return }
        if now.timeIntervalSince(usedSince) >= breakEvery * 60 {
            usedSince = now
            hub?.showAlert(IslandAlert(symbol: "figure.walk", tint: .green, title: "Time for a break",
                                       subtitle: "Look away from the screen and stretch for a minute", seconds: 8),
                           historyText: "Break reminder")
            if !sound.isEmpty { NSSound(named: NSSound.Name(sound))?.play() }
        }
    }

    func makeSettingsView() -> AnyView { AnyView(TimerSettings(tool: self)) }
}

private struct TimerSettings: View {
    @ObservedObject var tool: TimerTool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = tool.timer {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                            Text(FocusTimer.clock(t.left(at: ctx.date)))
                                .font(.system(size: 26, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        Spacer(minLength: 0)
                        PillButton(title: t.isPaused ? "Resume" : "Pause", symbol: t.isPaused ? "play.fill" : "pause.fill",
                                   prominent: true) { tool.togglePause() }
                        PillButton(title: "+1 min") { tool.addMinute() }
                        if t.phase != .plain { PillButton(title: "Skip", symbol: "forward.end.fill") { tool.skip() } }
                        PillButton(title: "Stop", symbol: "xmark") { tool.cancel() }
                    }
                }
            }
            SettingRow(label: "Timer") {
                ChipPicker(options: [1.0, 5, 10, 15, 25, 30, 45, 60].map { ($0, "\(Int($0)) min") },
                           selection: tool.timer?.phase == .plain ? tool.timer!.length / 60 : -1) { tool.startPlain(minutes: $0) }
            }
            SettingRow(label: "Pomodoro") {
                PillButton(title: tool.timer?.phase == .plain || tool.timer == nil ? "Start" : "Restart", symbol: "play.fill") {
                    tool.startPomodoro()
                }
            }
            SettingRow(label: "Focus for") {
                ChipPicker(options: [15.0, 25, 30, 45, 50, 60].map { ($0, "\(Int($0)) min") },
                           selection: tool.plan.focus / 60) { m in tool.setPlan { $0.focus = m * 60 } }
            }
            SettingRow(label: "Short break") {
                ChipPicker(options: [3.0, 5, 10, 15].map { ($0, "\(Int($0)) min") },
                           selection: tool.plan.shortBreak / 60) { m in tool.setPlan { $0.shortBreak = m * 60 } }
            }
            SettingRow(label: "Long break") {
                ChipPicker(options: [10.0, 15, 20, 30].map { ($0, "\(Int($0)) min") },
                           selection: tool.plan.longBreak / 60) { m in tool.setPlan { $0.longBreak = m * 60 } }
            }
            SettingRow(label: "Long break after") {
                ChipPicker(options: [2, 3, 4, 5, 6].map { ($0, "\($0) rounds") },
                           selection: tool.plan.rounds) { n in tool.setPlan { $0.rounds = n } }
            }
            SettingRow(label: "Start next by itself") {
                Toggle("", isOn: Binding(get: { tool.plan.autoContinue }, set: { v in tool.setPlan { $0.autoContinue = v } }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            SettingRow(label: "Break reminders") {
                ChipPicker(options: [0.0, 20, 30, 45, 60, 90].map { ($0, $0 == 0 ? "Off" : "\(Int($0)) min") },
                           selection: tool.breakEvery) { tool.setBreakEvery($0) }
            }
            SettingRow(label: "Sound") {
                ChipPicker(options: [("", "None")] + TimerTool.sounds.map { ($0, $0) }, selection: tool.sound) { tool.setSound($0) }
            }
            Text("A running timer shows beside the notch. Break reminders count time you\u{2019}re using the Mac; five minutes away counts as a break.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

// MARK: - Settings Island can change by name

extension TimerTool {
    var aliases: [String] { ["pomodoro", "timers"] }

    var settings: [ToolSetting] {
        func minutes(_ id: String, _ label: String, _ keywords: [String], _ choices: [Double],
                     _ key: WritableKeyPath<FocusTimer.Plan, TimeInterval>) -> ToolSetting {
            .choice(id: id, path: [label], keywords: keywords, options: choices.map { ($0, "\(Int($0)) min") },
                    get: { [unowned self] in plan[keyPath: key] / 60 },
                    set: { [unowned self] m in setPlan { $0[keyPath: key] = m * 60 } })
        }
        return [
            minutes("timer.focus", "Focus for", ["focus length", "focus time"], [15, 25, 30, 45, 50, 60], \.focus),
            minutes("timer.shortBreak", "Short break", [], [3, 5, 10, 15], \.shortBreak),
            minutes("timer.longBreak", "Long break", [], [10, 15, 20, 30], \.longBreak),
            .choice(id: "timer.rounds", path: ["Long break after"], keywords: ["rounds"],
                    options: [2, 3, 4, 5, 6].map { ($0, "\($0) rounds") },
                    get: { [unowned self] in plan.rounds }, set: { [unowned self] n in setPlan { $0.rounds = n } }),
            ToolSetting(id: "timer.autoContinue", path: ["Start next by itself"], keywords: ["auto continue", "autostart"],
                        kind: .toggle(get: { [unowned self] in plan.autoContinue },
                                      set: { [unowned self] v in setPlan { $0.autoContinue = v } })),
            .choice(id: "timer.breakReminders", path: ["Break reminders"], keywords: ["remind me to take breaks"],
                    options: [0.0, 20, 30, 45, 60, 90].map { ($0, $0 == 0 ? "Off" : "\(Int($0)) min") },
                    get: { [unowned self] in breakEvery }, set: { [unowned self] in setBreakEvery($0) }),
            .choice(id: "timer.sound", path: ["Sound"], keywords: ["timer sound", "chime"], ordered: false,
                    options: [("", "None", ["silent", "no sound"])] + TimerTool.sounds.map { ($0, $0, []) },
                    get: { [unowned self] in sound }, set: { [unowned self] in setSound($0) }),
        ]
    }
}
