// Self-test for the signal processing, on simulated audio. Run: ./build.sh test
import AwarenessCore
import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    print((ok ? "PASS " : "FAIL ") + name + (detail.isEmpty ? "" : "  (\(detail))"))
    if !ok { failures += 1 }
}

// Deterministic noise.
struct LCG { var s: UInt64
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double(s >> 11) / Double(1 << 53)
    }
    mutating func gaussian() -> Double {
        let u = max(next(), 1e-12), v = next()
        return (-2 * log(u)).squareRoot() * cos(2 * Double.pi * v)
    }
}

/// A speech-band noise burst arriving from `azimuth` as a plane wave, received by mics at `positions`,
/// with independent sensor noise at `snrDB`. Fractional delays are applied in the frequency domain.
func simulate(positions: [[Double]], azimuth: Double, sampleRate: Double = 48000,
              seconds: Double = 0.8, snrDB: Double = 5, seed: UInt64 = 1) -> [[Float]] {
    var rng = LCG(s: seed)
    let n = Int(sampleRate * seconds)
    let size = FFT.nextPowerOfTwo(atLeast: 2 * n)
    let fft = FFT(size: size)
    var re = [Double](repeating: 0, count: size)
    var im = [Double](repeating: 0, count: size)
    for i in 0..<n { re[i] = rng.gaussian() }
    fft.transform(&re, &im, inverse: false)
    for k in 0..<size {
        let f = Double(min(k, size - k)) * sampleRate / Double(size)
        if f < 200 || f > 5000 { re[k] = 0; im[k] = 0 }
    }
    let rad = azimuth * Double.pi / 180
    let ux = sin(rad), uy = cos(rad)
    let noiseScale = pow(10, -snrDB / 20)
    return positions.map { p in
        let delay = -(p[0] * ux + p[1] * uy) / 343 + 0.005 // seconds
        var r = re, i2 = im
        for k in 0..<size {
            let kk = k <= size / 2 ? Double(k) : Double(k - size)
            let w = -2 * Double.pi * kk / Double(size) * delay * sampleRate
            let c = cos(w), s = sin(w)
            let a = r[k], b = i2[k]
            r[k] = a * c - b * s
            i2[k] = a * s + b * c
        }
        fft.transform(&r, &i2, inverse: true)
        var power = 0.0
        for j in 0..<n { power += r[j] * r[j] }
        let rms = (power / Double(n)).squareRoot()
        return (0..<n).map { Float(r[$0] + rng.gaussian() * rms * noiseScale) }
    }
}

// 1. FFT against a naive DFT, and round trip.
do {
    var rng = LCG(s: 7)
    let n = 64
    let x = (0..<n).map { _ in rng.gaussian() }
    var re = x, im = [Double](repeating: 0, count: n)
    FFT(size: n).transform(&re, &im, inverse: false)
    var maxErr = 0.0
    for k in 0..<n {
        var sr = 0.0, si = 0.0
        for t in 0..<n {
            let a = -2 * Double.pi * Double(k * t) / Double(n)
            sr += x[t] * cos(a); si += x[t] * sin(a)
        }
        maxErr = max(maxErr, abs(sr - re[k]), abs(si - im[k]))
    }
    check(maxErr < 1e-9, "FFT matches naive DFT", "max error \(maxErr)")
    FFT(size: n).transform(&re, &im, inverse: true)
    let rt = zip(x, re).map { abs($0 - $1) }.max() ?? 1
    check(rt < 1e-9, "FFT inverse round trip", "max error \(rt)")
}

// 2. Four-mic ReSpeaker layout: full 360 degrees.
do {
    let positions = MicArrayPreset.respeakerUSB4.positions
    let est = DirectionEstimator(positions: positions, sampleRate: 48000)
    check(!est.isCollinear, "4-mic square is not collinear")
    var worst = 0.0, minConf = 1.0
    for (i, az) in stride(from: 0.0, to: 360.0, by: 20).enumerated() {
        let audio = simulate(positions: positions, azimuth: az, snrDB: 5, seed: UInt64(i + 10))
        guard let r = est.estimate(channels: audio) else { check(false, "estimate returned nil"); continue }
        worst = max(worst, abs(Angle.difference(r.azimuth, az)))
        minConf = min(minConf, r.confidence)
    }
    check(worst <= 6, "4-mic: direction within 6° over 18 directions at 5 dB SNR", "worst \(worst)°")
    check(minConf > 0.3, "4-mic: confident on a clear source", "min confidence \(minConf)")
}

// 3. Two mics, 14 cm apart, left/right only.
do {
    let positions: [[Double]] = [[-0.07, 0], [0.07, 0]]
    let est = DirectionEstimator(positions: positions, sampleRate: 48000)
    check(est.isCollinear, "2 mics are collinear (front/back ambiguous)")
    let cases: [(Double, String)] = [(60, "To your right"), (120, "To your right"), (240, "To your left"), (300, "To your left"), (0, "In front of you or behind you")]
    for (i, c) in cases.enumerated() {
        let audio = simulate(positions: positions, azimuth: c.0, seed: UInt64(100 + i))
        guard let r = est.estimate(channels: audio) else { check(false, "2-mic nil"); continue }
        let d = DirectionDescriber.describe(azimuth: r.azimuth, frontBackAmbiguous: r.frontBackAmbiguous)
        check(d.title == c.1, "2-mic: source at \(Int(c.0))° reads as \"\(c.1)\"", "got \"\(d.title)\" at \(r.azimuth)°")
    }
}

