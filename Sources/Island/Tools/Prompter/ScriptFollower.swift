import Foundation

/// Works out where in a script the speaker is, from the last words heard. Pure logic, so it can be tested.
enum ScriptFollower {
    /// Lowercased words, with punctuation dropped ("Don't" and "dont" match).
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "'", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Same word, allowing one slip in longer words (the recognizer writes "colour" for "color" and so on).
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 4, b.count >= 4, abs(a.count - b.count) <= 1 else { return false }
        return distance(Array(a), Array(b)) <= 1
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = a[i - 1] == b[j - 1] ? prev : 1 + min(prev, row[j], row[j - 1])
                prev = cur
            }
        }
        return row[b.count]
    }

    /// How many of `heard` appear, in order, in `part` (longest common subsequence).
    private static func overlap(_ heard: ArraySlice<String>, _ part: ArraySlice<String>) -> Int {
        let h = Array(heard), p = Array(part)
        guard !h.isEmpty, !p.isEmpty else { return 0 }
        var row = [Int](repeating: 0, count: p.count + 1)
        for i in 1...h.count {
            var prev = 0
            for j in 1...p.count {
                let cur = row[j]
                row[j] = same(h[i - 1], p[j - 1]) ? prev + 1 : max(row[j], row[j - 1])
                prev = cur
            }
        }
        return row[p.count]
    }

    /// The index of the next word to say, given where the speaker was (`position`) and the words heard so far.
    /// Moves forward when the last words heard line up with the script; jumps back only on a strong match
    /// (re-reading a line); stays put on chatter that isn't in the script.
    static func advance(script: [String], from position: Int, heard: [String]) -> Int {
        guard let last = heard.last, !script.isEmpty else { return position }
        let tail = heard.suffix(8)
        var best = position, bestScore = 0, bestGap = Int.max
        let lo = max(1, position - 40), hi = min(script.count, position + 30)
        guard lo <= hi else { return position }
        for end in lo...hi where same(last, script[end - 1]) {
            let score = overlap(tail, script[max(0, end - tail.count - 3)..<end])
            // Back: only a clear re-read. Just ahead: one word will do. Further: at least two in order.
            let needed = end <= position ? 4 : (end <= position + 3 ? 1 : 2)
            guard score >= needed else { continue }
            let gap = abs(end - position)
            if score > bestScore || (score == bestScore && gap < bestGap) {
                best = end; bestScore = score; bestGap = gap
            }
        }
        return best
    }
}
