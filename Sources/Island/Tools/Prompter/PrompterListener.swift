import AVFoundation
import Speech
import os

/// On-device speech recognition for the Prompter: reports every word heard since it started, several times a
/// second. Nothing leaves the Mac. Uses SpeechAnalyzer on macOS 26 and later; on older systems,
/// SFSpeechRecognizer, restarted every 50 s (it stops itself after about a minute).
final class PrompterListener: @unchecked Sendable {
    var onWords: (@MainActor ([String]) -> Void)?
    var onProblem: (@MainActor (String) -> Void)?

    private let engine = AVAudioEngine()
    private let log = Logger(subsystem: "local.island.hub", category: "prompter")
    private var running = false
    private let lock = NSLock()
    /// Where audio goes: the analyzer (new) or a recognition request (old).
    private var sink: ((AVAudioPCMBuffer) -> Void)?
    private var analyzer: AnyObject?
    private var fallback: Fallback?

    /// Asks for the microphone and speech recognition (once), then starts listening.
    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                Task { @MainActor in
                    guard status == .authorized else {
                        self.onProblem?("Allow Island in System Settings \u{203A} Privacy & Security \u{203A} Speech Recognition")
                        return
                    }
                    guard mic else {
                        self.onProblem?("Allow Island in System Settings \u{203A} Privacy & Security \u{203A} Microphone")
                        return
                    }
                    await self.begin()
                }
            }
        }
    }

    @MainActor
    private func begin() async {
        running = true
        // For testing: ISLAND_PROMPTER_AUDIO=<file> plays a recording in, in real time, instead of the microphone.
        let testFile = ProcessInfo.processInfo.environment["ISLAND_PROMPTER_AUDIO"].flatMap { try? AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
        let format = testFile?.processingFormat ?? engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { onProblem?("No microphone found"); return }

        var started = false
        if #available(macOS 26, *) {
            let a = PrompterAnalyzer(sampleRate: format.sampleRate) { [weak self] words in
                Task { @MainActor in self?.onWords?(words) }
            }
            do {
                try await a.start()
                analyzer = a
                setSink { a.append($0) }
                started = true
                log.notice("listening with SpeechAnalyzer")
            } catch {
                log.notice("SpeechAnalyzer unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
        if !started {
            guard let f = Fallback(onWords: { [weak self] words in Task { @MainActor in self?.onWords?(words) } }) else {
                onProblem?("Speech recognition isn\u{2019}t available. Turn on Dictation in System Settings \u{203A} Keyboard.")
                return
            }
            fallback = f
            f.start()
            setSink { f.append($0) }
            log.notice("listening with SFSpeechRecognizer")
        }
        guard running else { await end(); return }

        if let testFile {
            feed(testFile)
            return
        }
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.send(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            onProblem?("Couldn\u{2019}t start the microphone: \(error.localizedDescription)")
        }
    }

    private func setSink(_ s: @escaping (AVAudioPCMBuffer) -> Void) { lock.lock(); sink = s; lock.unlock() }
    private func send(_ buffer: AVAudioPCMBuffer) { lock.lock(); let s = sink; lock.unlock(); s?(buffer) }

    private func feed(_ file: AVAudioFile) {
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        DispatchQueue.global().async { [weak self] in
            while let self, self.running {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk),
                      (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 else { break }
                self.send(buffer)
                Thread.sleep(forTimeInterval: 0.1)
            }
            self?.log.notice("test audio finished")
        }
    }

    @MainActor
    func stop() {
        running = false
        Task { await end() }
    }

    @MainActor
    private func end() async {
        setSink { _ in }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        fallback?.stop(); fallback = nil
        if #available(macOS 26, *), let a = analyzer as? PrompterAnalyzer { await a.stop() }
        analyzer = nil
    }

    // MARK: - SFSpeechRecognizer (before macOS 26)

    private final class Fallback: @unchecked Sendable {
        private let recognizer: SFSpeechRecognizer
        private let onWords: ([String]) -> Void
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var task: SFSpeechRecognitionTask?
        private var timer: Timer?
        /// Words from recognitions that already ended, so the count only grows.
        private var earlier: [String] = []
        private var current: [String] = []

        init?(onWords: @escaping ([String]) -> Void) {
            guard let r = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
                  r.isAvailable else { return nil }
            recognizer = r
            self.onWords = onWords
        }

        func start() {
            next()
            let t = Timer(timeInterval: 50, repeats: true) { [weak self] _ in self?.next() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }

        func append(_ b: AVAudioPCMBuffer) { lock.lock(); let r = request; lock.unlock(); r?.append(b) }

        private func next() {
            lock.lock()
            request?.endAudio()
            earlier += current
            current = []
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request
            lock.unlock()
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    self.lock.lock()
                    if self.request === request { self.current = ScriptFollower.words(result.bestTranscription.formattedString) }
                    let all = self.earlier + self.current
                    self.lock.unlock()
                    Logger(subsystem: "local.island.hub", category: "prompter").debug("heard \(all.count) words")
                    self.onWords(all)
                }
                if let error { Logger(subsystem: "local.island.hub", category: "prompter").notice("recognition ended: \(error.localizedDescription, privacy: .public)") }
                if error != nil || result?.isFinal == true {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self, self.timer != nil, self.request === request else { return }
                        self.next()
                    }
                }
            }
        }

        func stop() {
            timer?.invalidate(); timer = nil
            request?.endAudio(); task?.cancel()
        }
    }
}

