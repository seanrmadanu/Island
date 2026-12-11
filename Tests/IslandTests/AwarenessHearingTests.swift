import XCTest
import AwarenessCore

/// Catching other people calling: sound-alikes of the name said like a call.
final class AwarenessHearingTests: XCTestCase {
    private func words(_ s: [(String, Double)]) -> [CallOutGate.Word] {
        s.map { CallOutGate.Word(text: $0.0, start: $0.1, end: $0.1 + 0.3) }
    }
    private func judge(_ w: [CallOutGate.Word], _ i: Int, heard: Double = 10) -> CallOutGate.Verdict {
        CallOutGate.nameLikeJudge(words: w, index: i, heardUntil: heard, isCallWord: { _ in false })
    }

    func testSoundAlikeSaidLikeACallCounts() {
        XCTAssertEqual(judge(words([("son", 0), ("can", 0.4), ("you", 0.7), ("help", 1.0)]), 0), .callOut)
        XCTAssertEqual(judge(words([("shon", 0)]), 0), .callOut)
        XCTAssertEqual(judge(words([("dinner", 0), ("son", 2.0), ("come", 2.4)]), 1), .callOut)
    }

    func testSoundAlikeInsideASentenceDoesNot() {
        XCTAssertEqual(judge(words([("your", 0), ("son", 0.35), ("would", 0.7)]), 1), .notCallOut)
        XCTAssertEqual(judge(words([("shown", 0), ("in", 0.4), ("the", 0.7)]), 0), .notCallOut)
    }

    func testWaitsForSilenceAfterALoneSoundAlike() {
        XCTAssertEqual(judge(words([("son", 0)]), 0, heard: 0.35), .undecided)
    }
}
