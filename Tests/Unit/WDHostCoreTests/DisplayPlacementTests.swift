import CoreGraphics
import XCTest
@testable import WDHostCore

final class DisplayPlacementTests: XCTestCase {
    private let mainBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    private let ipadSize = CGSize(width: 1366, height: 1024)

    func testCenteredPlacementMatchesLegacyOrigin() {
        for edge in DisplayPosition.allCases {
            let legacy = edge.origin(for: ipadSize, relativeTo: mainBounds)
            let modern = DisplayPlacement.centered(edge).origin(for: ipadSize, relativeTo: mainBounds)
            XCTAssertEqual(modern, legacy)
        }
    }

    func testSnapKeepsDisplayFlushOnClosestEdgeWithoutOverlap() {
        // Dragged left and slightly down -> left edge, alignment > 0.5
        let placed = DisplayPlacement.snap(
            proposedOrigin: CGPoint(x: -1400, y: 420),
            displaySize: ipadSize,
            relativeTo: mainBounds
        )
        XCTAssertEqual(placed.edge, .left)
        XCTAssertGreaterThan(placed.alignment, 0.5)

        let origin = placed.origin(for: ipadSize, relativeTo: mainBounds)
        XCTAssertEqual(origin.x, -ipadSize.width)
        let rect = CGRect(origin: origin, size: ipadSize)
        XCTAssertFalse(rect.intersects(mainBounds))
        // Guarantees at least 120 pt shared vertical overlap for pointer crossing
        let overlapY = min(rect.maxY, mainBounds.maxY) - max(rect.minY, mainBounds.minY)
        XCTAssertGreaterThanOrEqual(overlapY, 120)
    }

    func testSnapCenterDetentLocksNearCenterToExactHalf() {
        let centeredOrigin = DisplayPosition.right.origin(for: ipadSize, relativeTo: mainBounds)
        let nudged = CGPoint(x: centeredOrigin.x + 15, y: centeredOrigin.y + 8)
        let placed = DisplayPlacement.snap(
            proposedOrigin: nudged,
            displaySize: ipadSize,
            relativeTo: mainBounds,
            centerDetent: 0.04
        )
        XCTAssertEqual(placed.edge, .right)
        XCTAssertEqual(placed.alignment, 0.5, accuracy: 0.0001)
    }

    func testInferRoundTripsPlacementAcrossAllEdges() {
        for edge in DisplayPosition.allCases {
            for alignment in [0.15, 0.5, 0.85] {
                let expected = DisplayPlacement(edge: edge, alignment: alignment)
                let origin = expected.origin(for: ipadSize, relativeTo: mainBounds)
                let inferred = DisplayPlacement.infer(
                    displayBounds: CGRect(origin: origin, size: ipadSize),
                    relativeTo: mainBounds
                )
                XCTAssertEqual(inferred.edge, expected.edge)
                XCTAssertEqual(inferred.alignment, expected.alignment, accuracy: 0.005)
            }
        }
    }

    func testNonFiniteAndNegativeGeometryStayFiniteAndCodableClamps() throws {
        let p = DisplayPlacement.centered(.left)
        let nanOrigin = p.origin(for: CGSize(width: CGFloat.nan, height: 100), relativeTo: mainBounds)
        XCTAssertEqual(nanOrigin, CGPoint.zero)
        let negOrigin = p.origin(for: CGSize(width: -100, height: -50), relativeTo: mainBounds)
        XCTAssertTrue(negOrigin.x.isFinite && negOrigin.y.isFinite)

        let rawJSON = Data(#"{"edge":"right","alignment":4.2}"#.utf8)
        let decoded = try JSONDecoder().decode(DisplayPlacement.self, from: rawJSON)
        XCTAssertEqual(decoded.alignment, 1.0)
        XCTAssertFalse(decoded.isCentered)
    }
}
