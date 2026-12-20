import WDHostCore
import XCTest

/// CR-015: a closed transport or a late callback must not report a frame as sent.
final class FirstFrameMarkTests: XCTestCase {
    func testOnlyAnAcceptedFrameCounts() {
        var mark = FirstFrameMark()
        mark.frameSent(generation: mark.generation, accepted: false)
        XCTAssertFalse(mark.sent)
        mark.frameSent(generation: mark.generation, accepted: true)
        XCTAssertTrue(mark.sent)
    }

    func testLateCallbackFromAnEndedSessionIsIgnored() {
        var mark = FirstFrameMark()
        let old = mark.generation
        mark.reset()
        mark.frameSent(generation: old, accepted: true)
        XCTAssertFalse(mark.sent)
        mark.frameSent(generation: mark.generation, accepted: true)
        XCTAssertTrue(mark.sent)
    }
}
