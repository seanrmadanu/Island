import AppKit
import SwiftUI

/// GIFs that go with the song playing now, shown under the music list. Found with GIPHY's search
/// ("<song> <artist> dance", then just the song and artist). GIPHY needs a free API key, which
/// is pasted into this tool's settings and kept in this Mac's preferences.
@MainActor
final class SongGifs: ObservableObject, IslandTool {
    struct Gif: Identifiable, Equatable, Codable {
        let id: String
        let url: URL
        /// A single still frame (a few KB) shown while the animated GIF downloads.
        let still: URL?
        /// Width divided by height, so each GIF keeps its shape in the row.
        let aspect: CGFloat
        /// When GIPHY last listed it as trending; nil if it never trended. Optional so favourites saved
        /// before this field existed still load.
        var trending: Date? = nil
        /// The GIF's page on GIPHY (not the media file). Optional so older saved favourites still load.
        var page: URL? = nil
        /// "klipy" for GIFs from KLIPY; nil (older favourites) or "giphy" for GIPHY.
        var source: String? = nil
        /// The GIF's title and which search found it (meme, title, mood), for the log.
        var title: String? = nil
        var tier: String? = nil

        /// Where "Open on …" goes: the page the source gave us, or GIPHY's standard page for this id.
        var pageURL: URL { page ?? URL(string: "https://giphy.com/gifs/\(id)")! }
        /// The site's name for the "Open on …" button.
        var sourceName: String { source == "klipy" ? "KLIPY" : "GIPHY" }
    }

    let id = "song-gifs"
    let name = "Song GIFs"
    let symbol = "sparkles.tv"
    let tint = Color.pink

    @Published private(set) var gifs: [Gif] = []
    @Published private(set) var query: String?
    @Published private(set) var problem: String?
    /// True once every search for the current song came back empty.
    @Published private(set) var nothingFound = false
    @Published private(set) var enabled: Bool
    @Published private(set) var hasKey: Bool
    /// Optional AI key (Gemini). With it, each new song is described once by the AI (meme dance, mood, searches).
    @Published private(set) var hasAIKey: Bool
    @Published private(set) var aiProblem: String?

    private static let keyName = "giphyAPIKey"
    /// Each song's GIFs, sorted into the groups the row deals from (see GifMix).
    private var groupCache: [String: GifGroups] = [:]
    private var rotation: Task<Void, Never>?
    private static let enabledName = "songGifsEnabled"
    private var task: Task<Void, Never>?
    private var cache: [String: [Gif]] = [:]

