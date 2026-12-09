import Foundation

/// `Island --compare-taggers`: asks Claude Haiku and Gemini Flash about the same songs and prints a side-by-side
/// table (meme, top GIF search, mood, confidence, time, tokens, searches, and how many GIPHY GIFs pass the filter).
/// Needs both AI keys and the GIPHY key saved in Song GIFs settings. GIPHY answers are cached on disk, so running
/// it again doesn't use up GIPHY's hourly limit. The AI calls are made fresh each run (that's the comparison).
enum TaggerComparison {
    static let songs: [(title: String, artist: String)] = [
        ("Ева", "Винтаж"),
        ("Caramelldansen", "Caramell"),
        ("Renai Circulation", "Kana Hanazawa"),
        ("Espresso", "Sabrina Carpenter"),
        ("LIGHTS OUT!", "angst!"),
        ("MONOLITH", "KXRDELIUS"),
        ("No Pole", "Don Toliver"),
        ("Raindance", "Dave & Tems"),
        ("Blinding Lights", "The Weeknd"),
        ("APT.", "ROSÉ & Bruno Mars"),
    ]

    private struct Row {
        var song: String
        var provider: String
        var meme = "-"
        var query = "-"
        var mood = "-"
        var confidence = "-"
        var seconds = "-"
        var usage = "-"
        var kept = "-"
    }

    /// The shorter list for a one-provider check (`--compare-taggers gemini` / `claude`).
    static let quickSongs: [(title: String, artist: String)] = [
        ("Ева", "Винтаж"), ("Caramelldansen", "Caramell"), ("Espresso", "Sabrina Carpenter"), ("LIGHTS OUT!", "angst!"),
    ]

    /// `only`: run just that provider on the short list. `extra`: more songs (from `--song "Title|Artist"`).
    @MainActor
    static func run(only: TagProviderChoice? = nil, extra: [(title: String, artist: String)] = []) async -> Int32 {
        let choices = only.map { [$0] } ?? [.claude, .gemini]
        var keyed: [(TagProviderChoice, String)] = []
        for c in choices {
            guard let k = c.key else {
                print(only == nil
                      ? "Both AI keys are needed: save a Claude key and a Gemini key in Island → Apps → Song GIFs first."
                      : "The \(c.provider.name) key is needed: save it in Island → Apps → Song GIFs first.")
                return 1
            }
            keyed.append((c, k))
        }
        let list = (only == nil ? songs : quickSongs) + extra
        guard let giphy = UserDefaults.standard.string(forKey: "giphyAPIKey"), !giphy.isEmpty else {
            print("The GIPHY key is needed: save it in Island → Apps → Song GIFs first.")
            return 1
        }
        var rows: [Row] = []
        for song in list {
            for (choice, key) in keyed {
                let provider = choice.provider
                var row = Row(song: "\(song.title) – \(song.artist)", provider: provider.name)
                switch await provider.tag(title: song.title, artist: song.artist, key: key) {
                case .failure(let e):
                    row.meme = "error: \(e.message)"
                case .success(let o):
                    let t = o.tag
                    row.meme = t.hasMeme ? (t.memeName ?? "?") : "none"
                    row.query = t.gifQueries.first ?? t.vibeQueries.first ?? "-"
                    row.mood = "\(t.mood) \(String(format: "%.1f", t.energy))"
                    row.confidence = String(format: "%.2f", t.confidence)
                    row.seconds = String(format: "%.1fs", o.seconds)
                    row.usage = "\(o.inputTokens)/\(o.outputTokens) tok, \(o.searches) srch"
                    row.kept = await survivors(t, song: song, giphyKey: giphy)
                }
                rows.append(row)
                print("· \(row.song) [\(row.provider)] done")
            }
        }
        printTable(rows)
        return 0
    }

    /// How many GIPHY GIFs pass the filter: for a meme, its first search against the meme's name;
    /// otherwise the title search against the song (and its hook).
    @MainActor
    private static func survivors(_ t: SongTag, song: (title: String, artist: String), giphyKey: String) async -> String {
        if t.hasMeme, let q = t.gifQueries.first {
            let core = SongGifs.memeWords(t.memeName ?? q)
            guard case .items(let items) = await cachedFetch(q, key: giphyKey) else { return "GIPHY error" }
            let n = items.filter { SongGifs.memeMatch($0, core) != nil }.count
            return "\(n)/\(items.count) meme"
        }
        let wanted = SongGifs.Wanted(title: song.title, artist: song.artist, hook: t.hook ?? "")
        guard case .items(let items) = await cachedFetch("\(song.title) \(song.artist)", key: giphyKey) else {
            return "GIPHY error"
        }
        let n = items.filter { SongGifs.relevance($0, wanted) != nil }.count
        return "\(n)/\(items.count) title"
    }

    /// GIPHY search, answered from ~/Library/Application Support/Island/giphy-cache when asked before.
    @MainActor
    private static func cachedFetch(_ q: String, key: String) async -> SongGifs.Fetched {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Island/giphy-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = SongGifs.norm(q).replacingOccurrences(of: " ", with: "_").prefix(80)
        let file = dir.appendingPathComponent("\(name).json")
        if let data = try? Data(contentsOf: file),
           let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return .items(items)
        }
        let r = await SongGifs.fetch(q, key: key)
        if case .items(let items) = r, let data = try? JSONSerialization.data(withJSONObject: items) {
            try? data.write(to: file)
        }
        return r
    }

    private static func printTable(_ rows: [Row]) {
        let headers = ["Song", "AI", "Meme", "Top GIF search", "Mood", "Conf", "Time", "Usage", "GIFs kept"]
        let cells = rows.map { [$0.song, $0.provider, $0.meme, $0.query, $0.mood, $0.confidence, $0.seconds, $0.usage, $0.kept] }
        var widths = headers.map(\.count)
        for r in cells { for (i, c) in r.enumerated() { widths[i] = min(36, max(widths[i], c.count)) } }
        func line(_ r: [String]) -> String {
            r.enumerated().map { i, c in
                let s = c.count > widths[i] ? String(c.prefix(widths[i] - 1)) + "…" : c
                return s.padding(toLength: widths[i], withPad: " ", startingAt: 0)
            }.joined(separator: " | ")
        }
        print("")
        print(line(headers))
        print(widths.map { String(repeating: "-", count: $0) }.joined(separator: "-|-"))
        for r in cells { print(line(r)) }
    }
}
