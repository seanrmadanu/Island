import AppKit
import SwiftUI

// MARK: - Model

/// One word with when it's sung, in seconds from the start of the song.
struct LyricWord: Equatable {
    var text: String
    var start: Double
    var end: Double
}

/// One line of lyrics. `words` is empty for a musical break ("♪").
struct LyricLine: Equatable {
    var text: String
    var start: Double
    var end: Double
    var words: [LyricWord]
    var isBreak: Bool { words.isEmpty }
}

struct Lyrics: Equatable {
    var lines: [LyricLine]
    /// True when the source timed every word (LRCLIB's word-synced lyrics). False when only lines were timed and the
    /// word timing is spread over each line by Island.
    var wordSynced: Bool

    /// The line being sung at `t` (the last one that has started), or -1 before the first.
    func lineIndex(at t: Double) -> Int {
        var lo = 0, hi = lines.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }
}

// MARK: - Parsing

enum LyricsParser {
    /// Breaks longer than this between two lines get a "♪" line of their own.
    static let breakGap: Double = 4

    /// LRCLIB's `lyricsfile` (YAML): a `lines:` list, each line with `text`, `start_ms`, `end_ms` and its `words`, each
    /// with `text` and `start_ms` (and sometimes `end_ms`). Only that part of the YAML is read.
    static func lyricsfile(_ yaml: String) -> [LyricLine]? {
        struct Item { var text = ""; var start: Double?; var end: Double? }
        var lines: [(Item, [Item])] = []
        var inLines = false
        for raw in yaml.components(separatedBy: "\n") {
            if !inLines {
                if raw.trimmingCharacters(in: .whitespaces) == "lines:" && !raw.hasPrefix(" ") { inLines = true }
                continue
            }
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let indent = raw.prefix { $0 == " " }.count
            var body = String(raw.dropFirst(indent))
            if indent == 0 && !body.hasPrefix("- ") { break }   // the next top-level key: the lines are over
            var newItem = false
            if body.hasPrefix("- ") { newItem = true; body = String(body.dropFirst(2)) }
            // A list item's own keys sit two spaces in from its dash.
            let level = newItem ? indent : indent - 2
            if newItem {
                if level == 0 { lines.append((Item(), [])) } else if !lines.isEmpty { lines[lines.count - 1].1.append(Item()) }
            }
            guard !lines.isEmpty, let colon = body.firstIndex(of: ":") else { continue }
            let key = String(body[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = scalar(String(body[body.index(after: colon)...]))
            func set(_ item: inout Item) {
                switch key {
                case "text": item.text = value
                case "start_ms": item.start = Double(value).map { $0 / 1000 }
                case "end_ms": item.end = Double(value).map { $0 / 1000 }
                default: break
                }
            }
            if level == 0 { set(&lines[lines.count - 1].0) }
            else if level == 2, !lines[lines.count - 1].1.isEmpty {
                let w = lines[lines.count - 1].1.count - 1
                set(&lines[lines.count - 1].1[w])
            }
        }
        var out: [LyricLine] = []
        for (i, (line, words)) in lines.enumerated() {
            guard let start = line.start ?? words.first?.start else { continue }
            let next = i + 1 < lines.count ? (lines[i + 1].0.start ?? lines[i + 1].1.first?.start) : nil
            let end = line.end ?? next ?? start + 4
            var ws: [LyricWord] = []
            for (j, w) in words.enumerated() {
                let ws0 = w.start ?? start
                let we = w.end ?? (j + 1 < words.count ? words[j + 1].start : nil) ?? end
                ws.append(LyricWord(text: w.text, start: ws0, end: max(ws0, we)))
            }
            let text = line.text.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            if ws.isEmpty { ws = spread(text, start: start, end: end) }
            out.append(LyricLine(text: text, start: start, end: end, words: ws))
        }
        return out.isEmpty ? nil : withBreaks(out)
    }

    /// A YAML scalar: 'single quoted' ('' is a quote), "double quoted" (with \ escapes), or plain.
    static func scalar(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, t.hasPrefix("'"), t.hasSuffix("'") {
            return String(t.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") {
            return String(t.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: " ")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return t
    }

    /// Plain LRC: `[mm:ss.xx] text`, several stamps on a line allowed. Enhanced LRC's `<mm:ss.xx>` word stamps are
    /// used when present; otherwise each line's words are spread over the time it's sung. Empty lines are breaks.
    static func lrc(_ text: String) -> (lines: [LyricLine], wordSynced: Bool)? {
        var stamped: [(Double, String)] = []
        for raw in text.components(separatedBy: .newlines) {
            var rest = Substring(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                if let t = time(rest[rest.index(after: rest.startIndex)..<close]) { times.append(t) }
                rest = rest[rest.index(after: close)...]
            }
            for t in times { stamped.append((t, String(rest))) }
        }
        stamped.sort { $0.0 < $1.0 }
        guard !stamped.isEmpty else { return nil }
        var lines: [LyricLine] = []
        var anyWordStamps = false
        for (i, (start, body)) in stamped.enumerated() {
            let next = i + 1 < stamped.count ? stamped[i + 1].0 : start + 5
            let (plain, words) = wordStamps(body, lineStart: start, lineEnd: next)
            let text = plain.trimmingCharacters(in: .whitespaces)
            if text.isEmpty {
                lines.append(LyricLine(text: "\u{266A}", start: start, end: next, words: []))
                continue
            }
            if !words.isEmpty { anyWordStamps = true }
            let sung = min(next, start + max(1.2, Double(text.count) * 0.085))
            lines.append(LyricLine(text: text, start: start, end: next,
                                   words: words.isEmpty ? spread(text, start: start, end: sung) : words))
        }
        // Drop "♪" lines that sit right before the next line, and repeats.
        var cleaned: [LyricLine] = []
        for (i, l) in lines.enumerated() {
            if l.isBreak {
                if cleaned.last?.isBreak == true { continue }
                if i + 1 < lines.count, lines[i + 1].start - l.start < 2 { continue }
            }
            cleaned.append(l)
        }
        if let first = cleaned.first, !first.isBreak, first.start > 3 {
            cleaned.insert(LyricLine(text: "\u{266A}", start: 0, end: first.start, words: []), at: 0)
        }
        return (cleaned, anyWordStamps)
    }

    /// `<mm:ss.xx>word <mm:ss.xx>word` inside an LRC line: the words with their own times.
    private static func wordStamps(_ body: String, lineStart: Double, lineEnd: Double) -> (String, [LyricWord]) {
        guard body.contains("<") else { return (body, []) }
        var words: [LyricWord] = []
        var plain = ""
        var rest = Substring(body)
        var pending: Double?
        var buffer = ""
        func flush(_ until: Double?) {
            if let p = pending, !buffer.trimmingCharacters(in: .whitespaces).isEmpty {
                words.append(LyricWord(text: buffer, start: p, end: until ?? lineEnd))
            }
            buffer = ""
        }
        while !rest.isEmpty {
            if rest.hasPrefix("<"), let close = rest.firstIndex(of: ">"),
               let t = time(rest[rest.index(after: rest.startIndex)..<close]) {
                flush(t)
                pending = t
                rest = rest[rest.index(after: close)...]
            } else {
                buffer.append(rest.removeFirst())
                plain.append(buffer.last!)
            }
        }
        flush(nil)
        for i in words.indices where i + 1 < words.count { words[i].end = min(words[i].end, words[i + 1].start) }
        return (plain, words)
    }

    /// "mm:ss.xx" or "mm:ss" in seconds.
    static func time(_ s: Substring) -> Double? {
        let parts = s.split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) else { return nil }
        return m * 60 + sec
    }

    /// Spreads a line's words over [start, end] by their length: the fallback when only lines are timed.
    static func spread(_ text: String, start: Double, end: Double) -> [LyricWord] {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return [] }
        let weights = parts.map { Double($0.count) + 1 }
        let total = weights.reduce(0, +)
        var t = start
        return parts.enumerated().map { i, w in
            let d = (end - start) * weights[i] / total
            defer { t += d }
            return LyricWord(text: i == parts.count - 1 ? w : w + " ", start: t, end: t + d)
        }
    }

    /// Adds "♪" lines for long instrumental gaps, and one at the start when the singing begins late.
    static func withBreaks(_ lines: [LyricLine]) -> [LyricLine] {
        var out: [LyricLine] = []
        if let first = lines.first, first.start > 3 {
            out.append(LyricLine(text: "\u{266A}", start: 0, end: first.start, words: []))
        }
        for (i, l) in lines.enumerated() {
            out.append(l)
            if i + 1 < lines.count, lines[i + 1].start - l.end > breakGap {
                out.append(LyricLine(text: "\u{266A}", start: l.end, end: lines[i + 1].start, words: []))
            }
        }
        return out
    }
}

// MARK: - Fetching

/// Lyrics for the playing song, from LRCLIB (lrclib.net: free, no account). Word-synced lyrics when LRCLIB has them
/// (its `lyricsfile`), otherwise line-synced LRC with the words spread over each line. Kept in memory per song.
@MainActor
final class LyricsStore: ObservableObject {
    enum State: Equatable {
        case idle, loading
        case found(Lyrics)
        /// Lyrics exist but have no timing.
        case unsynced
        case missing
        case failed
    }

    @Published private(set) var state: State = .idle
    private var key = ""
    private var cache: [String: State] = [:]

    func load(title: String, artist: String, duration: Double?) {
        let k = "\(title)|\(artist)"
        guard k != key else { return }
        key = k
        if let hit = cache[k] { state = hit; return }
        state = .loading
        Task {
            let result = await Self.fetch(title: title, artist: artist, duration: duration)
            if result != .failed { cache[k] = result }
            if key == k { state = result }
        }
    }

    private static func fetch(title: String, artist: String, duration: Double?) async -> State {
        var get = URLComponents(string: "https://lrclib.net/api/get")!
        get.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)]
        if let duration, duration > 0 { get.queryItems?.append(.init(name: "duration", value: "\(Int(duration.rounded()))")) }
        var failed = false
        if let url = get.url {
            switch await request(url) {
            case .some(.some(let json)): if let s = state(from: json), s != .unsynced { return s }
            case .some(.none): break   // not found
            case .none: failed = true
            }
        }
        // Not found as is: search, with "- Remastered 2011" and "(feat. …)" taken off the title.
        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [.init(name: "track_name", value: cleaned(title)), .init(name: "artist_name", value: artist)]
        guard let url = search.url, let data = await requestData(url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return failed ? .failed : .missing
        }
        let ranked = list.sorted { a, b in
            func score(_ j: [String: Any]) -> Double {
                var s = 0.0
                if (j["lyricsfile"] as? String)?.isEmpty == false { s -= 100 }
                if (j["syncedLyrics"] as? String)?.isEmpty == false { s -= 50 }
                if let duration, let d = j["duration"] as? Double { s += abs(d - duration) }
                return s
            }
            return score(a) < score(b)
        }
        for json in ranked.prefix(5) {
            if let duration, let d = json["duration"] as? Double, abs(d - duration) > 8 { continue }
            if let s = state(from: json), s != .unsynced { return s }
        }
        return list.isEmpty ? .missing : .unsynced
    }