// MARK: - SpeechAnalyzer (macOS 26+)

@available(macOS 26, *)
private final class PrompterAnalyzer: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unsupported, notInstalled, noFormat
        var errorDescription: String? {
            switch self {
            case .unsupported: "this language isn\u{2019}t supported"
            case .notInstalled: "the speech model isn\u{2019}t downloaded"
            case .noFormat: "no audio format"
            }
        }
    }

    private let sampleRate: Double
    private let onWords: ([String]) -> Void
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var inFormat: AVAudioFormat?
    private var outFormat: AVAudioFormat?
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finals: [String] = []
    private var volatile: [String] = []

    init(sampleRate: Double, onWords: @escaping ([String]) -> Void) {
        self.sampleRate = sampleRate
        self.onWords = onWords
    }

    func start() async throws {
        guard SpeechTranscriber.isAvailable else { throw Failure.unsupported }
        // A model already on this Mac, in the Mac's language if there is one (downloading is left to the system).
        let installed = await SpeechTranscriber.installedLocales
        let language = Locale.current.language.languageCode
        var found = installed.first { $0.identifier(.bcp47) == Locale.current.identifier(.bcp47) }
            ?? installed.first { $0.language.languageCode == language }
            ?? installed.first { $0.language.languageCode == .english }
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) }
        guard let locale = found else { throw Failure.unsupported }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { throw Failure.notInstalled }
        guard let natural = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: natural)
        else { throw Failure.noFormat }
        inFormat = natural
        outFormat = format
        converter = AVAudioConverter(from: natural, to: format)
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        continuation = cont
        let analyzer = SpeechAnalyzer(modules: [transcriber])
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

    /// Audio thread: down to one channel, into the model's format, and queued.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let inFormat, let outFormat, let continuation else { return }
        let mono: AVAudioPCMBuffer
        if buffer.format.channelCount == 1, buffer.format.commonFormat == .pcmFormatFloat32 {
            mono = buffer
        } else {
            guard let m = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: buffer.frameLength),
                  let src = buffer.floatChannelData, let dst = m.floatChannelData else { return }
            m.frameLength = buffer.frameLength
            for i in 0..<Int(buffer.frameLength) { dst[0][i] = src[0][i] }
            mono = m
        }
        let ratio = outFormat.sampleRate / mono.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(mono.frameLength) * ratio) + 32)
        else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return mono
        }
        if error == nil, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }

    private func take(_ r: SpeechTranscriber.Result) {
        let words = ScriptFollower.words(String(r.text.characters))
        lock.lock()
        if r.isFinal { finals += words; volatile = [] } else { volatile = words }
        let all = finals + volatile
        lock.unlock()
        onWords(all)
    }
}
