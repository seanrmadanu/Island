import XCTest
@testable import AIUpdatesCore

final class ChatButtonTests: XCTestCase {
    func testClaudeStopLabels() {
        XCTAssertTrue(ChatApp.claude.isStop(["Stop response"]))
        XCTAssertTrue(ChatApp.claude.isStop(["stop", "stop"]))      // Claude Code's composer
        XCTAssertTrue(ChatApp.claude.isStop(["Interrupt"]))
        XCTAssertFalse(ChatApp.claude.isStop(["Stop dictation"]))
        XCTAssertFalse(ChatApp.claude.isStop(["send feedback", "copy"]))
    }

    func testChatGPTKeepsItsOriginalStopLabels() {
        XCTAssertTrue(ChatApp.chatGPT.isStop(["Stop generating"]))
        XCTAssertTrue(ChatApp.chatGPT.isStop(["Stop streaming"]))
        // A bare "Stop" (Codex tasks, voice) must not count, or a ChatGPT chat would never finish.
        XCTAssertFalse(ChatApp.chatGPT.isStop(["Stop"]))
        XCTAssertFalse(ChatApp.chatGPT.isStop(["Interrupt"]))
    }

    func testSendLabels() {
        XCTAssertTrue(ChatApp.isSend(["Send message"]))
        XCTAssertTrue(ChatApp.isSend(["send"]))
        XCTAssertFalse(ChatApp.isSend(["Send feedback"]))
    }
}

final class ChatTitleTests: XCTestCase {
    func testPageTitleSuffixesAreDropped() {
        XCTAssertEqual(ChatTitle.claude(page: "Plan a trip - Claude", window: "Claude"), "Plan a trip")
        XCTAssertEqual(ChatTitle.claude(page: "preload - Claude Code", window: "Claude"), "preload")
        XCTAssertEqual(ChatTitle.claude(page: "Notes – Claude", window: nil), "Notes")
    }

    func testFallsBackToWindowThenChat() {
        XCTAssertEqual(ChatTitle.claude(page: nil, window: "Budget - Claude"), "Budget")
        XCTAssertEqual(ChatTitle.claude(page: "Claude", window: "Claude"), "Chat")
        XCTAssertEqual(ChatTitle.claude(page: "  ", window: nil), "Chat")
    }
}

final class CompletionTrackerTests: XCTestCase {
    func testClaudeFinishesAfterTwoScansWithoutStop() {
        var t = CompletionTracker<Int>()
        XCTAssertNil(t.claude(1, title: "Trip", stop: true))
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))       // first quiet scan: settling
        XCTAssertEqual(t.claude(1, title: "Trip", stop: false), "Trip")
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))       // only once
    }

    func testClaudeFlickerDoesNotFinish() {
        var t = CompletionTracker<Int>()
        _ = t.claude(1, title: "Trip", stop: true)
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))
        XCTAssertNil(t.claude(1, title: "Trip", stop: true))        // Stop came back: still running
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))
        XCTAssertEqual(t.claude(1, title: "Trip", stop: false), "Trip")
    }

    func testClaudeKeepsStartingTitleWhenPageHasNone() {
        var t = CompletionTracker<Int>()
        _ = t.claude(1, title: "Trip", stop: true)
        _ = t.claude(1, title: "Chat", stop: false)
        XCTAssertEqual(t.claude(1, title: "Chat", stop: false), "Trip")
    }

    func testClaudeNeverRunningNeverFinishes() {
        var t = CompletionTracker<Int>()
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))
        XCTAssertNil(t.claude(1, title: "Trip", stop: false))
    }

    func testChatGPTFinishesWhenSendReturnsInSameChat() {
        var t = CompletionTracker<Int>()
        XCTAssertNil(t.chatGPT(1, title: "Recipe", stop: true, send: false))
        XCTAssertEqual(t.chatGPT(1, title: "Recipe", stop: false, send: true), "Recipe")
        XCTAssertNil(t.chatGPT(1, title: "Recipe", stop: false, send: true))
    }

    func testChatGPTIgnoresSwitchedChatAndPlainWindow() {
        var t = CompletionTracker<Int>()
        _ = t.chatGPT(1, title: "Recipe", stop: true, send: false)
        XCTAssertNil(t.chatGPT(1, title: "Other chat", stop: false, send: true))
        _ = t.chatGPT(2, title: "Recipe", stop: true, send: false)
        XCTAssertNil(t.chatGPT(2, title: "ChatGPT", stop: false, send: true))
        XCTAssertNil(t.running[2])
    }

    func testClosedWindowsAreForgotten() {
        var t = CompletionTracker<Int>()
        _ = t.claude(1, title: "A", stop: true)
        _ = t.claude(2, title: "B", stop: true)
        t.keep(only: [2])
        XCTAssertNil(t.running[1])
        XCTAssertEqual(t.running[2], "B")
    }
}

