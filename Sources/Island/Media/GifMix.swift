import Foundation

/// The share of tiles each group gets over time. One place to change them.
/// Song-specific GIFs come first: the song's meme and the anime/movie it's from are what make a GIF "this song's".
/// The scene (vibe) and generic dance GIFs only fill around them.
enum GifMix {
    /// When the song has a meme or a source work: those take most tiles (meme first when it has both).
    static let work = 55.0
    static let memeShareWithSource = 0.6
    /// GIFs of the song's title, lyric or the artist's own uploads.
    static let other = 20.0
    /// Scene GIFs: anime characters dancing in what the song makes you picture.
    static let vibe = 15.0
    /// Generic anime dances for the mood.
    static let dance = 10.0
    /// When there's no meme or source: the title/artist GIFs lead, the scene fills most of the rest.
    static let otherNoWork = 40.0
    static let vibeNoWork = 40.0
    static let danceNoWork = 20.0
}

/// A song's GIFs, sorted by where they came from. Each list is best first, without repeats.
struct GifGroups {
    var vibe: [SongGifs.Gif] = []
    var meme: [SongGifs.Gif] = []
    var source: [SongGifs.Gif] = []
    var dance: [SongGifs.Gif] = []
    var other: [SongGifs.Gif] = []
    /// How to find more of a group when it runs low: attempt 0, 1, 2 (each one search), [] when there's no more.
    var refills: [GifDealer.Group: GifDealer.Refill] = [:]

    var summary: String {
        "vibe \(vibe.count), meme \(meme.count), source \(source.count), dance \(dance.count), other \(other.count)"
    }
}

/// Deals the row's sets from the groups in the fixed mix: not random but a fixed, even pattern (smooth weighted
/// round-robin), so every few sets match the percentages.
/// - Groups empty from the start drop out and their share goes to the others in proportion.
/// - The most song-specific GIF of each set (meme, then source, title/artist, scene, dance) sits in the middle tile.
/// - No GIF is shown twice while the song plays (by id, or the same title); pinned favourites aside.
/// - A group with fewer than 6 unseen GIFs fetches more of its own kind (at most `maxRefills` searches per play).
///   A group that has run out for good hands its turns to the next group that has GIFs; a tile only holds its GIF
///   when no group has anything new.
@MainActor
final class GifDealer {
    enum Group: String, CaseIterable { case vibe, meme, source, dance, other }
    typealias Refill = @MainActor (Int) async -> (label: String, gifs: [SongGifs.Gif])

    static let lowWater = 6
    static let maxRefills = 3
    /// Most song-specific first.
    static let priority: [Group] = [.meme, .source, .other, .vibe, .dance]

    private(set) var slots: Int
    private var queue: [Group: [SongGifs.Gif]] = [:]
    private var weights: [(Group, Double)] = []
    private var credit: [Group: Double] = [:]
    private var seenIDs: Set<String>
    private var seenTitles = Set<String>()
    private let refills: [Group: Refill]
    private var attempts: [Group: Int] = [:]
    private var running: [Group: Task<Void, Never>] = [:]
    private var exhausted = Set<Group>()
    /// For the log and tests.
    private(set) var refillCount = 0
    private(set) var holdCount = 0
    private(set) var shown = 0
    var log: (String) -> Void = { _ in }

    init(_ g: GifGroups, slots: Int, excluding pinned: Set<String> = []) {
        seenIDs = pinned
        refills = g.refills
        self.slots = 0
        // A GIF found by two searches belongs to the first group here.
        admit(g.meme, .meme); admit(g.source, .source); admit(g.vibe, .vibe); admit(g.other, .other); admit(g.dance, .dance)
        let has = { (x: Group) in !(self.queue[x] ?? []).isEmpty }
        var w: [(Group, Double)]
        if has(.meme) || has(.source) {
            w = [(.other, GifMix.other), (.vibe, GifMix.vibe), (.dance, GifMix.dance)]
            w += has(.meme) && has(.source)
                ? [(.meme, GifMix.work * GifMix.memeShareWithSource), (.source, GifMix.work * (1 - GifMix.memeShareWithSource))]
                : [(.meme, GifMix.work), (.source, GifMix.work)]
        } else {
            w = [(.other, GifMix.otherNoWork), (.vibe, GifMix.vibeNoWork), (.dance, GifMix.danceNoWork)]
        }
        weights = w.filter { has($0.0) }
        for (group, _) in weights { credit[group] = 0 }
        self.slots = min(max(0, slots), queue.values.reduce(0) { $0 + $1.count })
    }