// 4. Pure noise should not look like a confident direction.
do {
    var rng = LCG(s: 99)
    let audio = (0..<4).map { _ in (0..<38400).map { _ in Float(rng.gaussian()) } }
    let r = DirectionEstimator(positions: MicArrayPreset.respeakerUSB4.positions, sampleRate: 48000).estimate(channels: audio)
    check((r?.confidence ?? 0) < 0.1, "uncorrelated noise has low confidence", "confidence \(r?.confidence ?? -1)")
}

// 5. Trigger phrases.
do {
    let m = TriggerMatcher(phrases: AwarenessConfig().triggerPhrases)
    check(m.matches(in: "Hey Sean, got a sec?").map(\.phrase) == ["Sean"], "matches a name in a sentence")
    check(m.matches(in: "Excuse me, can I get past").map(\.phrase) == ["excuse me"], "matches \"excuse me\"")
    check(m.matches(in: "shawn's laptop").count == 1, "matches a possessive spelling variant")
    check(m.matches(in: "the seance was excused").isEmpty, "ignores look-alike words")
}

// 6. Overlay placement.
do {
    let d = DirectionDescriber.describe(azimuth: 225, frontBackAmbiguous: false)
    check(d.title == "Behind you, to the left" && d.horizontal < -0.5 && d.vertical < -0.5,
          "behind-left goes bottom-left and says so", "\(d)")
    let f = DirectionDescriber.describe(azimuth: 5, frontBackAmbiguous: false)
    check(f.title == "In front of you" && f.horizontal == 0 && f.vertical > 0.5, "front goes top-center")
    var cfg = AwarenessConfig()
    cfg.frontOffsetDegrees = 90
    check(abs(cfg.userAzimuth(fromArray: 90)) < 1e-9, "calibration offset maps array 90° to your front")
    cfg.mirror = true
    check(abs(cfg.userAzimuth(fromArray: 180) - 270) < 1e-9, "mirror swaps right for left")
}

// 7. Ring buffer wrap-around and loudest window.
do {
    let ring = MultiChannelRingBuffer(channelCount: 2, capacity: 1000)
    for block in 0..<5 {
        ring.append(frames: 300) { ch, f in Float(block * 300 + f + ch * 10000) }
    }
    let got = ring.read(from: 1200, count: 10)
    check(got?[0].first == 1200 && got?[1].first == 11200, "ring buffer reads across wrap")
    check(ring.read(from: 0, count: 100) == nil, "ring buffer drops audio older than its capacity")

    let quiet = MultiChannelRingBuffer(channelCount: 1, capacity: 10000)
    quiet.append(frames: 8000) { _, f in (f >= 5000 && f < 5800) ? 1 : 0.01 }
    let start = quiet.loudestWindow(endingBefore: 8000, lookback: 8000, length: 800)
    check(start.map { abs($0 - 5000) <= 100 } ?? false, "finds the loud stretch", "start \(start ?? -1)")
}

// 8. Casual call-outs: "Yo!" on its own counts, "hey" mid-sentence doesn't.
do {
    typealias W = CallOutGate.Word
    func words(_ list: [(String, Double)]) -> [W] { list.map { W(text: $0.0, start: $0.1, end: $0.1 + 0.3) } }
    let alone = words([("yo", 1.0)])
    check(CallOutGate.judge(words: alone, index: 0, length: 1, heardUntil: 4) == .callOut, "\"yo\" on its own is a call-out")
    check(CallOutGate.judge(words: alone, index: 0, length: 1, heardUntil: 1.5) == .undecided, "waits to hear what follows")
    let short = words([("hey", 1.0), ("you", 1.4), ("got", 1.7), ("a", 1.9), ("sec", 2.1)])
    check(CallOutGate.judge(words: short, index: 0, length: 1, heardUntil: 5) == .callOut, "\"hey, you got a sec\" is a call-out")
    let midSentence = words([("so", 0.0), ("i", 0.3), ("said", 0.5), ("hey", 0.8), ("to", 1.1), ("him", 1.3)])
    check(CallOutGate.judge(words: midSentence, index: 3, length: 1, heardUntil: 5) == .notCallOut, "\"hey\" mid-sentence is ignored")
    var long: [(String, Double)] = [("hi", 0.0)]
    for k in 1...10 { long.append(("w\(k)", 0.4 * Double(k))) }
    check(CallOutGate.judge(words: words(long), index: 0, length: 1, heardUntil: 8) == .notCallOut, "\"hi\" starting a long sentence is ignored")
    let afterPause = words([("ok", 0.0), ("bye", 0.3), ("bro", 3.0)])
    check(CallOutGate.judge(words: afterPause, index: 2, length: 1, heardUntil: 8) == .callOut, "\"bro\" after a pause counts")
    let m = TriggerMatcher(phrases: AwarenessConfig().greetingPhrases)
    check(m.matches(in: "whoa what's up").first?.phrase == "what's up", "matches \"what's up\"")
}

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
