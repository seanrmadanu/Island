import XCTest
@testable import Island

/// How the GIF row deals its sets: the song's own GIFs first and in the middle, no repeats, no frozen tiles.
@MainActor
final class GifMixTests: XCTestCase {
    private func gifs(_ prefix: String, _ n: Int) -> [SongGifs.Gif] {
        (0..<n).map { SongGifs.Gif(id: "\(prefix)\($0)", url: URL(string: "https://x/\(prefix)\($0).gif")!, still: nil,
                                   aspect: 1, title: "\(prefix) \($0)") }
    }

    private func deal(_ g: GifGroups, sets: Int) -> [[(GifDealer.Group, SongGifs.Gif)]] {
        let d = GifDealer(g, slots: 3)
        var previous: [SongGifs.Gif] = []
        return (0..<sets).map { _ in
            let s = d.nextLabelled(previous: previous)
            previous = s.map(\.1)
            return s
        }
    }

    func testSongsOwnGifsTakeMostTilesAndTheMiddle() {
        var g = GifGroups()
        g.meme = gifs("meme", 10); g.source = gifs("src", 10); g.vibe = gifs("vibe", 10)
        g.dance = gifs("dance", 10); g.other = gifs("title", 10)
        let sets = deal(g, sets: 6)
        let groups = sets.flatMap { $0.map(\.0) }
        let work = groups.filter { $0 == .meme || $0 == .source }.count
        XCTAssertGreaterThanOrEqual(Double(work) / Double(groups.count), 0.5)
        for s in sets {
            let middle = s[1].0
            XCTAssertTrue(s.allSatisfy { GifDealer.priority.firstIndex(of: $0.0)! >= GifDealer.priority.firstIndex(of: middle)! })
        }
    }

    func testWithoutMemeOrSourceTitleGifsLead() {
        var g = GifGroups()
        g.vibe = gifs("vibe", 10); g.dance = gifs("dance", 10); g.other = gifs("title", 10)
        let first = deal(g, sets: 1)[0]
        XCTAssertEqual(first[1].0, .other)
    }

    func testEmptyGroupHandsOverInsteadOfFreezingATile() {
        var g = GifGroups()
        g.other = gifs("title", 1); g.vibe = gifs("vibe", 12); g.dance = gifs("dance", 12)
        let sets = deal(g, sets: 4)
        let ids = sets.flatMap { $0.map(\.1.id) }
        XCTAssertEqual(ids.count, Set(ids).count, "no GIF shown twice")
        XCTAssertEqual(ids.count, 12)
    }

    func testArrangePutsMostSpecificInTheMiddle() {
        XCTAssertEqual(GifDealer.arrange([.vibe, .dance, .meme]), [.vibe, .meme, .dance])
        XCTAssertEqual(GifDealer.arrange([.source, .meme, .other]), [.source, .meme, .other])
    }
}

/// Saved song answers: a small model's re-ask keeps what an earlier answer found.
@MainActor
final class SongTagMergeTests: XCTestCase {
    private func tag(source: String?, model: String?) -> SongTag {
        var t = SongTag(hasMeme: false, gifQueries: [], mood: "romantic", energy: 0.4, vibeQueries: [], hook: nil,
                        confidence: 0.2)
        t.sourceType = source == nil ? "none" : "movie"
        t.sourceTitle = source
        t.sourceConfidence = source == nil ? 0 : 0.9
        t.model = model
        return t
    }

    func testSmallModelKeepsAnEarlierSource() {
        let old = tag(source: "Dirty Dancing", model: "gemini-3.5-flash")
        let merged = SongTagStore.merge(new: tag(source: nil, model: "gemini-flash-lite-latest"), old: old)
        XCTAssertEqual(merged.sourceTitle, "Dirty Dancing")
        XCTAssertTrue(merged.hasSource)
        XCTAssertEqual(merged.model, "gemini-flash-lite-latest")
    }

    func testBiggerModelsAnswerWins() {
        let old = tag(source: "Dirty Dancing", model: "gemini-flash-lite-latest")
        let merged = SongTagStore.merge(new: tag(source: nil, model: "gemini-3.5-flash"), old: old)
        XCTAssertFalse(merged.hasSource)
    }

    func testOnlySmallOrUnknownModelsAreAskedAgain() {
        XCTAssertTrue(tag(source: nil, model: nil).fromSmallModel)
        XCTAssertTrue(tag(source: nil, model: "gemini-flash-lite-latest").fromSmallModel)
        XCTAssertFalse(tag(source: nil, model: "gemini-3.5-flash").fromSmallModel)
    }
}