final class CodexRolloutTests: XCTestCase {
    let since = ISO8601DateFormatter().date(from: "2026-12-07T18:00:00Z")!

    private func line(_ type: String, payload: String, at time: String) -> Data {
        Data(#"{"timestamp":"\#(time)","type":"\#(type)","payload":{"type":"\#(payload)"}}"#.utf8)
    }

    func testTaskCompleteAfterStart() {
        XCTAssertTrue(CodexRollout.isTaskComplete(line("event_msg", payload: "task_complete", at: "2026-12-07T18:05:00.123Z"), since: since))
    }

    func testOlderOrOtherEventsAreIgnored() {
        XCTAssertFalse(CodexRollout.isTaskComplete(line("event_msg", payload: "task_complete", at: "2026-12-07T17:59:59.000Z"), since: since))
        XCTAssertFalse(CodexRollout.isTaskComplete(line("event_msg", payload: "task_started", at: "2026-12-07T18:05:00.000Z"), since: since))
        XCTAssertFalse(CodexRollout.isTaskComplete(line("response_item", payload: "task_complete", at: "2026-12-07T18:05:00.000Z"), since: since))
        XCTAssertFalse(CodexRollout.isTaskComplete(Data("task_complete not json".utf8), since: since))
    }
}

final class BadgeWatcherTests: XCTestCase {
    func testFirstLookIsBaselineThenRisesCount() {
        var w = BadgeWatcher()
        XCTAssertFalse(w.rose(.chatGPT, label: "11"))   // baseline
        XCTAssertTrue(w.rose(.chatGPT, label: "12"))    // a reply came in (seen in Island's log at 12:29)
        XCTAssertFalse(w.rose(.chatGPT, label: "12"))
        XCTAssertFalse(w.rose(.chatGPT, label: "11"))   // read one: going down isn't an alert
    }

    func testBadgeAppearingFromNothing() {
        var w = BadgeWatcher()
        XCTAssertFalse(w.rose(.claude, label: nil))
        XCTAssertTrue(w.rose(.claude, label: "•"))
        XCTAssertFalse(w.rose(.claude, label: ""))
    }

    func testAppsAreTrackedSeparately() {
        var w = BadgeWatcher()
        _ = w.rose(.chatGPT, label: "3")
        XCTAssertFalse(w.rose(.claude, label: "5"))     // Claude's first look
        XCTAssertTrue(w.rose(.chatGPT, label: "4"))
    }
}

final class BannerMatchTests: XCTestCase {
    func testSeparateTexts() {
        let m = BannerMatch.match(["Claude", "Plan a trip", "Here's a 3-day plan…"])
        XCTAssertEqual(m?.app, .claude)
        XCTAssertEqual(m?.title, "Plan a trip")
    }

    func testCombinedDescription() {
        let m = BannerMatch.match(["ChatGPT, Recipe ideas, Done"])
        XCTAssertEqual(m?.app, .chatGPT)
        XCTAssertEqual(m?.title, "Recipe ideas")
    }

    func testBundleIdentifier() {
        let m = BannerMatch.match(["com.anthropic.claudefordesktop", "Claude finished", "Your answer is ready"])
        XCTAssertEqual(m?.app, .claude)
        XCTAssertEqual(m?.title, "Claude finished")
    }

    func testOtherAppsAreIgnored() {
        XCTAssertNil(BannerMatch.match(["Messages", "Alex", "Claude said hi"]))
        XCTAssertNil(BannerMatch.match([]))
    }
}

final class AlertDeduperTests: XCTestCase {
    func testSameAppWithinWindowIsSkipped() {
        var d = AlertDeduper(window: 10)
        let t = Date()
        XCTAssertTrue(d.shouldShow(.claude, at: t))
        XCTAssertFalse(d.shouldShow(.claude, at: t.addingTimeInterval(5)))
        XCTAssertTrue(d.shouldShow(.chatGPT, at: t.addingTimeInterval(5)))
        XCTAssertTrue(d.shouldShow(.claude, at: t.addingTimeInterval(11)))
    }
}

final class ClaudeDesktopLogTests: XCTestCase {
    func testTurnFinishedLine() {
        XCTAssertTrue(ClaudeDesktopLog.isTurnFinished(
            "2026-12-07 13:29:12 [info] [keep-awake] code session hold released (idle, held 76056ms, longest stretch without input 57000ms)"))
    }

    func testOtherLinesAreIgnored() {
        XCTAssertFalse(ClaudeDesktopLog.isTurnFinished("2026-12-07 13:27:56 [info] [keep-awake] code session hold taken (turn, battery=true)"))
        XCTAssertFalse(ClaudeDesktopLog.isTurnFinished("2026-12-07 18:46:21 [info] [remote-tools-device] keep-awake released (quiet, held 300013ms)"))
        XCTAssertFalse(ClaudeDesktopLog.isTurnFinished("2026-12-07 14:43:59 [info] Session local_396 query iterator completed"))
    }
}
