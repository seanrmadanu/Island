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
            /// Any text ("listen for Sean, excuse me"); set by saying one of the setting's `phrases` and then the text.
            case text(current: String)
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
        /// Set when any number in a range will do, not only the options.
        var number: NumberSetting?
        /// Text settings: what comes right before the value, e.g. "weather in".
        var phrases: [String] = []
        var saying: String?
        var title: String { path.last ?? id }
    }

    /// Something a tool can do, like the buttons on its page: "Learn my face", "Next song".
    struct Action: Equatable {
        let id: String
        /// The tool it belongs to, or `Breadcrumb.islandID`.
        let toolID: String
        let title: String
        /// Ways to say it. All the words of one must be there, and nothing else that means anything.
        let phrases: [String]
    }

    var tools: [Tool]
    var settings: [Setting]
    var actions: [Action] = []

    func tool(_ id: String) -> Tool? { tools.first { $0.id == id } }
    func setting(_ id: String) -> Setting? { settings.first { $0.id == id } }
    func action(_ id: String) -> Action? { actions.first { $0.id == id } }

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
        case .setNumber(let id, let value):
            guard let s = setting(id), let number = s.number else { return nil }
            let label = number.unit.label(value)
            return ("Set \(s.title) to \(label)", "\(s.title) set to \(label)", breadcrumb(for: s))
        case .setText(let id, let text):
            guard let s = setting(id) else { return nil }
            let short = text.count > 40 ? text.prefix(38) + "\u{2026}" : text[...]
            if let said = s.saying?.replacingOccurrences(of: "%@", with: short) { return (said, said, breadcrumb(for: s)) }
            return ("Set \(s.title) to \u{201C}\(short)\u{201D}", "\(s.title) set to \u{201C}\(short)\u{201D}", breadcrumb(for: s))
        case .runAction(let id):
            guard let a = action(id) else { return nil }
            return (a.title, a.title, [Breadcrumb.root] + (tool(a.toolID).map { [$0.name] } ?? []))
        case .startTimer(let seconds):
            let label = SpokenTime.label(seconds)
            return ("Start a \(label) timer", "\(label) timer started", [Breadcrumb.root, tool("timer")?.name ?? "Timer"])
        case .addToTimer(let seconds):
            let label = SpokenTime.label(seconds)
            return ("Add \(label) to the timer", "\(label) added to the timer", [Breadcrumb.root, tool("timer")?.name ?? "Timer"])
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
    /// Set a setting to a number that isn't one of its options, by setting id, in the setting's own unit.
    case setNumber(String, Double)
    case setText(String, String)
    /// Do something, like pressing a button on a tool's page, by action id.
    case runAction(String)
    /// Seconds.
    case startTimer(TimeInterval)
    case addToTimer(TimeInterval)
}

/// A setting that takes any number in a range.
struct NumberSetting: Equatable {
    enum Unit: Equatable {
        case minutes, seconds, percent, points, rounds, feet, metres