    /// Hearted GIFs per song (keyed like the search, "<title> <artist>"). They show first next time.
    @Published private(set) var favorites: [String: [Gif]] = [:]
    /// The GIF shown big over the island after a click.
    @Published var preview: Gif?
    private static let favoritesName = "songGifFavorites"

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledName) as? Bool ?? true
        hasKey = Secrets.has(Self.keyName)
        hasAIKey = TagProviderChoice.current.key != nil
        if let data = d.data(forKey: Self.favoritesName),
           let saved = try? JSONDecoder().decode([String: [Gif]].self, from: data) {
            favorites = saved
        }
    }

    func isFavorite(_ g: Gif) -> Bool {
        guard let q = query else { return false }
        return favorites[q]?.contains { $0.id == g.id } ?? false
    }

    /// Hearts or un-hearts a GIF for the song playing now.
    func toggleFavorite(_ g: Gif) {
        guard let q = query else { return }
        var list = favorites[q] ?? []
        if let i = list.firstIndex(where: { $0.id == g.id }) {
            list.remove(at: i)
        } else {
            list.insert(g, at: 0)
            hub?.notify(toolID: id, text: "Favourited a GIF for \(lastTitle.isEmpty ? "this song" : lastTitle)")
        }
        favorites[q] = list.isEmpty ? nil : list
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: Self.favoritesName)
        }
    }

    /// The song's favorites first, then the search results without repeats.
    private func withFavorites(_ list: [Gif], for q: String) -> [Gif] {
        let favs = favorites[q] ?? []
        let ids = Set(favs.map(\.id))
        return Array((favs + list.filter { !ids.contains($0.id) }).prefix(SongGifRow.maxShown))   // favourites count toward the 3
    }

    var statusLine: String {
        if !hasKey { return "Needs a key" }
        return enabled ? "On" : "Off"
    }

    /// Whether the GIF row takes room in the island.
    var showsRow: Bool { enabled && hasKey }

    private weak var hub: IslandHub?

    func start(hub: IslandHub) { self.hub = hub }
    func stop() { task?.cancel(); rotation?.cancel() }

    func makeSettingsView() -> AnyView { AnyView(SongGifsSettings(tool: self)) }

    var isOn: Bool { enabled }
    func setOn(_ on: Bool) { setEnabled(on) }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledName)
        if !on { gifs = [] }
    }

    func setKey(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        Secrets.set(Self.keyName, k)
        hasKey = !k.isEmpty
        cache = [:]
        problem = nil
        let q = query
        query = nil
        if let q { lookUp(q, title: lastTitle, artist: lastArtist, latin: lastLatin) }
    }

    /// Which AI describes songs (Claude Haiku or Gemini Flash).
    var aiProvider: TagProviderChoice { TagProviderChoice.current }

    func setAIProvider(_ p: TagProviderChoice) {
        UserDefaults.standard.set(p.rawValue, forKey: TagProviderChoice.settingName)
        objectWillChange.send()
        setAIKey(nil, for: p)
    }

    func hasKey(for p: TagProviderChoice) -> Bool { p.key != nil }

    /// Saves a provider's key (nil keeps the saved one) and searches again.
    func setAIKey(_ key: String?, for p: TagProviderChoice) {
        if let key {
            Secrets.set(p.keyName, key)
        }
        hasAIKey = TagProviderChoice.current.key != nil
        aiProblem = nil
        cache = [:]
        groupCache = [:]
        let q = query
        query = nil
        if let q { lookUp(q, title: lastTitle, artist: lastArtist, latin: lastLatin) }
    }

    /// Called when the song playing changes, whether the island is open or closed.
    func show(title: String?, artist: String?) {
        guard showsRow, let title, !title.isEmpty else {
            task?.cancel()
            rotation?.cancel()
            query = nil
            gifs = []
            return
        }
        let t = Self.clean(title)
        let a = artist.map(Self.clean) ?? ""
        let q = [t, a].filter { !$0.isEmpty }.joined(separator: " ")
        // Non-Latin titles (e.g. "Ева") match far more GIFs written in Latin letters ("Eva").
        var latin: String?
        if Self.hasNonLatin(q) {
            let l = [Self.latin(t), Self.latin(a)].filter { !$0.isEmpty }.joined(separator: " ")
            if !l.isEmpty, l != q { latin = l }
        }
        lookUp(q, title: t, artist: a, latin: latin)
    }

    private var lastTitle = ""
    private var lastArtist = ""
    private var lastLatin: String?
    /// Lyric hook per song ("" when there are no lyrics), so lyrics are fetched once per song.
    private var hooks: [String: String] = [:]

    private func lookUp(_ q: String, title: String, artist rawArtist: String, latin: String?) {
        guard q != query else { return }
        query = q
        lastTitle = title
        lastArtist = rawArtist
        lastLatin = latin
        let artist = Self.hasNonLatin(rawArtist) ? Self.latin(rawArtist) : rawArtist
        nothingFound = false
        preview = nil
        rotation?.cancel()
        // Favorites show right away, before the search comes back.
        let favs = favorites[q] ?? []
        gifs = Array(favs.prefix(SongGifRow.maxShown))
        AnimatedGif.prefetch(Array(favs.prefix(SongGifRow.maxShown)))
        if let hit = groupCache[q] { apply(q, groups: hit); return }
        task?.cancel()
        guard let key = Secrets.get(Self.keyName) else { return }
        let knownHook = hooks[q]
        task = Task { [weak self] in
            // Relevance comes first: a GIF is kept only if its title, uploader or link names this song (or
            // its lyric hook, or the artist with a dance/edit). Fewer GIFs, or none, beats unrelated ones.
            let song = latin.map { _ in Self.latin(title) } ?? title
            // With an AI key, the AI describes the song first and the search follows its lead.
            let choice = TagProviderChoice.current
            if let aiKey = choice.key {
                await self?.aiLookUp(q, title: title, artist: artist, song: song, giphyKey: key,
                                     provider: choice.provider, aiKey: aiKey)
                return
            }
            var wanted = Wanted(title: title, artist: artist, hook: "")
            var picked: [String: Pick] = [:]
            var rejected = 0
            var failure: String?
            var order = 0
            func run(_ queries: [String]) async {
                for w in queries where !w.trimmingCharacters(in: .whitespaces).isEmpty {
                    guard !Task.isCancelled, failure == nil, !Self.enough(picked) else { return }
                    switch await Self.fetch(w, key: key) {
                    case .failure(let why): failure = why
                    case .items(let items):
                        for item in items {
                            order += 1
                            guard let id = item["id"] as? String, picked[id] == nil else { continue }
                            guard let score = Self.relevance(item, wanted), let gif = Self.makeGif(item) else {
                                rejected += 1; continue
                            }
                            picked[id] = Pick(gif: gif, title: item["title"] as? String ?? "", score: score,
                                              animation: Self.animationScore(item), order: order)
                        }
                    }
                }
            }
            var queries = ["\(song) \(artist)", "\(song) dance", song]
            if latin != nil { queries.append(title) }     // GIPHY sometimes tags the original spelling too
            await run(queries)
            // Not enough yet: try the song's lyric hook (meme dances are often tagged with it, not the title).
            if !Self.enough(picked), failure == nil, !Task.isCancelled {
                var hook = knownHook
                if hook == nil {
                    hook = await Self.lyricHook(title: title, artist: rawArtist) ?? ""
                    guard !Task.isCancelled else { return }
                    self?.hooks[q] = hook
                }
                if let hook, !hook.isEmpty {
                    wanted.hook = hook
                    await run(["\(hook) dance", hook])
                }
            }
            // Nothing from GIPHY passed the filter: one try on KLIPY with the title search.
            if picked.isEmpty, !Task.isCancelled, let r = await GifSearch.fromKlipy("\(song) \(artist)") {
                if case .items(let items) = r {
                    for item in items {
                        order += 1
                        guard let id = item["id"] as? String, picked[id] == nil,
                              let score = Self.relevance(item, wanted), let gif = Self.makeGif(item) else { continue }
                        picked[id] = Pick(gif: gif, title: item["title"] as? String ?? "", score: score,
                                          animation: Self.animationScore(item), order: order)
                    }
                }
            }
            guard !Task.isCancelled, let self, self.query == q else { return }
            let best = Self.rank(Array(picked.values))
            NSLog("SongGifs: \(title) – \(artist): kept \(best.map(\.title)), rejected \(rejected)")
            if let failure, best.isEmpty {
                self.gifs = Array((self.favorites[q] ?? []).prefix(SongGifRow.maxShown))
                self.problem = failure
                self.nothingFound = false
                return
            }
            let list = best.map(\.gif)
            self.cache[q] = list
            self.groupCache[q] = GifGroups(other: list)
            AnimatedGif.prefetch(list)
            self.gifs = self.withFavorites(list, for: q)
            self.problem = nil
            self.nothingFound = self.gifs.isEmpty
        }
    }

    enum Fetched { case items([[String: Any]]), failure(String) }

    // MARK: AI-guided search

    /// Used for the mood GIFs until the AI has described the song (or when it can't).
    static let genericVibe = "anime dance"

    /// With an AI key. Nothing waits for the AI:
    /// 1. Right away: the title search (relevance-filtered) and mood GIFs, from the saved AI answer if the song was seen
    ///    before, otherwise generic anime dances. The row fills as soon as these come back.
    /// 2. When the AI answers (new songs): the meme's GIFs (only ones that name the meme) and mood GIFs that fit, which
    ///    replace the first ones.
    private func aiLookUp(_ q: String, title: String, artist: String, song: String,
                          giphyKey: String, provider: SongTagProvider, aiKey: String) async {
        let started = Date()
        func ms() -> String { String(format: "%.1f s", Date().timeIntervalSince(started)) }
        let tagKey = SongTagStore.key(title: title, artist: artist)
        let saved = SongTagStore.shared.tag(for: tagKey)
        // Answers saved before Island asked where songs are from get asked again, once, when the song plays.
        let recheck = SongTagStore.shared.needsSourceCheck(tagKey)

        // The AI runs alongside the searches below (new songs, and old answers without a source).
        let aiTask: Task<SongTag?, Never>? = saved != nil && !recheck ? nil : Task { [weak self] in
            switch await SongTagStore.shared.ask(provider, key: tagKey, title: song, artist: artist, apiKey: aiKey) {
            case .success(let o):
                self?.aiProblem = nil
                GifLog.write("\(title) – \(artist): AI (\(provider.name), \(o.model.isEmpty ? "?" : o.model)) answered in \(String(format: "%.1f", o.seconds)) s, "
                             + "\(o.searches) web searches: meme=\(o.tag.hasMeme ? (o.tag.memeName ?? "?") : "none"), mood=\(o.tag.mood), "
                             + "source=\(Self.describeSource(o.tag))")
                return o.tag
            case .failure(let e):
                self?.aiProblem = e.message
                GifLog.write("\(title) – \(artist): AI (\(provider.name)) failed: \(e.message)")
                return nil
            }
        }

        // 1. Right away, all at the same time: title GIFs, the generic mood dances, and (from a saved answer) the
        //    scene, meme and source GIFs.
        let wanted = Wanted(title: title, artist: artist, hook: saved?.hook ?? "")
        let songSeed = Self.seed("\(title) \(artist)")
        let danceQuery = Self.moodQuery(saved, seed: songSeed)
        async let titleResult = Self.titlePicks(song: song, artist: artist, wanted: wanted,
                                                hookQuery: saved.flatMap { $0.hasMeme ? nil : $0.hook.map { "\($0) dance" } })
        async let danceResult = Self.vibePool(danceQuery, seed: songSeed)
        var groups = GifGroups()
        if let t = saved { groups = await Self.tagGroups(t, seed: songSeed) }
        let (titles, rejected) = await titleResult
        groups.other = Self.rank(titles).map(\.gif)
        groups.dance = await danceResult
        groups.refills = Self.refills(saved, song: song, artist: artist, wanted: wanted, danceQuery: danceQuery, seed: songSeed)
        guard !Task.isCancelled, query == q else { aiTask?.cancel(); return }
        GifLog.write("\(title) – \(artist): first GIFs after \(ms()) (\(Self.describeSource(saved)); scene "
                     + "\(saved?.scene ?? "not asked")): \(groups.summary) (title rejected \(rejected))")
        show(q, groups: groups)

        // 2. Upgrade once the AI has described the song (new songs, or old answers missing the newer fields).
        guard let aiTask else { return }
        let tag = await aiTask.value
        guard let t = tag, !Task.isCancelled, query == q else { return }
        var upgraded = await Self.tagGroups(t, seed: songSeed)
        upgraded.other = groups.other
        upgraded.dance = groups.dance
        let mq = Self.moodQuery(t, seed: songSeed)
        if mq != danceQuery {
            let v = await Self.vibePool(mq, seed: songSeed)
            if !v.isEmpty { upgraded.dance = v }
        }
        upgraded.refills = Self.refills(t, song: song, artist: artist,
                                        wanted: Wanted(title: title, artist: artist, hook: t.hook ?? ""),
                                        danceQuery: mq, seed: songSeed)
        guard !Task.isCancelled, query == q else { return }
        GifLog.write("\(title) – \(artist): upgraded after \(ms()) (\(Self.describeSource(t)); scene \(t.scene ?? "-"), "
                     + "visuals \(t.visuals ?? [])): \(upgraded.summary)")
        show(q, groups: upgraded)
    }

    /// How each group finds more of its own kind when it runs low during the rotation: one search per attempt
    /// (GIPHY, else KLIPY; cached on disk), same filter as the group's first search. First the next page of the
    /// group's own searches, then variants built from the AI's answer.
    static func refills(_ t: SongTag?, song: String, artist: String, wanted: Wanted, danceQuery: String,
                        seed songSeed: UInt64) -> [GifDealer.Group: GifDealer.Refill] {
        func plan(_ steps: [(String, Int)], keep: @escaping ([String: Any]) -> Bool) -> GifDealer.Refill {
            let steps = steps.filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }
            return { attempt in
                guard attempt < steps.count else { return ("(nothing left to try)", []) }
                let (q, page) = steps[attempt]
                var items: [[String: Any]] = []
                if case .items(let i) = await GifSearch.fetch(q, giphyKey: giphyKeyNow, page: page), !i.isEmpty { items = i }
                else if case .items(let i)? = await GifSearch.fromKlipy(q, page: page) { items = i }
                let kept = items.filter(keep).sorted { animationScore($0) > animationScore($1) }.compactMap { makeGif($0) }
                return ("\"\(q)\"" + (page > 0 ? " page \(page + 1)" : ""), kept)
            }
        }
        func danced(_ q: String) -> String {
            Set(norm(q).split(separator: " ").map(String.init)).isDisjoint(with: motionWords) ? q + " dance" : q
        }
        var r: [GifDealer.Group: GifDealer.Refill] = [:]
        let mood = t?.mood ?? ""
        let moodVariants = (moodQueries[mood] ?? genericQueries).filter { $0 != danceQuery }
        r[.dance] = plan([(danceQuery, 1)] + moodVariants.prefix(2).map { ($0, 0) }) { isMoodGif($0, anime: true) }
        let hook = wanted.hook
        r[.other] = plan([("\(song) \(artist)", 1), (hook.isEmpty ? "" : "\(hook) dance", 0), (song, 0)]) {
            relevance($0, wanted) != nil
        }
        guard let t else { return r }
        // Vibe: scene searches not used yet, then the feeling words ("anime aggressive dance"), then the visuals,
        // then the next page of the first scene search. The first 3 are tried.
        let scene = (t.sceneQueries ?? []).map(danced)
        let unused = scene.dropFirst(3).map { ($0, 0) }
        let feel = (t.vibeWords ?? []).prefix(2).map { ("anime \($0) dance", 0) }
        let seen = (t.visuals ?? []).prefix(2).map { ("anime \($0) dance", 0) }
        r[.vibe] = plan(Array(unused) + feel + seen + scene.prefix(1).map { ($0, 1) }) { isMoodGif($0, anime: true) }
        if t.hasMeme, t.confidence >= 0.5 {
            let core = memeWords(t.memeName ?? t.gifQueries.first ?? "")
            let rest = Array(t.gifQueries.dropFirst(2))
            r[.meme] = plan(rest.map { ($0, 0) } + t.gifQueries.prefix(1).map { ($0, 1) }
                            + [(t.memeName.map { "\($0) dance" } ?? "", 0)]) {
                !(($0["title"] as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty && memeMatch($0, core) != nil
            }
        }
        if t.hasSource, let title = t.sourceTitle {
            let core = words(title)
            let qs = t.sourceQueries ?? []
            r[.source] = plan(qs.prefix(1).map { ($0, 1) } + [(title, 1)] + qs.dropFirst().prefix(1).map { ($0, 1) }) {
                sourceMatch($0, core)
            }
        }
        _ = songSeed
        return r
    }

    /// The groups that come from the AI's answer: scene (vibe), meme and source GIFs.
    private static func tagGroups(_ t: SongTag, seed songSeed: UInt64) async -> GifGroups {
        async let scene = scenePool(t, seed: songSeed)
        let memes = (t.hasMeme && t.confidence >= 0.5) ? await memePicks(t) : []
        let src: (main: [Gif], mood: [Gif]) = t.hasSource ? await sourceGifs(t, seed: songSeed) : ([], [])
        var g = GifGroups()
        g.meme = rank(memes).map(\.gif)
        g.source = src.main + src.mood
        g.vibe = await scene
        return g
    }

    /// Scene GIFs (the "vibe" group): the AI's searches for anime characters dancing in what the song makes you
    /// picture. Same anime + dance filter as the mood dances; GIFs whose title or link names the scene or its
    /// visuals (laser, club, neon, rain...) go first, then animated-looking ones, then the song's own order.
    private static func scenePool(_ t: SongTag, seed songSeed: UInt64) async -> [Gif] {
        // Every search must ask for dancing (the filter keeps only dancing GIFs): "anime street race" becomes
        // "anime street race dance".
        let queries = Array((t.sceneQueries ?? []).prefix(3)).map { q in
            Set(norm(q).split(separator: " ").map(String.init)).isDisjoint(with: motionWords) ? q + " dance" : q
        }
        guard !queries.isEmpty else { return [] }
        let cues = Set(([t.scene ?? ""] + (t.visuals ?? [])).flatMap { words($0) }
            .filter { !["anime", "dance", "dancing", "girl", "boy"].contains($0) })
        var seen = Set<String>()
        var kept: [[String: Any]] = []
        for q in queries where kept.count < 9 {
            var items: [[String: Any]] = []
            if case .items(let i) = await GifSearch.fetch(q, giphyKey: giphyKeyNow), !i.isEmpty { items = i }
            else if case .items(let i)? = await GifSearch.fromKlipy(q) { items = i }
            for item in items {
                guard let id = item["id"] as? String, seen.insert(id).inserted, isMoodGif(item, anime: true) else { continue }
                kept.append(item)
            }
        }
        func cueScore(_ item: [String: Any]) -> Int {
            var slug = item["slug"] as? String ?? ""
            if let id = item["id"] as? String, slug.hasSuffix("-" + id) { slug.removeLast(id.count + 1) }
            let text = Set(norm((item["title"] as? String ?? "") + " " + slug.replacingOccurrences(of: "-", with: " "))
                .split(separator: " ").map(String.init))
            return cues.filter(text.contains).count
        }
        let sorted = kept.sorted { a, b in
            let ca = cueScore(a), cb = cueScore(b)
            if ca != cb { return ca > cb }
            let sa = animationScore(a), sb = animationScore(b)
            if sa != sb { return sa > sb }
            return seed("\(songSeed)|\(a["id"] ?? "")") < seed("\(songSeed)|\(b["id"] ?? "")")
        }
        return Array(sorted.compactMap { makeGif($0) }.prefix(12))
    }

    private func logShown(_ list: [Gif]) {
        let what = list.map { "\"\($0.title ?? "?")\" (\($0.tier ?? "favourite"), \($0.sourceName))" }.joined(separator: ", ")
        GifLog.write("\(lastTitle): showing \(list.isEmpty ? "nothing" : what)")
    }

    private func show(_ q: String, groups: GifGroups) {
        groupCache[q] = groups
        problem = nil
        apply(q, groups: groups)
    }

    // MARK: Where the song is from

    nonisolated static func describeSource(_ t: SongTag?) -> String {
        guard let t else { return "not asked" }
        guard let type = t.sourceType else { return "not asked yet" }
        guard type != "none", let title = t.sourceTitle else { return "none" }
        return "\(type) \(title)" + (t.sourceDetail.map { ", \($0)" } ?? "")
            + String(format: ", %.2f", t.sourceConfidence ?? 0) + (t.hasSource ? "" : " (too unsure, not used)")
    }

    /// The source's own GIFs fill the mood slots; generic anime dances only when the source gave too few.
    private static func moodFill(source: (main: [Gif], mood: [Gif]), anime: [Gif]) -> [Gif] {
        let have = source.main.count + source.mood.count
        if have == 0 { return anime }
        return have < SongGifRow.maxShown ? source.mood + anime : source.mood
    }

    /// One word per mood to pair with the work's title ("black clover fight", "tron legacy dark").
    nonisolated private static let sourceMoodWord = ["hype": "fight", "happy": "happy", "chill": "scene",
                                                     "sad": "sad", "dark": "dark", "romantic": "love"]

    /// A GIF belongs to the work when its title, slug or uploader names it: both words of a two-word title
    /// ("black clover"), two of a longer one, or the one word of a one-word title.
    nonisolated static func sourceMatch(_ item: [String: Any], _ core: [String]) -> Bool {
        guard !core.isEmpty else { return false }
        var slug = item["slug"] as? String ?? ""
        if let id = item["id"] as? String, slug.hasSuffix("-" + id) { slug.removeLast(id.count + 1) }
        // The work's name must be in the GIF's own title or slug (an uploader's name alone doesn't count),
        // and untitled GIFs are skipped.
        let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return false }
        let heading = title + " " + slug.replacingOccurrences(of: "-", with: " ")
        let text = Set(norm(heading).split(separator: " ").map(String.init))
        return core.filter(text.contains).count >= min(2, core.count)
    }

    /// GIFs from the anime/movie/show/game the song is from (any kind, not only dances): the AI's searches plus the
    /// title itself (`main`), and "<title> <mood word>" for the mood slots (`mood`). Only GIFs that name the work.
    static func sourceGifs(_ t: SongTag, seed songSeed: UInt64) async -> (main: [Gif], mood: [Gif]) {
        guard t.hasSource, let title = t.sourceTitle else { return ([], []) }
        let core = words(title)
        guard !core.isEmpty else { return ([], []) }
        func search(_ q: String) async -> [[String: Any]] {
            if case .items(let i) = await GifSearch.fetch(q, giphyKey: giphyKeyNow), !i.isEmpty { return i }
            if case .items(let i)? = await GifSearch.fromKlipy(q) { return i }
            return []
        }
        var ids = Set<String>()
        func keep(_ items: [[String: Any]], tier: String) -> [Gif] {
            // Dancing or moving scenes of the work first (the scene the song is famous for), then animated ones.
            func moving(_ item: [String: Any]) -> Bool {
                let text = norm((item["title"] as? String ?? "") + " " + (item["slug"] as? String ?? "").replacingOccurrences(of: "-", with: " "))
                return !Set(text.split(separator: " ").map(String.init)).isDisjoint(with: motionWords)
            }
            let kept = items.filter { sourceMatch($0, core) }.sorted { a, b in
                let ma = moving(a), mb = moving(b)
                if ma != mb { return ma }
                let sa = animationScore(a), sb = animationScore(b)
                if sa != sb { return sa > sb }
                return seed("\(songSeed)|\(a["id"] ?? "")") < seed("\(songSeed)|\(b["id"] ?? "")")
            }
            return kept.compactMap { makeGif($0) }.filter { ids.insert($0.id).inserted }
                .map { var g = $0; g.tier = tier; return g }
        }
        var main: [Gif] = []
        var seen = Set<String>()
        for q in ((t.sourceQueries ?? []) + [title]).filter({ seen.insert(norm($0)).inserted }).prefix(3)
        where main.count < 9 {
            main += keep(await search(q), tier: "source").prefix(4)
        }
        let word = sourceMoodWord[t.mood] ?? "scene"
        let mood = keep(await search("\(title) \(word)"), tier: "source mood")
        return (main, Array(mood.prefix(8)))
    }

    /// The meme's GIFs: the AI's searches, keeping only GIFs that name the meme (GIPHY, then KLIPY if none pass).
    private static func memePicks(_ t: SongTag) async -> [Pick] {
        let core = memeWords(t.memeName ?? t.gifQueries.first ?? "")
        var picked: [String: Pick] = [:]
        var order = 0
        func take(_ items: [[String: Any]]) {
            for item in items {
                order += 1
                guard let id = item["id"] as? String, picked[id] == nil,
                      !(item["title"] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
                      let hits = memeMatch(item, core), let gif = makeGif(item) else { continue }
                var g = gif; g.tier = "meme"
                // The meme is usually a dance: GIFs of the dancing moment go before stills of the same people.
                let text = norm((item["title"] as? String ?? "") + " " + (item["slug"] as? String ?? "").replacingOccurrences(of: "-", with: " "))
                let dancing = !Set(text.split(separator: " ").map(String.init)).isDisjoint(with: danceWords)
                picked[id] = Pick(gif: g, title: item["title"] as? String ?? "", score: 6 + hits + (dancing ? 2 : 0),
                                  animation: animationScore(item), order: order)
            }
        }
        for w in t.gifQueries.prefix(2) where !enough(picked) {
            if case .items(let items) = await GifSearch.fetch(w, giphyKey: giphyKeyNow) { take(items) }
        }
        if picked.isEmpty, let w = t.gifQueries.first, case .items(let items)? = await GifSearch.fromKlipy(w) { take(items) }
        return rank(Array(picked.values))
    }

    /// The song itself: "<song> <artist>" (and the hook, when known), relevance-filtered; KLIPY when GIPHY has none.
    private static func titlePicks(song: String, artist: String, wanted: Wanted, hookQuery: String?) async -> ([Pick], Int) {
        var picked: [String: Pick] = [:]
        var order = 0, rejected = 0
        func take(_ items: [[String: Any]]) {
            for item in items {
                order += 1
                guard let id = item["id"] as? String, picked[id] == nil else { continue }
                guard let score = relevance(item, wanted), var gif = makeGif(item) else { rejected += 1; continue }
                gif.tier = "title"
                picked[id] = Pick(gif: gif, title: item["title"] as? String ?? "", score: score,
                                  animation: animationScore(item), order: order)
            }
        }
        for w in ["\(song) \(artist)", hookQuery].compactMap({ $0 }) where !enough(picked) {
            if case .items(let items) = await GifSearch.fetch(w, giphyKey: giphyKeyNow) { take(items) }
        }
        if picked.isEmpty, case .items(let items)? = await GifSearch.fromKlipy("\(song) \(artist)") { take(items) }
        return (rank(Array(picked.values)), rejected)
    }

    /// Mood searches per mood (the AI's own mood searches are mixed in). One is picked per song, seeded by the song,
    /// so a song always gets the same set and different songs get different ones.
    nonisolated static let moodQueries: [String: [String]] = [
        "hype": ["anime hype dance", "anime girl hype dance", "anime boy dance", "amv dance edit", "chibi dance", "vtuber dance"],
        "dark": ["anime dark dance", "dark anime dance edit", "anime villain dance", "amv dark edit", "anime goth dance"],
        "chill": ["anime chill dance", "anime vibing", "chibi dance", "lofi anime dance", "cute anime girl dancing"],
        "happy": ["anime happy dance", "chibi dance", "anime girl dance", "vtuber dance", "anime celebration dance"],
        "sad": ["anime sad dance", "anime rain dance", "anime slow dance"],
        "romantic": ["anime couple dance", "anime romantic dance", "anime slow dance"],
    ]
    /// Before the AI has described a song (or when it can't).
    nonisolated static let genericQueries = ["anime dance", "anime girl dance", "chibi dance", "anime boy dance",
                                             "vtuber dance", "amv dance edit", "anime dancing"]

    /// A stable number per song (FNV-1a), for picking and shuffling its mood GIFs.
    nonisolated static func seed(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in norm(s).utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    nonisolated static func moodQuery(_ tag: SongTag?, seed: UInt64) -> String {
        guard let tag else { return genericQueries[Int(seed % UInt64(genericQueries.count))] }
        let list = Array(NSOrderedSet(array: tag.vibeQueries.prefix(2) + (moodQueries[tag.mood] ?? genericQueries))) as? [String]
            ?? genericQueries
        return list[Int(seed % UInt64(list.count))]
    }

    /// Mood GIFs: no song check (they're meant to be generic), but they must be anime or animated, dancing or moving,
    /// and not branded or a reaction GIF. Shuffled by the song's seed (animated-looking ones first). Topped up from a
    /// generic anime dance search if fewer than 3 pass; dance-only (any style) as a last resort so the row never empties.
    private static func vibePool(_ q: String, seed songSeed: UInt64) async -> [Gif] {
        func items(_ q: String) async -> [[String: Any]] {
            if case .items(let i) = await GifSearch.fetch(q, giphyKey: giphyKeyNow), !i.isEmpty { return i }
            if case .items(let i)? = await GifSearch.fromKlipy(q) { return i }
            return []
        }
        func arrange(_ list: [[String: Any]], strict: Bool) -> [Gif] {
            let kept = list.filter { isMoodGif($0, anime: strict) }
            let shuffled = kept.sorted { a, b in
                let sa = animationScore(a), sb = animationScore(b)
                if sa != sb { return sa > sb }
                return seed("\(songSeed)|\(a["id"] ?? "")") < seed("\(songSeed)|\(b["id"] ?? "")")
            }
            return shuffled.compactMap { makeGif($0) }.map { var g = $0; g.tier = "mood"; return g }
        }
        let first = await items(q)
        var list = arrange(first, strict: true)
        let generic = genericQueries[Int((songSeed >> 8) % UInt64(genericQueries.count))]
        var topUp: [[String: Any]] = []
        if list.count < SongGifRow.maxShown, generic != q {
            topUp = await items(generic)
            let ids = Set(list.map(\.id))
            list += arrange(topUp, strict: true).filter { !ids.contains($0.id) }
        }
        // Any style of dance only when no anime one was found at all, so the row never empties.
        if list.isEmpty { list = arrange(first + topUp, strict: false) }
        return list
    }

    nonisolated private static let motionWords: Set<String> = ["dance", "dancing", "dances", "dancer", "groove", "grooving",
        "vibe", "vibes", "vibing", "moves", "twerk", "twerking", "shuffle", "shuffling", "dab", "hype", "party", "rave",
        "bop", "bopping", "jam", "jamming", "headbang", "headbanging", "choreo", "choreography", "spin", "spinning",
        "jump", "jumping", "edit", "amv", "boogie", "swag", "strut", "fight", "battle", "club", "clubbing", "disco",
        "dancefloor", "raving"]
    nonisolated private static let animeWords: Set<String> = ["anime", "chibi", "amv", "vtuber", "manga", "otaku",
        "waifu", "kawaii", "miku", "hatsune", "mmd", "senpai", "hololive", "nijisanji", "vocaloid", "teto", "kasane",
        "kagamine", "konosuba", "jojo", "naruto", "slayer", "jujutsu", "kaisen", "csm", "chainsaw", "anya", "haruhi",
        "nichijou", "kaguya", "bocchi", "evangelion", "sailor", "pokemon", "kirby", "umamusume", "uma", "musume",
        "madoka", "ddlc", "sayori", "monika", "touhou", "cirno", "edgerunners", "genshin", "honkai", "frieren", "oshi",
        "dandadan", "konata", "azari", "gura", "pekora", "kobayashi", "kanna", "gintama"]
    nonisolated private static let notMoodWords: Set<String> = ["cat", "cats", "kitty", "dog", "puppy", "reaction",
        "stop", "fire", "burn", "facepalm", "eye", "roll", "shocked", "crying", "cry", "no", "yes", "ok", "okay",
        "thank", "thanks", "hello", "bye", "food", "eating", "sleep", "sleeping", "meme",
        // Branded and Western shows/games/holidays.
        "penguin", "marvel", "xmen", "harley", "quinn", "hbo", "hbomax", "adultswim",
        "disney", "pixar", "nickelodeon", "spongebob", "simpsons", "roblox", "adopt", "fortnite", "minecraft",
        "christmas", "xmas", "halloween", "thanksgiving", "easter", "valentines", "valentine", "4th", "july",
        "birthday", "nba", "nfl", "sports", "aardman", "sealed", "netflix", "snl", "nft", "basketball"]

    /// A mood GIF must name a dance or movement, nothing that marks a reaction GIF or a brand/holiday, and (when
    /// `anime`) look like anime or animation (a word for it, or the animated-style score).
    nonisolated private static func isMoodGif(_ item: [String: Any], anime: Bool) -> Bool {
        var slug = item["slug"] as? String ?? ""
        if let id = item["id"] as? String, slug.hasSuffix("-" + id) { slug.removeLast(id.count + 1) }
        let user = item["user"] as? [String: Any] ?? [:]
        let who = [item["username"] as? String ?? "", user["display_name"] as? String ?? ""].joined(separator: " ")
        let text = Set(norm((item["title"] as? String ?? "") + " " + slug.replacingOccurrences(of: "-", with: " ") + " " + who)
            .split(separator: " ").map(String.init))
        guard !text.isDisjoint(with: motionWords), text.isDisjoint(with: notMoodWords) else { return false }
        // Anime needs an anime word: "animation", "art" or a studio name also matches stock cartoon loops
        // (Pop Art Dance, BuzzFeed Animation) that have nothing to do with the song.
        return !anime || !text.isDisjoint(with: animeWords)
    }

    private static var giphyKeyNow: String { Secrets.get(keyName) ?? "" }

    /// How often the row moves on to the next GIFs (Apps → Song GIFs), in seconds.
    static let rotationChoices: [Double] = [10, 15, 30, 60]
    @Published private(set) var rotationSeconds: Double = {
        let v = UserDefaults.standard.double(forKey: "gifRotationSeconds")
        return v > 0 ? v : 15
    }()
    func setRotationSeconds(_ s: Double) {
        rotationSeconds = s
        UserDefaults.standard.set(s, forKey: "gifRotationSeconds")
    }
    /// Set by the hub: false while the island is closed or the song is paused (the row then holds still).
    var canRotate: () -> Bool = { true }

    /// Favourites stay pinned first; the other slots are dealt from the song's groups in the fixed mix (GifMix:
    /// vibe 50%, meme 25%, anime dance 10%, everything else 15%), a new set every `rotationSeconds`. Only GIFs
    /// already found; no new searches. The next set is downloaded 2 s before the swap. Holds still while the
    /// island is closed, the song is paused, or a GIF is open bigger.
    private func apply(_ q: String, groups: GifGroups) {
        rotation?.cancel()
        let favs = Array((favorites[q] ?? []).prefix(SongGifRow.maxShown))
        let dealer = GifDealer(groups, slots: SongGifRow.maxShown - favs.count, excluding: Set(favs.map(\.id)))
        let song = lastTitle
        dealer.log = { GifLog.write("\(song): \($0)") }
        gifs = favs + dealer.next()
        logShown(gifs)
        AnimatedGif.prefetch(gifs)
        nothingFound = gifs.isEmpty
        guard dealer.canRotate else { return }
        rotation = Task { [weak self] in
            var elapsed = 0.0
            var upcoming: [Gif]?
            let tick = 0.5
            while true {
                try? await Task.sleep(for: .seconds(tick))
                guard let self, !Task.isCancelled, self.query == q else { return }
                guard self.canRotate(), self.preview == nil else { continue }
                elapsed += tick
                let interval = self.rotationSeconds
                if upcoming == nil, elapsed >= interval - 2 {
                    let next = dealer.next(previous: Array(self.gifs.dropFirst(favs.count)))
                    AnimatedGif.prefetch(next)
                    upcoming = next
                }
                guard elapsed >= interval else { continue }
                elapsed = 0
                let set = favs + (upcoming ?? dealer.next(previous: Array(self.gifs.dropFirst(favs.count))))
                upcoming = nil
                if set != self.gifs {
                    self.gifs = set
                    self.logShown(set)
                }
            }
        }
    }

    /// The words that identify a meme ("dante devil may cry"), without dance/meme filler.
    nonisolated static func memeWords(_ s: String) -> [String] {
        let filler: Set<String> = ["meme", "anime", "gif", "character", "cartoon", "game", "viral", "trend"]
        return words(s).filter { !danceWords.contains($0) && !filler.contains($0) }
    }

    /// nil unless the GIF names the meme: two of its words, or its first word (usually the character) plus a dance word.
    nonisolated static func memeMatch(_ item: [String: Any], _ core: [String]) -> Int? {
        guard let first = core.first else { return nil }
        let user = item["user"] as? [String: Any] ?? [:]
        var slug = item["slug"] as? String ?? ""
        if let id = item["id"] as? String, slug.hasSuffix("-" + id) { slug.removeLast(id.count + 1) }
        let heading = [item["title"] as? String ?? "", slug.replacingOccurrences(of: "-", with: " "),
                       user["display_name"] as? String ?? "", item["username"] as? String ?? ""].joined(separator: " ")
        let text = Set(norm(heading).split(separator: " ").map(String.init))
        let hits = core.filter(text.contains).count
        let dance = !text.isDisjoint(with: danceWords)
        return hits >= min(2, core.count) || (text.contains(first) && dance) ? hits : nil
    }

    // MARK: Relevance

    /// One kept GIF and how well it matched.
    private struct Pick {
        let gif: Gif
        let title: String
        let score: Int
        let animation: Int
        let order: Int
    }

    /// What the song's GIFs should mention.
    struct Wanted {
        let titlePhrase: String          // the whole title, normalized: "blinding lights"
        let titleWords: Int              // its meaningful words
        let artists: [[String]]          // each artist's name as words: [["the", "weeknd"]]
        var hookWords: [String] = []
        init(title: String, artist: String, hook: String) {
            titlePhrase = SongGifs.norm(title)
            titleWords = SongGifs.words(title).count
            artists = SongGifs.artistNames(artist)
            self.hook = hook
        }
        var hook: String { didSet { hookWords = SongGifs.words(hook) } }
    }

    nonisolated private static let relevanceStop: Set<String> = ["i", "im", "you", "the", "a", "an", "and", "to", "of", "in", "on",
        "it", "is", "me", "my", "we", "be", "so", "but", "that", "this", "for", "your", "all", "just", "by", "at",
        "feat", "ft", "featuring", "remix", "official", "version", "edit", "mix", "with", "x", "vs", "remastered"]
    nonisolated static let danceWords: Set<String> = ["dance", "dancing", "dances", "edit", "edits", "tiktok", "trend",
        "choreo", "choreography"]

    /// Latin letters, no accents, lowercase, punctuation as spaces: "ROSÉ & Bruno" -> "rose bruno".
    nonisolated static func norm(_ s: String) -> String {
        let latin = (s.applyingTransform(.toLatin, reverse: false) ?? s)
        let plain = (latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin).lowercased()
        let spaced = String(plain.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return spaced.split(separator: " ").joined(separator: " ")
    }

    /// The meaningful words: no filler like "the", "feat", "remix".
    nonisolated static func words(_ s: String) -> [String] {
        norm(s).split(separator: " ").map(String.init).filter { $0.count >= 2 && !relevanceStop.contains($0) }
    }

    /// "Dave & Tems", "ROSÉ, Bruno Mars", "A feat. B" -> each artist's name as words.
    nonisolated static func artistNames(_ s: String) -> [[String]] {
        let parts = s.replacingOccurrences(of: #"\s*(,|&|\bx\b|\bfeat\.?|\bft\.?|\band\b|\bwith\b)\s*"#,
                                           with: "|", options: [.regularExpression, .caseInsensitive])
        return parts.split(separator: "|").map { norm(String($0)).split(separator: " ").map(String.init) }
            .filter { !$0.isEmpty }
    }

    /// nil when the GIF doesn't belong to this song; otherwise how strongly it matches.
    nonisolated static func relevance(_ item: [String: Any], _ w: Wanted) -> Int? {
        let user = item["user"] as? [String: Any] ?? [:]
        let display = user["display_name"] as? String ?? ""
        let uploader = [display, user["username"] as? String ?? "", item["username"] as? String ?? ""].joined(separator: " ")
        // The slug ends in the GIF's id ("the-weeknd-blinding-lights-AbC123"); drop it.
        var slug = item["slug"] as? String ?? ""
        if let id = item["id"] as? String, slug.hasSuffix("-" + id) { slug.removeLast(id.count + 1) }
        let heading = [item["title"] as? String ?? "", slug.replacingOccurrences(of: "-", with: " "), display]
            .joined(separator: " ")
        let who = Set(norm(uploader).split(separator: " ").map(String.init))
        let text = Set(norm(heading).split(separator: " ").map(String.init)).union(who)

        let titleOK = !w.titlePhrase.isEmpty && " \(norm(heading)) ".contains(" \(w.titlePhrase) ")
        let hookOK = !w.hookWords.isEmpty && w.hookWords.allSatisfy(text.contains)
        let official = w.artists.contains { $0.allSatisfy(who.contains) }
        // A one-word artist name that's also an everyday word ("Rose", "Dave") only counts from their own channel.
        let artistOK = official || w.artists.contains { $0.count >= 2 && $0.allSatisfy(text.contains) }
        let dance = !text.isDisjoint(with: danceWords)

        // The title alone isn't enough for short titles ("Lights Out" is also a TV show): it needs the artist or a dance.
        let keep = (titleOK && (artistOK || w.titleWords >= 3 || dance))
            || (hookOK && (dance || artistOK || Set(w.hookWords).count >= 2))
            || (artistOK && dance)
            || official
        guard keep else { return nil }
        return (titleOK ? 3 : 0) + (hookOK ? 3 : 0) + (artistOK ? 2 : 0) + (official ? 1 : 0)
    }

    /// Three strong matches (the title, or the hook, plus the artist) and there's no need to search further.
    nonisolated private static func enough(_ picked: [String: Pick]) -> Bool {
        picked.values.filter { $0.score >= 5 }.count >= SongGifRow.maxShown
    }

    /// Most relevant first; then animated-looking over live action; trending only breaks ties.
    nonisolated private static func rank(_ picks: [Pick]) -> [Pick] {
        let sorted = picks.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.animation != b.animation { return a.animation > b.animation }
            let ta = a.gif.trending ?? .distantPast, tb = b.gif.trending ?? .distantPast
            if ta != tb { return ta > tb }
            return a.order < b.order
        }
        return Array(sorted.prefix(SongGifRow.maxShown))
    }

    // MARK: Lyric hook

    private static let fillers: Set<String> = ["ooh", "oh", "ah", "eh", "hoo", "la", "na", "da", "uh", "yeah", "hey",
        "whoa", "mm", "hmm", "ay", "ayy", "yo", "woo", "ha", "huh", "ohh", "oooh"]
    private static let stopWords: Set<String> = ["i", "im", "you", "the", "a", "an", "and", "to", "of", "in", "on", "it",
        "is", "me", "my", "we", "be", "so", "but", "that", "this", "for", "your", "all", "just", "by", "at"]

    /// Finds the song's most repeated lyric phrase ("lonely lonely" for "Ева" by Vintage), using
    /// LRCLIB's free lyrics database. Returns nil when there are no lyrics or the lookup fails.
    private static func lyricHook(title: String, artist: String) async -> String? {
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { c.queryItems?.append(URLQueryItem(name: "artist_name", value: artist)) }
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Island (personal macOS app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let lyrics = items.lazy.compactMap({ $0["plainLyrics"] as? String }).first(where: { !$0.isEmpty })
        else { return nil }
        return hook(in: lyrics)
    }

    /// The most repeated two-word phrase, stretched to up to four words when the longer phrase
    /// repeats nearly as often ("shake it" -> "shake it off"). Lines are lowercased, stripped of
    /// punctuation and written in Latin letters first.
    static func hook(in lyrics: String) -> String? {
        let lines: [[String]] = lyrics.split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
            if hasNonLatin(line) { line = latin(line).lowercased() }
            let words = line.split { !$0.isLetter }.map(String.init)
            return words.isEmpty ? nil : words
        }
        func counts(_ n: Int) -> [[String]: Int] {
            var c: [[String]: Int] = [:]
            for l in lines where l.count >= n {
                for i in 0...(l.count - n) {
                    let g = Array(l[i..<(i + n)])
                    if g.allSatisfy({ stopWords.contains($0) }) || g.contains(where: { fillers.contains($0) || $0.count < 2 }) { continue }
                    c[g, default: 0] += 1
                }
            }
            return c
        }
        guard let top = counts(2).max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key.joined() > $1.key.joined()) }),
              top.value >= 3 else { return nil }
        var phrase = top.key
        for n in 3...4 {
            let longer = counts(n).filter { g, m in
                m >= top.value * 3 / 4 && (Array(g.prefix(phrase.count)) == phrase || Array(g.suffix(phrase.count)) == phrase)
            }
            guard let best = longer.max(by: { $0.value < $1.value }) else { break }
            phrase = best.key
        }
        while let f = phrase.first, stopWords.contains(f), phrase.count > 2 { phrase.removeFirst() }
        while let l = phrase.last, stopWords.contains(l), phrase.count > 2 { phrase.removeLast() }
        return phrase.joined(separator: " ")
    }

    nonisolated(unsafe) private static let animatedWords = try! NSRegularExpression(pattern:
        #"anime|cartoon|animat|chibi|vtuber|manga|pixel|illustrat|drawing|doodle|kawaii|gacha|ddlc|cirno|touhou|umamusume|vocaloid|miku|teto|hololive|pokemon|\btoon|emote|\b(2d|3d|mmd|art)\b"#,
        options: [.caseInsensitive])
    nonisolated(unsafe) private static let liveActionWords = try! NSRegularExpression(pattern:
        #"\b(film|films|movie|movies|tv|show|series|actor|actress|season|episode|ep|snl|nbc|bbc|cbs|abc|fox|hbo|showtime|netflix|bravo|mtv|vh1|realitytv|reality|real|vevo|celebrity|interview|sitcom)\b|tv-show|late-night"#,
        options: [.caseInsensitive])

    /// +1 when a GIF's title, slug or uploader looks like animation, -1 when it looks like live-action
    /// film or TV. Mild on purpose: real people still show up when nothing animated exists.
    nonisolated private static func animationScore(_ item: [String: Any]) -> Int {
        let text = [item["title"], item["slug"], item["username"]].compactMap { $0 as? String }
            .joined(separator: " ").replacingOccurrences(of: "-", with: " ")
        let range = NSRange(text.startIndex..., in: text)
        var score = 0
        if animatedWords.firstMatch(in: text, range: range) != nil { score += 1 }
        if liveActionWords.firstMatch(in: text, range: range) != nil { score -= 1 }
        return score
    }

    static func trendingCount(_ list: [Gif]) -> Int { list.filter { $0.trending != nil }.count }

    /// GIPHY's `trending_datetime`: "0000-00-00 00:00:00" or empty when it never trended.
    nonisolated private static func trendingDate(_ item: [String: Any]) -> Date? {
        guard let s = item["trending_datetime"] as? String, !s.isEmpty, !s.hasPrefix("0000") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }

    /// GIPHY search with KLIPY as the fallback and a 7-day disk cache (see GifSearch).
    static func fetch(_ q: String, key: String) async -> Fetched {
        await GifSearch.fetch(q, giphyKey: key)
    }

    nonisolated private static func makeGif(_ item: [String: Any]) -> Gif? {
        guard let id = item["id"] as? String,
              let images = item["images"] as? [String: Any],
              let small = (images["fixed_height_small"] ?? images["fixed_height"]) as? [String: Any],
              let s = small["url"] as? String, let u = URL(string: s) else { return nil }
        let w = CGFloat(Double(small["width"] as? String ?? "") ?? 100)
        let h = CGFloat(Double(small["height"] as? String ?? "") ?? 100)
        let still = ((images["fixed_height_small_still"] ?? images["fixed_height_still"]) as? [String: Any])?["url"] as? String
        return Gif(id: id, url: u, still: still.flatMap(URL.init(string:)), aspect: h > 0 ? w / h : 1,
                   trending: trendingDate(item),
                   page: (item["url"] as? String).flatMap(URL.init(string:)),
                   source: item["source"] as? String,
                   title: item["title"] as? String)
    }

    /// True when the text has letters outside the Latin script (Cyrillic, Greek, CJK, ...).
    private static func hasNonLatin(_ s: String) -> Bool {
        s.unicodeScalars.contains { c in
            guard c.properties.isAlphabetic else { return false }
            // Basic Latin through Latin Extended-B, plus Latin Extended Additional, count as Latin.
            return !(c.value <= 0x024F || (0x1E00...0x1EFF).contains(c.value))
        }
    }

    /// "Ева" -> "Eva": transliterate to Latin letters and drop accents.
    private static func latin(_ s: String) -> String {
        let l = s.applyingTransform(.toLatin, reverse: false) ?? s
        return (l.applyingTransform(.stripDiacritics, reverse: false) ?? l).trimmingCharacters(in: .whitespaces)
    }

    /// Drops "(feat. ...)", "- Remastered 2011" and similar, which make searches miss.
    private static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        return t.trimmingCharacters(in: .whitespaces)
    }
}

