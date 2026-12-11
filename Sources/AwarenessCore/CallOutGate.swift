import Foundation

/// Decides whether a casual greeting ("hey", "yo", "bro", "what's up", ...) was a call-out
/// aimed at someone, or just a word in the middle of a conversation.
///
/// Short words like "hi" and "hey" come up constantly in normal talk, so a greeting only
/// counts when it starts a fresh utterance (a pause before it, or nothing before it) and is
/// followed by only a few words before the speaker stops. "Hey!" or "Yo, Sean" counts;
/// "so I said hey to him and then we went to lunch" doesn't.
public enum CallOutGate {
    public struct Word: Equatable {
        public var text: String
        /// Seconds from the start of the recognition request.
        public var start: Double
        public var end: Double
        public init(text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public enum Verdict: Equatable {
        case callOut
        case notCallOut
        /// Not enough of what came after has been heard yet.
        case undecided
    }

    /// Pause needed before the greeting, in seconds.
    public static let pauseBefore = 0.7
    /// How long after the greeting to look at.
    public static let window = 2.0
    /// Most words allowed in that window ("hey, you got a sec" is fine; a sentence isn't).
    public static let maxWordsAfter = 4

    /// `index`/`length` locate the greeting in `words`. `heardUntil` is how far into the
    /// request audio has been processed, so silence after the greeting can be told apart from
    /// "not heard yet".
    public static func judge(words: [Word], index: Int, length: Int, heardUntil: Double) -> Verdict {
        guard index >= 0, length > 0, index + length <= words.count else { return .notCallOut }
        let first = words[index]
        let last = words[index + length - 1]
        if index > 0 {
            let gap = first.start - words[index - 1].end
            if gap < pauseBefore { return .notCallOut }
        }
        let windowEnd = last.end + window
        let after = words[(index + length)...].filter { $0.start < windowEnd }
        if after.count > maxWordsAfter { return .notCallOut }
        // Speech running straight on past the window means a longer sentence.
        if let next = words[(index + length)...].first(where: { $0.start >= windowEnd }),
           next.start - (after.last ?? last).end < pauseBefore {
            return .notCallOut
        }
        return heardUntil >= windowEnd ? .callOut : .undecided
    }
}

extension CallOutGate {
    /// Pause before a greeting that follows ordinary speech, in seconds (much shorter than `pauseBefore`).
    public static let quickPause = 0.4
    /// Silence after the greeting (or the few words after it) that settles it.
    public static let quickSilence = 0.3

    /// The fast check used while listening. A greeting counts when it starts fresh (nothing before it, a short pause
    /// before it, or another call word right before it, as in "hi, hello") and is followed by another call word, or by
    /// at most 3 words (0 when `strict`, for likely mis-hearings like "you" for "yo") and then a short silence.
    /// Words that start more than 1.2 s after the previous one are a new utterance and aren't counted.
    /// Returns the verdict and, for a rejection, why.
    public static func quickJudge(words: [Word], index: Int, length: Int, heardUntil: Double,
                                  strict: Bool = false, isCallWord: (Int) -> Bool) -> (Verdict, String) {
        guard index >= 0, length > 0, index + length <= words.count else { return (.notCallOut, "bad index") }
        let first = words[index], last = words[index + length - 1]
        if index > 0, !isCallWord(index - 1) {
            let gap = first.start - words[index - 1].end
            if gap < quickPause { return (.notCallOut, String(format: "no pause before it (%.2f s)", gap)) }
        }
        let next = index + length
        if next < words.count, isCallWord(next), !strict { return (.callOut, "") }
        var after = 0
        var end = last.end
        for j in next..<words.count {
            if words[j].start - end > 1.2 { break }
            if !isCallWord(j) { after += 1 }
            end = max(end, words[j].end)
        }
        let maxAfter = strict ? 0 : 3
        if after > maxAfter { return (.notCallOut, "part of a sentence (\(after) words after it)") }
        return heardUntil - end >= quickSilence ? (.callOut, "") : (.undecided, "")
    }
}

extension CallOutGate {
    /// Words the recognizer writes when someone else says "Sean" (other voices, accents, distance): heard in tests as
    /// "son", "shon", "shan", "shown". They're ordinary words too ("your son", "the show was"), so they only count
    /// when said like a call: see `nameLikeJudge`.
    public static let seanSoundAlikes: Set<String> = ["son", "shon", "shan", "shane", "shown", "sian", "seon", "shawne",
                                                       "seann", "shone", "sean's", "shorn"]

    /// Words that typically follow a name when calling someone: "son, come here", "shon can you", "shan, dinner".
    public static let callFollowers: Set<String> = ["come", "can", "could", "dinner", "phone", "look", "are", "where",
        "wake", "get", "help", "quick", "listen", "please", "hey", "yo", "you", "your", "do", "did", "what", "lunch",
        "food", "door", "there", "here", "over", "check", "hurry", "time", "call", "someone", "mom", "dad", "we",
        "i", "it", "its", "lets", "let", "are", "is", "wanna", "want", "need", "got", "have"]

    /// A sound-alike of the name counts as the name when it starts a fresh utterance (nothing, a pause, or a call word
    /// before it) and is followed by silence, a call word, or a typical follow-up ("son, can you help").
    public static func nameLikeJudge(words: [Word], index: Int, heardUntil: Double,
                                     isCallWord: (Int) -> Bool) -> Verdict {
        guard index >= 0, index < words.count else { return .notCallOut }
        let w = words[index]
        if index > 0, !isCallWord(index - 1), w.start - words[index - 1].end < quickPause { return .notCallOut }
        let next = index + 1
        if next < words.count, words[next].start - w.end <= 1.2 {
            return isCallWord(next) || callFollowers.contains(words[next].text) ? .callOut : .notCallOut
        }
        return heardUntil - w.end >= quickSilence ? .callOut : .undecided
    }
}
