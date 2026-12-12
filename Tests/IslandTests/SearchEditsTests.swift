import XCTest
import SwiftUI
@testable import Island

/// How long "23 mins", "an hour and a half" or "1:30" is, and how Island writes a length back.
final class SpokenTimeTests: XCTestCase {
    func testLengthsPeopleType() {
        let cases: [(String, TimeInterval)] = [
            ("23 mins", 1380), ("23min", 1380), ("23 m", 1380), ("1 minute", 60),
            ("90 seconds", 90), ("45s", 45), ("2 hours", 7200), ("1h 15m", 4500), ("1h15m", 4500),
            ("1 hour and 15 minutes", 4500), ("1 hour 30", 5400), ("an hour", 3600), ("half an hour", 1800),
            ("an hour and a half", 5400), ("1.5 hours", 5400), ("2 and a half minutes", 150),
            ("twenty three minutes", 1380), ("five minutes", 300), ("1:30", 90), ("1:05:00", 3900),
        ]
        for (text, seconds) in cases { XCTAssertEqual(SpokenTime.parse(text), seconds, text) }
    }

    func testABareNumberIsMinutesOnlyWhenAsked() {
        XCTAssertNil(SpokenTime.parse("23"))
        XCTAssertEqual(SpokenTime.parse("23", bareNumbersAreMinutes: true), 1380)
    }

    func testNotALength() {
        for text in ["", "soon", "minutes", "-5 minutes of fame", "0 minutes"] {
            XCTAssertNil(SpokenTime.parse(text, bareNumbersAreMinutes: true), text)
        }
    }

    func testWrittenBack() {
        XCTAssertEqual(SpokenTime.label(1380), "23 min")
        XCTAssertEqual(SpokenTime.label(90), "1 min 30 s")
        XCTAssertEqual(SpokenTime.label(45), "45 s")
        XCTAssertEqual(SpokenTime.label(5400), "1 h 30 min")
    }
}

/// Edits typed in the search field, against the real tools' own settings and actions (read through the hub).
/// Awareness and Behind Me are left out: making them opens their saved files and sets up the camera.
@MainActor
final class SearchEditsTests: XCTestCase {
    var hub: IslandHub!
    var timer: TimerTool!
    var prompter: PrompterTool!

    override func setUp() async throws {
        Self.clearSaved()
        hub = IslandHub()
        timer = TimerTool()
        prompter = PrompterTool()
        hub.install(tools: [timer, prompter, AILimitsTool()])
    }

    override func tearDown() async throws {
        hub.shutdown()
        Self.clearSaved()
    }

    /// These are the test runner's own preferences, not Island's.
    static func clearSaved() {
        let d = UserDefaults.standard
        for key in d.dictionaryRepresentation().keys where key.hasPrefix("timer.") || key.hasPrefix("prompter.") || key.hasPrefix("aiLimits.") {
            d.removeObject(forKey: key)
        }
    }

    /// Types `text` and presses Return.
    @discardableResult
    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> CommandParse {
        let parse = CommandParser(catalog: hub.commandCatalog()).parse(text)
        if case .command(let c) = parse { hub.run(c) } else { XCTFail("\u{201C}\(text)\u{201D} gave \(parse)", file: file, line: line) }
        return parse
    }

    // MARK: Timers

    func testSetATimerForAnyLength() {
        for (text, seconds) in [("set a timer for 23 mins", 1380.0), ("set the timer for 23 minutes", 1380), ("timer 23", 1380),
                                ("23 minute timer", 1380), ("start a timer for 1 hour 10 minutes", 4200),
                                ("can you set a 90 second timer please", 90), ("timer for half an hour", 1800),
                                ("remind me in 7 minutes", 420), ("set timer to 5 min", 300)] {
            type(text)
            XCTAssertEqual(timer.timer?.length, seconds, text)
            XCTAssertEqual(timer.timer?.isPaused, false, text)
        }
    }

    func testStartingATimerSaysSo() {
        type("set a timer for 23 mins")
        XCTAssertEqual(hub.alert?.title, "23 min timer started")
    }

    func testPausingTheTimerPausesItAndLeavesTheToolOn() {
        type("set a timer for 23 mins")
        type("pause the timer")
        XCTAssertEqual(timer.timer?.isPaused, true)
        XCTAssertTrue(timer.isOn)
    }

    func testResumingTheTimer() {
        type("timer 23")
        type("pause timer")
        type("resume the timer")
        XCTAssertEqual(timer.timer?.isPaused, false)
    }

    func testStoppingTheTimerEndsItAndLeavesTheToolOn() {
        type("timer 23")
        type("stop the timer")
        XCTAssertNil(timer.timer)
        XCTAssertTrue(timer.isOn)
    }

    func testStoppingWithNothingRunningSaysSo() {
        type("cancel the timer")
        XCTAssertEqual(hub.alert?.title, "No timer is running")
    }

    func testTurningTheTimerToolOffStillWorks() {
        type("turn off the timer")
        XCTAssertFalse(timer.isOn)
    }

