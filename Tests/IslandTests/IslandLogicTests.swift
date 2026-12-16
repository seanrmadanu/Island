import XCTest
import IslandLimits
@testable import Island

/// The island's sizes in each state.
final class IslandMetricsTests: XCTestCase {
    let notched = IslandMetrics(notch: CGSize(width: 185, height: 32))
    let plain = IslandMetrics(notch: .zero)

    func testNotchDetection() {
        XCTAssertTrue(notched.hasNotch)
        XCTAssertFalse(plain.hasNotch)
        XCTAssertEqual(plain.notch, CGSize(width: 190, height: 26), "a Mac without a notch gets a small sliver")
    }

    func testCollapsedMatchesNotch() {
        XCTAssertEqual(notched.size(for: .collapsed, media: 0), notched.notch)
        XCTAssertEqual(plain.size(for: .collapsed, media: 0).height, 0, "nothing shows at rest without a notch")
    }

    func testCompactAddsTwoEars() {
        let s = notched.size(for: .compact, media: 1)
        XCTAssertEqual(s.width, 185 + 2 * notched.ear)
        XCTAssertEqual(s.height, 32)
    }

    func testOpenStatesFitTheWindow() {
        let window = notched.windowSize
        for display: IslandHub.Display in [.alert, .page(.home), .page(.tool("x"))] {
            for media in [0, 1, 5] {
                let s = notched.size(for: display, media: media, gifRow: true, tools: 12)
                XCTAssertLessThanOrEqual(s.width, window.width, "\(display) is wider than the window")
                XCTAssertLessThanOrEqual(s.height, window.height, "\(display) is taller than the window")
                XCTAssertGreaterThan(s.height, notched.band, "\(display) has no room below the notch")
            }
        }
    }

    func testHomeGrowsForMusicAndGifs() {
        let none = notched.size(for: .page(.home), media: 0)
        let music = notched.size(for: .page(.home), media: 1, gifRow: true)
        XCTAssertGreaterThanOrEqual(music.height, none.height)
        XCTAssertGreaterThanOrEqual(none.height, notched.band + 140, "home keeps its minimum height")
    }
}

/// The sky behind the clock.
final class SkyTests: XCTestCase {
    private func at(_ h: Double) -> Date { Calendar.current.startOfDay(for: Date()).addingTimeInterval(h * 3600) }

    func testPhasesThroughTheDay() {
        let rise = at(6.75), set = at(17)
        let kinds: [(Double, SkyCanvas.Phase.Kind)] = [
            (7, .dawn), (12, .day), (16.5, .evening), (20, .night), (1, .deepNight), (23.75, .deepNight), (5.5, .night),
        ]
        for (h, kind) in kinds {
            XCTAssertEqual(SkyCanvas.phase(at: at(h), sunrise: rise, sunset: set).kind, kind, "at \(h) h")
        }
    }

    func testSunArc() {
        let rise = at(6), set = at(18)
        XCTAssertEqual(SkyCanvas.phase(at: at(12), sunrise: rise, sunset: set).sun, 0.5, accuracy: 0.001)
        XCTAssertEqual(SkyCanvas.phase(at: at(3), sunrise: rise, sunset: set).sun, 0, "clamped before sunrise")
        XCTAssertEqual(SkyCanvas.phase(at: at(22), sunrise: rise, sunset: set).sun, 1, "clamped after sunset")
    }

    func testWorksWithoutSunTimes() {
        XCTAssertEqual(SkyCanvas.phase(at: at(12), sunrise: nil, sunset: nil).kind, .day)
        XCTAssertEqual(SkyCanvas.phase(at: at(2), sunrise: nil, sunset: nil).kind, .deepNight)
    }

    func testDarknessRange() {
        for h in stride(from: 0.0, to: 24, by: 0.25) {
            let d = SkyCanvas.phase(at: at(h), sunrise: at(6.75), sunset: at(17)).darkness
            XCTAssert((0...1).contains(d), "darkness \(d) at \(h) h")
        }
    }

    func testWeatherFromWMOCodes() {
        let cases: [(Int?, SkyWeather)] = [
            (nil, .clear), (0, .clear), (1, .partlyCloudy), (2, .partlyCloudy), (3, .cloudy), (45, .fog), (48, .fog),
            (51, .drizzle), (57, .drizzle), (61, .rain), (67, .rain), (80, .rain), (82, .rain), (71, .snow), (77, .snow),
            (85, .snow), (86, .snow), (95, .storm), (99, .storm), (12345, .cloudy),
        ]
        for (code, sky) in cases { XCTAssertEqual(SkyWeather(code: code), sky, "code \(String(describing: code))") }
    }

