import SwiftUI

/// "Set timer": hours, minutes and seconds on three wheels, a Study / Break switch, and Start / Reset. Any length
/// from one second to 23:59:59. Swipe up or down over a wheel (two fingers or the mouse wheel) to turn it, or click a
/// number to bring it to the middle. While a timer runs, the wheels show the time left and the bar fills.
struct TimerPickerCard: View {
    @ObservedObject var tool: TimerTool
    @AppStorage("timer.pickerMode") private var mode = Mode.study.rawValue

    enum Mode: String { case study, rest }

    private var isBreak: Bool { mode == Mode.rest.rawValue }
    /// What the wheels show while nothing runs: this mode's last length.
    private var length: TimeInterval { isBreak ? tool.breakLength : tool.lastLength }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.timer == nil ? "Set timer" : (tool.timer?.title ?? "Timer"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Text(tool.timer == nil ? "Swipe or click each number." : endsText)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 8)
                ModeSwitch(isBreak: isBreak) { mode = ($0 ? Mode.rest : Mode.study).rawValue }
                    .disabled(tool.timer != nil)
                    .opacity(tool.timer != nil ? 0.4 : 1)
            }
            TimelineView(.periodic(from: .now, by: tool.timer?.isPaused == false ? 1 : 3600)) { ctx in
                VStack(spacing: 10) {
                    wheels(at: ctx.date)
                    // How far the running timer has got.
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.08))
                            Capsule().fill(.white)
                                .frame(width: geo.size.width * (tool.timer?.progress(at: ctx.date) ?? 0))
                                .animation(.linear(duration: 1), value: tool.timer?.progress(at: ctx.date) ?? 0)
                        }
                    }
                    .frame(height: 4)
                }
            }
            buttons
        }
        .padding(14)
        .background(IslandCard().fill(Color(white: 0.07)))
    }

    private var endsText: String {
        guard let t = tool.timer else { return "" }
        if t.isPaused { return "Paused" }
        return t.endsAt.map { "Ends at " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
    }

    @ViewBuilder private func wheels(at date: Date) -> some View {
        let running = tool.timer
        let shown = Int((running?.left(at: date) ?? length).rounded(.up))
        let h = shown / 3600, m = shown / 60 % 60, s = shown % 60
        VStack(spacing: 4) {
            ZStack {
                // The band the chosen numbers sit in.
                IslandCard(radius: 10).fill(.white.opacity(0.08))
                    .frame(height: NumberWheel.row + 10)
                HStack(spacing: 0) {
                    NumberWheel(range: 0...23, value: h, frozen: running != nil) { set(h: $0, m: m, s: s) }
                    colon
                    NumberWheel(range: 0...59, value: m, frozen: running != nil) { set(h: h, m: $0, s: s) }
                    colon
                    NumberWheel(range: 0...59, value: s, frozen: running != nil) { set(h: h, m: m, s: $0) }
                }
            }
            HStack(spacing: 0) {
                label("HOURS"); Color.clear.frame(width: 18); label("MIN"); Color.clear.frame(width: 18); label("SEC")
            }
        }
    }

    private var colon: some View {
        Text(":").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.8))
            .frame(width: 18).offset(y: -2)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 9, weight: .bold)).tracking(0.6).foregroundStyle(.white.opacity(0.4))
            .frame(maxWidth: .infinity)
    }

    private func set(h: Int, m: Int, s: Int) {
        let seconds = TimeInterval(h * 3600 + m * 60 + s)
        if isBreak { tool.setBreakLength(seconds) } else { tool.setLastLength(seconds) }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if let t = tool.timer {
                CardButton(title: t.isPaused ? "Resume" : "Pause", prominent: true) { tool.togglePause() }
                CardButton(title: "+1 min") { tool.addMinute() }
                if t.phase != .plain { CardButton(title: "Skip") { tool.skip() } }
                CardButton(title: "Stop") { tool.cancel() }
            } else {
                CardButton(title: "Start", prominent: true) { tool.startPicked(seconds: length, isBreak: isBreak) }
                    .disabled(length < 1)
                CardButton(title: "Reset") { set(h: 0, m: isBreak ? 5 : 25, s: 0) }
            }
        }
    }
}

