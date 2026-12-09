import SwiftUI

/// The animated sky behind the clock, like the iOS Weather app: it follows the time of day (a low sun after
/// sunrise, a bright sun at noon, an orange sun in the evening, the moon and stars at night, only stars after
/// midnight) and the weather (clouds drift, rain and snow fall, storms flash, fog rolls). Drawn with Canvas at up to
/// 30 frames a second, only while the island is open.
struct SkyBackdrop: View {
    var weather: SkyWeather
    var sunrise: Date?
    var sunset: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            SkyCanvas(date: context.date, weather: weather, sunrise: sunrise, sunset: sunset)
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

    var clouds: Int {
        switch self {
        case .clear: return 0
        case .partlyCloudy: return 2
        case .fog: return 0
        case .cloudy, .drizzle, .snow: return 4
        case .rain, .storm: return 5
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
        let t = date.timeIntervalSinceReferenceDate
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let rect = CGRect(origin: .zero, size: size)
            // The sky's colour.
            ctx.fill(Path(rect), with: .linearGradient(Gradient(colors: skyColors(p)),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            let veil = weather.cover

            // Stars: at night, fewer behind clouds, twinkling.
            if p.kind == .night || p.kind == .deepNight || p.darkness > 0.4 {
                let alpha = (p.kind == .deepNight ? 1.0 : 0.8) * (1 - veil * 0.85)
                for i in 0..<46 {
                    let x = Self.rand(i, 1) * w, y = Self.rand(i, 2) * h * 0.85
                    let r = 0.5 + Self.rand(i, 3) * 1.1
                    let tw = 0.55 + 0.45 * sin(t * (0.8 + Self.rand(i, 4) * 2.2) + Self.rand(i, 5) * 6.28)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                             with: .color(.white.opacity(alpha * tw)))
                }
                // Now and then a shooting star, on clear nights.
                if veil < 0.3 {
                    let cycle = t.truncatingRemainder(dividingBy: 11)
                    if cycle < 0.7 {
                        let k = cycle / 0.7, seed = Int(t / 11)
                        let sx = (0.2 + Self.rand(seed, 6) * 0.6) * w, sy = Self.rand(seed, 7) * h * 0.3
                        let ex = sx - 40 * k, ey = sy + 18 * k
                        var line = Path(); line.move(to: CGPoint(x: ex + 14, y: ey - 6)); line.addLine(to: CGPoint(x: ex, y: ey))
                        ctx.stroke(line, with: .color(.white.opacity(0.8 * (1 - k))), lineWidth: 1.2)
                    }
                }
            }

            // The moon (not after midnight: "just stars").
            if p.kind == .night {
                // Low on the right, under the seconds and AM/PM, so it doesn't sit on the digits.
                let c = CGPoint(x: w * 0.88, y: h * 0.72), r: CGFloat = 8
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 3, y: c.y - r * 3, width: r * 6, height: r * 6)),
                         with: .radialGradient(Gradient(colors: [.white.opacity(0.22 * (1 - veil)), .clear]),
                                               center: c, startRadius: r, endRadius: r * 3))
                var moon = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                moon = moon.subtracting(Path(ellipseIn: CGRect(x: c.x - r * 0.45, y: c.y - r * 1.15, width: 2 * r, height: 2 * r)))
                ctx.fill(moon, with: .color(Color(white: 0.95).opacity(0.95 - veil * 0.5)))
            }

