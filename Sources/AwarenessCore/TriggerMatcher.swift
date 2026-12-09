import Foundation

/// Finds trigger phrases ("sean", "excuse me", ...) in a run of recognized words.
public struct TriggerMatcher {
    public struct Match: Equatable {
        public let phrase: String
        /// Index of the first token of the match.
        public let start: Int
        public let length: Int
    }

    public let phrases: [(text: String, tokens: [String])]

    public init(phrases: [String]) {
        self.phrases = phrases
            .map { (text: $0, tokens: TriggerMatcher.tokenize($0)) }
            .filter { !$0.tokens.isEmpty }
            .sorted { $0.tokens.count > $1.tokens.count } // prefer the longest phrase at a position
    }

    /// Lowercases and splits on anything that is not a letter or digit ("Sean's" -> ["sean", "s"]).
    public static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }

    public func matches(tokens: [String]) -> [Match] {
        var result: [Match] = []
        var i = 0
        outer: while i < tokens.count {
            for p in phrases where i + p.tokens.count <= tokens.count {
                if Array(tokens[i..<(i + p.tokens.count)]) == p.tokens {
                    result.append(Match(phrase: p.text, start: i, length: p.tokens.count))
                    i += p.tokens.count
                    continue outer
                }
            }
            i += 1
        }
        return result
    }

    public func matches(in text: String) -> [Match] {
        matches(tokens: TriggerMatcher.tokenize(text))
    }
}
