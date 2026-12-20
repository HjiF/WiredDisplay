import CoreGraphics
import Testing
@testable import WDHostCore

@Suite("PointerDelta & Hot Corners")
struct PointerDeltaTests {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 960)

    @Test("Normal interior movement computes relative delta without corner")
    func interiorMove() {
        let delta = PointerDelta.compute(
            from: CGPoint(x: 500, y: 400),
            to: CGPoint(x: 512.4, y: 394.6),
            in: bounds
        )
        #expect(delta.dx == 12)
        #expect(delta.dy == -5)
        #expect(delta.corner == nil)
    }

    @Test("Sub-point movement still produces +/-1 delta")
    func subPointMove() {
        let delta = PointerDelta.compute(
            from: CGPoint(x: 500, y: 400),
            to: CGPoint(x: 500.3, y: 399.7),
            in: bounds
        )
        #expect(delta.dx == 1)
        #expect(delta.dy == -1)
        #expect(delta.corner == nil)
    }

    @Test("Moving into each of the four corners applies outward corner pressure")
    func enteringAllFourCorners() {
        let tl = PointerDelta.compute(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 0, y: 0), in: bounds)
        #expect(tl.corner == .topLeft)
        #expect(tl.dx <= -2 && tl.dy <= -2)

        let tr = PointerDelta.compute(from: CGPoint(x: 1438, y: 1), to: CGPoint(x: 1439.9, y: 0), in: bounds)
        #expect(tr.corner == .topRight)
        #expect(tr.dx >= 2 && tr.dy <= -2)

        let bl = PointerDelta.compute(from: CGPoint(x: 1, y: 958), to: CGPoint(x: 0, y: 959.9), in: bounds)
        #expect(bl.corner == .bottomLeft)
        #expect(bl.dx <= -2 && bl.dy >= 2)

        let br = PointerDelta.compute(from: CGPoint(x: 1438, y: 958), to: CGPoint(x: 1439.9, y: 959.9), in: bounds)
        #expect(br.corner == .bottomRight)
        #expect(br.dx >= 2 && br.dy >= 2)
    }

    @Test("Holding at a corner still pushes outward")
    func holdingAtCorner() {
        let br = PointerDelta.compute(from: CGPoint(x: 1439.9, y: 959.9), to: CGPoint(x: 1439.9, y: 959.9), in: bounds)
        #expect(br.corner == .bottomRight)
        #expect(br.dx == 2 && br.dy == 2)
    }

    @Test("Moving away from a corner does not apply outward corner pressure")
    func movingAwayFromCorner() {
        let away = PointerDelta.compute(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 1.0, y: 1.0), in: bounds)
        #expect(away.corner == nil)
        #expect(away.dx == 1 && away.dy == 1)
    }

    @Test("Disabling corner pressure (e.g. while dragging) suppresses Hot Corner detection")
    func disabledCornerPressure() {
        let drag = PointerDelta.compute(
            from: CGPoint(x: 5, y: 5),
            to: CGPoint(x: 0, y: 0),
            in: bounds,
            allowCornerPressure: false
        )
        #expect(drag.corner == nil)
        #expect(drag.dx == -5 && drag.dy == -5)
    }

    @Test("Secondary display with non-zero origin detects corners accurately")
    func secondaryDisplayOrigin() {
        let secondary = CGRect(x: 1920, y: -200, width: 1440, height: 960)
        let tr = PointerDelta.compute(
            from: CGPoint(x: 3355, y: -195),
            to: CGPoint(x: 3359.9, y: -200),
            in: secondary
        )
        #expect(tr.corner == .topRight)
        #expect(tr.dx >= 2 && tr.dy <= -2)
    }
}
