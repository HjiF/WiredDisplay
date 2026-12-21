import WDHostCore
import XCTest

final class BrightnessKeyMapTests: XCTestCase {
    private func dir(_ code: Int64, mod: Bool = false, other: Bool = false) -> Bool? {
        BrightnessKeyMap.direction(keyCode: code, commandOrControl: mod, otherBrightnessAppRunning: other)
    }

    func testActionKeysAsF14F15AlwaysAdjust() {
        XCTAssertEqual(dir(113), true)
        XCTAssertEqual(dir(107), false)
        XCTAssertEqual(dir(113, other: true), true)
        XCTAssertNil(dir(113, mod: true))
    }

    func testConsumerKeys() {
        XCTAssertEqual(dir(144), true)
        XCTAssertEqual(dir(145), false)
    }

    func testF1F2OnlyWhileAnotherBrightnessAppRuns() {
        XCTAssertNil(dir(122))
        XCTAssertNil(dir(120))
        XCTAssertEqual(dir(120, other: true), true)
        XCTAssertEqual(dir(122, other: true), false)
        XCTAssertNil(dir(120, mod: true, other: true))
    }

    func testOtherKeysPassThrough() {
        XCTAssertNil(dir(0))
        XCTAssertNil(dir(99, other: true))
    }
}