        func label(_ v: Double) -> String {
            let n = v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v)
            switch self {
            case .minutes: return SpokenTime.label(v * 60)
            case .seconds: return v == v.rounded() ? SpokenTime.label(v) : n + " s"
            case .percent: return n + "%"
            case .points: return n + " pt"
            case .rounds: return n + (v == 1 ? " round" : " rounds")
            case .feet: return n + " ft"
            case .metres: return n + " m"
            }
        }
    }
    let range: ClosedRange<Double>
    let unit: Unit
    /// How far "more" or "less" moves it when it isn't on one of the options.
    let step: Double
    let current: Double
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
        let time = SpokenTime.find(in: SpokenTime.tokens(text))?.seconds
        for setting in catalog.settings {
            if case .text = setting.kind { continue }   // see `textCommand`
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
                let value = setting.number.flatMap { Self.value(for: $0, time: time, numbers: numbers) }
                if let value, let number = setting.number,
                   Self.option(options, tokens: tokens, numbers: []) == nil {
                    // Any number in range, as the matching option if there is one. Out of range: no command.
                    if let i = options.firstIndex(where: { Self.leadingNumber($0.label) == value }) {
                        command = .setChoice(setting.id, i)
                    } else if number.range.contains(value) {
                        command = .setNumber(setting.id, value)
                    }
                    if command != nil { score += 2 }
                } else if let pick = Self.option(options, tokens: tokens, numbers: setting.number == nil ? numbers : []) {
                    command = .setChoice(setting.id, pick)
                    score += 2
                } else if ordered, let current, !restSet.isDisjoint(with: Self.upWords) {
                    command = .setChoice(setting.id, min(current + 1, options.count - 1))
                } else if ordered, let current, !restSet.isDisjoint(with: Self.downWords) {
                    command = .setChoice(setting.id, max(current - 1, 0))
                } else if ordered, let n = setting.number, !restSet.isDisjoint(with: Self.upWords) {
                    command = .setNumber(setting.id, min(n.current + n.step, n.range.upperBound))
                } else if ordered, let n = setting.number, !restSet.isDisjoint(with: Self.downWords) {
                    command = .setNumber(setting.id, max(n.current - n.step, n.range.lowerBound))
                } else if off, let none = options.firstIndex(where: { Self.noneLabels.contains($0.label.lowercased()) }) {
                    command = .setChoice(setting.id, none)
                }
            case .text: break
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

    /// The number an option's label starts with ("50 min" → 50).
    static func leadingNumber(_ label: String) -> Double? { words(label).first.flatMap(number) }

    /// The number the text gives for a setting, in the setting's unit.
    private static func value(for n: NumberSetting, time: TimeInterval?, numbers: [Double]) -> Double? {
        switch n.unit {
        case .minutes: return time.map { $0 / 60 } ?? numbers.first
        case .seconds: return time ?? numbers.first
        // "5 m" reads as five minutes, but here it's metres.
        case .metres, .feet: return numbers.first
        case .percent, .points, .rounds: return time == nil ? numbers.first : nil
        }
    }

    // MARK: Timers, text and actions

    private static let negations = Set(["dont", "not", "never"].map(stem))
    private static let timerWords: Set<String> = ["timer", "countdown"]
    private static let startWords = Set(["start", "run", "begin", "new", "create", "another", "give", "remind", "count"].map(stem))
    private static let addWords = Set(["add", "extend", "more", "extra", "plus"].map(stem))

    /// "set a timer for 23 mins", "timer 23", "remind me in 7 minutes", "add 5 minutes to the timer".
    private func timerCommand(_ text: String) -> IslandCommand? {
        guard catalog.tool("timer") != nil else { return nil }
        let tokens = SpokenTime.tokens(text)
        var found = SpokenTime.find(in: tokens)
        if found == nil {
            // "timer 23": a number with no unit is minutes.
            guard let i = tokens.indices.first(where: { SpokenTime.number(tokens, at: $0) != nil }),
                  let n = SpokenTime.number(tokens, at: i) else { return nil }
            found = (n.value * 60, i..<n.next)
        }
        guard let (seconds, range) = found, (1...24 * 3600).contains(seconds) else { return nil }
        let rest = Set(tokens.enumerated().filter { !range.contains($0.offset) }.map { Self.stem($0.element) })
        guard rest.isDisjoint(with: Self.negations) else { return nil }
        // Anything else that means something ("focus timer 40") is about a setting.
        guard rest.subtracting(Self.stopWords).subtracting(Self.timerWords).subtracting(Self.startWords)
            .subtracting(Self.addWords).isEmpty else { return nil }
        let timer = !rest.isDisjoint(with: Self.timerWords)
        if timer, !rest.isDisjoint(with: Self.addWords) { return .addToTimer(seconds) }
        return timer || rest.contains("remind") ? .startTimer(seconds) : nil
    }

    /// "weather in Tokyo", "set prompter script to Hello everyone": one of a text setting's phrases, then the text as typed.
    private func textCommand(_ text: String) -> IslandCommand? {
        var best: (length: Int, command: IslandCommand)?
        for s in catalog.settings {
            guard case .text = s.kind else { continue }
            for phrase in s.phrases where phrase.count > (best?.length ?? 0) {
                let p = NSRegularExpression.escapedPattern(for: phrase).replacingOccurrences(of: " ", with: "\\s+")
                let pattern = "^\\s*(?:please\\s+)?(?:(?:set|change|make)\\s+)?(?:(?:the|my)\\s+)?\(p)(?:\\s+(?:to|is|as)\\b|\\s*[:=])?\\s+(\\S.*?)\\s*$"
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                      let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let r = Range(m.range(at: 1), in: text) else { continue }
                best = (phrase.count, .setText(s.id, String(text[r])))
            }
        }
        return best?.command
    }

    /// "next song", "pause the timer", "learn my face": every word of one of an action's phrases, and nothing else
    /// that means anything.
    private func actionCommand(_ tokens: [String]) -> IslandCommand? {
        let said = Set(tokens)
        guard said.isDisjoint(with: Self.negations) else { return nil }
        var best: (length: Int, id: String)?
        for action in catalog.actions {
            for phrase in action.phrases {
                let words = Set(Self.stems(phrase))
                guard !words.isEmpty, words.isSubset(of: said), words.count > (best?.length ?? 0),
                      said.subtracting(words).subtracting(Self.stopWords).isEmpty,
                      // "turn off" is never a way to say one of these, unless its phrase has those words.
                      said.subtracting(words).isDisjoint(with: Self.switchWords) else { continue }
                best = (words.count, action.id)
            }
        }
        return best.map { .runAction($0.id) }
    }
    private static let switchWords = Set(["off", "on", "disable", "enable", "without", "no"].map(stem))

    // MARK: Parsing

    func parse(_ text: String) -> CommandParse {
        let tokens = Self.stems(text)
        guard !tokens.isEmpty else { return .none }
        if let c = textCommand(text) ?? timerCommand(text) ?? actionCommand(tokens) { return .command(c) }
        // "don't stop the timer": nothing to do, and certainly not the opposite.
        if tokens.contains(where: { $0 == "dont" || $0 == "not" || $0 == "never" }), tokens.contains(where: Self.stopping.contains) {
            return .none
        }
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

    private static let stopping = Set(["stop", "pause", "disable", "cancel", "quit", "kill", "mute"].map(stem))

    // MARK: Searching (the list while typing)

    /// Actions whose title or phrases cover everything typed. Nothing typed: none (they're buttons, not a list to browse).
    func searchActions(_ text: String) -> [CommandCatalog.Action] {
        let q = Self.searchWords(text)
        if q.isEmpty { return [] }
        return catalog.actions.filter { a in ([a.title] + a.phrases).contains { Self.covers(q, Self.words($0)) } }
    }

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