    func testATimerCanBeStartedWhileTheToolIsOff() {
        type("turn off the timer")
        type("set a timer for 23 mins")
        XCTAssertTrue(timer.isOn)
        XCTAssertEqual(timer.timer?.length, 1380)
    }

    func testAddingTime() {
        type("timer 10")
        type("add 5 minutes to the timer")
        XCTAssertEqual(timer.timer?.length, 900)
    }

    func testStartingAPomodoro() {
        type("start a pomodoro")
        XCTAssertEqual(timer.timer?.title, "Focus 1 of 4")
    }

    // MARK: Settings take any value, not only the ones on the buttons

    func testFocusLengthOffTheButtons() {
        type("focus for 52 minutes")
        XCTAssertEqual(timer.plan.focus, 3120)
        XCTAssertNil(timer.timer, "changing the length doesn't start anything")
    }

    func testFocusLengthInHours() {
        type("set focus to 2 hours")
        XCTAssertEqual(timer.plan.focus, 7200)
    }

    func testShortBreakOffTheButtons() {
        type("short break 7 minutes")
        XCTAssertEqual(timer.plan.shortBreak, 420)
    }

    func testBreakRemindersEvery25Minutes() {
        type("break reminders every 25 minutes")
        XCTAssertEqual(timer.breakEvery, 25)
    }

    func testOddSettingIsConfirmedWithItsValue() {
        type("focus for 52 minutes")
        XCTAssertEqual(hub.alert?.title, "Focus for set to 52 min")
    }

    func testAValueThatMakesNoSenseChangesNothing() {
        let parse = CommandParser(catalog: hub.commandCatalog()).parse("focus for 900 hours")
        XCTAssertEqual(parse, .none)
    }

    func testPrompterTextSizeInPoints() {
        type("prompter text size 25")
        XCTAssertEqual(prompter.fontSize, 25)
    }

    func testPrompterScript() {
        type("set prompter script to Hello everyone, thanks for coming")
        XCTAssertEqual(prompter.script, "Hello everyone, thanks for coming")
    }

    // MARK: Other things in the island

    func testWeatherCityCanBeFoundByName() {
        let parse = CommandParser(catalog: hub.commandCatalog()).parse("set weather city to New York")
        XCTAssertEqual(parse, .command(.setText("glance.city", "New York")))
    }

    func testMediaControls() {
        let parser = CommandParser(catalog: hub.commandCatalog())
        XCTAssertEqual(parser.parse("next song"), .command(.runAction("media.next")))
        XCTAssertEqual(parser.parse("skip this song"), .command(.runAction("media.next")))
        XCTAssertEqual(parser.parse("pause the music"), .command(.runAction("media.pause")))
    }

    func testShowingAPageUnderTheClock() {
        let parser = CommandParser(catalog: hub.commandCatalog())
        XCTAssertEqual(parser.parse("show my calendar"), .command(.runAction("glance.calendar")))
        XCTAssertEqual(parser.parse("show the weather"), .command(.runAction("glance.weather")))
    }

    func testSayingNotToDoesNothing() {
        type("timer 23")
        let parse = CommandParser(catalog: hub.commandCatalog()).parse("don\u{2019}t stop the timer")
        XCTAssertNotEqual(parse, .command(.runAction("timer.stop")))
        XCTAssertNotEqual(parse, .command(.setToolOn("timer", false)))
    }
}

/// The box on the Timer page where you type a length instead of picking one.
@MainActor
final class TimerLengthBoxTests: XCTestCase {
    override func setUp() async throws { SearchEditsTests.clearSaved() }
    override func tearDown() async throws { SearchEditsTests.clearSaved() }

    func testTypingALengthStartsIt() {
        let tool = TimerTool()
        XCTAssertTrue(tool.startTyped("23"))
        XCTAssertEqual(tool.timer?.length, 1380)
    }

    func testTypingNonsenseStartsNothing() {
        let tool = TimerTool()
        XCTAssertFalse(tool.startTyped("soon"))
        XCTAssertFalse(tool.startTyped("30 hours"), "over a day")
        XCTAssertNil(tool.timer)
    }

    func testTheLastLengthIsThereNextTime() {
        _ = TimerTool().startTyped("1h 15m")
        XCTAssertEqual(TimerTool().lastLength, 4500)
    }

    func testTheBoxKeepsToItsRange() {
        XCTAssertEqual(LengthField.read("52", minutes: 1...600), 3120)
        XCTAssertEqual(LengthField.read("90 seconds", minutes: 1...600), 90)
        XCTAssertNil(LengthField.read("30 seconds", minutes: 1...600))
        XCTAssertNil(LengthField.read("11 hours", minutes: 1...600))
    }

    func testMinusAndPlusStayInRange() {
        XCTAssertEqual(LengthField.step(1500, by: 5, minutes: 1...600), 1800)
        XCTAssertEqual(LengthField.step(1380, by: 5, minutes: 1...600), 1500, "up to the next 5 minutes")
        XCTAssertEqual(LengthField.step(1380, by: -5, minutes: 1...600), 1200)
        XCTAssertEqual(LengthField.step(300, by: -5, minutes: 1...600), 60)
        XCTAssertEqual(LengthField.step(36000, by: 5, minutes: 1...600), 36000)
    }
}