    func testCloudCoverOrder() {
        XCTAssertEqual(SkyWeather.clear.cover, 0)
        XCTAssertLessThan(SkyWeather.partlyCloudy.cover, SkyWeather.cloudy.cover)
        XCTAssertLessThan(SkyWeather.cloudy.cover, SkyWeather.storm.cover)
    }

    func testStableRandom() {
        XCTAssertEqual(SkyCanvas.rand(3, 7), SkyCanvas.rand(3, 7), "stars must not jump between frames")
        for i in 0..<200 { XCTAssert((0..<1).contains(SkyCanvas.rand(i, 1))) }
    }
}

/// Weather symbols and words from Open-Meteo's codes.
@MainActor
final class WeatherTextTests: XCTestCase {
    func testSymbols() {
        XCTAssertEqual(GlanceModel.symbol(0, day: true), "sun.max.fill")
        XCTAssertEqual(GlanceModel.symbol(0, day: false), "moon.stars.fill")
        XCTAssertEqual(GlanceModel.symbol(95, day: true), "cloud.bolt.rain.fill")
        XCTAssertEqual(GlanceModel.symbol(-1, day: true), "cloud.fill")
    }

    func testSummaries() {
        XCTAssertEqual(GlanceModel.summary(0), "Clear")
        XCTAssertEqual(GlanceModel.summary(63), "Rain")
        XCTAssertEqual(GlanceModel.summary(81), "Showers")
        XCTAssertEqual(GlanceModel.summary(73), "Snow")
    }
}

/// Audio Sync's packets, as the iPhone app reads them.
final class AudioSyncPacketTests: XCTestCase {
    func testRoundTrip() {
        var p = Packet(type: .audio, sourceID: 0xDEADBEEF, payload: Data([1, 2, 3, 4]))
        p.sequence = 42; p.sampleRate = 48_000; p.channels = 2; p.frameCount = 240; p.timestamp = 123_456_789
        let back = Packet(data: p.encoded())
        XCTAssertNotNil(back)
        XCTAssertEqual(back?.type, .audio)
        XCTAssertEqual(back?.sourceID, 0xDEADBEEF)
        XCTAssertEqual(back?.sequence, 42)
        XCTAssertEqual(back?.sampleRate, 48_000)
        XCTAssertEqual(back?.channels, 2)
        XCTAssertEqual(back?.frameCount, 240)
        XCTAssertEqual(back?.timestamp, 123_456_789)
        XCTAssertEqual(back?.payload, Data([1, 2, 3, 4]))
    }

    func testHeaderSize() {
        XCTAssertEqual(Packet(type: .hello, sourceID: 1).encoded().count, Packet.headerSize)
    }

    func testRejectsJunk() {
        XCTAssertNil(Packet(data: Data()))
        XCTAssertNil(Packet(data: Data(repeating: 0, count: 64)), "wrong magic")
        var bad = Packet(type: .audio, sourceID: 1).encoded()
        bad[5] = 99
        XCTAssertNil(Packet(data: bad), "unknown packet type")
        var old = Packet(type: .audio, sourceID: 1).encoded()
        old[4] = 0
        XCTAssertNil(Packet(data: old), "other protocol version")
    }

    func testSlicedDataStillParses() {
        // Network buffers often arrive as slices with a non-zero start index.
        let whole = Data([0xFF, 0xFF]) + Packet(type: .bye, sourceID: 7).encoded()
        XCTAssertEqual(Packet(data: whole.dropFirst(2))?.sourceID, 7)
    }

    func testPacketFitsInOneWiFiFrame() {
        let payload = AudioSyncProtocol.framesPerPacket * 2 * MemoryLayout<Int16>.size
        XCTAssertLessThan(Packet.headerSize + payload, 1_400)
    }
}

