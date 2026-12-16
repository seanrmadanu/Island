import SwiftUI

/// Draw only while visible. A fixed frame keeps the current weather with Reduce Motion.
struct SkyBackdrop: View {
    var weather: SkyWeather
    var sunrise: Date?
    var sunset: Date?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var origin = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
            SkyCanvas(elapsed: reduceMotion ? 0 : context.date.timeIntervalSince(origin), date: context.date, weather: weather, sunrise: sunrise, sunset: sunset)
        }
        .allowsHitTesting(false)
    }
}

/// What the weather looks like, from the WMO code Open-Meteo reports.
enum SkyWeather: Equatable {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, snow, storm

    init(code: Int?) {
        switch code {
        case nil, 0?: self = .clear
        case 1?, 2?: self = .partlyCloudy
        case 3?: self = .cloudy
        case 45?, 48?: self = .fog
        case let c? where (51...57).contains(c): self = .drizzle
        case let c? where (61...67).contains(c) || (80...82).contains(c): self = .rain
        case let c? where (71...77).contains(c) || c == 85 || c == 86: self = .snow
        case let c? where (95...99).contains(c): self = .storm
        default: self = .cloudy
        }
    }

    /// How much the clouds hide the sun, moon and stars (0 = not at all).
    var cover: Double {
        switch self {
        case .clear: return 0
        case .partlyCloudy: return 0.25
        case .fog: return 0.6
        case .drizzle, .snow: return 0.6
        case .cloudy: return 0.7
        case .rain, .storm: return 0.85
        }
    }
}

/// One frame of the sky.
struct SkyCanvas: View {
    let elapsed: Double
    let date: Date
    let weather: SkyWeather
    let sunrise: Date?
    let sunset: Date?

    /// Where the day is: the sun's progress from sunrise (0) to sunset (1), and how dark the night is.
    struct Phase {
        enum Kind { case dawn, day, evening, night, deepNight }
        var kind: Kind
        /// 0 at sunrise, 1 at sunset (outside the day it's clamped).
        var sun: Double
        /// 0 in daylight, 1 in the middle of the night.
        var darkness: Double
    }

    static func phase(at date: Date, sunrise: Date?, sunset: Date?) -> Phase {
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        func clock(_ d: Date?, _ fallback: Double) -> Double {
            guard let d else { return fallback }
            return d.timeIntervalSince(cal.startOfDay(for: d)) / 3600
        }
        let rise = clock(sunrise, 6.75), set = clock(sunset, 17.0)
        let h = date.timeIntervalSince(start) / 3600
        let sun = min(1, max(0, (h - rise) / max(1, set - rise)))
        let kind: Phase.Kind
        if h >= rise - 0.4 && h < rise + 1.5 { kind = .dawn }
        else if h >= rise + 1.5 && h < set - 1.5 { kind = .day }
        else if h >= set - 1.5 && h < set + 0.7 { kind = .evening }
        else if (h >= set + 0.7 && h < 23.5) || (h >= rise - 2 && h < rise - 0.4) { kind = .night }
        else { kind = .deepNight }
        let darkness: Double
        switch kind {
        case .day: darkness = 0
        case .dawn: darkness = max(0, min(1, (rise + 0.3 - h) / 0.7)) * 0.6
        case .evening: darkness = max(0, min(1, (h - set + 0.3) / 1.0)) * 0.7
        case .night: darkness = 0.85
        case .deepNight: darkness = 1
        }
        return Phase(kind: kind, sun: sun, darkness: darkness)
    }

    var body: some View {
        let p = Self.phase(at: date, sunrise: sunrise, sunset: sunset)
        let night = p.kind == .deepNight ? 1.0 : p.darkness
        let warmth = (p.kind == .dawn || p.kind == .evening) ? 1.0 : 0.0
        let rain: Float = weather == .storm ? 1.3 : weather == .rain ? 1 : weather == .drizzle ? 0.4 : 0
        let seed = Self.rand(Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0, 7)
        Rectangle().fill(ShaderLibrary.islandSky(
            .boundingRect, .float(Float(elapsed + seed * 180)),
            .float4(Float(night), Float(warmth), Float(p.sun), Float(weather.cover)),
            .float4(rain, weather == .snow ? 1 : 0, weather == .fog ? 1 : 0, weather == .storm ? 1 : 0)
        ))
    }

    static func rand(_ i: Int, _ k: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ k &* 19_349_663 &+ 0x9E37_79B9)
        x ^= x >> 33; x &*= 0xff51_afd7_ed55_8ccd; x ^= x >> 33; x &*= 0xc4ce_b9fe_1a85_ec53; x ^= x >> 33
        return Double(x % 10_000) / 10_000
    }
}
