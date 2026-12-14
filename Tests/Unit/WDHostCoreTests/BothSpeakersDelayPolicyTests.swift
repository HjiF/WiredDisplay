import WDHostCore
import XCTest

final class BothSpeakersDelayPolicyTests: XCTestCase {
    func testFreshInstallUsesRecommendedUSBAndWiFiDefaults() {
        let resolved = BothSpeakersDelayPolicy.resolve(
            usbStored: nil,
            wifiStored: nil,
            legacyStored: nil,
            migrated: false
        )
        XCTAssertEqual(resolved.usbMs, 45)
        XCTAssertEqual(resolved.wifiMs, 65)
        XCTAssertFalse(resolved.migratedFromLegacy)
    }

    func testLegacyWiFiValueDoesNotLeakIntoUSB() {
        let resolved = BothSpeakersDelayPolicy.resolve(
            usbStored: nil,
            wifiStored: nil,
            legacyStored: 65,
            migrated: false
        )
        XCTAssertEqual(resolved.usbMs, 45)
        XCTAssertEqual(resolved.wifiMs, 65)
        XCTAssertTrue(resolved.migratedFromLegacy)
    }

    func testLegacyUSBValueMigratesToUSBAndKeepsWiFiDefault() {
        let resolved = BothSpeakersDelayPolicy.resolve(
            usbStored: nil,
            wifiStored: nil,
            legacyStored: 35,
            migrated: false
        )
        XCTAssertEqual(resolved.usbMs, 35)
        XCTAssertEqual(resolved.wifiMs, 65)
        XCTAssertTrue(resolved.migratedFromLegacy)
    }

    func testExplicitPerTransportValuesArePreservedAndClamped() {
        let resolved = BothSpeakersDelayPolicy.resolve(
            usbStored: 38,
            wifiStored: 150,
            legacyStored: 65,
            migrated: true
        )
        XCTAssertEqual(resolved.usbMs, 38)
        XCTAssertEqual(resolved.wifiMs, 120)
        XCTAssertFalse(resolved.migratedFromLegacy)
    }
}