            // The sun: along an arc from the left (sunrise) over the top to the right (sunset).
            if p.kind == .dawn || p.kind == .day || p.kind == .evening {
                let c = CGPoint(x: w * (0.1 + 0.8 * p.sun), y: h * (0.75 - 0.5 * sin(.pi * p.sun)))
                let noon = sin(.pi * p.sun)   // 0 at the horizon, 1 at noon
                let core: Color = p.kind == .day ? Color(red: 1, green: 0.97, blue: 0.85)
                    : Color(red: 1, green: 0.62 + 0.15 * noon, blue: 0.28)
                let r: CGFloat = p.kind == .day ? 10 + 3 * noon : 11
                let glow = (p.kind == .day ? 0.55 : 0.45) * (1 - veil * 0.8)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 5, y: c.y - r * 5, width: r * 10, height: r * 10)),
                         with: .radialGradient(Gradient(colors: [core.opacity(glow), core.opacity(glow * 0.25), .clear]),
                                               center: c, startRadius: r * 0.6, endRadius: r * 5))
                // Slow turning rays around a bright noon sun.
                if p.kind == .day && veil < 0.5 {
                    var rays = ctx
                    rays.translateBy(x: c.x, y: c.y)
                    rays.rotate(by: .radians(t * 0.15))
                    for i in 0..<12 {
                        let a = Double(i) / 12 * 2 * .pi
                        let len = r * (1.9 + 0.25 * sin(t * 1.3 + Double(i)))
                        var ray = Path()
                        ray.move(to: CGPoint(x: cos(a) * r * 1.35, y: sin(a) * r * 1.35))
                        ray.addLine(to: CGPoint(x: cos(a) * len, y: sin(a) * len))
                        rays.stroke(ray, with: .color(core.opacity(0.35 * (1 - veil))), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    }
                }
                // A little see-through, so the clock's digits stay readable over it.
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .color(core.opacity(0.8 - veil * 0.45)))
            }

            // Clouds drift across.
            let cloudShade = p.darkness > 0.5 ? Color(white: 0.45) : Color(white: weather == .storm ? 0.6 : 0.92)
            for i in 0..<weather.clouds {
                let speed = 3 + Self.rand(i, 8) * 4
                let span = w + 90
                let x = (Self.rand(i, 9) * span + t * speed).truncatingRemainder(dividingBy: span) - 45
                let y = h * (0.1 + Self.rand(i, 10) * 0.35)
                let s = 0.8 + Self.rand(i, 11) * 0.6
                ctx.fill(Self.cloud(at: CGPoint(x: x, y: y), scale: s),
                         with: .color(cloudShade.opacity(0.28 + 0.12 * Self.rand(i, 12))))
            }

            // Fog: soft bands rolling sideways.
            if weather == .fog {
                for i in 0..<4 {
                    let y = h * (0.2 + Double(i) * 0.2)
                    let x = sin(t * 0.25 + Double(i)) * 20
                    ctx.fill(Path(roundedRect: CGRect(x: x - 30, y: y, width: w + 60, height: 9), cornerRadius: 4.5),
                             with: .color(.white.opacity(0.1)))
                }
            }

            // Rain and drizzle: slanted streaks.
            if weather == .rain || weather == .drizzle || weather == .storm {
                let count = weather == .drizzle ? 22 : 48
                let fall = weather == .drizzle ? 90.0 : 170.0
                for i in 0..<count {
                    let x0 = Self.rand(i, 13) * (w + 20)
                    let y = (Self.rand(i, 14) * h + t * fall * (0.8 + Self.rand(i, 15) * 0.4)).truncatingRemainder(dividingBy: h + 12) - 12
                    let x = x0 - (y / h) * 10
                    let len = weather == .drizzle ? 4.0 : 8.0
                    var drop = Path(); drop.move(to: CGPoint(x: x, y: y)); drop.addLine(to: CGPoint(x: x - 2, y: y + len))
                    ctx.stroke(drop, with: .color(Color(red: 0.75, green: 0.85, blue: 1).opacity(0.45)), lineWidth: 1)
                }
            }

            // Snow: flakes drifting down, swaying.
            if weather == .snow {
                for i in 0..<36 {
                    let y = (Self.rand(i, 16) * h + t * (14 + Self.rand(i, 17) * 12)).truncatingRemainder(dividingBy: h + 6) - 6
                    let x = Self.rand(i, 18) * w + sin(t * 0.9 + Double(i)) * 5
                    let r = 0.8 + Self.rand(i, 19) * 1.3
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.75)))
                }
            }

            // Storms: a flash every few seconds.
            if weather == .storm {
                let cycle = t.truncatingRemainder(dividingBy: 6.5)
                if cycle < 0.18 || (cycle > 0.3 && cycle < 0.4) {
                    ctx.fill(Path(rect), with: .color(.white.opacity(0.22)))
                }
            }
        }
    }

    private func skyColors(_ p: Phase) -> [Color] {
        switch p.kind {
        case .dawn:
            return [Color(red: 0.16, green: 0.14, blue: 0.36), Color(red: 0.55, green: 0.32, blue: 0.42), Color(red: 0.9, green: 0.55, blue: 0.35)]
        case .day:
            let grey = weather.cover > 0.5
            return grey ? [Color(red: 0.2, green: 0.25, blue: 0.32), Color(red: 0.32, green: 0.38, blue: 0.46)]
                        : [Color(red: 0.07, green: 0.3, blue: 0.62), Color(red: 0.27, green: 0.55, blue: 0.85)]
        case .evening:
            return [Color(red: 0.14, green: 0.12, blue: 0.34), Color(red: 0.55, green: 0.27, blue: 0.35), Color(red: 0.95, green: 0.5, blue: 0.22)]
        case .night:
            return [Color(red: 0.02, green: 0.04, blue: 0.13), Color(red: 0.06, green: 0.09, blue: 0.24)]
        case .deepNight:
            return [Color(red: 0.0, green: 0.0, blue: 0.03), Color(red: 0.02, green: 0.03, blue: 0.1)]
        }
    }

    private static func cloud(at c: CGPoint, scale s: Double) -> Path {
        var p = Path()
        p.addEllipse(in: CGRect(x: c.x - 22 * s, y: c.y - 4 * s, width: 44 * s, height: 14 * s))
        p.addEllipse(in: CGRect(x: c.x - 14 * s, y: c.y - 12 * s, width: 18 * s, height: 18 * s))
        p.addEllipse(in: CGRect(x: c.x - 3 * s, y: c.y - 15 * s, width: 22 * s, height: 22 * s))
        return p
    }

    /// The same "random" number every frame for star i, property k, so things don't jump around.
    static func rand(_ i: Int, _ k: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ k &* 19_349_663 &+ 0x9E37_79B9)
        x ^= x >> 33; x &*= 0xff51_afd7_ed55_8ccd; x ^= x >> 33; x &*= 0xc4ce_b9fe_1a85_ec53; x ^= x >> 33
        return Double(x % 10_000) / 10_000
    }
}
