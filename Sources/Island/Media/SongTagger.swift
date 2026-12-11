import Foundation

/// What an AI model says about a song, used to pick its GIFs: a known meme dance (if any), its mood,
/// and search phrases for GIPHY. One call per song, then cached on disk.
struct SongTag: Codable, Equatable {
    var hasMeme: Bool
    var memeName: String?
    /// GIPHY searches for the meme, best first ("dante devil may cry dance").
    var gifQueries: [String]
    /// hype, happy, chill, sad, dark or romantic.
    var mood: String
    /// 0 calm ... 1 intense.
    var energy: Double
    /// Anime-dance searches that fit the mood ("anime girl happy dance").
    var vibeQueries: [String]
    /// The lyric people quote, if there is one.
    var hook: String?
    /// How sure the model is (0...1). Low means it's guessing.
    var confidence: Double
    /// When this was asked, so "no meme" answers can be re-checked later.
    var checked = Date()
    /// Where the song is from: anime, movie, tv, game or none. nil on answers saved before this was asked.
    var sourceType: String? = nil
    /// "Black Clover", "Tron: Legacy".
    var sourceTitle: String? = nil
    /// "opening 3", "soundtrack".
    var sourceDetail: String? = nil
    /// GIPHY searches for the work ("black clover asta", "tron light cycle").
    var sourceQueries: [String]? = nil
    var sourceConfidence: Double? = nil
    /// What the song makes a listener picture: a setting ("night club"), what you'd see ("laser lights", "strobe"),
    /// feelings ("euphoric"), and GIPHY searches of anime characters dancing there. nil on answers saved before
    /// this was asked.
    var scene: String? = nil
    var visuals: [String]? = nil
    var vibeWords: [String]? = nil
    var sceneQueries: [String]? = nil
    /// The model that answered ("gemini-flash-lite-latest"); nil on answers saved before this was kept.
    var model: String? = nil

    /// Answered by the small fallback model (or not known): worth asking a bigger model again later.
    var fromSmallModel: Bool { model.map { $0.contains("lite") } ?? true }

    /// A work the song really belongs to, sure enough to show its GIFs.
    var hasSource: Bool {
        guard let type = sourceType, type != "none", let t = sourceTitle, !t.isEmpty else { return false }
        return (sourceConfidence ?? 0) >= 0.6
    }
}

enum SongTagError: Error {
    case badKey, limit, failed(String)

    var message: String {
        switch self {
        case .badKey: return "The AI key wasn\u{2019}t accepted."
        case .limit: return "The AI key\u{2019}s free limit was reached. Try again later."
        case .failed(let why): return why
        }
    }
}

/// One answer plus what it cost, for the log and the comparison table.
struct TagOutcome {
    var tag: SongTag
    var inputTokens = 0
    var outputTokens = 0
    var searches = 0
    var seconds: Double = 0
    /// The exact model that answered ("gemini-3.5-flash").
    var model = ""
}

/// Any model that can answer the song question: Claude (Haiku) or Gemini (Flash). Others can slot in later.
protocol SongTagProvider {
    var name: String { get }
    func tag(title: String, artist: String, key: String) async -> Result<TagOutcome, SongTagError>
}

/// The providers Island knows, as picked in Song GIFs settings.
enum TagProviderChoice: String, CaseIterable, Identifiable {
    case claude, gemini
    var id: String { rawValue }
    var label: String { self == .claude ? "Claude Haiku" : "Gemini Flash" }
    var keyName: String { self == .claude ? "claudeAPIKey" : "geminiAPIKey" }
    var provider: SongTagProvider { self == .claude ? ClaudeTagger() : GeminiTagger() }
    static let settingName = "songTagProvider"
    static var current: TagProviderChoice {
        TagProviderChoice(rawValue: UserDefaults.standard.string(forKey: settingName) ?? "") ?? .claude
    }
    /// The saved key for this provider, or nil.
    var key: String? {
        Secrets.get(keyName)
    }
}