/// Study | Break, as two capsules in a track; the chosen one is white.
private struct ModeSwitch: View {
    let isBreak: Bool
    let onPick: (Bool) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            option("Study", on: !isBreak) { onPick(false) }
            option("Break", on: isBreak) { onPick(true) }
        }
        .padding(3)
        .background(Capsule().fill(.white.opacity(0.08)))
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isBreak)
    }

    private func option(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? .black : .white.opacity(0.75))
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background {
                    if on { Capsule().fill(.white).matchedGeometryEffect(id: "mode", in: ns) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct CardButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(prominent ? .black : .white)
                .frame(maxWidth: prominent ? 140 : 100)
                .frame(height: 32)
                .background {
                    if prominent { Capsule().fill(.white) }
                    else { Capsule().fill(.white.opacity(0.06)).overlay(Capsule().strokeBorder(.white.opacity(0.14))) }
                }
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}

/// One wheel of numbers: the chosen one in the middle, two either side tilting away and fading, like a drum. It
/// wraps around (59 → 00). Swipe over it to turn it; click a number to bring it to the middle.
struct NumberWheel: View {
    let range: ClosedRange<Int>
    let value: Int
    /// Shows the value without letting it be changed (while a timer runs).
    var frozen = false
    let onChange: (Int) -> Void

    static let row: CGFloat = 26
    /// Where the drum is, in rows. Unbounded, so turning past 59 keeps going the same way (and animates that way).
    @State private var position = 0
    @State private var synced = false
    /// Unfinished trackpad travel, in points.
    @State private var travel: CGFloat = 0
    @State private var settle: DispatchWorkItem?

    private var count: Int { range.count }
    private func wrap(_ n: Int) -> Int { range.lowerBound + ((n - range.lowerBound) % count + count) % count }

    var body: some View {
        ZStack {
            ForEach(position - 3...position + 3, id: \.self) { n in
                let o = Double(n - position) - Double(travel / Self.row)
                Text(String(format: "%02d", wrap(n)))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .modifier(WheelTurn(offset: o))
                    .onTapGesture { if !frozen, n != position { turn(by: n - position) } }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.row * 4.6)
        .clipped()
        .contentShape(Rectangle())
        .overlay { if !frozen { ScrollCatcher { up, precise in swiped(up, precise: precise) } } }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: position)
        .onAppear { if !synced { position = value; synced = true } }
        .onChange(of: value) { _, v in
            // Set from outside (Reset, a running timer): turn the short way round to it.
            guard wrap(position) != v else { return }
            var d = v - wrap(position)
            if d > count / 2 { d -= count } else if d < -count / 2 { d += count }
            position += d
        }
    }

    private func turn(by steps: Int) {
        position += steps
        onChange(wrap(position))
    }

    /// Fingers up turn the drum up (to bigger numbers). Trackpad: one number per row of travel; wheel: one per notch.
    private func swiped(_ up: CGFloat, precise: Bool) {
        guard precise else { turn(by: up > 0 ? 1 : -1); return }
        travel += up
        let steps = Int(travel / Self.row)
        if steps != 0 {
            travel -= CGFloat(steps) * Self.row
            turn(by: steps)
        }
        // When the fingers stop, the drum settles on the number in the middle.
        settle?.cancel()
        let work = DispatchWorkItem { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { travel = 0 } }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}

/// A number `offset` rows from the middle of its wheel: up or down the curve, tilted, smaller and fainter.
private struct WheelTurn: ViewModifier, Animatable {
    var offset: Double
    var animatableData: Double {
        get { offset }
        set { offset = newValue }
    }

    func body(content: Content) -> some View {
        let a = max(-80, min(80, offset * 26))
        let r = a * .pi / 180
        let d = abs(offset)
        content
            .scaleEffect(1 - 0.22 * min(1, d) - 0.06 * max(0, d - 1))
            .rotation3DEffect(.degrees(-a), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .offset(y: CGFloat(sin(r)) * NumberWheel.row * 2.3)
            .opacity(d > 2.6 ? 0 : (d < 1 ? 1 - 0.38 * d : max(0, 0.62 - 0.22 * (d - 1))))
    }
}
