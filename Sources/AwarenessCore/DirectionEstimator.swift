import Foundation

/// Result of a direction estimate, in the microphone array's own frame.
public struct DirectionEstimate: Equatable, Sendable {
    /// Degrees clockwise seen from above: 0 = the array's "front" (+y), 90 = right (+x), 180 = back, 270 = left.
    public var azimuth: Double
    /// 0...1. Roughly "how much of the sound looked like one plane wave from that direction".
    /// Noise and diffuse sound land near 0; a clear voice in a quiet room is typically 0.3 or more.
    public var confidence: Double
    /// True when the mics lie on one line (for example, two mics). Then front and back mirror each
    /// other and the estimate is folded into the front half; only left/right is meaningful.
    public var frontBackAmbiguous: Bool

    public init(azimuth: Double, confidence: Double, frontBackAmbiguous: Bool) {
        self.azimuth = azimuth
        self.confidence = confidence
        self.frontBackAmbiguous = frontBackAmbiguous
    }
}

/// Estimates where a sound came from with SRP-PHAT: GCC-PHAT cross-correlation for every mic pair,
/// then a search over candidate directions for the one whose expected delays best fit all pairs.
/// Positions are in meters, x = right, y = front (top view). Assumes a far-field source in the
/// horizontal plane, which is fine for someone talking to you across a room.
public final class DirectionEstimator {
    public let positions: [(x: Double, y: Double)]
    public let sampleRate: Double
    public let minHz: Double
    public let maxHz: Double
    public let speedOfSound: Double
    public let isCollinear: Bool
    private let pairs: [(Int, Int)]
    private let maxLag: Int
    private var fftCache: [Int: FFT] = [:]

    public init(positions: [[Double]], sampleRate: Double,
                minHz: Double = 300, maxHz: Double = 4000, speedOfSound: Double = 343) {
        self.positions = positions.map { (x: $0.first ?? 0, y: $0.count > 1 ? $0[1] : 0) }
        self.sampleRate = sampleRate
        self.minHz = minHz
        self.maxHz = maxHz
        self.speedOfSound = speedOfSound
        var p: [(Int, Int)] = []
        let n = positions.count
        if n >= 2 {
            for i in 0..<(n - 1) {
                for j in (i + 1)..<n { p.append((i, j)) }
            }
        }
        pairs = p
        var maxDistance = 0.0
        for (i, j) in p {
            let dx = self.positions[i].x - self.positions[j].x
            let dy = self.positions[i].y - self.positions[j].y
            maxDistance = max(maxDistance, (dx * dx + dy * dy).squareRoot())
        }
        maxLag = Int((maxDistance / speedOfSound * sampleRate).rounded(.up)) + 2
        isCollinear = DirectionEstimator.collinear(self.positions)
    }

    /// True when every mic is within 5 mm of the line through the two farthest-apart mics.
    static func collinear(_ p: [(x: Double, y: Double)]) -> Bool {
        guard p.count >= 3 else { return true }
        var a = p[0], b = p[1], best = -1.0
        for i in 0..<p.count {
            for j in (i + 1)..<p.count {
                let d = pow(p[i].x - p[j].x, 2) + pow(p[i].y - p[j].y, 2)
                if d > best { best = d; a = p[i]; b = p[j] }
            }
        }
        let ax = b.x - a.x, ay = b.y - a.y
        let len = (ax * ax + ay * ay).squareRoot()
        guard len > 0 else { return true }
        for q in p {
            let cross = abs(ax * (q.y - a.y) - ay * (q.x - a.x)) / len
            if cross > 0.005 { return false }
        }
        return true
    }

    private func fft(_ n: Int) -> FFT {
        if let f = fftCache[n] { return f }
        let f = FFT(size: n)
        fftCache[n] = f
        return f
    }

