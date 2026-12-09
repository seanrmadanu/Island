import Foundation

/// The share of tiles each group gets over time. One place to change them.
enum GifMix {
    /// Scene GIFs: anime characters dancing in what the song makes you picture.
    static let vibe = 50.0
    /// The song's meme. When the song is also from an anime/movie, meme and source split it (meme first).
    static let meme = 25.0
    static let memeWithSource = 15.0
    static let sourceWithMeme = 10.0
    /// Generic anime dances for the mood.
    static let dance = 10.0
    /// Everything else: GIFs of the song's title or lyric.
    static let other = 15.0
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
/// - Every set has at least one vibe GIF (when there are any), in the middle tile.
/// - Meme and source GIFs never sit side by side.
/// - No GIF is shown twice while the song plays (by id, or the same title); pinned favourites aside.
/// - A group with fewer than 6 unseen GIFs fetches more of its own kind (at most `maxRefills` searches per play).
///   While it has none, its tile keeps showing the GIF it has: never a repeat, never another group's GIF.
@MainActor
final class GifDealer {
    enum Group: String, CaseIterable { case vibe, meme, source, dance, other }
    typealias Refill = @MainActor (Int) async -> (label: String, gifs: [SongGifs.Gif])

    static let lowWater = 6
    static let maxRefills = 3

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
        var w: [(Group, Double)] = [(.vibe, GifMix.vibe), (.dance, GifMix.dance), (.other, GifMix.other)]
        w += has(.meme) && has(.source) ? [(.meme, GifMix.memeWithSource), (.source, GifMix.sourceWithMeme)]
                                        : [(.meme, GifMix.meme), (.source, GifMix.meme)]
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
        // At least one vibe GIF per set: it replaces the least important pick (dance, then other, source, meme).
        if weights.contains(where: { $0.0 == .vibe }), !picks.contains(.vibe), !picks.isEmpty {
            for victim in [Group.dance, .other, .source, .meme] {
                if let i = picks.lastIndex(of: victim) {
                    picks[i] = .vibe
                    credit[.vibe, default: 0] -= total
                    credit[victim, default: 0] += total
                    break
                }
            }
        }
        let order = Self.arrange(picks)
        var out: [(Group, SongGifs.Gif)?] = order.map { g in
            guard var list = queue[g], !list.isEmpty else { return nil }
            let gif = list.removeFirst()
            queue[g] = list
            return (g, gif)
        }
        // A group with nothing new: its tile keeps the GIF it shows now. The very first set has nothing to keep,
        // so it takes whatever is there.
        for i in out.indices where out[i] == nil {
            if previous.count == out.count {
                let kept = previous[i]
                out[i] = (Group(rawValue: kept.tier ?? "") ?? order[i], kept)
                holdCount += 1
            } else if let g = Group.allCases.first(where: { !(queue[$0] ?? []).isEmpty }), var list = queue[g] {
                let gif = list.removeFirst(); queue[g] = list
                out[i] = (g, gif)
            }
        }
        shown += out.compactMap { $0 }.count
        for g in Set(order) { topUp(g) }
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

    /// Vibe in the middle tile; meme and source never next to each other. Tries every order (at most 3 tiles).
    private static func arrange(_ picks: [Group]) -> [Group] {
        let loud: Set<Group> = [.meme, .source]
        func ok(_ p: [Group]) -> Bool {
            if p.contains(.vibe), p.count >= 2, p[p.count / 2] != .vibe { return false }
            for i in 1..<max(1, p.count) where loud.contains(p[i]) && loud.contains(p[i - 1]) { return false }
            return true
        }
        func perms(_ a: [Group]) -> [[Group]] {
            guard a.count > 1 else { return [a] }
            return a.indices.flatMap { i -> [[Group]] in
                var rest = a; let x = rest.remove(at: i)
                return perms(rest).map { [x] + $0 }
            }
        }
        return perms(picks).first(where: ok) ?? picks
    }
}