/// The row of GIFs under the music cards.
struct SongGifRow: View {
    @ObservedObject var gifs: SongGifs
    static let height: CGFloat = 64
    /// At most three GIFs per song, favourites first.
    static let maxShown = 3
    static let gap: CGFloat = 6

    var body: some View {
        Group {
            if !gifs.gifs.isEmpty {
                // Equal tiles that always span the column: 3 → thirds, 2 → halves, 1 → full width.
                GeometryReader { geo in
                    let n = CGFloat(gifs.gifs.count)
                    let w = max(1, (geo.size.width - Self.gap * (n - 1)) / n)
                    HStack(spacing: Self.gap) {
                        // Slots are fixed; the GIF inside crossfades when the row moves on, one tile after another.
                        ForEach(Array(gifs.gifs.enumerated()), id: \.offset) { i, gif in
                            ZStack {
                                GifTile(gif: gif, gifs: gifs, width: w, height: Self.height)
                                    .id(gif.id)
                                    .transition(.opacity)
                            }
                            .frame(width: w, height: Self.height)
                            .animation(.easeInOut(duration: 0.5).delay(Double(i) * 0.15), value: gif.id)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles.tv").foregroundStyle(.white.opacity(0.35))
                    Text(gifs.problem ?? (gifs.query == nil ? "GIFs show up when a song plays"
                                         : gifs.nothingFound ? "No GIFs for this song" : "Finding GIFs\u{2026}"))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.4))
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(height: Self.height)
    }
}

/// One GIF filling its tile (aspect-fill, centre-cropped), with a soft shimmer underneath until it loads.
private struct GifTile: View {
    let gif: SongGifs.Gif
    @ObservedObject var gifs: SongGifs
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        // Size the image so it covers the tile at its own shape; the tile crops the overflow.
        let aspect = max(0.2, gif.aspect)
        let coverW = max(width, height * aspect)
        let coverH = coverW / aspect
        ZStack {
            Shimmer()
            AnimatedGif(url: gif.url, still: gif.still)
                .frame(width: coverW, height: coverH)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { gifs.preview = gif }
        .overlay(alignment: .bottomTrailing) {
            FavoriteButton(on: gifs.isFavorite(gif), size: 9) { gifs.toggleFavorite(gif) }
                .padding(3)
        }
        .help("Click to see it bigger")
    }
}

/// A faint light sweeping across, shown while a GIF loads.
private struct Shimmer: View {
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(.white.opacity(0.06))
                .overlay(
                    LinearGradient(colors: [.clear, .white.opacity(0.08), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.6)
                        .offset(x: phase * geo.size.width)
                )
                .clipped()
        }
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1.4 }
        }
    }
}