enum SongTagPrompt {
    static let system = """
    You are a pop-culture and internet-meme expert. Given a song, say whether it is famously tied to a specific \
    viral dance or meme (an anime, cartoon, video-game or animated character dance, or a well-known TikTok/Reels \
    dance) and describe its mood.
    If web search is available, search "<title> <artist> meme" and "<title> <artist> movie scene" first. Many songs \
    are famous for one scene in a movie, show, anime or game (a dance, a lip-sync, an ending): think about that \
    before answering source_type, and name it when you know it.

    Rules:
    - has_meme is true ONLY for a well-known meme tied to this exact track or its viral remix (examples: \
    "Ева" / "Lonely Lonely" by Vintage -> Dante (Devil May Cry) dance; "Renai Circulation" -> Nadeko Sengoku dance; \
    "Caramelldansen" -> Caramelldansen anime dance). If unsure, has_meme is false. Never invent a connection.
    - Prefer animated / anime / cartoon / game-character dances over real people.
    - gif_queries: 2-4 short GIPHY search phrases for the meme, best first (e.g. "dante devil may cry dance"). \
    Empty when has_meme is false.
    - mood: exactly one of hype, happy, chill, sad, dark, romantic. energy: 0 to 1.
    - vibe_queries: 2-3 short GIPHY phrases for anime dance GIFs that fit the mood (e.g. "anime girl happy dance").
    - hook: the lyric line people quote from the song, or null.
    - confidence: 0 to 1, how sure you are about has_meme and meme_name.
    - source_type: anime, movie, tv, game or none. Name a source ONLY if the song was written for that work or \
    featured prominently in it (opening, ending, soundtrack, a famous scene). Examples: "Haruka Mirai" by Kankaku \
    Piero -> anime "Black Clover" (opening 3); "End of Line" by Daft Punk -> movie "Tron: Legacy" (soundtrack). \
    A song that was merely used in a few TikToks or an ad is "none". If unsure, "none".
    - source_title: the work's usual English title, or null. source_detail: e.g. "opening 3", "soundtrack", or null.
    - source_gif_queries: 2-3 short GIPHY phrases for that work's characters or scenes (e.g. "black clover asta", \
    "tron legacy", "tron light cycle"). Empty when source_type is none.
    - source_confidence: 0 to 1, how sure you are about the source.
    - When you listen to this song, what setting and visuals does it bring to mind? scene: the one short setting a \
    listener would picture (e.g. "night club", "rainy city at night", "beach sunset", "street race", "bedroom late \
    night", "festival crowd"). Example: "Faux Armour" by Fourier -> "night club" with "laser lights".
    - visuals: 2-4 short visual motifs of that scene (e.g. "laser lights", "neon", "strobe", "smoke", "rain on window").
    - vibe_words: 2-3 single words for the feeling (e.g. "euphoric", "hazy", "aggressive").
    - scene_gif_queries: 3-4 short GIPHY phrases of anime characters dancing in that scene (e.g. "anime girl \
    dancing club lights", "anime rave dance", "anime dance neon"). Every one must include "dance" or "dancing".

    Your final reply must be ONLY one JSON object: no prose, no markdown, no code fences:
    {"has_meme": bool, "meme_name": string|null, "gif_queries": [string], "mood": string, "energy": number, \
    "vibe_queries": [string], "hook": string|null, "confidence": number, "source_type": string, \
    "source_title": string|null, "source_detail": string|null, "source_gif_queries": [string], \
    "source_confidence": number, "scene": string, "visuals": [string], "vibe_words": [string], \
    "scene_gif_queries": [string]}
    """

    static func user(title: String, artist: String) -> String {
        "Song: \"\(title)\"" + (artist.isEmpty ? "" : " by \(artist)")
    }

