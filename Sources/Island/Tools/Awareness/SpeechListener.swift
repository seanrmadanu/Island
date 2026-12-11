import AVFoundation
import AwarenessCore
import CoreMedia
import Speech

enum SpeechError: LocalizedError {
    case unsupportedLocale(String)
    case onDeviceUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let l):
            return "Speech recognition does not support \(l)."
        case .onDeviceUnavailable:
            return "On-device speech recognition isn't ready. Turn on Dictation in System Settings > Keyboard (this downloads the on-device model), then restart Awareness."
        }
    }
}

/// Continuous on-device speech recognition that reports names and casual call-outs as soon as they're heard.
///
/// On macOS 26 and later it uses SpeechAnalyzer + SpeechTranscriber with fast, volatile results (lowest latency, no
/// one-minute limit). Otherwise, or if that can't start, it falls back to SFSpeechRecognizer with partial results,
/// recycling the request every ~50 s with a short overlap so no audio is lost in between.
///
/// Every word is placed on one timeline (seconds since the first audio buffer), so a word seen again in a revised or
/// overlapping result is recognised as the same word and alerts once.
final class SpeechListener: @unchecked Sendable {
    struct Hit: Sendable {
        enum Kind: Sendable { case name, greeting }
        var kind: Kind = .name
        let phrase: String
        /// The word it stands for ("yo" for a heard "yoh"); names all count as one.
        var canonical: String = ""
        let transcript: String
        /// Absolute frame range of the trigger words, when the recognizer provided timings.
        let startFrame: Int64?
        let endFrame: Int64?
        /// Seconds from the end of the word to the alert, when the recognizer provided timings.
        var latency: Double? = nil

        /// Repeats of the same word share a cooldown; different words don't.
        var cooldownKey: String { canonical.isEmpty ? phrase.lowercased() : canonical }
    }

    var onHit: (@Sendable (Hit) -> Void)?
    var onStatus: (@Sendable (String) -> Void)?
    /// One line per call word that was considered and turned down, with the reason.
    var onDebug: (@Sendable (String) -> Void)?
    private(set) var engineName = "starting"

    private let localeID: String
    private let allowServer: Bool
    private let sampleRate: Double
    private let names: TriggerMatcher
    private let greetings: TriggerMatcher?
    /// Likely mis-hearings of short greetings, accepted only when said on their own.
    private static let aliases: [String: String] = ["you": "yo", "yoh": "yo", "yow": "yo",
                                                    "high": "hi", "hai": "hi", "hay": "hey", "hate": "hey"]
    private let contextual: [String]
    /// The name list has Sean (or a spelling of it): its sound-alikes count when said like a call.
    private let listensForSean: Bool
    private static let nameSpellings: Set<String> = ["sean", "shawn", "shaun", "shon"]

    private let queue = DispatchQueue(label: "awareness.speech")
    private let lock = NSLock()
    private var running = false
    private var firstFrame: Int64 = -1
    private var latestFrame: Int64 = 0

    // Detection state (guarded by lock).
    private var fired: [(key: String, time: Double, timed: Bool)] = []
    private var turnedDown: [(key: String, time: Double, timed: Bool)] = []
    private var recheckScheduled = false
    private var lastWords: [Word] = []

    // Engines.
    private var sf: SFEngine?
    private var analyzer: AnyObject?
    private var analyzerAppend: ((AVAudioPCMBuffer) -> Void)?

    init(localeID: String, phrases: [String], greetings: [String] = [], sampleRate: Double, allowServer: Bool) throws {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else {
            throw SpeechError.unsupportedLocale(localeID)
        }
        if !r.supportsOnDeviceRecognition && !allowServer { throw SpeechError.onDeviceUnavailable }
        self.localeID = localeID
        self.allowServer = allowServer
        self.sampleRate = sampleRate
        var nameList = phrases
        if phrases.contains(where: { $0.lowercased() == "sean" }) { nameList += ["Shon", "Shaun", "Shawn"] }
        names = TriggerMatcher(phrases: nameList)
        self.greetings = greetings.isEmpty ? nil : TriggerMatcher(phrases: greetings)
        contextual = phrases + greetings + ["excuse me", "hey Sean", "yo Sean"]
        listensForSean = nameList.contains { Self.nameSpellings.contains($0.lowercased()) }
    }

