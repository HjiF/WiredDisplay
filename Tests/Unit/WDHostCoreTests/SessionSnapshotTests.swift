import WDHostCore
import WDSession
import XCTest

/// CR-019: a missing session dictionary must never unlock iPad input.
final class SessionSnapshotTests: XCTestCase {
    private let key: InputEvent = .key(usage: 4, down: true)

    func testMissingDictionaryIsUnknown() {
        XCTAssertNil(SessionSnapshot(dictionary: nil))
    }

    func testDictionaryWithoutLockKeyMeansUnlockedOnConsole() {
        XCTAssertEqual(SessionSnapshot(dictionary: [:]), SessionSnapshot(locked: false, onConsole: true))
        XCTAssertEqual(SessionSnapshot(dictionary: [SessionSnapshot.lockedKey: true, SessionSnapshot.onConsoleKey: false]),
                       SessionSnapshot(locked: true, onConsole: false))
    }

    func testUnknownAfterLockKeepsInputBlocked() {
        var state = PowerState(locked: true)
        SessionSnapshot.apply(nil, to: &state, atLaunch: false)
        XCTAssertTrue(state.locked)
        XCTAssertEqual(InputGate.decision(for: key, state: state), .wakeAndDrop)
    }

    func testUnknownAfterResignActiveKeepsInputDropped() {
        var state = PowerState(sessionActive: false)
        SessionSnapshot.apply(nil, to: &state, atLaunch: false)
        XCTAssertEqual(InputGate.decision(for: key, state: state), .drop)
    }

    func testUnknownAtLaunchDropsInputWithoutClaimingLock() {
        var state = PowerState()
        SessionSnapshot.apply(nil, to: &state, atLaunch: true)
        XCTAssertFalse(state.locked) // no lock screen sent to the iPad on a guess
        XCTAssertEqual(InputGate.decision(for: key, state: state), .drop)
    }

    func testValidUnlockRestoresInput() {
        var state = PowerState(locked: true, sessionActive: false)
        SessionSnapshot.apply(nil, to: &state, atLaunch: false)
        SessionSnapshot.apply(SessionSnapshot(dictionary: [:]), to: &state, atLaunch: false)
        XCTAssertEqual(InputGate.decision(for: key, state: state), .inject)
    }
}