/// A heart in a dark circle, for the corner of a GIF.
struct FavoriteButton: View {
    let on: Bool
    var size: CGFloat = 9
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(on ? Color.pink : Color.white)
                .padding(size * 0.4)
                .background(Circle().fill(.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .help(on ? "Remove from favorites" : "Favorite: show this first next time this song plays")
    }
}

/// A clicked GIF shown big over the island. Click anywhere to close it.
struct GifPreview: View {
    @ObservedObject var gifs: SongGifs
    let gif: SongGifs.Gif

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black.opacity(0.92))
            AnimatedGif(url: gif.url, still: gif.still)
                .aspectRatio(max(0.3, gif.aspect), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(10)
        }
        .contentShape(Rectangle())
        .onTapGesture { gifs.preview = nil }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 8) {
                Button {
                    NSWorkspace.shared.open(gif.pageURL)
                    gifs.preview = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                        Text("Open on \(gif.sourceName)")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(.black.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .help("Open this GIF\u{2019}s page on \(gif.sourceName) in your browser")
                FavoriteButton(on: gifs.isFavorite(gif), size: 14) { gifs.toggleFavorite(gif) }
            }
            .padding(14)
        }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
                .padding(12)
        }
        .transition(.opacity)
    }
}

/// Plays an animated GIF from the web. NSImageView animates GIFs on its own. Shows a still frame
/// first, and downloads and decodes off the main thread, so the row fills in quickly.
struct AnimatedGif: NSViewRepresentable {
    let url: URL
    var still: URL? = nil
    private static let cache = NSCache<NSURL, NSImage>()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 8
        c.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 64 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    /// Starts downloading GIFs (stills first) as soon as search results arrive.
    static func prefetch(_ gifs: [SongGifs.Gif]) {
        for g in gifs { if let s = g.still { fetch(s) { _ in } } }
        for g in gifs { fetch(g.url) { _ in } }
    }