    /// `channels[i]` must be the audio of the mic at `positions[i]`, all the same time span.
    public func estimate(channels: [[Float]]) -> DirectionEstimate? {
        guard positions.count >= 2, channels.count == positions.count else { return nil }
        let n = channels.map(\.count).min() ?? 0
        guard n >= 256 else { return nil }
        let size = FFT.nextPowerOfTwo(atLeast: 2 * n)
        let fft = fft(size)

        // Forward transforms.
        var specRe: [[Double]] = []
        var specIm: [[Double]] = []
        for ch in channels {
            var mean = 0.0
            for k in 0..<n { mean += Double(ch[k]) }
            mean /= Double(n)
            var re = [Double](repeating: 0, count: size)
            var im = [Double](repeating: 0, count: size)
            for k in 0..<n { re[k] = Double(ch[k]) - mean }
            fft.transform(&re, &im, inverse: false)
            specRe.append(re)
            specIm.append(im)
        }

        // Speech band only: below ~300 Hz is mostly HVAC/rumble, above ~4 kHz the mic spacing aliases.
        let binHz = sampleRate / Double(size)
        var bandBins: [Int] = []
        for k in 0..<size {
            let f = Double(min(k, size - k)) * binHz
            if f >= minHz && f <= maxHz { bandBins.append(k) }
        }
        guard !bandBins.isEmpty else { return nil }
        // A perfectly coherent pair peaks at bandBins.count / size after the inverse FFT; scale that to 1.
        let norm = Double(size) / Double(bandBins.count)

        // GCC-PHAT per pair, keeping only physically possible lags.
        var correlations: [[Double]] = []
        for (i, j) in pairs {
            var re = [Double](repeating: 0, count: size)
            var im = [Double](repeating: 0, count: size)
            for k in bandBins {
                let ar = specRe[i][k], ai = specIm[i][k]
                let br = specRe[j][k], bi = specIm[j][k]
                let cr = ar * br + ai * bi      // a * conj(b)
                let ci = ai * br - ar * bi
                let mag = (cr * cr + ci * ci).squareRoot()
                if mag > 1e-20 {
                    re[k] = cr / mag
                    im[k] = ci / mag
                }
            }
            fft.transform(&re, &im, inverse: true)
            var r = [Double](repeating: 0, count: 2 * maxLag + 1)
            for lag in -maxLag...maxLag {
                let idx = lag >= 0 ? lag : size + lag
                r[lag + maxLag] = re[idx] * norm
            }
            correlations.append(r)
        }

        // Steered response power over candidate directions (0.5 degree steps).
        // With collinear mics, front and back give identical delays, so search the front half only.
        let candidates: [Double] = isCollinear
            ? Array(stride(from: -90.0, through: 90.0, by: 0.5))
            : Array(stride(from: 0.0, to: 360.0, by: 0.5))
        var bestAzimuth = 0.0
        var bestScore = -Double.infinity
        for az in candidates {
            let rad = az * Double.pi / 180
            let ux = sin(rad), uy = cos(rad)
            var score = 0.0
            for (pairIndex, (i, j)) in pairs.enumerated() {
                let dx = positions[i].x - positions[j].x
                let dy = positions[i].y - positions[j].y
                // A plane wave from direction u reaches mic p at time -(p . u) / c.
                let tau = -(dx * ux + dy * uy) / speedOfSound * sampleRate + Double(maxLag)
                let r = correlations[pairIndex]
                let k = max(0, min(r.count - 2, Int(tau.rounded(.down))))
                let frac = max(0, min(1, tau - Double(k)))
                score += r[k] * (1 - frac) + r[k + 1] * frac
            }
            if score > bestScore {
                bestScore = score
                bestAzimuth = az
            }
        }
        let confidence = max(0, min(1, bestScore / Double(pairs.count)))
        return DirectionEstimate(azimuth: Angle.normalize(bestAzimuth),
                                 confidence: confidence,
                                 frontBackAmbiguous: isCollinear)
    }
}

public enum Angle {
    /// Wraps to [0, 360).
    public static func normalize(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        return d
    }

    /// Signed difference a - b wrapped to (-180, 180].
    public static func difference(_ a: Double, _ b: Double) -> Double {
        var d = normalize(a - b)
        if d > 180 { d -= 360 }
        return d
    }
}
