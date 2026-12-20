import WDHostCore
import XCTest

final class ClipboardSyncDefaultTests: XCTestCase {
    func testNewInstallStartsOff() {
        XCTAssertEqual(ClipboardSyncDefault.valueToStore(stored: nil, storedKeys: []), false)
        XCTAssertFalse(ClipboardSyncDefault.newInstall)
    }

    func testUnrelatedKeysCountAsNewInstall() {
        XCTAssertEqual(ClipboardSyncDefault.valueToStore(stored: nil, storedKeys: ["NSWindow Frame x"]), false)
    }

    func testEarlierInstallKeepsItOn() {
        for marker in ClipboardSyncDefault.priorInstallMarkers {
            XCTAssertEqual(ClipboardSyncDefault.valueToStore(stored: nil, storedKeys: [marker]), true, marker)
        }
    }

    func testStoredChoiceIsNeverChanged() {
        XCTAssertNil(ClipboardSyncDefault.valueToStore(stored: true, storedKeys: []))
        XCTAssertNil(ClipboardSyncDefault.valueToStore(stored: false, storedKeys: ["updateCheck.lastCheck"]))
    }
}
