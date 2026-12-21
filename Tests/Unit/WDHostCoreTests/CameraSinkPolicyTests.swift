import XCTest
@testable import WDHostCore

/// CL-021: another signed app cannot feed the virtual camera, and a second client cannot take
/// over or stop the host's stream.
final class CameraSinkPolicyTests: XCTestCase {
    private let host = UUID()
    private let other = UUID()

    private func policy() -> CameraSinkPolicy {
        CameraSinkPolicy(hostSigningIDs: CameraSinkPolicy.hostSigningIDs(forExtensionBundleID: "org.example.host.camera"))
    }

    func testHostIDsComeFromTheExtensionBundleID() {
        XCTAssertEqual(CameraSinkPolicy.hostSigningIDs(forExtensionBundleID: "org.example.host.camera"),
                       ["dev.wireddisplay.host", "org.example.host"])
        XCTAssertEqual(CameraSinkPolicy.hostSigningIDs(forExtensionBundleID: nil), ["dev.wireddisplay.host"])
        XCTAssertEqual(CameraSinkPolicy.hostSigningIDs(forExtensionBundleID: "org.example.other"), ["dev.wireddisplay.host"])
    }

    func testAnotherSignedAppIsRefused() {
        var p = policy()
        XCTAssertFalse(p.authorize(clientID: other, signingID: "com.example.spoofcam"))
        XCTAssertNil(p.ownerID)
    }

    func testTheHostAndAnUnsignedClientAreAccepted() {
        var p = policy()
        XCTAssertTrue(p.authorize(clientID: host, signingID: "org.example.host"))
        p.release(clientID: host)
        XCTAssertTrue(p.authorize(clientID: other, signingID: nil), "the host shows no signing ID in the extension")
    }

    func testASecondClientCannotTakeOverTheSink() {
        var p = policy()
        XCTAssertTrue(p.authorize(clientID: host, signingID: nil))
        XCTAssertFalse(p.authorize(clientID: other, signingID: nil))
        XCTAssertTrue(p.authorize(clientID: host, signingID: nil), "the owner may start again")
        p.release(clientID: other)
        XCTAssertEqual(p.ownerID, host, "another client's disconnect does not free the sink")
    }

    func testStopOrDisconnectFreesTheSink() {
        var p = policy()
        XCTAssertTrue(p.authorize(clientID: host, signingID: nil))
        p.release(clientID: nil)
        XCTAssertTrue(p.authorize(clientID: other, signingID: nil))
        p.release(clientID: other)
        XCTAssertNil(p.ownerID)
    }
}
