import Foundation

/// The timer's rules, with no UI: plain timers, Pomodoro rounds (focus, short break, a long break every few
/// rounds) and when each stretch ends. Saved as JSON so a running timer survives Island restarting.
struct FocusTimer: Codable, Equatable {
    enum Phase: String, Codable { case focus, shortBreak, longBreak, plain }

    struct Plan: Codable, Equatable {
        var focus: TimeInterval = 25 * 60
        var shortBreak: TimeInterval = 5 * 60
        var longBreak: TimeInterval = 15 * 60
        /// Focus rounds before a long break.
        var rounds = 4
        /// Starts the next stretch by itself when one ends.
        var autoContinue = true
    }

    var phase: Phase
    /// Which focus round this is, counting from 1 (Pomodoro only).
    var round: Int
    var length: TimeInterval
    /// When it ends, while running.
    var endsAt: Date?
    /// Time left, while paused.
    var pausedLeft: TimeInterval?
    var plan: Plan
    /// A plain timer's name ("Study", "Break") from the timer picker. Nil: "Timer".
    var label: String? = nil

    /// A plain timer that's a break (picked as "Break" in the timer picker).
    var isBreakLabel: Bool { phase == .plain && label == "Break" }

    static func plain(minutes: Double, now: Date = Date()) -> FocusTimer {
        let length = minutes * 60
        return FocusTimer(phase: .plain, round: 0, length: length, endsAt: now + length, pausedLeft: nil, plan: Plan())
    }

    static func pomodoro(_ plan: Plan, now: Date = Date()) -> FocusTimer {
        FocusTimer(phase: .focus, round: 1, length: plan.focus, endsAt: now + plan.focus, pausedLeft: nil, plan: plan)
    }

    var isPaused: Bool { pausedLeft != nil }

    func left(at now: Date = Date()) -> TimeInterval {
        if let pausedLeft { return pausedLeft }
        return max(0, (endsAt ?? now).timeIntervalSince(now))
    }

    /// 0 at the start, 1 when it ends.
    func progress(at now: Date = Date()) -> Double {
        length > 0 ? min(1, max(0, 1 - left(at: now) / length)) : 1
    }

    func isDone(at now: Date = Date()) -> Bool { !isPaused && left(at: now) <= 0 }

    mutating func pause(at now: Date = Date()) {
        guard !isPaused else { return }
        pausedLeft = left(at: now)
        endsAt = nil
    }

    mutating func resume(at now: Date = Date()) {
        guard let pausedLeft else { return }
        endsAt = now + pausedLeft
        self.pausedLeft = nil
    }

    /// Adds time (a minute, say) to what's left.
    mutating func add(_ seconds: TimeInterval, at now: Date = Date()) {
        length += seconds
        if let p = pausedLeft { pausedLeft = p + seconds } else { endsAt = max(endsAt ?? now, now) + seconds }
    }

    /// The stretch after this one, or nil when a plain timer ends. Paused at its start unless the plan
    /// says to carry on.
    func next(at now: Date = Date()) -> FocusTimer? {
        var t = self
        switch phase {
        case .plain:
            return nil
        case .focus:
            t.phase = round >= plan.rounds ? .longBreak : .shortBreak
            t.length = t.phase == .longBreak ? plan.longBreak : plan.shortBreak
        case .shortBreak, .longBreak:
            t.round = phase == .longBreak ? 1 : round + 1
            t.phase = .focus
            t.length = plan.focus
        }
        if plan.autoContinue {
            t.endsAt = now + t.length
            t.pausedLeft = nil
        } else {
            t.endsAt = nil
            t.pausedLeft = t.length
        }
        return t
    }

    var title: String {
        switch phase {
        case .plain: return label ?? "Timer"
        case .focus: return "Focus \(round) of \(plan.rounds)"
        case .shortBreak: return "Short break"
        case .longBreak: return "Long break"
        }
    }

    /// "4:59", or "1:04:59" past an hour.
    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}
