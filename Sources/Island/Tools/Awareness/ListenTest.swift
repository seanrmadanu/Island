import AVFoundation
import AwarenessCore
import Foundation

/// `Island --listen-test <list> <out>`: plays prepared voice clips (from `say`) into the speech listener at real-time
/// pace, as if they came from the mic, and writes how many call-outs were caught and how fast. Nothing is played aloud
/// and no alert is shown. Each list line: `kind|expected phrase or -|text|seconds of silence after|clip path`.
/// The cooldown applied is the same as the Awareness alert's (per word, `cooldownSeconds`).
enum ListenTest {
    struct Clip { let kind, expect, text: String; let gap: Double; let path: String }
    struct Played { let clip: Clip; let start: Date; let end: Date; var latency: Double? = nil }

    static func run(listPath: String, outPath: String) async -> Int32 {
        var out = ""
        func say(_ s: String) { out += s + "\n"; print(s) }
        guard let list = try? String(contentsOfFile: listPath, encoding: .utf8) else { print("No list"); return 1 }
        let clips = list.split(separator: "\n").compactMap { line -> Clip? in
            let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard p.count >= 5, let g = Double(p[3]) else { return nil }
            return Clip(kind: p[0], expect: p[1].lowercased(), text: p[2], gap: g, path: p[4])
        }
        let config = ConfigStore.load()
        let rate = 48_000.0
        let listener: SpeechListener
        do {
            listener = try SpeechListener(localeID: config.locale, phrases: config.triggerPhrases,
                                          greetings: config.greetingPhrases, sampleRate: rate,
                                          allowServer: config.allowServerRecognition || ProcessInfo.processInfo.environment["ISLAND_SERVER"] != nil)
        } catch { print("Listener failed: \(error.localizedDescription)"); return 1 }

        let lock = NSLock()
        var played: [Played] = []
        var hits: [(Date, SpeechListener.Hit)] = []
        listener.onHit = { hit in lock.lock(); hits.append((Date(), hit)); lock.unlock() }
        let statusLock = NSLock()
        var statuses: [String] = []
        listener.onStatus = { m in statusLock.lock(); statuses.append(m); statusLock.unlock() }
        listener.onDebug = { m in statusLock.lock(); statuses.append(m); statusLock.unlock() }
        listener.start()
        try? await Task.sleep(for: .seconds(1.5))       // let the engine get ready

        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return 1 }
        var frame: Int64 = 0
        let chunk = 960                                   // 20 ms
        let began = Date()
        func feed(_ samples: [Float]) async {
            var i = 0
            while i < samples.count {
                let n = min(chunk, samples.count - i)
                let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
                buf.frameLength = AVAudioFrameCount(n)
                samples.withUnsafeBufferPointer { src in
                    buf.floatChannelData![0].update(from: src.baseAddress! + i, count: n)
                }
                listener.append(buf, startFrame: frame)
                frame += Int64(n)
                i += n
                // Real-time pace against the wall clock.
                let due = began.addingTimeInterval(Double(frame) / rate)
                let wait = due.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
        await feed([Float](repeating: 0, count: Int(rate * 1)))
        for clip in clips {
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: clip.path)),
                  let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buf)) != nil, let data = buf.floatChannelData?[0] else { print("bad clip \(clip.path)"); continue }
            let samples = Array(UnsafeBufferPointer(start: data, count: Int(buf.frameLength)))
            let start = Date()
            await feed(samples)
            played.append(Played(clip: clip, start: start, end: Date()))
            await feed([Float](repeating: 0, count: Int(rate * clip.gap)))
        }
        await feed([Float](repeating: 0, count: Int(rate * 2)))
        listener.stop()

        // Alerts as the Awareness tool would show them (cooldown per word).
        let cooldown = config.cooldownSeconds
        var lastByKey: [String: Date] = [:]
        var alerts: [(Date, SpeechListener.Hit)] = []
        for (t, h) in hits.sorted(by: { $0.0 < $1.0 }) {
            let key = h.cooldownKey
            if let last = lastByKey[key], t.timeIntervalSince(last) < cooldown { continue }
            lastByKey[key] = t
            alerts.append((t, h))
        }
        let names = Set(config.triggerPhrases.map { $0.lowercased() })
        func matches(_ expect: String, _ h: SpeechListener.Hit) -> Bool {
            let p = h.phrase.lowercased()
            if expect == "sean" { return names.contains(p) || h.kind == .name }
            let plain = { (x: String) in x.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "") }
            return plain(h.canonical) == plain(expect) || plain(p) == plain(expect)
        }
        var falseAlerts: [String] = []
        for (t, h) in alerts {
            // Credit the earliest uncredited clip that expects this word and ended at most 6 s before.
            // Latest clip that started before the alert: an earlier missed clip must not take the credit.
            if let i = played.indices.last(where: { played[$0].latency == nil && played[$0].clip.expect != "-"
                    && matches(played[$0].clip.expect, h) && t.timeIntervalSince(played[$0].start) > -0.1
                    && t.timeIntervalSince(played[$0].end) < 6 }) {
                played[i].latency = t.timeIntervalSince(played[i].end)
            } else {
                let during = played.last(where: { $0.start <= t })?.clip.text ?? "?"
                falseAlerts.append("\(h.phrase) (during \"\(during)\")")
            }
        }
        say("cooldown \(cooldown) s, engine: \(listener.engineName)")
        for m in statuses { say("status: \(m)") }
        var kinds: [String] = []
        for p in played where !kinds.contains(p.clip.kind) && p.clip.expect != "-" { kinds.append(p.clip.kind) }
        for kind in kinds {
            let group = played.filter { $0.clip.kind == kind }
            let caught = group.compactMap(\.latency)
            let avg = caught.isEmpty ? 0 : caught.reduce(0, +) / Double(caught.count)
            say("\(kind): caught \(caught.count)/\(group.count), average \(String(format: "%.2f", avg)) s after the word ended")
            for p in group {
                say("  \(p.clip.text.padding(toLength: 48, withPad: " ", startingAt: 0)) "
                    + (p.latency.map { String(format: "%.2f s", $0) } ?? "missed"))
            }
        }
        say("false alerts (\(falseAlerts.count)): \(falseAlerts.joined(separator: ", "))")
        say("raw hits: " + hits.map { String(format: "%@@%.1f", $0.1.phrase, $0.0.timeIntervalSince(began)) }.joined(separator: " "))
        try? out.write(toFile: outPath, atomically: true, encoding: .utf8)
        return 0
    }
}
