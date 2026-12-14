import WDHostCore
import XCTest

final class DeviceClaimFilterTests: XCTestCase {
    private struct MockPeer: Equatable {
        let id: String
        let fingerprintPrefix: String?
    }

    func testBoundControllerSelectsOnlyItsOwnSerial() {
        let devices = ["SER-A", "SER-B", "SER-C"]
        let filtered = DeviceClaimFilter.filterUSB(
            devices,
            serial: { $0 },
            boundSerial: "SER-B",
            claimedByOthers: ["SER-A", "SER-B", "SER-C"]
        )
        XCTAssertEqual(filtered, ["SER-B"])
    }

    func testUnboundControllerSkipsClaimedUSBDevices() {
        let devices = ["SER-A", "SER-B"]
        let filtered = DeviceClaimFilter.filterUSB(
            devices,
            serial: { $0 },
            boundSerial: nil,
            claimedByOthers: ["SER-A"]
        )
        XCTAssertEqual(filtered, ["SER-B"])

        let allClaimed = DeviceClaimFilter.filterUSB(
            devices,
            serial: { $0 },
            boundSerial: nil,
            claimedByOthers: ["SER-A", "SER-B"]
        )
        XCTAssertTrue(allClaimed.isEmpty)
    }

    func testUnboundControllerWithoutClaimedDevicesKeepsAll() {
        let devices = ["SER-A", "SER-B"]
        let filtered = DeviceClaimFilter.filterUSB(
            devices,
            serial: { $0 },
            boundSerial: nil,
            claimedByOthers: []
        )
        XCTAssertEqual(filtered, devices)
    }

    func testWiFiFilterSkipsPeerAlreadyActiveOnAnotherController() {
        let ipad1 = MockPeer(id: "ipad-1", fingerprintPrefix: "88798dcd2fd31e43")
        let ipad2 = MockPeer(id: "ipad-2", fingerprintPrefix: "a009cc7a2e92530e")
        let unknown = MockPeer(id: "unknown", fingerprintPrefix: nil)

        // While ipad1 is active over USB-C, unbound controller skips it over Wi-Fi
        // but still allows a second iPad or an unidentified peer.
        let whileCabled = DeviceClaimFilter.filterWiFiPeers(
            [ipad1, ipad2, unknown],
            fingerprintPrefix: \.fingerprintPrefix,
            activePeerFingerprints: ["88798dcd2fd31e43"]
        )
        XCTAssertEqual(whileCabled, [ipad2, unknown])

        // Once USB-C unplugs and clears its active fingerprint, ipad1 is immediately eligible over Wi-Fi.
        let afterUnplug = DeviceClaimFilter.filterWiFiPeers(
            [ipad1],
            fingerprintPrefix: \.fingerprintPrefix,
            activePeerFingerprints: []
        )
        XCTAssertEqual(afterUnplug, [ipad1])
    }
}