    static func requestAuthorization(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { done(status == .authorized) }
        }
    }

    func start() {
        lock.lock(); running = true; lock.unlock()
        if #available(macOS 26, *), Self.useAnalyzer {
            let engine = AnalyzerEngine(localeID: localeID, contextual: contextual, sampleRate: sampleRate) { [weak self] words, final in
                self?.process(words)
            }
            Task {
                do {
                    try await engine.start()
                    self.lock.lock()
                    let still = self.running
                    if still {
                        self.analyzer = engine
                        self.analyzerAppend = { [weak engine] b in engine?.append(b) }
                        self.engineName = "SpeechAnalyzer"
                    }
                    self.lock.unlock()
                    if still { self.onStatus?("Speech: using SpeechAnalyzer (fast results)") } else { await engine.stop() }
                } catch {
                    self.onStatus?("Speech: SpeechAnalyzer unavailable (\(error.localizedDescription)); using SFSpeechRecognizer")
                    self.startSF()
                }
            }
        } else {
            startSF()
        }
    }

    /// SFSpeechRecognizer is the default. SpeechAnalyzer (macOS 26) only with `ISLAND_SPEECH_ENGINE=analyzer`
    /// (or `--speech-analyzer`): on 72 test calls from 12 voices (11 Dec) it caught 43 against SFSpeech's 51-52.
    /// It often writes another voice's "Sean" as "sure" or "s", and missed far more quiet and far-away calls.
    static var useAnalyzer: Bool { ProcessInfo.processInfo.environment["ISLAND_SPEECH_ENGINE"] == "analyzer"
        || CommandLine.arguments.contains("--speech-analyzer") }

    private func startSF() {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else { return }
        let engine = SFEngine(recognizer: r, onDeviceOnly: r.supportsOnDeviceRecognition || !allowServer,
                              contextual: contextual, queue: queue,
                              streamTime: { [weak self] in self?.heardUntil() ?? 0 },
                              onWords: { [weak self] words in self?.process(words) },
                              onStatus: { [weak self] in self?.onStatus?($0) })
        lock.lock()
        guard running else { lock.unlock(); return }
        sf = engine
        engineName = "SFSpeechRecognizer"
        lock.unlock()
        engine.start()
    }

    func stop() {
        lock.lock()
        running = false
        let s = sf, a = analyzer
        sf = nil; analyzer = nil; analyzerAppend = nil
        lock.unlock()
        s?.stop()
        if #available(macOS 26, *), let a = a as? AnalyzerEngine { Task { await a.stop() } }
    }

    /// Called from the audio thread.
    func append(_ buffer: AVAudioPCMBuffer, startFrame: Int64) {
        lock.lock()
        if firstFrame < 0 { firstFrame = startFrame }
        latestFrame = startFrame + Int64(buffer.frameLength)
        let s = sf, a = analyzerAppend
        let t = Double(startFrame - firstFrame) / sampleRate
        lock.unlock()
        if let a { a(buffer) } else { s?.append(buffer, at: t) }
    }


    static let traceHits = CommandLine.arguments.contains("--listen-test")
    private func heardUntilLocked() -> Double { firstFrame < 0 ? 0 : Double(latestFrame - firstFrame) / sampleRate }

    /// Seconds of audio received so far (the shared timeline).
    private func heardUntil() -> Double {
        lock.lock(); defer { lock.unlock() }
        return firstFrame < 0 ? 0 : Double(latestFrame - firstFrame) / sampleRate
    }

    // MARK: Detection

    /// One recognized word on the shared timeline. `timed` is false when the recognizer gave no timing and the time is
    /// when the word first showed up.
    struct Word { let text: String; let start: Double; let end: Double; let timed: Bool }

    /// `defaults write <Island> awareness.debugWords -bool YES`: logs what the recognizer hears (for diagnosing).
    static let debugWords = UserDefaults.standard.bool(forKey: "awareness.debugWords")
        || CommandLine.arguments.contains("--listen-test")

    private func process(_ words: [Word]) {
        lock.lock()
        lastWords = words
        lock.unlock()
        if Self.debugWords { onDebug?("Words: " + words.suffix(8).map(\.text).joined(separator: " ")) }
        evaluate(words)
    }

    private func evaluate(_ words: [Word]) {
        let heard = heardUntil()
        let tokens = words.map(\.text)
        let transcript = tokens.suffix(12).joined(separator: " ")
        var callIndex = Set<Int>()
        let nameMatches = names.matches(tokens: tokens)
        for m in nameMatches { for k in m.start..<(m.start + m.length) { callIndex.insert(k) } }
        let greetMatches = greetings?.matches(tokens: tokens) ?? []
        for m in greetMatches { for k in m.start..<(m.start + m.length) { callIndex.insert(k) } }
        var aliasAt: [Int: String] = [:]
        if greetings != nil {
            for (k, t) in tokens.enumerated() where !callIndex.contains(k) {
                if let c = Self.aliases[t] { aliasAt[k] = c }
            }
        }

        // Names (and anything else in the "call me" list): right away, on the first partial that has them.
        // The name and its spellings share one key; other words in that list ("hi") get their own.
        let nameStarts = Set(nameMatches.map(\.start))
        for m in nameMatches {
            let w = words[m.start], last = words[m.start + m.length - 1]
            let key = Self.nameSpellings.contains(m.phrase.lowercased()) ? "name" : m.phrase.lowercased()
            report(Hit(kind: .name, phrase: m.phrase, canonical: key, transcript: transcript,
                       startFrame: frame(w), endFrame: frame(last, end: true),
                       latency: last.timed ? heard - last.end : nil), at: w.start, timed: w.timed, key: key)
        }

        // Casual call-outs: as soon as the quick gate is sure.
        let gateWords = words.map { CallOutGate.Word(text: $0.text, start: $0.start, end: $0.end) }
        var undecided = false

        // Sound-alikes of the name (other people's voices often come out as "son", "shon", "shown"): only when said
        // like a call. Reported as the name, so the name's cooldown covers both.
        if listensForSean {
            for (k, t) in tokens.enumerated() where !callIndex.contains(k) && CallOutGate.seanSoundAlikes.contains(t) {
                let w = words[k]
                if alreadyHandled("name", at: w.start, timed: w.timed) { continue }
                switch CallOutGate.nameLikeJudge(words: gateWords, index: k, heardUntil: heard,
                                                 isCallWord: { callIndex.contains($0) }) {
                case .callOut:
                    report(Hit(kind: .name, phrase: t, canonical: "name", transcript: transcript,
                               startFrame: frame(w), endFrame: frame(w, end: true),
                               latency: w.timed ? heard - w.end : nil), at: w.start, timed: w.timed, key: "name")
                case .undecided: undecided = true
                case .notCallOut: break
                }
            }
        }
        func judge(index: Int, length: Int, phrase: String, canonical: String, strict: Bool) {
            let w = words[index], last = words[index + length - 1]
            if alreadyHandled(canonical, at: w.start, timed: w.timed) { return }
            let (verdict, why) = CallOutGate.quickJudge(words: gateWords, index: index, length: length, heardUntil: heard,
                                                        strict: strict,
                                                        isCallWord: { callIndex.contains($0) })
            switch verdict {
            case .undecided: undecided = true
            case .notCallOut: turnDown(canonical, heard: phrase, at: w.start, timed: w.timed, why: why)
            case .callOut:
                report(Hit(kind: .greeting, phrase: phrase, canonical: canonical, transcript: transcript,
                           startFrame: frame(w), endFrame: frame(last, end: true),
                           latency: last.timed ? heard - last.end : nil), at: w.start, timed: w.timed, key: canonical)
            }
        }
        for m in greetMatches where !nameStarts.contains(m.start) {    // already reported as a name-list word
            judge(index: m.start, length: m.length, phrase: m.phrase, canonical: m.phrase.lowercased(), strict: false)
        }
        for (k, c) in aliasAt.sorted(by: { $0.key < $1.key }) {
            judge(index: k, length: 1, phrase: c, canonical: c, strict: true)
        }
        if undecided { scheduleRecheck() }
    }

    /// Same word near the same moment = the same word seen again in a newer result. Untimed words carry the time
    /// they first showed up, which runs up to ~2 s behind the audio, so they get a wider window.
    private static func same(_ a: (key: String, time: Double, timed: Bool), _ key: String, _ t: Double, _ timed: Bool) -> Bool {
        a.key == key && abs(a.time - t) < (a.timed && timed ? 0.8 : 2.5)
    }

    private func alreadyHandled(_ key: String, at t: Double, timed: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return fired.contains { Self.same($0, key, t, timed) } || turnedDown.contains { Self.same($0, key, t, timed) }
    }

    private func report(_ hit: Hit, at t: Double, timed: Bool, key: String) {
        lock.lock()
        if fired.contains(where: { Self.same($0, key, t, timed) }) { lock.unlock(); return }
        fired.append((key, t, timed))
        if Self.traceHits { onDebug?(String(format: "fire %@ t=%.2f timed=%d heard=%.2f", key, t, timed ? 1 : 0, heardUntilLocked())) }
        if fired.count > 60 { fired.removeFirst(fired.count - 60) }
        lock.unlock()
        onHit?(hit)
    }

    private func turnDown(_ key: String, heard phrase: String, at t: Double, timed: Bool, why: String) {
        lock.lock()
        turnedDown.append((key, t, timed))
        if turnedDown.count > 60 { turnedDown.removeFirst(turnedDown.count - 60) }
        lock.unlock()
        onDebug?("Ignored \u{201C}\(phrase)\u{201D}: \(why)")
    }

    /// Re-checks undecided greetings as silence builds up, even when no new result arrives.
    private func scheduleRecheck() {
        lock.lock()
        if recheckScheduled { lock.unlock(); return }
        recheckScheduled = true
        lock.unlock()
        queue.asyncAfter(deadline: .now() + 0.1) {
            self.lock.lock()
            self.recheckScheduled = false
            let words = self.lastWords, live = self.running
            self.lock.unlock()
            if live { self.evaluate(words) }
        }
    }

    private func frame(_ w: Word, end: Bool = false) -> Int64? {
        guard w.timed else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard firstFrame >= 0 else { return nil }
        return firstFrame + Int64((end ? w.end : w.start) * sampleRate)
    }
}

