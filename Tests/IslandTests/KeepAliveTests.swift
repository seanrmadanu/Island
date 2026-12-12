import XCTest
@testable import Island

/// Keeping a microphone or camera going: a tool that loses it must come back by itself, however long it takes.
/// Only time is faked; everything goes through `KeepAlive`'s own interface.
@MainActor
final class KeepAliveTests: XCTestCase {
    /// A clock that only moves when told to, and runs whatever was due on the way.
    final class FakeClock {
        private(set) var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        private var due: [(at: Date, run: () -> Void)] = []
        func after(_ s: TimeInterval, _ run: @escaping () -> Void) { due.append((now + s, run)) }
        func advance(_ seconds: TimeInterval) {
            let end = now + seconds
            while let i = due.indices.filter({ due[$0].at <= end }).min(by: { due[$0].at < due[$1].at }) {
                let job = due.remove(at: i)
                now = max(now, job.at)
                job.run()
            }
            now = end
        }
    }

    /// A microphone that can be unplugged and plugged back in.
    final class FakeMic {
        let clock: FakeClock
        var opens = 0
        var delivers = true
        var openError: Error?
        /// When set, opening never finishes (Core Audio stuck).
        var hangs = false
        init(_ clock: FakeClock) { self.clock = clock }
        var lastSound: Date?
        func open(_ done: @escaping (Error?) -> Void) {
            opens += 1
            if hangs { return }
            lastSound = nil
            done(openError)
        }
        func tick() { if delivers, openError == nil { lastSound = clock.now } }
    }

    struct NoMic: LocalizedError { var errorDescription: String? { "No microphone found" } }

    let clock = FakeClock()
    lazy var mic = FakeMic(clock)
    var states: [KeepAlive.State] = []

    func make() -> KeepAlive {
        let clock = self.clock, mic = self.mic
        let k = KeepAlive(silentMessage: "No sound", now: { clock.now }, after: { clock.after($0, $1) },
                          open: { mic.open($0) }, lastSign: { mic.lastSound })
        k.onState = { [unowned self] in states.append($0) }
        return k
    }

    /// Moves time on a second at a time, with the mic delivering sound if it's working.
    func run(_ seconds: Int) { for _ in 0..<seconds { mic.tick(); clock.advance(1) } }

    func testWorkingMicIsOpenedOnceAndLeftAlone() {
        let k = make()
        k.start()
        run(600)
        XCTAssertEqual(mic.opens, 1)
        XCTAssertEqual(k.state, .working)
    }

    func testComesBackAfterTheMicWasGoneForAnHour() {
        let k = make()
        k.start()
        run(10)
        mic.delivers = false
        run(3600)
        mic.delivers = true
        run(60)
        XCTAssertEqual(k.state, .working)
    }

    func testSaysSoWhenNoSoundKeepsComing() {
        let k = make()
        mic.delivers = false
        k.start()
        run(60)
        XCTAssertEqual(k.state, .failing("No sound"))
    }

    func testKeepsTryingWhenOpeningFails() {
        let k = make()
        mic.openError = NoMic()
        k.start()
        XCTAssertEqual(k.state, .failing("No microphone found"))
        run(300)
        mic.openError = nil
        run(60)
        XCTAssertEqual(k.state, .working)
    }

    func testTriesAgainWhenOpeningHangs() {
        let k = make()
        mic.hangs = true
        k.start()
        run(30)
        mic.hangs = false
        run(60)
        XCTAssertEqual(k.state, .working)
    }

    func testDoesNotHammerABrokenMic() {
        let k = make()
        mic.delivers = false
        k.start()
        run(3600)
        XCTAssertLessThan(mic.opens, 130, "about twice a minute at most")
    }

    func testStoppingMeansItStaysStopped() {
        let k = make()
        mic.delivers = false
        k.start()
        run(5)
        k.stop()
        let opens = mic.opens
        run(600)
        XCTAssertEqual(mic.opens, opens)
        XCTAssertEqual(k.state, .stopped)
    }

    func testWakingTheMacTriesStraightAway() {
        let k = make()
        mic.delivers = false
        k.start()
        run(600)
        mic.delivers = true
        k.retryNow()
        run(4)
        XCTAssertEqual(k.state, .working)
    }
}
