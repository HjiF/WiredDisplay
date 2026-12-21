import CoreGraphics
import Foundation

/// Quick placement of the WiredDisplay virtual screen relative to the Mac's
/// main display when running in Extended Display mode.
public enum DisplayPosition: String, CaseIterable, Sendable, Equatable, Codable {
    case left
    case right
    case above
    case below

    public var title: String {
        switch self {
        case .left:  return "Left"
        case .right: return "Right"
        case .above: return "Above"
        case .below: return "Below"
        }
    }

    public var symbol: String {
        switch self {
        case .left:  return "rectangle.lefthalf.inset.filled"
        case .right: return "rectangle.righthalf.inset.filled"
        case .above: return "rectangle.tophalf.inset.filled"
        case .below: return "rectangle.bottomhalf.inset.filled"
        }
    }

    /// Computes the CoreGraphics origin `(x, y)` for a display of `displaySize`
    /// placed adjacent to `mainBounds` (centered along the shared edge).
    public func origin(for displaySize: CGSize, relativeTo mainBounds: CGRect) -> CGPoint {
        DisplayPlacement(edge: self, alignment: 0.5).origin(for: displaySize, relativeTo: mainBounds)
    }

    /// Infers which side of `mainBounds` a display currently sits on.
    public static func infer(displayBounds: CGRect, relativeTo mainBounds: CGRect) -> DisplayPosition {
        let eps: CGFloat = 1.0
        let leftOf = displayBounds.maxX <= mainBounds.minX + eps
        let rightOf = displayBounds.minX >= mainBounds.maxX - eps
        let aboveOf = displayBounds.maxY <= mainBounds.minY + eps
        let belowOf = displayBounds.minY >= mainBounds.maxY - eps

        // Prefer the unambiguous flush/non-overlapping side when the display sits
        // strictly along one axis (e.g. Above & aligned far left on a wide main screen).
        if (aboveOf || belowOf) && !(leftOf || rightOf) {
            return aboveOf ? .above : .below
        }
        if (leftOf || rightOf) && !(aboveOf || belowOf) {
            return leftOf ? .left : .right
        }
        let dx = displayBounds.midX - mainBounds.midX
        let dy = displayBounds.midY - mainBounds.midY
        if abs(dx) >= abs(dy) {
            return dx < 0 ? .left : .right
        }
        return dy < 0 ? .above : .below
    }
}

/// Full edge + along-edge alignment placement of the virtual display relative to
/// the Mac's main display (macOS Display Arrangement style).
///
/// `alignment` is normalized to `0.0...1.0`, where `0.5` centers the virtual
/// display along the shared edge, `0.0` aligns toward the top/left end, and
/// `1.0` aligns toward the bottom/right end while always preserving enough
/// shared edge overlap for the pointer to cross comfortably.
public struct DisplayPlacement: Sendable, Equatable, Codable {
    public var edge: DisplayPosition
    public var alignment: Double

    public init(edge: DisplayPosition, alignment: Double = 0.5) {
        self.edge = edge
        self.alignment = Self.clampAlignment(alignment)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let edge = try container.decode(DisplayPosition.self, forKey: .edge)
        let rawAlignment = try container.decodeIfPresent(Double.self, forKey: .alignment) ?? 0.5
        self.init(edge: edge, alignment: rawAlignment)
    }

    public static func centered(_ edge: DisplayPosition) -> DisplayPlacement {
        DisplayPlacement(edge: edge, alignment: 0.5)
    }

    public var isCentered: Bool {
        abs(Self.clampAlignment(alignment) - 0.5) <= 0.03
    }

    private static func clampAlignment(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(1.0, max(0.0, value))
    }

    private static func sharedAxisRange(
        mainMin: CGFloat,
        mainSpan: CGFloat,
        displaySpan: CGFloat
    ) -> (min: CGFloat, max: CGFloat) {
        let safeMainSpan = max(0, mainSpan)
        let safeDisplaySpan = max(0, displaySpan)
        let minOverlap = min(120.0, min(safeMainSpan, safeDisplaySpan) * 0.45)
        let low = mainMin - safeDisplaySpan + minOverlap
        let high = mainMin + safeMainSpan - minOverlap
        if high <= low {
            let centered = mainMin + (safeMainSpan - safeDisplaySpan) / 2
            return (centered, centered)
        }
        return (low, high)
    }