// MARK: - SFSpeechRecognizer engine

/// Partial results, recycled every ~50 s. The new request starts before the old one ends (1.5 s overlap), and a
/// request that finishes on its own is replaced at once, so audio keeps flowing into a live request.
private final class SFEngine: @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let onDeviceOnly: Bool
    private let contextual: [String]
    private let queue: DispatchQueue
    private let streamTime: () -> Double
    private let onWords: ([SpeechListener.Word]) -> Void
    private let onStatus: (String) -> Void
    private let lock = NSLock()

    private final class Pass {
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        /// Timeline time of this request's first buffer.
        var origin: Double = -1
        /// When each word position first showed up, with the word it held then (a changed word gets a new time).
        var firstSeen: [(text: String, time: Double)] = []
        let started = Date()
        var ending = false
        init(_ r: SFSpeechAudioBufferRecognitionRequest) { request = r }
    }
    private var current: Pass?
    private var draining: Pass?
    private var running = false

    init(recognizer: SFSpeechRecognizer, onDeviceOnly: Bool, contextual: [String],
         queue: DispatchQueue, streamTime: @escaping () -> Double,
         onWords: @escaping ([SpeechListener.Word]) -> Void, onStatus: @escaping (String) -> Void) {
        self.recognizer = recognizer
        self.onDeviceOnly = onDeviceOnly
        self.contextual = contextual
        self.queue = queue
        self.streamTime = streamTime
        self.onWords = onWords
        self.onStatus = onStatus
    }

    func start() {
        lock.lock(); running = true; lock.unlock()
        begin()
    }

    func stop() {
        lock.lock()
        running = false
        let passes = [current, draining].compactMap { $0 }
        current = nil; draining = nil
        lock.unlock()
        for p in passes { p.request.endAudio(); p.task?.cancel() }
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: Double) {
        lock.lock()
        let cur = current, old = draining
        if let cur, cur.origin < 0 { cur.origin = time }
        let recycle = cur.map { !$0.ending && Date().timeIntervalSince($0.started) > 50 } ?? false
        if recycle { cur?.ending = true }
        lock.unlock()
        cur?.request.append(buffer)
        old?.request.append(buffer)
        if recycle { queue.async { self.begin(overlap: true) } }
    }

    /// Starts a new request. With `overlap`, the previous one keeps getting audio for 1.5 s before it's ended.
    private func begin(overlap: Bool = false) {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = onDeviceOnly
        req.contextualStrings = contextual
        req.taskHint = .dictation
        req.addsPunctuation = false
        let pass = Pass(req)
        lock.lock()
        guard running else { lock.unlock(); return }
        let previous = current
        current = pass
        if overlap { draining = previous }
        lock.unlock()
        if let previous {
            if overlap {
                queue.asyncAfter(deadline: .now() + 1.5) {
                    previous.request.endAudio()
                    self.lock.lock()
                    if self.draining === previous { self.draining = nil }
                    self.lock.unlock()
                    // Let its last result arrive, then drop it.
                    self.queue.asyncAfter(deadline: .now() + 3) { previous.task?.cancel() }
                }
            } else {
                previous.request.endAudio()
                previous.task?.cancel()
            }
        }
        pass.task = recognizer.recognitionTask(with: req) { [weak self, weak pass] result, error in
            guard let self, let pass else { return }
            self.handle(pass, result: result, error: error)
        }
    }

    private func handle(_ pass: Pass, result: SFSpeechRecognitionResult?, error: Error?) {
        lock.lock()
        let isCurrent = pass === current
        let live = isCurrent || pass === draining || pass.ending
        lock.unlock()
        guard live else { return }

        if let result {
            let now = streamTime()
            let segments = result.bestTranscription.segments
            var words: [SpeechListener.Word] = []
            lock.lock()
            let origin = max(0, pass.origin)
            var k = 0
            var seen: [(text: String, time: Double)] = []
            var cursor = pass.firstSeen.startIndex
            for seg in segments {
                for token in TriggerMatcher.tokenize(seg.substring) {
                    // Keep a word's first-seen time when a revised result still has it, even at a different position.
                    if let j = pass.firstSeen[cursor...].firstIndex(where: { $0.text == token }) {
                        seen.append(pass.firstSeen[j]); cursor = j + 1
                    } else {
                        seen.append((token, now))
                    }
                    if seg.duration > 0 {
                        words.append(.init(text: token, start: origin + seg.timestamp,
                                           end: origin + seg.timestamp + seg.duration, timed: true))
                    } else {
                        let t = seen[k].time
                        words.append(.init(text: token, start: t, end: t, timed: false))
                    }
                    k += 1
                }
            }
            pass.firstSeen = seen
            lock.unlock()
            onWords(words)
            if result.isFinal, isCurrent { begin() }        // finished on its own: replace it right away
            if result.isFinal { return }
        }
        if let error, isCurrent {
            let ns = error as NSError
            // 1110 = "no speech detected", 216/301 = cancelled. Those are routine; just start over.
            if ![1110, 216, 301].contains(ns.code) {
                onStatus("Speech recognition hiccup: \(ns.localizedDescription)")
            }
            begin()
        }
    }
}

