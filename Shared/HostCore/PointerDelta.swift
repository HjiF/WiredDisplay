import CoreGraphics

/// One of the four screen corners on a macOS display (top-left origin, matching CGDisplayBounds).
public enum DisplayCorner: Equatable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    /// Minimum outward mouse delta (in points) that signals macOS WindowServer / Dock
    /// that the pointer is pressing into this corner for Hot Corners.
    public var outwardDelta: (dx: Int64, dy: Int64) {
        switch self {
        case .topLeft: return (-2, -2)
        case .topRight: return (2, -2)
        case .bottomLeft: return (-2, 2)
        case .bottomRight: return (2, 2)
        }
    }
}

/// Relative mouse delta and corner-pressure calculation for synthesized macOS CGEvents.
///
/// macOS WindowServer / Dock requires non-zero `.mouseEventDeltaX` / `.mouseEventDeltaY`
/// (and outward corner pressure) on `.mouseMoved` events to trigger Hot Corners,
/// auto-hide Dock reveal, and fullscreen menu bar reveal.
public struct PointerDelta: Equatable, Sendable {
    public let dx: Int64
    public let dy: Int64
    /// Non-nil only when `allowCornerPressure` is true and the pointer is entering
    /// or pressing into a display corner.
    public let corner: DisplayCorner?

    public init(dx: Int64, dy: Int64, corner: DisplayCorner?) {
        self.dx = dx
        self.dy = dy
        self.corner = corner
    }

    public static func detectCorner(
        at point: CGPoint,
        in bounds: CGRect,
        tolerance: CGFloat = 1.5
    ) -> DisplayCorner? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let atLeft = point.x <= bounds.minX + tolerance
        let atRight = point.x >= bounds.maxX - tolerance
        let atTop = point.y <= bounds.minY + tolerance
        let atBottom = point.y >= bounds.maxY - tolerance

        if atLeft && atTop { return .topLeft }
        if atRight && atTop { return .topRight }
        if atLeft && atBottom { return .bottomLeft }
        if atRight && atBottom { return .bottomRight }
        return nil
    }

    public static func compute(
        from previous: CGPoint?,
        to point: CGPoint,
        in bounds: CGRect,
        edgeTolerance: CGFloat = 1.5,
        allowCornerPressure: Bool = true
    ) -> PointerDelta {
        let rawDX = previous.map { point.x - $0.x } ?? 0
        let rawDY = previous.map { point.y - $0.y } ?? 0

        var dx = roundedDelta(rawDX)
        var dy = roundedDelta(rawDY)

        guard allowCornerPressure,
              let corner = detectCorner(at: point, in: bounds, tolerance: edgeTolerance) else {
            return PointerDelta(dx: dx, dy: dy, corner: nil)
        }

        // Only apply outward corner pressure when entering or pushing into the corner,
        // never when the user is moving away from it.
        let pushingIntoCorner: Bool
        switch corner {
        case .topLeft: pushingIntoCorner = rawDX <= 0 && rawDY <= 0
        case .topRight: pushingIntoCorner = rawDX >= 0 && rawDY <= 0
        case .bottomLeft: pushingIntoCorner = rawDX <= 0 && rawDY >= 0
        case .bottomRight: pushingIntoCorner = rawDX >= 0 && rawDY >= 0
        }

        guard pushingIntoCorner else {
            return PointerDelta(dx: dx, dy: dy, corner: nil)
        }

        let outward = corner.outwardDelta
        dx = outward.dx < 0 ? min(dx, outward.dx) : max(dx, outward.dx)
        dy = outward.dy < 0 ? min(dy, outward.dy) : max(dy, outward.dy)
        return PointerDelta(dx: dx, dy: dy, corner: corner)
    }

    private static func roundedDelta(_ value: CGFloat) -> Int64 {
        guard value.isFinite else { return 0 }
        let rounded = Int64(value.rounded())
        if rounded != 0 { return rounded }
        if value > 0.05 { return 1 }
        if value < -0.05 { return -1 }
        return 0
    }
}