    /// Computes the CoreGraphics origin `(x, y)` that snaps flush against `edge`
    /// of `mainBounds` at `alignment`. Returns `.zero` for non-finite inputs.
    public func origin(for displaySize: CGSize, relativeTo mainBounds: CGRect) -> CGPoint {
        guard displaySize.width.isFinite, displaySize.height.isFinite,
              mainBounds.origin.x.isFinite, mainBounds.origin.y.isFinite,
              mainBounds.size.width.isFinite, mainBounds.size.height.isFinite else {
            return .zero
        }
        let main = mainBounds.standardized
        let size = CGSize(width: max(0, displaySize.width), height: max(0, displaySize.height))
        let a = CGFloat(Self.clampAlignment(alignment))
        switch edge {
        case .left:
            let range = Self.sharedAxisRange(mainMin: main.minY, mainSpan: main.height, displaySpan: size.height)
            let y = range.min + (range.max - range.min) * a
            return CGPoint(x: (main.minX - size.width).rounded(), y: y.rounded())
        case .right:
            let range = Self.sharedAxisRange(mainMin: main.minY, mainSpan: main.height, displaySpan: size.height)
            let y = range.min + (range.max - range.min) * a
            return CGPoint(x: main.maxX.rounded(), y: y.rounded())
        case .above:
            let range = Self.sharedAxisRange(mainMin: main.minX, mainSpan: main.width, displaySpan: size.width)
            let x = range.min + (range.max - range.min) * a
            return CGPoint(x: x.rounded(), y: (main.minY - size.height).rounded())
        case .below:
            let range = Self.sharedAxisRange(mainMin: main.minX, mainSpan: main.width, displaySpan: size.width)
            let x = range.min + (range.max - range.min) * a
            return CGPoint(x: x.rounded(), y: main.maxY.rounded())
        }
    }

    /// Snaps a dragged `proposedOrigin` to the closest valid point flush along
    /// one of the four edges of `mainBounds`, with an optional gentle detent at center.
    public static func snap(
        proposedOrigin: CGPoint,
        displaySize: CGSize,
        relativeTo mainBounds: CGRect,
        centerDetent: Double = 0.04
    ) -> DisplayPlacement {
        var best = DisplayPlacement.centered(.right)
        var bestDistSq = CGFloat.greatestFiniteMagnitude

        for edge in DisplayPosition.allCases {
            let candidate: CGPoint
            let rawAlignment: Double
            switch edge {
            case .left:
                let range = sharedAxisRange(mainMin: mainBounds.minY, mainSpan: mainBounds.height, displaySpan: displaySize.height)
                let y = min(range.max, max(range.min, proposedOrigin.y))
                candidate = CGPoint(x: mainBounds.minX - displaySize.width, y: y)
                rawAlignment = range.max > range.min ? Double((y - range.min) / (range.max - range.min)) : 0.5
            case .right:
                let range = sharedAxisRange(mainMin: mainBounds.minY, mainSpan: mainBounds.height, displaySpan: displaySize.height)
                let y = min(range.max, max(range.min, proposedOrigin.y))
                candidate = CGPoint(x: mainBounds.maxX, y: y)
                rawAlignment = range.max > range.min ? Double((y - range.min) / (range.max - range.min)) : 0.5
            case .above:
                let range = sharedAxisRange(mainMin: mainBounds.minX, mainSpan: mainBounds.width, displaySpan: displaySize.width)
                let x = min(range.max, max(range.min, proposedOrigin.x))
                candidate = CGPoint(x: x, y: mainBounds.minY - displaySize.height)
                rawAlignment = range.max > range.min ? Double((x - range.min) / (range.max - range.min)) : 0.5
            case .below:
                let range = sharedAxisRange(mainMin: mainBounds.minX, mainSpan: mainBounds.width, displaySpan: displaySize.width)
                let x = min(range.max, max(range.min, proposedOrigin.x))
                candidate = CGPoint(x: x, y: mainBounds.maxY)
                rawAlignment = range.max > range.min ? Double((x - range.min) / (range.max - range.min)) : 0.5
            }
            let dx = proposedOrigin.x - candidate.x
            let dy = proposedOrigin.y - candidate.y
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                let aligned = abs(rawAlignment - 0.5) <= centerDetent ? 0.5 : rawAlignment
                best = DisplayPlacement(edge: edge, alignment: aligned)
            }
        }
        return best
    }

    /// Infers the current `DisplayPlacement` (edge + along-edge alignment) from
    /// CoreGraphics display bounds.
    public static func infer(displayBounds: CGRect, relativeTo mainBounds: CGRect) -> DisplayPlacement {
        let edge = DisplayPosition.infer(displayBounds: displayBounds, relativeTo: mainBounds)
        let alignment: Double
        switch edge {
        case .left, .right:
            let range = sharedAxisRange(mainMin: mainBounds.minY, mainSpan: mainBounds.height, displaySpan: displayBounds.height)
            alignment = range.max > range.min ? Double((displayBounds.minY - range.min) / (range.max - range.min)) : 0.5
        case .above, .below:
            let range = sharedAxisRange(mainMin: mainBounds.minX, mainSpan: mainBounds.width, displaySpan: displayBounds.width)
            alignment = range.max > range.min ? Double((displayBounds.minX - range.min) / (range.max - range.min)) : 0.5
        }
        return DisplayPlacement(edge: edge, alignment: alignment)
    }
}
