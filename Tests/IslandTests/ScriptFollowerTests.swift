import XCTest
@testable import Island

final class ScriptFollowerTests: XCTestCase {
    let script = ScriptFollower.words("""
        Good morning everyone. Today I want to talk about why the island matters, and how we built it in a week.
        First, the island is where your Mac talks to you. Second, it should never get in the way.
        Thank you all for coming, and thank you for listening.
        """)

    func follow(_ spoken: String, from start: Int = 0) -> Int {
        var pos = start
        var heard: [String] = []
        for w in ScriptFollower.words(spoken) {
            heard.append(w)
            pos = ScriptFollower.advance(script: script, from: pos, heard: heard)
        }
        return pos
    }

    func testFollowsReadingWordByWord() {
        let pos = follow("Good morning everyone today I want to talk about")
        XCTAssertEqual(Array(script[..<pos]).suffix(2), ["talk", "about"])
    }

    func testIgnoresChatterNotInTheScript() {
        let pos = follow("Good morning everyone um sorry my coffee is cold")
        XCTAssertEqual(pos, 3, "stays after \"everyone\"")
    }

    func testCopesWithMisheardAndSkippedWords() {
        // "islands" for "island", and "and how we" skipped.
        let pos = follow("why the islands matters built it in a week")
        XCTAssertEqual(script[pos - 1], "week")
    }

    func testOneCommonWordDoesNotJumpAhead() {
        // "thank" appears much later; one word alone mustn't jump there.
        let pos = follow("thank", from: 5)
        XCTAssertEqual(pos, 5)
    }

    func testJumpsBackOnlyWhenRereading() {
        let after = follow("first the island is where your mac talks to you")
        XCTAssertEqual(script[after - 1], "you")
        XCTAssertEqual(follow("the island", from: after), after, "two words aren't enough to go back")
        let back = follow("today I want to talk about why", from: after)
        XCTAssertEqual(script[back - 1], "why")
    }

    func testWordsAndFuzzyMatch() {
        XCTAssertEqual(ScriptFollower.words("Don't stop—it's 9 o'clock!"), ["dont", "stop", "its", "9", "oclock"])
        XCTAssertTrue(ScriptFollower.same("colour", "color"))
        XCTAssertFalse(ScriptFollower.same("cat", "cut"), "short words must match exactly")
    }
}
