import WDHostCore
import XCTest

/// CR-009: an asynchronous encode failure must not swallow a keyframe request.
final class EncodeFailureRecoveryTests: XCTestCase {
    func testLostForcedFrameRequestsAKeyframeForEveryFailureKind() {
        for failure in [EncodeFailureRecovery.Failure.encoderError, .noOutput, .packaging] {
            var recovery = EncodeFailureRecovery()
            XCTAssertTrue(recovery.shouldRequestKeyframe(after: failure, forced: true, currentLane: true, now: 1), "\(failure)")
        }
    }

    func testLostDeltaFrameRequestsAKeyframeOnlyWhenTheChainBreaks() {
        var recovery = EncodeFailureRecovery()
        XCTAssertFalse(recovery.shouldRequestKeyframe(after: .noOutput, forced: false, currentLane: true, now: 1))
        XCTAssertTrue(recovery.shouldRequestKeyframe(after: .packaging, forced: false, currentLane: true, now: 2))
    }

    func testSupersededLaneIsIgnored() {
        var recovery = EncodeFailureRecovery()
        XCTAssertFalse(recovery.shouldRequestKeyframe(after: .encoderError, forced: true, currentLane: false, now: 1))
    }

    func testRepeatedFailuresAreSpaced() {
        var recovery = EncodeFailureRecovery(minimumInterval: 0.25)
        XCTAssertTrue(recovery.shouldRequestKeyframe(after: .encoderError, forced: false, currentLane: true, now: 1.0))
        XCTAssertFalse(recovery.shouldRequestKeyframe(after: .encoderError, forced: true, currentLane: true, now: 1.1))
        XCTAssertTrue(recovery.shouldRequestKeyframe(after: .encoderError, forced: true, currentLane: true, now: 1.3))
    }
}
