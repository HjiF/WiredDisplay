import XCTest
@testable import WDHostCore

/// CL-005: a version 2 receiver carries no fingerprint prefix; the tag check still keeps an
/// unbound controller off an iPad that another controller serves.
final class DeviceClaimTagTests: XCTestCase {
    private struct Peer: Equatable { let name: String; let prefix: String?; let servedElsewhere: Bool }

    func testATaggedPeerServedElsewhereIsSkipped() {
        let served = Peer(name: "served", prefix: nil, servedElsewhere: true)
        let free = Peer(name: "free", prefix: nil, servedElsewhere: false)
        let kept = DeviceClaimFilter.filterWiFiPeers([served, free], fingerprintPrefix: \.prefix,
                                                     activePeerFingerprints: ["0011223344556677"],
                                                     isActive: \.servedElsewhere)
        XCTAssertEqual(kept, [free])
    }

    func testVersionOnePrefixesStillFilter() {
        let old = Peer(name: "old", prefix: "0011223344556677", servedElsewhere: false)
        let kept = DeviceClaimFilter.filterWiFiPeers([old], fingerprintPrefix: \.prefix,
                                                     activePeerFingerprints: ["0011223344556677"])
        XCTAssertTrue(kept.isEmpty)
    }

    func testNothingIsSkippedWhenNoOtherControllerIsActive() {
        let peer = Peer(name: "p", prefix: nil, servedElsewhere: true)
        XCTAssertEqual(DeviceClaimFilter.filterWiFiPeers([peer], fingerprintPrefix: \.prefix,
                                                         activePeerFingerprints: [], isActive: \.servedElsewhere),
                       [peer])
    }
}
