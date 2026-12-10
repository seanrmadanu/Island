import Foundation

// Typed commands in the search field under the notch: "open Awareness", "turn Awareness off", "stop speaking
// warnings", "make the prompter text bigger". Everything here is plain data, so it's tested without the app.

/// Everything a typed command can reach, as plain data: the tools and their settings, with current values.
struct CommandCatalog: Equatable {
    struct Tool: Equatable {
        let id: String
        let name: String
        var aliases: [String] = []
        var isOn = false
    }

    struct Setting: Equatable {
        enum Kind: Equatable {
            case toggle(current: Bool)
            /// `current` is the index of the option in use (nil: none of them).
            case choice(options: [Option], ordered: Bool, current: Int?)
        }
        struct Option: Equatable {
            let label: String
            var aliases: [String] = []
        }
        let id: String
        /// The tool it belongs to, or `Breadcrumb.islandID` for Island's own settings.
        let toolID: String
        let path: [String]
        var keywords: [String] = []
        let kind: Kind
        var title: String { path.last ?? id }
    }

    var tools: [Tool]
    var settings: [Setting]

    func tool(_ id: String) -> Tool? { tools.first { $0.id == id } }
    func setting(_ id: String) -> Setting? { settings.first { $0.id == id } }

    /// Where the setting lives: "Island › Awareness › Knocks & doorbells › Sensitivity".
    func breadcrumb(for setting: Setting) -> [String] {
        Breadcrumb.setting(setting.path, toolName: setting.toolID == Breadcrumb.islandID ? nil : tool(setting.toolID)?.name)
    }

    /// How a command reads before it runs ("Turn Awareness off"), after it ran ("Awareness turned off"), and where
    /// the thing it changes lives.
    func describe(_ command: IslandCommand) -> (action: String, done: String, breadcrumb: [String])? {
        switch command {
        case .openTool(let id):
            guard let t = tool(id) else { return nil }
            return ("Open \(t.name)", "Opened \(t.name)", [Breadcrumb.root, t.name])
        case .setToolOn(let id, let on):
            guard let t = tool(id) else { return nil }
            return ("Turn \(t.name) \(on ? "on" : "off")", "\(t.name) turned \(on ? "on" : "off")",
                    Breadcrumb.toolSwitch(t.name))
        case .setToggle(let id, let on):
            guard let s = setting(id) else { return nil }
            return ("Turn \(s.title) \(on ? "on" : "off")", "\(s.title) turned \(on ? "on" : "off")", breadcrumb(for: s))
        case .setChoice(let id, let index):
            guard let s = setting(id), case .choice(let options, _, _) = s.kind, options.indices.contains(index) else {
                return nil
            }
            let label = options[index].label
            return ("Set \(s.title) to \(label)", "\(s.title) set to \(label)", breadcrumb(for: s))
        }
    }
}

/// Something Island can do for a typed command.
enum IslandCommand: Hashable {
    /// Open the island on the tool's settings page.
    case openTool(String)
    /// Switch the tool on or off (its switch in the Active column).
    case setToolOn(String, Bool)
    /// Set a toggle setting, by setting id.
    case setToggle(String, Bool)
    /// Pick option `index` of a choice setting, by setting id.
    case setChoice(String, Int)
}

enum CommandParse: Equatable {
    case command(IslandCommand)
    /// Several commands fit equally well ("turn off sound": which tool's?). Offer them all and change nothing.
    case choices([IslandCommand])
    case none
}

/// Turns typed text into a command. `CommandParser` (wrapped by `WordMatchInterpreter`) is the built-in one: instant,
/// offline, and it only knows the words in the catalog.
///
/// The hook for an LLM: write another interpreter that sends the text plus the catalog (tool names, setting
/// breadcrumbs, option labels) to a model and asks for one `IslandCommand` back, then set it as
/// `IslandHub.askFallback`. The search field asks it only when the word matcher finds nothing, on Return.
/// (`SongTagger` already has the Claude and Gemini calls and keys it could reuse.)
protocol CommandInterpreter {
    @MainActor func interpret(_ text: String, catalog: CommandCatalog) async -> CommandParse
}

struct WordMatchInterpreter: CommandInterpreter {
    func interpret(_ text: String, catalog: CommandCatalog) async -> CommandParse {
        CommandParser(catalog: catalog).parse(text)
    }
}

/// The built-in, word-matching command parser.
struct CommandParser {
    let catalog: CommandCatalog

    // MARK: Words

    /// Words that carry no meaning for matching (they're still read for on/off/open).
    static let stopWords: Set<String> = [
        "a", "an", "the", "to", "for", "of", "in", "on", "off", "at", "and", "or", "is", "are", "it", "its", "be", "by",
        "i", "im", "me", "my", "you", "your", "please", "pls", "plz", "can", "could", "would", "should", "will", "set",
        "turn", "switch", "make", "change", "want", "wanna", "like", "id", "so", "that", "this", "them", "with", "when",
        "now", "just", "jus", "ts", "use", "using", "island", "dont", "do", "not", "no", "never", "without", "always",
        "enable", "enabled", "disable", "disabled", "get", "be", "from", "about", "there", "up", "down", "too",
    ].map(stem).reduce(into: Set<String>()) { $0.insert($1) }