    /// Adds GIFs not seen yet (by id, or the same title). Returns how many were new.
    @discardableResult
    private func admit(_ list: [SongGifs.Gif], _ group: Group) -> Int {
        var added = 0
        for gif in list {
            guard !seenIDs.contains(gif.id) else { continue }
            // Same title = looks like a repeat ("Album Cover Dance GIF" twice), even from different uploaders.
            let t = (gif.title ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            if !t.isEmpty {
                guard !seenTitles.contains(t) else { continue }
                seenTitles.insert(t)
            }
            seenIDs.insert(gif.id)
            var x = gif; x.tier = group.rawValue
            queue[group, default: []].append(x)
            added += 1
        }
        return added
    }

    /// The rotation can go on: something unseen is left, or a group can still look for more.
    var canRotate: Bool {
        slots > 0 && (queue.values.contains { !$0.isEmpty } || weights.contains { !exhausted.contains($0.0) && refills[$0.0] != nil })
    }

    /// The next set, left to right. `previous` is what the row shows now: a group with nothing new keeps its tile.
    func next(previous: [SongGifs.Gif] = []) -> [SongGifs.Gif] { nextLabelled(previous: previous).map(\.1) }

    func nextLabelled(previous: [SongGifs.Gif] = []) -> [(Group, SongGifs.Gif)] {
        guard slots > 0, !weights.isEmpty else { return [] }
        let total = weights.reduce(0) { $0 + $1.1 }
        var picks: [Group] = []
        for _ in 0..<slots {
            for (g, w) in weights { credit[g, default: 0] += w }
            guard let best = weights.max(by: { credit[$0.0, default: 0] < credit[$1.0, default: 0] })?.0 else { break }
            credit[best, default: 0] -= total
            picks.append(best)
        }
        // A group with nothing new right now gives its turn to the next group (in priority order) that has some,
        // so a tile only holds its GIF when no group has anything new.
        let left = { (g: Group, taken: Int) in (self.queue[g] ?? []).count > taken }
        var taken: [Group: Int] = [:]
        for i in picks.indices {
            let g = picks[i]
            if left(g, taken[g, default: 0]) { taken[g, default: 0] += 1; continue }
            if let other = Self.priority.first(where: { $0 != g && left($0, taken[$0, default: 0]) }) {
                picks[i] = other
                taken[other, default: 0] += 1
            }
        }
        let order = Self.arrange(picks)
        var out: [(Group, SongGifs.Gif)?] = order.map { g in
            guard var list = queue[g], !list.isEmpty else { return nil }
            let gif = list.removeFirst()
            queue[g] = list
            return (g, gif)
        }
        // Nothing new anywhere: the tile keeps the GIF it shows now. The very first set has nothing to keep, so it
        // takes whatever is there.
        for i in out.indices where out[i] == nil {
            if previous.count == out.count {
                let kept = previous[i]
                out[i] = (Group(rawValue: kept.tier ?? "") ?? order[i], kept)
                holdCount += 1
            } else if let g = Self.priority.first(where: { !(queue[$0] ?? []).isEmpty }), var list = queue[g] {
                let gif = list.removeFirst(); queue[g] = list
                out[i] = (g, gif)
            }
        }
        shown += out.compactMap { $0 }.count
        // Every group in the mix keeps looking for more of its own kind, picked this time or not.
        for (g, _) in weights { topUp(g) }
        return out.compactMap { $0 }
    }

    /// Looks for more of this group when it's running low (one search at a time, at most `maxRefills` per play).
    private func topUp(_ g: Group) {
        guard (queue[g] ?? []).count < Self.lowWater, running[g] == nil, !exhausted.contains(g) else { return }
        let n = attempts[g, default: 0]
        guard let refill = refills[g], n < Self.maxRefills else {
            if (queue[g] ?? []).isEmpty, !exhausted.contains(g) {
                exhausted.insert(g)
                log("\(g.rawValue) exhausted (\(n) extra searches); its tile holds")
            }
            return
        }
        attempts[g] = n + 1
        running[g] = Task { [weak self] in
            let r = await refill(n)
            guard let self else { return }
            let added = self.admit(r.gifs, g)
            self.refillCount += 1
            self.running[g] = nil
            self.log("refill \(g.rawValue) #\(n + 1) \(r.label): +\(added) new (\((self.queue[g] ?? []).count) unseen)")
            AnimatedGif.prefetch(Array((self.queue[g] ?? []).prefix(2)))
        }
    }

    /// Waits for searches in flight (tests).
    func settle() async {
        while let t = running.values.first { await t.value }
    }

    /// The most song-specific pick in the middle tile, the next one on the left, the rest on the right.
    static func arrange(_ picks: [Group]) -> [Group] {
        let ranked = picks.sorted { (priority.firstIndex(of: $0) ?? 9) < (priority.firstIndex(of: $1) ?? 9) }
        guard ranked.count == 3 else { return ranked }
        return [ranked[1], ranked[0], ranked[2]]
    }
}