// MARK: - SpeechAnalyzer engine (macOS 26+)

@available(macOS 26, *)
private final class AnalyzerEngine: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unsupported, notInstalled, noFormat
        var errorDescription: String? {
            switch self {
            case .unsupported: return "this language isn\u{2019}t supported"
            case .notInstalled: return "the speech model isn\u{2019}t downloaded"
            case .noFormat: return "no audio format"
            }
        }
    }

    private let localeID: String
    private let contextual: [String]
    private let sampleRate: Double
    private let onWords: ([SpeechListener.Word], Bool) -> Void
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var outFormat: AVAudioFormat?
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    /// Final words of the last ~20 s, plus the latest volatile guess after them.
    private var finalized: [SpeechListener.Word] = []
    private var volatile: [SpeechListener.Word] = []

    init(localeID: String, contextual: [String], sampleRate: Double,
         onWords: @escaping ([SpeechListener.Word], Bool) -> Void) {
        self.localeID = localeID
        self.contextual = contextual
        self.sampleRate = sampleRate
        self.onWords = onWords
    }

    func start() async throws {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID))
        else { throw Failure.unsupported }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])
        // Only use a model that's already on this Mac; downloading is left to the system.
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw Failure.notInstalled }
        guard let natural = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: natural)
        else { throw Failure.noFormat }
        outFormat = format
        converter = AVAudioConverter(from: natural, to: format)
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        continuation = cont
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = contextual
        try? await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        self.analyzer = analyzer
        resultsTask = Task { [weak self] in
            do {
                for try await r in transcriber.results { self?.take(r) }
            } catch {}
        }
    }

    func stop() async {
        continuation?.finish()
        resultsTask?.cancel()
        await analyzer?.cancelAndFinishNow()
    }

    /// Audio thread: convert to the model's format and queue it.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let outFormat, let continuation else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }

    private func take(_ r: SpeechTranscriber.Result) {
        var words: [SpeechListener.Word] = []
        for run in r.text.runs {
            let text = String(r.text[run.range].characters)
            let tokens = TriggerMatcher.tokenize(text)
            guard !tokens.isEmpty else { continue }
            let range = run.audioTimeRange ?? r.range
            let s = range.start.seconds, e = range.end.seconds
            guard s.isFinite, e.isFinite else { continue }
            let step = (e - s) / Double(tokens.count)
            for (i, t) in tokens.enumerated() {
                words.append(.init(text: t, start: s + step * Double(i), end: s + step * Double(i + 1), timed: true))
            }
        }
        lock.lock()
        let cut = r.range.start.seconds
        if r.isFinal {
            finalized.removeAll { $0.start >= cut }
            finalized += words
            if let last = finalized.last { finalized.removeAll { $0.end < last.end - 20 } }
            volatile.removeAll { $0.start < r.range.end.seconds }
        } else {
            volatile = words
        }
        let lastFinal = finalized.last?.end ?? -1
        let all = finalized + volatile.filter { $0.start >= lastFinal - 0.01 }
        lock.unlock()
        onWords(all, r.isFinal)
    }
}
