import SwiftUI

/// A box for any length of time: type "23", "1h 15m" or "90s", or use − and +. It says what it understood as you type,
/// and only saves lengths in its range.
struct LengthField: View {
    let seconds: TimeInterval
    /// Shortest and longest it takes, in minutes.
    let minutes: ClosedRange<Double>
    /// Told when a new length is typed (Return, or clicking away) or stepped to.
    let onChange: (TimeInterval) -> Void
    /// Return pressed in the box. Nil: Return only saves.
    var onSubmit: ((TimeInterval) -> Void)?

    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 6) {
            stepButton("minus", by: -5)
            TextField(SpokenTime.label(seconds), text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 12).monospacedDigit())
                .padding(.horizontal, 8)
                .frame(width: 96, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.yellow.opacity(editing && typed == nil ? 0.7 : 0)))
                .focused($editing)
                .onSubmit { save(submit: true) }
                .accessibilityLabel("Length")
            stepButton("plus", by: 5)
            if editing {
                Text(typed.map(SpokenTime.label) ?? "Try 23, 1h 15m or 90s")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .onAppear { text = SpokenTime.label(seconds) }
        .onChange(of: seconds) { _, new in if !editing { text = SpokenTime.label(new) } }
        .onChange(of: editing) { _, now in if !now { save(submit: false) } }
    }

    private var typed: TimeInterval? { Self.read(text, minutes: minutes) }

    private func save(submit: Bool) {
        guard let typed else {
            if !submit { text = SpokenTime.label(seconds) }   // left with nonsense in it: back to what it was
            return
        }
        if typed != seconds { onChange(typed) }
        text = SpokenTime.label(typed)
        if submit {
            editing = false
            onSubmit?(typed)
        }
    }

    private func stepButton(_ symbol: String, by step: Double) -> some View {
        Button {
            let new = Self.step(typed ?? seconds, by: step, minutes: minutes)
            text = SpokenTime.label(new)
            if new != seconds { onChange(new) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.white.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(step < 0 ? "Less" : "More")
    }

    /// The typed length in seconds, or nil if it isn't one or is out of range. A number alone is minutes.
    nonisolated static func read(_ text: String, minutes: ClosedRange<Double>) -> TimeInterval? {
        guard let seconds = SpokenTime.parse(text, bareNumbersAreMinutes: true), minutes.contains(seconds / 60) else { return nil }
        return seconds
    }

    /// To the next multiple of `step` minutes, up or down, within the range.
    nonisolated static func step(_ seconds: TimeInterval, by step: Double, minutes: ClosedRange<Double>) -> TimeInterval {
        let now = seconds / 60, size = abs(step)
        let next = step > 0 ? (now / size).rounded(.down) * size + size : (now / size).rounded(.up) * size - size
        return min(max(next, minutes.lowerBound), minutes.upperBound) * 60
    }
}