    private static func fetch(_ url: URL, done: @escaping @MainActor (NSImage) -> Void) {
        if let img = cache.object(forKey: url as NSURL) {
            Task { @MainActor in done(img) }
            return
        }
        session.dataTask(with: url) { data, _, _ in
            guard let data, let img = NSImage(data: data) else { return }
            cache.setObject(img, forKey: url as NSURL)
            Task { @MainActor in done(img) }
        }.resume()
    }

    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.animates = true
        v.imageScaling = .scaleProportionallyUpOrDown
        v.canDrawSubviewsIntoLayer = true
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        load(into: v)
        return v
    }

    func updateNSView(_ v: NSImageView, context: Context) {
        if v.toolTip != url.absoluteString { load(into: v) }
    }

    private func load(into v: NSImageView) {
        v.toolTip = url.absoluteString
        if let img = Self.cache.object(forKey: url as NSURL) { v.image = img; return }
        v.image = still.flatMap { Self.cache.object(forKey: $0 as NSURL) }
        let url = self.url
        if let still, v.image == nil {
            Self.fetch(still) { img in
                if v.toolTip == url.absoluteString, Self.cache.object(forKey: url as NSURL) == nil { v.image = img }
            }
        }
        Self.fetch(url) { img in
            if v.toolTip == url.absoluteString { v.image = img }
        }
    }
}

