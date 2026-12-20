import WDSession
import XCTest

/// CR-038, CR-057: a file goes only to the device connected when the picker opened.
final class RecipientBindingTests: XCTestCase {
    func testSameDeviceIsAllowed() {
        XCTAssertTrue(RecipientBinding(expected: "A").allows(current: "A"))
    }

    func testAnotherDeviceIsRefused() {
        XCTAssertFalse(RecipientBinding(expected: "A").allows(current: "B"))
    }

    func testDisconnectedOrUnknownIsRefused() {
        XCTAssertFalse(RecipientBinding(expected: "A").allows(current: nil))
        XCTAssertFalse(RecipientBinding(expected: nil).allows(current: "A"))
        XCTAssertFalse(RecipientBinding(expected: nil).allows(current: nil))
    }
}
