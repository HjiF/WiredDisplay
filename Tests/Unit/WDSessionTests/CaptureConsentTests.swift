import WDSession
import XCTest

/// P-057, CR-035, CR-037: capture consent is per Mac and per foreground period.
final class CaptureConsentTests: XCTestCase {
    func testGrantForConnectedMacResumesOnlyForThatMac() {
        var consent = CaptureConsent()
        consent.grant(.microphone, connectedMac: "A")
        XCTAssertEqual(consent.macConnected("A"), [.microphone])
        XCTAssertEqual(consent.macConnected("B"), [])
        XCTAssertFalse(consent.isGranted(.microphone))
        XCTAssertEqual(consent.macConnected("A"), [], "consent does not come back for A either")
    }

    func testGrantWhileDisconnectedWaitsAndBindsToTheNextMac() {
        var consent = CaptureConsent()
        consent.grant(.camera, connectedMac: nil)
        XCTAssertTrue(consent.isPending(.camera, connectedMac: nil))
        XCTAssertEqual(consent.macConnected("B"), [.camera])
        XCTAssertFalse(consent.isPending(.camera, connectedMac: "B"))
        XCTAssertEqual(consent.macConnected("C"), [])
    }

    func testPendingGrantCanBeTurnedOff() {
        var consent = CaptureConsent()
        consent.grant(.microphone, connectedMac: nil)
        consent.revoke(.microphone)
        XCTAssertFalse(consent.isPending(.microphone, connectedMac: nil))
        XCTAssertEqual(consent.macConnected("A"), [])
    }

    func testLeavingTheForegroundEndsEveryGrant() {
        var consent = CaptureConsent()
        consent.grant(.microphone, connectedMac: "A")
        consent.grant(.camera, connectedMac: nil)
        consent.leftForeground()
        XCTAssertEqual(consent, CaptureConsent())
        XCTAssertEqual(consent.macConnected("A"), [])
    }

    func testDevicesAreIndependent() {
        var consent = CaptureConsent()
        consent.grant(.microphone, connectedMac: "A")
        consent.grant(.camera, connectedMac: "B")
        XCTAssertEqual(consent.macConnected("A"), [.microphone])
        XCTAssertFalse(consent.isGranted(.camera))
    }
}