private struct SongGifsSettings: View {
    @ObservedObject var tool: SongGifs
    @State private var key = ""
    @FocusState private var editing: Bool
    @State private var aiKey = ""
    @FocusState private var editingAI: Bool
    @State private var klipyKey = ""
    @FocusState private var editingKlipy: Bool
    @State private var hasKlipy = GifSearch.hasKlipy

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Shows GIFs that go with the song playing now, under your music. Results come from GIPHY (and KLIPY as a backup).")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
            SettingRow(label: "Show GIFs") {
                Toggle("", isOn: Binding(get: { tool.enabled }, set: { tool.setEnabled($0) }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            SettingRow(label: "New GIFs every") {
                ChipPicker(options: SongGifs.rotationChoices.map { ($0, "\(Int($0)) s") },
                           selection: tool.rotationSeconds) { tool.setRotationSeconds($0) }
            }
            SettingRow(label: "GIPHY API key") {
                SecureField(tool.hasKey ? "Saved. Paste a new one to replace it" : "Paste your key", text: $key)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($editing)
                    .onSubmit { save() }
                PillButton(title: "Save", prominent: !key.isEmpty) { save() }
            }
            Text("Get a free key at developers.giphy.com: sign in, Create an App, choose API, and copy the key.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
            SettingRow(label: "KLIPY API key") {
                SecureField(hasKlipy ? "Saved. Paste a new one to replace it" : "Optional: paste your key", text: $klipyKey)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($editingKlipy)
                    .onSubmit { saveKlipy() }
                PillButton(title: "Save", prominent: !klipyKey.isEmpty) { saveKlipy() }
            }
            Text("Optional backup for when GIPHY\u{2019}s hourly limit runs out. Get a key at partner.klipy.com (API Keys).")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
            SettingRow(label: "AI") {
                Picker("", selection: Binding(get: { tool.aiProvider }, set: { tool.setAIProvider($0) })) {
                    ForEach(TagProviderChoice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }
            SettingRow(label: tool.aiProvider == .claude ? "Claude API key" : "Gemini API key") {
                SecureField(tool.hasKey(for: tool.aiProvider) ? "Saved. Paste a new one to replace it" : "Optional: paste your key",
                            text: $aiKey)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
                    .focused($editingAI)
                    .onSubmit { saveAI() }
                PillButton(title: "Save", prominent: !aiKey.isEmpty) { saveAI() }
            }
            Text(tool.aiProvider == .claude
                 ? "Optional. Create a key at console.anthropic.com (API Keys). Island asks Claude once per new song for its meme dance and mood, so the GIFs fit better."
                 : "Optional. Create a key at aistudio.google.com (Get API key). Island asks Gemini once per new song for its meme dance and mood, so the GIFs fit better.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
            if let p = tool.aiProblem {
                Text(p).font(.system(size: 10)).foregroundStyle(.orange)
            }
            if let p = tool.problem {
                Text(p).font(.system(size: 10)).foregroundStyle(.orange)
            }
            Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 2)
            SpotifySettings()
        }
    }

    private func saveKlipy() {
        guard !klipyKey.isEmpty else { return }
        Secrets.set(GifSearch.klipy.keyName, klipyKey)
        klipyKey = ""
        editingKlipy = false
        hasKlipy = GifSearch.hasKlipy
    }

    private func saveAI() {
        guard !aiKey.isEmpty else { return }
        tool.setAIKey(aiKey, for: tool.aiProvider)
        aiKey = ""
        editingAI = false
    }

    private func save() {
        guard !key.isEmpty else { return }
        tool.setKey(key)
        key = ""
        editing = false
    }
}

extension SongGifs {
    /// `Island --mix-test <out>`: for each song, asks the chosen AI (reusing a saved answer that already has the
    /// scene, so re-runs cost no AI calls; a new answer is saved, as playing the song would), gathers the GIF groups,
    /// and lists the scene, the group counts and the first 4 sets the row would show.
    static func mixTest(_ songs: [(String, String)], sets: Int = 4, fresh: Bool = false) async -> String {
        var out = ""
        let choice = TagProviderChoice.current
        guard let key = choice.key else { return "No \(choice.label) key saved." }
        for (title, artist) in songs {
            let tagKey = SongTagStore.key(title: title, artist: artist)
            let saved = fresh ? nil : SongTagStore.shared.tag(for: tagKey).flatMap { SongTagStore.shared.needsSourceCheck(tagKey) ? nil : $0 }
            let result: Result<TagOutcome, SongTagError> = if let saved { .success(TagOutcome(tag: saved, model: "saved")) }
                else { await SongTagStore.shared.ask(choice.provider, key: tagKey, title: title, artist: artist, apiKey: key) }
            guard case .success(let o) = result else {
                if case .failure(let e) = result { out += "\(title) – \(artist): AI failed: \(e.message)\n\n" }
                continue
            }
            let t = o.tag
            let sd = seed("\(title) \(artist)")
            out += "\(title) – \(artist) [\(o.model)]\n"
            out += "  scene: \(t.scene ?? "-"); visuals: \(t.visuals ?? []); vibe words: \(t.vibeWords ?? [])\n"
            out += "  scene searches: \(t.sceneQueries ?? [])\n"
            out += "  meme: \(t.hasMeme ? (t.memeName ?? "?") : "none") \(t.gifQueries); source: \(describeSource(t)) \(t.sourceQueries ?? []); mood: \(t.mood); \(o.searches) searches, \(String(format: "%.1f", o.seconds)) s\n"
            var g = await tagGroups(t, seed: sd)
            let wanted = Wanted(title: title, artist: artist, hook: t.hook ?? "")
            g.other = rank(await titlePicks(song: title, artist: artist, wanted: wanted,
                                            hookQuery: t.hasMeme ? nil : t.hook.map { "\($0) dance" }).0).map(\.gif)
            g.dance = await vibePool(moodQuery(t, seed: sd), seed: sd)
            out += "  groups: \(g.summary)\n"
            for x in g.vibe.prefix(6) { out += "    vibe: \(x.title ?? "?")\n" }
            g.refills = refills(t, song: title, artist: artist, wanted: wanted, danceQuery: moodQuery(t, seed: sd), seed: sd)
            let dealer = GifDealer(g, slots: SongGifRow.maxShown)
            var notes: [String] = []
            dealer.log = { notes.append($0) }
            var previous: [Gif] = []
            var ids: [String] = []
            for i in 1...sets {
                let labelled = dealer.nextLabelled(previous: previous)
                let fresh = labelled.filter { p in !previous.contains { $0.id == p.1.id } }
                previous = labelled.map(\.1)
                ids += fresh.map(\.1.id)
                if i <= 4 || i == sets {
                    let set = labelled.map { "[\($0.0.rawValue)] \($0.1.title ?? "?")" }
                    out += "  set \(i): " + set.joined(separator: " | ") + "\n"
                }
                await dealer.settle()
            }
            out += "  over \(sets) sets: \(ids.count) GIFs shown, \(Set(ids).count) unique, \(dealer.refillCount) refills, "
                + "\(dealer.holdCount) held tiles\n"
            for n in notes { out += "    \(n)\n" }
            out += "\n"
        }
        return out
    }

    /// `Island --gif-test`: for each song, how long until the first GIFs show and how many (using saved AI answers,
    /// as a repeat play would; for songs without one, the generic mood GIFs). GIF searches are cached on disk.
    static func measureFirstGifs(_ songs: [(String, String)]) async -> String {
        var out = "song | first GIFs after | meme / title / mood GIFs\n"
        var withGifs = 0
        for (title, artist) in songs {
            let t0 = Date()
            let tag = SongTagStore.shared.tag(for: SongTagStore.key(title: title, artist: artist))
            let wanted = Wanted(title: title, artist: artist, hook: tag?.hook ?? "")
            async let titles = titlePicks(song: title, artist: artist, wanted: wanted,
                                          hookQuery: tag.flatMap { $0.hasMeme ? nil : $0.hook.map { "\($0) dance" } })
            let sd = seed("\(title) \(artist)")
            async let vibe = vibePool(moodQuery(tag, seed: sd), seed: sd)
            let memes = (tag.map { $0.hasMeme && $0.confidence >= 0.5 } ?? false) ? await memePicks(tag!) : []
            let (tp, _) = await titles
            let v = await vibe
            let shown = min(SongGifRow.maxShown, memes.count + tp.count + v.count)
            if shown > 0 { withGifs += 1 }
            out += "\(title) – \(artist) | \(String(format: "%.1f s", Date().timeIntervalSince(t0))) | "
                + "\(memes.count) / \(tp.count) / \(v.count)\(tag == nil ? " (no saved AI answer)" : "")\n"
        }
        out += "songs with GIFs: \(withGifs)/\(songs.count)\n"
        return out
    }
}

// MARK: - Settings Island can change by name

extension SongGifs {
    var aliases: [String] { ["gifs", "gif"] }

    var settings: [ToolSetting] {
        [.choice(id: "songGifs.rotation", path: ["New GIFs every"], keywords: ["rotation", "rotate"],
                 options: SongGifs.rotationChoices.map { ($0, "\(Int($0)) s") },
                 get: { [unowned self] in rotationSeconds }, set: { [unowned self] in setRotationSeconds($0) })
            .anyNumber(5...600, .seconds, get: { [unowned self] in rotationSeconds }, set: { [unowned self] in setRotationSeconds($0) })]
    }
}
