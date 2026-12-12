import SwiftUI

/// What Behind Me decides from who's in view: how close the nearest stranger is, whether to warn, and in what words.
/// No camera, sound or windows here, so it's tested on its own (`BehindMeRulesTests`).
struct BehindMeRules {
    struct Settings {
        /// Only count strangers within this many metres of you. 0 means anywhere in view.
        var range: Double
        var useFeet: Bool
        /// Note people you know when they show up.
        var showKnown: Bool

        /// "7 ft" or "2.0 m".
        func short(_ metres: Double) -> String {
            useFeet ? "\(max(1, Int((metres * 3.281).rounded()))) ft" : String(format: "%.1f m", metres)
        }

        /// "7 feet" or "2 meters", for reading out.
        func spoken(_ metres: Double) -> String {
            if useFeet {
                let feet = max(1, Int((metres * 3.281).rounded()))
                return feet == 1 ? "1 foot" : "\(feet) feet"
            }
            let half = max(0.5, (metres * 2).rounded() / 2)
            return half == 1 ? "1 meter" : "\(half.formatted()) meters"
        }
    }

    struct Someone {
        /// Metres from the camera.
        var distance: Double
        /// Metres per second toward the camera.
        var speed = 0.0
        var identity = Identity.unknown
        /// The person sitting at the Mac, which is you.
        var atDesk = false
    }

    struct Warning: Equatable {
        let level: BehindMeLevel
        let title: String
        let subtitle: String
        let spoken: String
    }

    struct Greeting: Equatable {
        let name: String
        let subtitle: String
    }

    struct Outcome {
        var level = BehindMeLevel.none
        var status = "Watching · all clear"
        var warning: Warning?
        /// People you know who just showed up.
        var greetings: [Greeting] = []
    }

    private var level = BehindMeLevel.none
    private var lastWarning = Date.distantPast
    private var friendsShown = Set<String>()
    /// Whether a frame has come in since the camera was started.
    private(set) var hasSeenAnything = false

    /// Takes in who's visible in one frame. `muted`: follow along without warning (while learning a face).
    mutating func see(_ people: [Someone], settings: Settings, muted: Bool, now: Date) -> Outcome {
        hasSeenAnything = true
        let yours = Self.yourDistance(people.first { $0.atDesk }?.distance)
        func behind(_ p: Someone) -> Double { max(0.1, p.distance - yours) }
        // Where they'll be in about half a second, so someone rushing in is flagged before they arrive.
        func soon(_ p: Someone) -> Double { max(0.1, behind(p) - max(0, p.speed) * 0.6) }

        let threats = people
            .filter { !$0.atDesk && $0.identity == .unknown }
            .filter { settings.range == 0 || soon($0) <= settings.range }
            .sorted { soon($0) < soon($1) }
        let friends: [(name: String, distance: Double)] = people.compactMap {
            if case .known(let name) = $0.identity, !$0.atDesk { return (name, behind($0)) } else { return nil }
        }
        var out = Outcome()

        let next = nextLevel(for: threats.first.map(soon))
        if let nearest = threats.first {
            let distance = behind(nearest), fast = nearest.speed > 1.2
            // Don't repeat a warning that went out a moment ago, unless they've come right up behind you.
            if next > level, !muted, next == .close || now.timeIntervalSince(lastWarning) > 5 {
                lastWarning = now
                out.warning = Self.warning(next, distance: distance, count: threats.count, fast: fast, settings: settings)
            }
            out.status = Self.status(next, distance: distance, count: threats.count, fast: fast, settings: settings)
        } else if let friend = friends.min(by: { $0.distance < $1.distance }) {
            out.status = "\(friend.name)\(friends.count > 1 ? " +\(friends.count - 1)" : "") behind you · ~\(settings.short(friend.distance))"
        }
        level = next
        out.level = next

        if settings.showKnown, threats.isEmpty, !muted {
            for friend in friends where friendsShown.insert(friend.name).inserted {
                out.greetings.append(Greeting(name: friend.name, subtitle: "About \(settings.short(friend.distance)) away"))
            }
        }
        friendsShown.formIntersection(friends.map(\.name))
        return out
    }

    private func nextLevel(for distance: Double?) -> BehindMeLevel {
        guard let distance else { return .none }
        let raw = BehindMeLevel(behind: distance)
        // Only step down once they're clearly past the boundary, so it doesn't flicker.
        if raw < level, BehindMeLevel(behind: distance - 0.3) >= level { return level }
        return raw
    }

    private static func who(_ count: Int) -> String { count > 1 ? "\(count) unknown people" : "Unknown person" }

    private static func warning(_ level: BehindMeLevel, distance: Double, count: Int, fast: Bool, settings: Settings) -> Warning {
        let title: String, spoken: String
        switch level {
        case .close:
            title = "\(who(count)) right behind you"
            spoken = title
        case .near:
            title = "\(who(count)) behind you"
            spoken = "\(title), about \(settings.spoken(distance))"
        case .far, .none:
            title = "\(who(count)) in the room"
            spoken = "\(title), about \(settings.spoken(distance))"
        }
        return Warning(level: level, title: title,
                       subtitle: "About \(settings.short(distance)) away\(fast ? " · coming fast" : "")", spoken: spoken)
    }

    private static func status(_ level: BehindMeLevel, distance: Double, count: Int, fast: Bool, settings: Settings) -> String {
        let rush = fast ? " · coming fast" : ""
        switch level {
        case .close: return "\(who(count)) right behind you · \(settings.short(distance))\(rush)"
        case .near: return "\(who(count)) behind you · ~\(settings.short(distance))\(rush)"
        case .far, .none: return "\(who(count)) in the room · ~\(settings.short(distance))\(rush)"
        }
    }

    /// How far you are from the camera: measured, or a usual sitting distance when you're out of view.
    static func yourDistance(_ measured: Double?) -> Double { measured ?? Watcher.assumedUserDistance }
}

/// How close the nearest unknown person behind you is.
enum BehindMeLevel: Int, Comparable {
    case none, far, near, close

    init(behind metres: Double) {
        self = metres < 1.0 ? .close : metres < 2.5 ? .near : .far
    }

    static func < (a: BehindMeLevel, b: BehindMeLevel) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .none, .far: return Color(red: 1.0, green: 0.78, blue: 0.1)
        case .near: return Color(red: 1.0, green: 0.5, blue: 0.1)
        case .close: return Color(red: 0.95, green: 0.2, blue: 0.2)
        }
    }

    static let knownColor = Color(red: 0.2, green: 0.55, blue: 0.95)
}
