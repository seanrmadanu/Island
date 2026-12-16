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
    private static let lastKey = "timer.lastLength"
    private static let breakLengthKey = "timer.breakLength"

    fileprivate weak var hub: IslandHub?
    private(set) var isOn: Bool
    @Published private(set) var timer: FocusTimer?
    @Published private(set) var plan: FocusTimer.Plan
    /// Minutes of use between break reminders; 0 is off.
    @Published private(set) var breakEvery: Double
    @Published private(set) var sound: String
    /// The length in the Timer box: the last one used, in seconds.
    @Published private(set) var lastLength: TimeInterval
    /// The Break length in the timer picker, in seconds.
    @Published private(set) var breakLength: TimeInterval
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
        lastLength = d.object(forKey: Self.lastKey) as? Double ?? 25 * 60
        breakLength = d.object(forKey: Self.breakLengthKey) as? Double ?? 5 * 60
    }

    var statusLine: String {
        guard isOn else { return "Off" }
        if let timer { return timer.isPaused ? "\(timer.title), paused" : "\(timer.title), \(FocusTimer.clock(timer.left())) left" }
        return breakEvery > 0 ? "Break every \(SpokenTime.label(breakEvery * 60))" : "Ready"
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
    func startPlain(seconds: TimeInterval) {
        setLastLength(seconds)
        startPlain(minutes: seconds / 60)
    }
    func setLastLength(_ seconds: TimeInterval) {
        lastLength = seconds
        UserDefaults.standard.set(seconds, forKey: Self.lastKey)
    }
    func setBreakLength(_ seconds: TimeInterval) {
        breakLength = seconds
        UserDefaults.standard.set(seconds, forKey: Self.breakLengthKey)
    }

    /// From the timer picker: a Study or Break timer of exactly this length.
    func startPicked(seconds: TimeInterval, isBreak: Bool) {
        guard seconds >= 1 else { return }
        if isBreak { setBreakLength(seconds) } else { setLastLength(seconds) }
        var t = FocusTimer.plain(minutes: seconds / 60)
        t.label = isBreak ? "Break" : "Study"
        run(t)
    }

    /// Starts a timer for a length as typed ("23", "1h 15m"). False when it isn't one.
    func startTyped(_ text: String) -> Bool {
        guard let seconds = LengthField.read(text, minutes: Self.timerRange) else { return false }
        startPlain(seconds: seconds)
        return true
    }
    func startPomodoro() { run(.pomodoro(plan)) }

    func togglePause() {
        guard var t = timer else { return }
        if t.isPaused { t.resume() } else { t.pause() }
        run(t)
    }

    func addMinute() { _ = add(60) }

    /// Adds time to the running timer. False when there isn't one.
    func add(_ seconds: TimeInterval) -> Bool {
        guard var t = timer else { return false }
        t.add(seconds)
        run(t)
        return true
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
        let isBreak = timer.phase == .shortBreak || timer.phase == .longBreak || timer.isBreakLabel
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
        case .plain where t.isBreakLabel: ("Break\u{2019}s over", "Back to it")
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
            TimerPickerCard(tool: tool)
                .padding(.bottom, 4)
            SettingRow(label: "Pomodoro") {
                PillButton(title: tool.timer?.phase == .plain || tool.timer == nil ? "Start" : "Restart", symbol: "play.fill") {
                    tool.startPomodoro()
                }
            }
            SettingRow(label: "Focus for") {
                LengthField(seconds: tool.plan.focus, minutes: TimerTool.focusRange, onChange: { s in tool.setPlan { $0.focus = s } })
            }
            SettingRow(label: "Short break") {
                LengthField(seconds: tool.plan.shortBreak, minutes: TimerTool.breakRange, onChange: { s in tool.setPlan { $0.shortBreak = s } })
            }
            SettingRow(label: "Long break") {
                LengthField(seconds: tool.plan.longBreak, minutes: TimerTool.breakRange, onChange: { s in tool.setPlan { $0.longBreak = s } })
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
                Toggle("", isOn: Binding(get: { tool.breakEvery > 0 }, set: { tool.setBreakEvery($0 ? 45 : 0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                if tool.breakEvery > 0 {
                    Text("every").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    LengthField(seconds: tool.breakEvery * 60, minutes: TimerTool.reminderRange, onChange: { tool.setBreakEvery($0 / 60) })
                }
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
    /// Lengths it takes, in minutes.
    static let timerRange = 1.0 / 60...24 * 60.0
    static let focusRange = 1.0...600.0
    static let breakRange = 1.0...180.0
    static let reminderRange = 1.0...480.0

    var actions: [ToolAction] {
        func withTimer(_ id: String, _ title: String, _ phrases: [String], _ run: @escaping (FocusTimer) -> String) -> ToolAction {
            ToolAction(id: "timer.\(id)", title: title, phrases: phrases) { [unowned self] in
                timer.map(run) ?? "No timer is running"
            }
        }
        return [
            withTimer("pause", "Pause the timer", ["pause timer", "pause pomodoro", "hold timer", "freeze timer"]) { [unowned self] t in
                guard !t.isPaused else { return "The timer is already paused" }
                togglePause()
                return "Timer paused"
            },
            withTimer("resume", "Resume the timer", ["resume timer", "continue timer", "unpause timer", "resume pomodoro", "continue pomodoro"]) { [unowned self] t in
                guard t.isPaused else { return "The timer is already running" }
                togglePause()
                return "Timer resumed"
            },
            withTimer("stop", "Stop the timer", ["stop timer", "cancel timer", "end timer", "clear timer", "delete timer", "kill timer",
                                                  "stop pomodoro", "cancel pomodoro", "end pomodoro"]) { [unowned self] _ in
                cancel()
                return "Timer stopped"
            },
            withTimer("skip", "Skip to the next stretch", ["skip break", "skip focus", "skip pomodoro", "skip timer"]) { [unowned self] _ in
                skip()
                return timer.map { "\($0.title) started" } ?? "Timer stopped"
            },
            ToolAction(id: "timer.pomodoro", title: "Start a Pomodoro", phrases: ["start pomodoro", "begin pomodoro", "new pomodoro", "start focus", "start focusing"]) { [unowned self] in
                setOn(true)
                startPomodoro()
                return "Focus for \(SpokenTime.label(plan.focus))"
            },
            ToolAction(id: "timer.new", title: "New timer", phrases: ["start timer", "new timer", "set timer", "create timer"]) { [unowned self] in
                hub?.openTool(fromBrowse: id)
                return nil
            },
        ]
    }

    var aliases: [String] { ["pomodoro", "timers"] }

    var settings: [ToolSetting] {
        func minutes(_ id: String, _ label: String, _ keywords: [String], _ choices: [Double],
                     _ range: ClosedRange<Double>, _ key: WritableKeyPath<FocusTimer.Plan, TimeInterval>) -> ToolSetting {
            .choice(id: id, path: [label], keywords: keywords, options: choices.map { ($0, "\(Int($0)) min") },
                    get: { [unowned self] in plan[keyPath: key] / 60 },
                    set: { [unowned self] m in setPlan { $0[keyPath: key] = m * 60 } })
            .anyNumber(range, .minutes, get: { [unowned self] in plan[keyPath: key] / 60 },
                       set: { [unowned self] m in setPlan { $0[keyPath: key] = m * 60 } })
        }
        return [
            minutes("timer.focus", "Focus for", ["focus length", "focus time"], [15, 25, 30, 45, 50, 60], Self.focusRange, \.focus),
            minutes("timer.shortBreak", "Short break", [], [3, 5, 10, 15], Self.breakRange, \.shortBreak),
            minutes("timer.longBreak", "Long break", [], [10, 15, 20, 30], Self.breakRange, \.longBreak),
            .choice(id: "timer.rounds", path: ["Long break after"], keywords: ["rounds"],
                    options: [2, 3, 4, 5, 6].map { ($0, "\($0) rounds") },
                    get: { [unowned self] in plan.rounds }, set: { [unowned self] n in setPlan { $0.rounds = n } })
                .anyNumber(1...12, .rounds, step: 1, get: { [unowned self] in Double(plan.rounds) },
                           set: { [unowned self] n in setPlan { $0.rounds = Int(n) } }),
            ToolSetting(id: "timer.autoContinue", path: ["Start next by itself"], keywords: ["auto continue", "autostart"],
                        kind: .toggle(get: { [unowned self] in plan.autoContinue },
                                      set: { [unowned self] v in setPlan { $0.autoContinue = v } })),
            .choice(id: "timer.breakReminders", path: ["Break reminders"], keywords: ["remind me to take breaks"],
                    options: [0.0, 20, 30, 45, 60, 90].map { ($0, $0 == 0 ? "Off" : "\(Int($0)) min") },
                    get: { [unowned self] in breakEvery }, set: { [unowned self] in setBreakEvery($0) })
                .anyNumber(Self.reminderRange, .minutes, get: { [unowned self] in breakEvery }, set: { [unowned self] in setBreakEvery($0) }),
            .choice(id: "timer.sound", path: ["Sound"], keywords: ["timer sound", "chime"], ordered: false,
                    options: [("", "None", ["silent", "no sound"])] + TimerTool.sounds.map { ($0, $0, []) },
                    get: { [unowned self] in sound }, set: { [unowned self] in setSound($0) }),
        ]
    }
}
