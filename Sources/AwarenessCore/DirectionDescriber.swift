import Foundation

/// What the overlay should say and where it should sit.
public struct DirectionDescription: Equatable, Sendable {
    public var title: String
    /// Arrow rotation, degrees clockwise from "up" (up = in front of you). nil = no arrow.
    public var arrowDegrees: Double?
    /// Card position: -1 = left edge, 0 = center, 1 = right edge.
    public var horizontal: Double
    /// Card position: -1 = bottom (behind you), 0 = middle, 1 = top (in front of you).
    public var vertical: Double

    public init(title: String, arrowDegrees: Double?, horizontal: Double, vertical: Double) {
        self.title = title
        self.arrowDegrees = arrowDegrees
        self.horizontal = horizontal
        self.vertical = vertical
    }
}

public enum DirectionDescriber {
    static let sectorTitles = [
        "In front of you",
        "In front, to your right",
        "To your right",
        "Behind you, to the right",
        "Behind you",
        "Behind you, to the left",
        "To your left",
        "In front, to your left",
    ]

    /// `azimuth` is relative to you: 0 = in front, 90 = right, 180 = behind, 270 = left.
    /// Pass nil when the direction is unknown.
    public static func describe(azimuth: Double?, frontBackAmbiguous: Bool) -> DirectionDescription {
        guard let azimuth else {
            return DirectionDescription(title: "Someone's calling you", arrowDegrees: nil, horizontal: 0, vertical: 0.55)
        }
        let az = Angle.normalize(azimuth)
        let rad = az * Double.pi / 180
        let lateral = sin(rad)
        let depth = cos(rad)

        if frontBackAmbiguous {
            if abs(lateral) < 0.38 {
                return DirectionDescription(title: "In front of you or behind you", arrowDegrees: nil, horizontal: 0, vertical: 0.55)
            }
            let right = lateral > 0
            return DirectionDescription(title: right ? "To your right" : "To your left",
                                        arrowDegrees: right ? 90 : 270,
                                        horizontal: right ? 1 : -1,
                                        vertical: 0)
        }

        let sector = Int(Angle.normalize(az + 22.5) / 45) % 8
        return DirectionDescription(title: sectorTitles[sector],
                                    arrowDegrees: az,
                                    horizontal: placement(lateral),
                                    vertical: placement(depth))
    }

    /// Pushes the card firmly to a side once the sound is clearly off-center.
    static func placement(_ v: Double) -> Double {
        if abs(v) < 0.3 { return 0 }
        let s: Double = v > 0 ? 1 : -1
        return s * min(1, 0.55 + abs(v) * 0.45)
    }
}