    /// Pulls the JSON object out of the model's reply (it may wrap it in text or a code fence).
    static func parse(_ reply: String) -> SongTag? {
        // The last {...} in the reply (any earlier text or fences are ignored).
        guard let end = reply.lastIndex(of: "}") else { return nil }
        var depth = 0
        var start: String.Index?
        var i = end
        while true {
            let c = reply[i]
            if c == "}" { depth += 1 } else if c == "{" { depth -= 1; if depth == 0 { start = i; break } }
            if i == reply.startIndex { break }
            i = reply.index(before: i)
        }
        guard let start, let data = String(reply[start...end]).data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func strings(_ k: String) -> [String] {
            ((j[k] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        func number(_ k: String) -> Double { (j[k] as? NSNumber)?.doubleValue ?? 0 }
        func text(_ k: String) -> String? {
            guard let s = (j[k] as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
                  s.lowercased() != "null" else { return nil }
            return s
        }
        let moods: Set<String> = ["hype", "happy", "chill", "sad", "dark", "romantic"]
        let mood = (text("mood") ?? "").lowercased()
        let hasMeme = (j["has_meme"] as? Bool) ?? false
        let kinds: Set<String> = ["anime", "movie", "tv", "game"]
        var kind = (text("source_type") ?? "none").lowercased()
        let sourceTitle = text("source_title")
        if !kinds.contains(kind) || sourceTitle == nil { kind = "none" }
        var tag = SongTag(hasMeme: hasMeme,
                       memeName: hasMeme ? text("meme_name") : nil,
                       gifQueries: hasMeme ? Array(strings("gif_queries").prefix(4)) : [],
                       mood: moods.contains(mood) ? mood : "happy",
                       energy: min(1, max(0, number("energy"))),
                       vibeQueries: Array(strings("vibe_queries").prefix(3)),
                       hook: text("hook"),
                       confidence: min(1, max(0, number("confidence"))))
        tag.sourceType = kind
        tag.scene = text("scene") ?? ""
        tag.visuals = Array(strings("visuals").prefix(4))
        tag.vibeWords = Array(strings("vibe_words").prefix(3))
        tag.sceneQueries = Array(strings("scene_gif_queries").prefix(4))
        if kind != "none" {
            tag.sourceTitle = sourceTitle
            tag.sourceDetail = text("source_detail")
            tag.sourceQueries = Array(strings("source_gif_queries").prefix(3))
            tag.sourceConfidence = min(1, max(0, number("source_confidence")))
        }
        return tag
    }
}

/// Google Gemini (Flash) with Google Search grounding, so it knows recent trends too.
/// The free tier may refuse grounding (429); then it asks again without search and stops asking for search this run.
struct GeminiTagger: SongTagProvider {
    let name = "Gemini Flash"
    /// Tried in order: the always-current Flash alias, then fixed versions. A model that's gone (404)
    /// or busy (503) moves on to the next one.
    private static let models = ["gemini-flash-latest", "gemini-3.5-flash", "gemini-3.8-flash", "gemini-3.7-flash", "gemini-flash-lite-latest"]
    /// Models whose free web-search quota is used up (each model has its own), until when.
    @MainActor private static var searchRefusedUntil: [String: Date] = [:]
    /// The model that answered last time goes first; a model that was busy (503) is skipped for 10 minutes.
    @MainActor private static var preferred: String?
    @MainActor private static var busyUntil: [String: Date] = [:]

    @MainActor private static func order() -> [String] {
        let now = Date()
        var list = models.filter { (busyUntil[$0] ?? .distantPast) < now }
        if let p = preferred, let i = list.firstIndex(of: p) { list.remove(at: i); list.insert(p, at: 0) }
        return list.isEmpty ? models : list
    }

    func tag(title: String, artist: String, key: String) async -> Result<TagOutcome, SongTagError> {
        var last = SongTagError.failed("Couldn\u{2019}t reach the AI.")
        for model in await Self.order() {
            var search = await (Self.searchRefusedUntil[model] ?? .distantPast) < Date()
            var r = await ask(model: model, title: title, artist: artist, key: key, search: search)
            if case .failure(.limit) = r, search {          // grounding quota: stop asking for search, retry without
                await MainActor.run { Self.searchRefusedUntil[model] = Date().addingTimeInterval(6 * 3600) }
                search = false
                r = await ask(model: model, title: title, artist: artist, key: key, search: false)
            }
            if case .failure(.limit) = r {                  // this model's free quota is used up: each model has its own
                await MainActor.run { Self.busyUntil[model] = Date().addingTimeInterval(1800) }
                last = .limit
                continue
            }
            switch r {
            case .success(var o):
                await MainActor.run { Self.preferred = model }
                o.model = model
                return .success(o)
            case .failure(.failed(let why)) where why == "404" || why == "503":
                await MainActor.run { Self.busyUntil[model] = Date().addingTimeInterval(why == "503" ? 600 : 86_400) }
                last = .failed(why == "503" ? "Gemini is busy right now. Try again later." : "No Gemini Flash model was available.")
                continue
            case .failure(.badKey): return .failure(.badKey)
            case .failure(let e):
                // Timed out or an unreadable answer: the next (usually faster) model gets a turn.
                last = e
                continue
            }
        }
        return .failure(last)
    }

    private func ask(model: String, title: String, artist: String, key: String, search: Bool) async -> Result<TagOutcome, SongTagError> {
        let started = Date()
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")
        else { return .failure(.failed("Bad AI address.")) }
        // 15 s per model: the GIF row doesn't wait for this (title and mood GIFs show first), it only upgrades later.
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")     // in a header, never in the URL
        var body: [String: Any] = [
            "systemInstruction": ["parts": [["text": SongTagPrompt.system]]],
            "contents": [["role": "user", "parts": [["text": SongTagPrompt.user(title: title, artist: artist)]]]],
            "generationConfig": ["temperature": 0.1],
        ]
        if search { body["tools"] = [["google_search": [String: Any]()]] }
        else { body["generationConfig"] = ["temperature": 0.1, "responseMimeType": "application/json"] }   // JSON mode (not allowed with search)
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if ProcessInfo.processInfo.environment["ISLAND_TAG_DEBUG"] != nil {
                FileHandle.standardError.write("Gemini \(model) search=\(search) status=\(status) \(String(data: data.prefix(2500), encoding: .utf8) ?? "")\n".data(using: .utf8)!)
            }
            if status == 404 { return .failure(.failed("404")) }
            if status == 503 || status == 500 { return .failure(.failed("503")) }
            if status == 401 || status == 403 { return .failure(.badKey) }
            if status == 429 { return .failure(.limit) }
            if status == 400, String(data: data, encoding: .utf8)?.contains("API_KEY") == true { return .failure(.badKey) }
            guard status == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else {
                return .failure(.failed("The AI sent an unexpected answer (\(status))."))
            }
            let text = parts.compactMap { $0["text"] as? String }.joined()
            guard let tag = SongTagPrompt.parse(text) else {
                let finish = candidates.first?["finishReason"] as? String ?? "?"
                NSLog("SongGifs AI (Gemini %@): unreadable answer (finish %@): %@", model, finish, String(text.prefix(400)))
                return .failure(.failed("The AI\u{2019}s answer couldn\u{2019}t be read."))
            }
            let usage = json["usageMetadata"] as? [String: Any] ?? [:]
            let grounding = candidates.first?["groundingMetadata"] as? [String: Any]
            return .success(TagOutcome(tag: tag,
                                       inputTokens: (usage["promptTokenCount"] as? Int) ?? 0,
                                       outputTokens: ((usage["candidatesTokenCount"] as? Int) ?? 0)
                                           + ((usage["thoughtsTokenCount"] as? Int) ?? 0),
                                       searches: (grounding?["webSearchQueries"] as? [Any])?.count ?? 0,
                                       seconds: Date().timeIntervalSince(started)))
        } catch {
            return .failure(.failed("Couldn\u{2019}t reach the AI."))
        }
    }
}

/// Claude Haiku over the Messages API (raw HTTP: Swift has no official SDK), with web search for recent trends.
struct ClaudeTagger: SongTagProvider {
    let name = "Claude Haiku"
    private static let model = "claude-haiku-5-5"

    func tag(title: String, artist: String, key: String) async -> Result<TagOutcome, SongTagError> {
        let started = Date()
        var messages: [[String: Any]] = [["role": "user", "content": SongTagPrompt.user(title: title, artist: artist)]]
        var outcome = TagOutcome(tag: SongTag(hasMeme: false, gifQueries: [], mood: "happy", energy: 0.5,
                                              vibeQueries: [], confidence: 0))
        outcome.model = Self.model
        // At most one resume if the server pauses a long search turn.
        for _ in 0..<2 {
            let body: [String: Any] = [
                "model": Self.model,
                "max_tokens": 2048,
                "output_config": ["effort": "low"],
                "system": SongTagPrompt.system,
                "tools": [["type": "web_search_20250305", "name": "web_search", "max_uses": 2]],
                "messages": messages,
            ]
            guard let url = URL(string: "https://api.anthropic.com/v1/messages") else { break }
            var req = URLRequest(url: url, timeoutInterval: 45)
            req.httpMethod = "POST"
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            let json: [String: Any]
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 || status == 403 { return .failure(.badKey) }
                if status == 429 || status == 529 { return .failure(.limit) }
                guard status == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return .failure(.failed("The AI sent an unexpected answer (\(status))."))
                }
                json = j
            } catch {
                return .failure(.failed("Couldn\u{2019}t reach the AI."))
            }
            let usage = json["usage"] as? [String: Any] ?? [:]
            outcome.inputTokens += (usage["input_tokens"] as? Int) ?? 0
            outcome.outputTokens += (usage["output_tokens"] as? Int) ?? 0
            outcome.searches += ((usage["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int) ?? 0
            let content = json["content"] as? [[String: Any]] ?? []
            switch json["stop_reason"] as? String {
            case "refusal":
                // Declined: treat it as "no meme" (still a real answer, so it's cached).
                outcome.seconds = Date().timeIntervalSince(started)
                return .success(outcome)
            case "max_tokens":
                return .failure(.failed("The AI\u{2019}s answer was cut off."))
            case "pause_turn":
                // Send the same conversation back with its partial answer; the server carries on.
                messages = [messages[0], ["role": "assistant", "content": content]]
                continue
            default:
                // Only the text blocks: search results and thinking are skipped.
                let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
                guard let tag = SongTagPrompt.parse(text) else {
                    return .failure(.failed("The AI\u{2019}s answer couldn\u{2019}t be read."))
                }
                outcome.tag = tag
                outcome.seconds = Date().timeIntervalSince(started)
                return .success(outcome)
            }
        }
        return .failure(.failed("The AI didn\u{2019}t finish."))
    }
}

/// Saved AI answers, one per song, in ~/Library/Application Support/Island/song-tags.json.
/// A meme answer is kept for good; a "no meme" answer is asked again after 14 days, in case the song went viral.
@MainActor
final class SongTagStore {
    static let shared = SongTagStore()
    private var entries: [String: SongTag] = [:]
    private let file: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Island", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("song-tags.json")
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: SongTag].self, from: data) {
            entries = saved
        }
    }

    static func key(title: String, artist: String) -> String {
        "\(SongGifs.norm(title))|\(SongGifs.norm(artist))"
    }

    func tag(for key: String) -> SongTag? {
        guard let t = entries[key] else { return nil }
        if !t.hasMeme, Date().timeIntervalSince(t.checked) > 14 * 86_400 { return nil }
        return t
    }

    /// Saved before the AI was asked where songs are from, or what they make you picture: asked again once, the
    /// next time the song plays.
    func needsSourceCheck(_ key: String) -> Bool {
        guard let t = entries[key] else { return false }
        // The bigger models only answer about 20 songs a day on Gemini's free tier, so most songs get the small
        // model. Those answers are asked again (at most twice a day, when the song plays) until a bigger one answers.
        let smallAndOld = t.fromSmallModel && Date().timeIntervalSince(t.checked) > 12 * 3600
        return t.sourceType == nil || t.sceneQueries == nil || smallAndOld
    }

    private var inflight: [String: Task<Result<TagOutcome, SongTagError>, Never>] = [:]

    /// Asks the provider, but never twice at once for the same song: a second caller waits for the first answer.
    func ask(_ provider: SongTagProvider, key: String, title: String, artist: String,
             apiKey: String) async -> Result<TagOutcome, SongTagError> {
        if let running = inflight[key] { return await running.value }
        let t = Task { await provider.tag(title: title, artist: artist, key: apiKey) }
        inflight[key] = t
        let r = await t.value
        inflight[key] = nil
        guard case .success(var o) = r else { return r }
        o.tag.model = o.model.isEmpty ? nil : o.model
        o.tag = Self.merge(new: o.tag, old: entries[key])
        save(o.tag, for: key)
        return .success(o)
    }

    /// A small model's new answer doesn't throw away a meme or source an earlier answer found: the small model
    /// often forgets them from one ask to the next.
    static func merge(new: SongTag, old: SongTag?) -> SongTag {
        guard let old, new.fromSmallModel else { return new }
        var t = new
        if old.hasMeme && old.confidence >= 0.5 && !(new.hasMeme && new.confidence >= 0.5) {
            t.hasMeme = true; t.memeName = old.memeName; t.gifQueries = old.gifQueries; t.confidence = old.confidence
        }
        if old.hasSource && !new.hasSource {
            t.sourceType = old.sourceType; t.sourceTitle = old.sourceTitle; t.sourceDetail = old.sourceDetail
            t.sourceQueries = old.sourceQueries; t.sourceConfidence = old.sourceConfidence
        }
        return t
    }

    func save(_ tag: SongTag, for key: String) {
        entries[key] = tag
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
    }
}
