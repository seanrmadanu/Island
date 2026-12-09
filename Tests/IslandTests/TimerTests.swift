import XCTest
@testable import Island

final class TimerTests: XCTestCase {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func testPlainTimerCountsDownAndEnds() {
        let t = FocusTimer.plain(minutes: 5, now: t0)
        XCTAssertEqual(t.left(at: t0), 300)
        XCTAssertEqual(t.left(at: t0 + 120), 180)
        XCTAssertEqual(t.progress(at: t0 + 150), 0.5, accuracy: 0.001)
        XCTAssertFalse(t.isDone(at: t0 + 299))
        XCTAssertTrue(t.isDone(at: t0 + 300))
        XCTAssertNil(t.next(at: t0 + 300), "a plain timer has nothing after it")
    }

    func testPauseKeepsTimeLeft() {
        var t = FocusTimer.plain(minutes: 1, now: t0)
        t.pause(at: t0 + 20)
        XCTAssertEqual(t.left(at: t0 + 500), 40)
        XCTAssertFalse(t.isDone(at: t0 + 500))
        t.resume(at: t0 + 500)
        XCTAssertEqual(t.left(at: t0 + 510), 30)
    }

    func testAddMinute() {
        var t = FocusTimer.plain(minutes: 1, now: t0)
        t.add(60, at: t0 + 30)
        XCTAssertEqual(t.left(at: t0 + 30), 90)
        XCTAssertEqual(t.length, 120)
    }

    func testPomodoroCycle() {
        var plan = FocusTimer.Plan()
        plan.rounds = 2
        var t = FocusTimer.pomodoro(plan, now: t0)
        var seen: [String] = []
        for _ in 0..<5 {
            seen.append(t.title)
            t = t.next(at: t0)!
        }
        XCTAssertEqual(seen, ["Focus 1 of 2", "Short break", "Focus 2 of 2", "Long break", "Focus 1 of 2"])
    }

    func testWithoutAutoContinueNextStartsPaused() {
        var plan = FocusTimer.Plan()
        plan.autoContinue = false
        let next = FocusTimer.pomodoro(plan, now: t0).next(at: t0 + 1500)!
        XCTAssertTrue(next.isPaused)
        XCTAssertEqual(next.left(at: t0 + 9999), plan.shortBreak)
    }

    func testClockAndSaving() throws {
        XCTAssertEqual(FocusTimer.clock(299.2), "5:00")
        XCTAssertEqual(FocusTimer.clock(59), "0:59")
        XCTAssertEqual(FocusTimer.clock(3725), "1:02:05")
        let t = FocusTimer.pomodoro(.init(), now: t0)
        XCTAssertEqual(try JSONDecoder().decode(FocusTimer.self, from: JSONEncoder().encode(t)), t)
    }
}