    static let offWords = Set(["off", "disable", "disabled", "stop", "pause", "dont", "never", "no", "not", "without",
                               "deactivate", "mute", "hide", "kill", "quit"].map(stem))
    static let onWords = Set(["on", "enable", "enabled", "start", "resume", "unpause", "activate", "use", "using",
                              "always", "unmute"].map(stem))
    static let openWords = Set(["open", "show", "go", "find", "where", "settings", "setting", "options", "prefs",
                                "preferences"].map(stem))
    static let upWords = Set(["more", "bigger", "larger", "higher", "longer", "louder", "increase", "raise", "up",
                              "big", "large", "high", "long"].map(stem))
    static let downWords = Set(["less", "smaller", "lower", "shorter", "quieter", "decrease", "reduce", "fewer", "down",
                                "small", "low", "short"].map(stem))
    static let noneLabels: Set<String> = ["off", "none"]
    private static let numberWords: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90,
    ]

    /// Lowercased words, without punctuation ("Don't" → "dont", "call-outs" → "call", "outs"). Decimals survive.
    static func words(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
        let spaced = String(lowered.map { $0.isLetter || $0.isNumber || $0 == "." ? $0 : " " })
        return spaced.split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
    }

    /// A rough word stem, so "alerts" meets "alert" and "speaking" meets "speak".
    static func stem(_ word: String) -> String {
        var w = word
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { w.removeLast() }
        if w.count > 5, w.hasSuffix("ing") { w.removeLast(3) }
        return w
    }

    static func stems(_ text: String) -> [String] { words(text).map(stem) }

    static func number(_ word: String) -> Double? { Double(word) ?? numberWords[word] }

    /// Where `phrase` occurs in `tokens` as a run, if it does.
    static func find(_ phrase: [String], in tokens: [String]) -> Range<Int>? {
        guard !phrase.isEmpty, phrase.count <= tokens.count else { return nil }
        for start in 0...(tokens.count - phrase.count) where Array(tokens[start..<start + phrase.count]) == phrase {
            return start..<start + phrase.count
        }
        return nil
    }

    // MARK: Tools

    /// The tool named in the text, and which words name it. The longest name wins ("AI Limits" over "Limits").
    func mentionedTool(in tokens: [String]) -> (id: String, range: Range<Int>)? {
        var best: (id: String, range: Range<Int>)?
        for tool in catalog.tools {
            let names = [tool.name, tool.name.replacingOccurrences(of: " ", with: "")] + tool.aliases
            for name in names {
                if let r = Self.find(Self.stems(name), in: tokens), r.count > (best?.range.count ?? 0) {
                    best = (tool.id, r)
                }
            }
        }
        return best
    }

    // MARK: Settings

    struct Candidate {
        let setting: CommandCatalog.Setting
        let score: Double
        let command: IslandCommand?
    }

    /// Every setting the text could be about, best first, each with the command it would run (nil when the text
    /// names the setting but doesn't say what to set it to).
    func candidates(_ text: String) -> [Candidate] {
        let tokens = Self.stems(text)
        let tool = mentionedTool(in: tokens)
        let toolPositions = Set(tool?.range ?? 0..<0)
        let numbers = tokens.enumerated().filter { !toolPositions.contains($0.offset) }.compactMap { Self.number($0.element) }

        var out: [Candidate] = []
        for setting in catalog.settings {
            let toolWords = Set(catalog.tool(setting.toolID).map { Self.stems($0.name) } ?? [])
            let phrases = (setting.path + setting.keywords).map {
                Self.stems($0).filter { !Self.stopWords.contains($0) && !toolWords.contains($0) }
            }
            let own = Set(phrases.joined())
            // Words of the text that aren't the tool's name or filler.
            let meaningful = tokens.enumerated()
                .filter { !toolPositions.contains($0.offset) && !Self.stopWords.contains($0.element) }
                .map(\.element)
            let matched = own.intersection(meaningful)
            guard !matched.isEmpty else { continue }

            var score = 2 * Double(matched.count)
            if phrases.contains(where: { $0.count >= 2 && Self.find($0, in: meaningful) != nil }) { score += 3 }
            if let tool {
                if tool.id == setting.toolID { score += 1.5 } else if setting.toolID != Breadcrumb.islandID { score -= 2 }
            }

            // What's left once the setting's and tool's words are taken out says what to do.
            let rest = tokens.enumerated()
                .filter { !toolPositions.contains($0.offset) && !own.contains($0.element) }
                .map(\.element)
            let restSet = Set(rest)
            let off = !restSet.isDisjoint(with: Self.offWords)
            let on = !off && !restSet.isDisjoint(with: Self.onWords)

            var command: IslandCommand?
            switch setting.kind {
            case .toggle:
                if off || on {
                    command = .setToggle(setting.id, on)
                } else {
                    // Saying a toggle's whole name ("speak warnings", "open at login") means you want it on.
                    let title = Self.stems(setting.title).filter { !Self.stopWords.contains($0) && !toolWords.contains($0) }
                    let openFirst = rest.first.map { Self.openWords.contains($0) } ?? false
                    if title.count >= 2, Set(title).isSubset(of: matched), !openFirst { command = .setToggle(setting.id, true) }
                }
            case .choice(let options, let ordered, let current):
                if let pick = Self.option(options, tokens: tokens, numbers: numbers) {
                    command = .setChoice(setting.id, pick)
                    score += 2
                } else if ordered, let current, !restSet.isDisjoint(with: Self.upWords) {
                    command = .setChoice(setting.id, min(current + 1, options.count - 1))
                } else if ordered, let current, !restSet.isDisjoint(with: Self.downWords) {
                    command = .setChoice(setting.id, max(current - 1, 0))
                } else if off, let none = options.firstIndex(where: { Self.noneLabels.contains($0.label.lowercased()) }) {
                    command = .setChoice(setting.id, none)
                }
            }
            out.append(Candidate(setting: setting, score: score, command: command))
        }
        return out.sorted { $0.score > $1.score }
    }

    /// The option the text names: by its label or another word for it (the longest match wins), else by a number
    /// in it ("8 seconds" → "8 s").
    static func option(_ options: [CommandCatalog.Setting.Option], tokens: [String], numbers: [Double]) -> Int? {
        var best: (index: Int, length: Int)?
        for (i, option) in options.enumerated() {
            for phrase in [option.label] + option.aliases {
                let p = stems(phrase)
                // A bare number label is left to the number match below.
                if p.count == 1, number(p[0]) != nil { continue }
                if find(p, in: tokens) != nil, p.count > (best?.length ?? 0) { best = (i, p.count) }
            }
        }
        if let best { return best.index }
        for n in numbers {
            if let i = options.firstIndex(where: { o in words(o.label).first.flatMap { number($0) } == n }) { return i }
        }
        return nil
    }

    // MARK: Parsing

    func parse(_ text: String) -> CommandParse {
        let tokens = Self.stems(text)
        guard !tokens.isEmpty else { return .none }
        let all = candidates(text)
        let decided = all.filter { $0.command != nil }

        // Only act on a setting if no setting that fits better is left without a value: "knocks" alone names the
        // Knocks toggle, so don't change something else that only half fits.
        if let best = decided.first, best.score >= (all.first?.score ?? 0) - 0.01, let command = best.command {
            let tied = decided.filter { best.score - $0.score < 1 }.compactMap(\.command)
            return tied.count == 1 ? .command(command) : .choices(tied)
        }

        let tool = mentionedTool(in: tokens)
        let rest = Set(tokens.enumerated().filter { !(tool?.range.contains($0.offset) ?? false) }.map(\.element))
        if let tool {
            if !rest.isDisjoint(with: Self.offWords) { return .command(.setToolOn(tool.id, false)) }
            if !rest.isDisjoint(with: Self.onWords) { return .command(.setToolOn(tool.id, true)) }
            return .command(.openTool(tool.id))
        }
        // "open knocks": open the tool the best-matching setting belongs to.
        if let top = all.first, top.setting.toolID != Breadcrumb.islandID, !rest.isDisjoint(with: Self.openWords) {
            return .command(.openTool(top.setting.toolID))
        }
        return .none
    }

    // MARK: Searching (the list while typing)

    /// The typed words that say what to look for, without filler or on/off/open.
    static func searchWords(_ text: String) -> [String] {
        words(text).filter { w in
            let s = stem(w)
            return !stopWords.contains(s) && !offWords.contains(s) && !onWords.contains(s) && !openWords.contains(s)
        }
    }

    /// Whether every typed word starts a word in `hay` (or is the same word in another form).
    static func covers(_ query: [String], _ hay: [String]) -> Bool {
        query.allSatisfy { w in hay.contains { $0.hasPrefix(w) || stem($0) == stem(w) } }
    }

    /// Tools with a word in their name (or another name) starting with each word typed. Nothing typed: all of them.
    func searchTools(_ text: String) -> [CommandCatalog.Tool] {
        let q = Self.searchWords(text)
        if q.isEmpty { return Self.words(text).isEmpty ? catalog.tools : [] }
        return catalog.tools.filter { tool in
            ([tool.name, tool.name.replacingOccurrences(of: " ", with: "")] + tool.aliases)
                .contains { Self.covers(q, Self.words($0)) }
        }
    }

    /// Settings whose breadcrumb or other words cover everything typed. Nothing typed: all of them.
    func searchSettings(_ text: String) -> [CommandCatalog.Setting] {
        let q = Self.searchWords(text)
        if q.isEmpty { return Self.words(text).isEmpty ? catalog.settings : [] }
        return catalog.settings.filter { s in
            Self.covers(q, Self.words((catalog.breadcrumb(for: s) + s.keywords).joined(separator: " ")))
        }
    }
}