/// "Limit reset" pop-ups.
final class LimitResetTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func limits(_ used: Double, resetAgo: TimeInterval) -> UsageLimits {
        UsageLimits(fiveHour: .init(usedPercent: used, resetsAt: now.addingTimeInterval(-resetAgo)),
                    weekly: .init(usedPercent: 10, resetsAt: now.addingTimeInterval(86_400)), updated: now, plan: nil)
    }

    func testAnnouncesANearlyUsedLimitThatJustReset() {
        let due = AILimitsTool.dueResets(apps: [("Claude", limits(92, resetAgo: 60))], announced: [], now: now)
        XCTAssertEqual(due.map(\.label), ["5-hour"])
        XCTAssertEqual(due.first?.app, "Claude")
    }

    func testSkipsLightUseOldResetsAndRepeats() {
        XCTAssertTrue(AILimitsTool.dueResets(apps: [("Claude", limits(40, resetAgo: 60))], announced: [], now: now).isEmpty)
        XCTAssertTrue(AILimitsTool.dueResets(apps: [("Claude", limits(95, resetAgo: 3_600))], announced: [], now: now).isEmpty)
        let first = AILimitsTool.dueResets(apps: [("Claude", limits(95, resetAgo: 60))], announced: [], now: now)
        XCTAssertTrue(AILimitsTool.dueResets(apps: [("Claude", limits(95, resetAgo: 60))],
                                             announced: Set(first.map(\.id)), now: now).isEmpty)
    }

    func testFutureResetsAndMissingDataAreQuiet() {
        XCTAssertTrue(AILimitsTool.dueResets(apps: [("ChatGPT", limits(99, resetAgo: -600))], announced: [], now: now).isEmpty)
        XCTAssertTrue(AILimitsTool.dueResets(apps: [("ChatGPT", nil)], announced: [], now: now).isEmpty)
    }
}

/// "An AI is working on Island."
final class AgentWorkTests: XCTestCase {
    private var file: URL!
    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString).json")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    private func write(_ json: String) { try! Data(json.utf8).write(to: file) }

    func testFreshEntryNamesTheAgent() {
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970)}"#)
        XCTAssertEqual(AgentWork.current(file: file), "Claude")
    }

    func testStaleEntryIsIgnored() {
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970 - 25 * 60)}"#)
        XCTAssertNil(AgentWork.current(file: file))
    }

    func testBlankNameAndJunk() {
        write(#"{"by":"  ","updated":\#(Date().timeIntervalSince1970)}"#)
        XCTAssertEqual(AgentWork.current(file: file), "an AI assistant")
        write("not json")
        XCTAssertNil(AgentWork.current(file: file))
        try? FileManager.default.removeItem(at: file)
        XCTAssertNil(AgentWork.current(file: file))
    }

    func testProgressIsReadAndClamped() {
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970)}"#)
        XCTAssertNil(AgentWork.progress(file: file))
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970),"progress":42.4}"#)
        XCTAssertEqual(AgentWork.progress(file: file), 42)
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970),"progress":180}"#)
        XCTAssertEqual(AgentWork.progress(file: file), 100)
        write(#"{"by":"Claude","updated":\#(Date().timeIntervalSince1970 - 25 * 60),"progress":50}"#)
        XCTAssertNil(AgentWork.progress(file: file))
    }
}

/// Reading lyrics from LRCLIB.
final class LyricsParseTests: XCTestCase {
    func testLyricsfileWords() {
        let yaml = """
        version: '1.0'
        lines:
        - text: I watched you change
          start_ms: 19520
          end_ms: 28620
          words:
          - text: 'I '
            start_ms: 19520
          - text: 'watched '
            start_ms: 21140
          - text: change
            start_ms: 22460
        - text: It's like
          start_ms: 51880
          end_ms: 53000
          words:
          - text: 'It''s '
            start_ms: 51880
          - text: like
            start_ms: 52254
        plain: |
          I watched you change
        """
        let lines = LyricsParser.lyricsfile(yaml)!
        // A "♪" before the late first line and one for the long gap between the two lines.
        XCTAssertEqual(lines.map(\.text), ["\u{266A}", "I watched you change", "\u{266A}", "It's like"])
        XCTAssertEqual(lines[1].words.map(\.text), ["I ", "watched ", "change"])
        XCTAssertEqual(lines[1].words[1].start, 21.14, accuracy: 0.001)
        XCTAssertEqual(lines[1].words[1].end, 22.46, accuracy: 0.001)
        XCTAssertEqual(lines[3].words[0].text, "It's ")
        let lyrics = Lyrics(lines: lines, wordSynced: true)
        XCTAssertEqual(lyrics.lineIndex(at: 1), 0)
        XCTAssertEqual(lyrics.lineIndex(at: 22), 1)
        XCTAssertEqual(lyrics.lineIndex(at: 60), 3)
    }

