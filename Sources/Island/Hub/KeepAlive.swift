import Foundation

/// Keeps something that delivers a steady stream (a microphone, the camera) going for as long as a tool is on.
///
/// Devices come and go: a USB adapter is unplugged, the Mac sleeps, another app takes the camera, or macOS opens
/// the device and then sends nothing. Tools used to try a few times and give up, or never notice, and then stay
/// dead until they were switched off and on. This opens the device, watches that it really delivers, and opens it
/// again whenever it doesn't: quickly at first, then every 30 s, and it never gives up.
@MainActor
final class KeepAlive {
    enum State: Equatable {
        case stopped
        /// Opening it, or opening it again after a hiccup too short to mention.
        case starting
        case working
        /// Still trying, but it's been long enough to tell the owner why.
        case failing(String)
    }

    /// Told when the state changes.
    var onState: ((State) -> Void)?
    private(set) var state = State.stopped

    /// How often to look for signs of life, how old the last one may be, and how long opening may take.
    private static let checkEvery: TimeInterval = 3
    private static let staleAfter: TimeInterval = 5
    private static let openTimeout: TimeInterval = 15
    /// Waits between tries; the last one repeats for good.
    private static let waits: [TimeInterval] = [0, 1, 2, 4, 8, 15, 30]
    /// Tries without a sign of life before saying so.
    private static let quietTries = 3

    private let silentMessage: String
    private let now: () -> Date
    private let after: (TimeInterval, @escaping () -> Void) -> Void
    private let open: (@escaping (Error?) -> Void) -> Void
    private let lastSign: () -> Date?

    /// Goes up with every try, so a late answer or check from an earlier one is ignored.
    private var attempt = 0
    private var failures = 0

    /// `open` opens the device (closing any earlier one) and calls back on the main thread when done, or with what
    /// went wrong. `lastSign` is when the device last delivered something since it was opened, if it has.
    init(silentMessage: String, now: @escaping () -> Date = Date.init,
         after: @escaping (TimeInterval, @escaping () -> Void) -> Void = { s, run in
             DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: run)
         },
         open: @escaping (@escaping (Error?) -> Void) -> Void, lastSign: @escaping () -> Date?) {
        self.silentMessage = silentMessage
        self.now = now
        self.after = after
        self.open = open
        self.lastSign = lastSign
    }

    func start() {
        failures = 0
        set(.starting)
        tryOpening()
    }

    func stop() {
        attempt += 1
        failures = 0
        set(.stopped)
    }

    /// The Mac woke up or the devices changed: try now instead of at the end of the wait.
    func retryNow() {
        guard state != .stopped else { return }
        failures = 0
        tryOpening()
    }

    private func tryOpening() {
        attempt += 1
        let mine = attempt
        var answered = false
        open { [weak self] error in
            guard let self, self.attempt == mine, !answered else { return }
            answered = true
            if let error {
                self.failed(error.localizedDescription, quiet: false)
            } else {
                self.check(mine)
            }
        }
        after(Self.openTimeout) { [weak self] in
            guard let self, self.attempt == mine, !answered else { return }
            answered = true
            self.failed(self.silentMessage, quiet: true)
        }
    }

    private func check(_ mine: Int) {
        after(Self.checkEvery) { [weak self] in
            guard let self, self.attempt == mine else { return }
            if let last = self.lastSign(), self.now().timeIntervalSince(last) < Self.staleAfter {
                self.failures = 0
                self.set(.working)
                self.check(mine)
            } else {
                self.failed(self.silentMessage, quiet: true)
            }
        }
    }

    /// `quiet`: a hiccup that often clears by itself, so the first few aren't worth telling the owner about.
    private func failed(_ why: String, quiet: Bool) {
        failures += 1
        set(quiet && failures < Self.quietTries ? .starting : .failing(why))
        attempt += 1
        let mine = attempt
        after(Self.waits[min(failures, Self.waits.count) - 1]) { [weak self] in
            guard let self, self.attempt == mine else { return }
            self.tryOpening()
        }
    }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        onState?(new)
    }
}