    private static func state(from json: [String: Any]) -> State? {
        if json["instrumental"] as? Bool == true { return .missing }
        if let yaml = json["lyricsfile"] as? String, json["hasWordSync"] as? Bool != false,
           let lines = LyricsParser.lyricsfile(yaml), lines.contains(where: { !$0.isBreak }) {
            return .found(Lyrics(lines: lines, wordSynced: true))
        }
        if let lrc = json["syncedLyrics"] as? String, let parsed = LyricsParser.lrc(lrc) {
            return .found(Lyrics(lines: parsed.lines, wordSynced: parsed.wordSynced))
        }
        if (json["plainLyrics"] as? String)?.isEmpty == false { return .unsynced }
        return nil
    }

    nonisolated static func cleaned(_ title: String) -> String {
        var t = title
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: #"\s*[\(\[](feat|ft|with)[^\)\]]*[\)\]]"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// nil: the request failed; .some(nil): not found; .some(json): found.
    private static func request(_ url: URL) async -> [String: Any]?? {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Island (macOS notch app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return .some(nil) }
        guard http.statusCode == 200 else { return nil }
        return .some(try? JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func requestData(_ url: URL) async -> Data? {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Island (macOS notch app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

// MARK: - View

enum LyricsMetrics {
    /// The lyrics area: three lines on a drum, the middle one big.
    static let height: CGFloat = 118
}

/// The lyrics page: the song on the left, its lyrics on a turning drum on the right. Three lines show; the one being
/// sung is in the middle, bigger, with each word turning green as it's sung.
struct LyricsPage: View {
    @ObservedObject var hub: IslandHub
    @ObservedObject var store: LyricsStore
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var volumes: AppVolumes

    /// AppleScript reports the position a moment after reading it; this makes up for that.
    private static let lead: Double = 0.15

    var body: some View {
        let item = hub.lyricsItem
        HStack(alignment: .center, spacing: 0) {
            songColumn(item)
                .frame(width: HomeLayout.mediaColumn, alignment: .leading)
                .padding(.trailing, HomeLayout.gutter)
            Divider().overlay(Color.white.opacity(0.08))
            drum(item)
                .padding(.leading, HomeLayout.gutter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: LyricsMetrics.height)
        .task(id: "\(item?.track?.title ?? "")|\(item?.track?.artist ?? "")") {
            guard let track = item?.track, !track.title.isEmpty else { return }
            store.load(title: track.title, artist: track.artist, duration: track.duration)
        }
    }

    /// The song as on Home: the artwork as a spinning CD, title, artist, like, previous / play / next and the volume.
    @ViewBuilder private func songColumn(_ item: MediaItem?) -> some View {
        if let item {
            MediaCard(item: item, nowPlaying: nowPlaying, volumes: volumes, onOpenApp: { hub.closeLyrics() }, disc: true)
                .frame(maxHeight: .infinity)
        } else {
            Text("Nothing playing").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                .frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder private func drum(_ item: MediaItem?) -> some View {
        switch store.state {
        case .found(let lyrics):
            if let track = item?.track {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: track.isPlaying != true)) { ctx in
                    let t = (track.position ?? 0) + (track.isPlaying == true ? max(0, ctx.date.timeIntervalSince(track.sampledAt)) : 0)
                        + Self.lead
                    LyricsDrum(lyrics: lyrics, time: t)
                }
            } else {
                message("music.note", "Nothing playing")
            }
        case .loading, .idle: message("text.quote", "Finding lyrics\u{2026}")
        case .unsynced: message("text.quote", "These lyrics aren\u{2019}t synced to the song")
        case .missing: message("text.quote", "No lyrics found for this song")
        case .failed: message("wifi.slash", "Couldn\u{2019}t reach the lyrics service")
        }
    }

    private func message(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.white.opacity(0.4))
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Lines on a cylinder: the current one faces you, the ones before and after tilt away above and below it. When the
/// next line starts, the drum turns to it.
struct LyricsDrum: View {
    let lyrics: Lyrics
    let time: Double

    static let green = Color(red: 0.12, green: 0.84, blue: 0.38)

    var body: some View {
        let current = lyrics.lineIndex(at: time)
        let lo = max(0, current - 2), hi = min(lyrics.lines.count - 1, current + 2)
        ZStack {
            if current < 0 {
                // Before the first line: a note in the middle, the first line coming up underneath.
                line(LyricLine(text: "\u{266A}", start: 0, end: 0, words: []), isCurrent: true)
                    .modifier(DrumTurn(offset: 0))
            }
            if lo <= hi {
                ForEach(lo...hi, id: \.self) { i in
                    line(lyrics.lines[i], isCurrent: i == current)
                        .modifier(DrumTurn(offset: Double(i - current)))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.spring(response: 0.55, dampingFraction: 0.86), value: current)
    }

    @ViewBuilder private func line(_ l: LyricLine, isCurrent: Bool) -> some View {
        Group {
            if isCurrent && !l.isBreak {
                l.words.reduce(Text("")) { text, w in
                    let sung = time >= w.start
                    return text + Text(w.text).foregroundColor(sung ? Self.green : .white.opacity(0.92))
                }
            } else {
                Text(l.text).foregroundColor(.white.opacity(isCurrent ? 0.92 : 0.6))
            }
        }
        .font(.system(size: 20, weight: .bold, design: .rounded))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }
}

/// Places a line on the drum `offset` lines from the front: up or down the curve, tilted away, smaller and fainter.
/// Animatable, so the drum turns smoothly from one line to the next.
private struct DrumTurn: ViewModifier, Animatable {
    var offset: Double
    var animatableData: Double {
        get { offset }
        set { offset = newValue }
    }

    /// Degrees of the drum between two lines, and its radius in points.
    private static let step = 34.0
    private static let radius: CGFloat = 66

    func body(content: Content) -> some View {
        let angle = max(-89, min(89, offset * Self.step))
        let r = angle * .pi / 180
        let near = min(1, abs(offset))
        content
            .scaleEffect(1 - 0.3 * near)
            .rotation3DEffect(.degrees(-angle), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .offset(y: CGFloat(sin(r)) * Self.radius)
            // The middle line and its two neighbours show; anything further round the drum fades out.
            .opacity(abs(offset) <= 1 ? 1 - 0.25 * near : max(0, 0.75 * (1.6 - abs(offset)) / 0.6))
    }
}