    func testLRCSpreadsWordsOverTheLine() {
        let (lines, wordSynced) = LyricsParser.lrc("[00:01.00] one two\n[00:05.00] \n[00:09.00]three")!
        XCTAssertFalse(wordSynced)
        XCTAssertEqual(lines.map(\.text), ["one two", "\u{266A}", "three"])
        XCTAssertEqual(lines[0].words.count, 2)
        XCTAssertEqual(lines[0].words[0].start, 1, accuracy: 0.001)
        XCTAssertLessThan(lines[0].words[1].start, 5)
    }

    func testEnhancedLRCWordStamps() {
        let (lines, wordSynced) = LyricsParser.lrc("[00:01.00]<00:01.00>Hi <00:01.50>there\n[00:04.00]next")!
        XCTAssertTrue(wordSynced)
        XCTAssertEqual(lines[0].text, "Hi there")
        XCTAssertEqual(lines[0].words.map(\.start), [1, 1.5])
    }

    func testCleanedTitle() {
        XCTAssertEqual(LyricsStore.cleaned("Change - Remastered 2011"), "Change")
        XCTAssertEqual(LyricsStore.cleaned("Song (feat. Someone)"), "Song")
    }
}

/// Reading the song AI's answer.
final class SongTagParseTests: XCTestCase {
    func testPullsJSONOutOfAChattyReply() {
        let reply = """
        Sure! Here you go:
        ```json
        {"has_meme": true, "meme_name": "Dance", "gif_queries": ["a","b","c","d","e"], "mood": "HYPE", "energy": 1.7,
         "vibe_queries": ["x"], "confidence": 0.9, "source_type": "anime", "source_title": "Black Clover"}
        ```
        """
        let t = SongTagPrompt.parse(reply)
        XCTAssertNotNil(t)
        XCTAssertEqual(t?.mood, "hype")
        XCTAssertEqual(t?.gifQueries.count, 4, "at most four meme searches")
        XCTAssertEqual(t?.energy, 1, "energy is clamped to 0...1")
        XCTAssertEqual(t?.sourceType, "anime")
        XCTAssertEqual(t?.sourceTitle, "Black Clover")
    }

    func testUnknownMoodAndMissingSource() {
        let t = SongTagPrompt.parse(#"{"has_meme": false, "mood": "angry", "source_type": "anime", "source_title": null}"#)
        XCTAssertEqual(t?.mood, "happy")
        XCTAssertEqual(t?.sourceType, "none", "a source needs a title")
        XCTAssertTrue(t?.gifQueries.isEmpty ?? false, "no meme, no meme searches")
    }

    func testNoJSON() {
        XCTAssertNil(SongTagPrompt.parse("I don't know this song."))
        XCTAssertNil(SongTagPrompt.parse("{ broken"))
    }
}

/// Which GIFs belong to an anime or film, and KLIPY results in GIPHY's shape.
final class GifMatchTests: XCTestCase {
    func testSourceMatchNeedsTheTitleInTheGif() {
        XCTAssertTrue(SongGifs.sourceMatch(["title": "Black Clover Asta fight", "slug": "x"], ["black", "clover"]))
        XCTAssertFalse(SongGifs.sourceMatch(["title": "Clover field", "slug": "x"], ["black", "clover"]))
        XCTAssertFalse(SongGifs.sourceMatch(["title": "", "slug": "black-clover"], ["black", "clover"]), "untitled GIFs are skipped")
        XCTAssertFalse(SongGifs.sourceMatch(["title": "anything"], []))
    }

    func testKlipyShape() {
        let item: [String: Any] = ["id": 12, "slug": "hello", "title": "Hi",
                                   "file": ["sm": ["gif": ["url": "https://k/a.gif", "width": 100, "height": 80],
                                                   "jpg": ["url": "https://k/a.jpg"]]]]
        let g = KlipySource.giphyShaped(item)
        XCTAssertEqual(g?["id"] as? String, "klipy-12")
        XCTAssertEqual(g?["url"] as? String, "https://klipy.com/gifs/hello")
        XCTAssertNil(KlipySource.giphyShaped(["content": "ad"]), "ads are dropped")
    }

    func testMediaApps() {
        XCTAssertTrue(MediaApps.isMedia("com.spotify.client"))
        XCTAssertFalse(MediaApps.isMedia("com.apple.finder"))
        XCTAssertFalse(MediaApps.isMedia(nil))
    }
}
