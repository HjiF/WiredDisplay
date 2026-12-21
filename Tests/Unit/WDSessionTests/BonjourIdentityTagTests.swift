import XCTest
@testable import WDSession

/// CL-005: the Bonjour tag changes with every nonce and only the identity key matches it.
final class BonjourIdentityTagTests: XCTestCase {
    private let key = Array(repeating: UInt8(7), count: 32)
    private let otherKey = Array(repeating: UInt8(9), count: 32)

    func testTheTagMatchesOnlyItsKeyAndNonce() {
        let nonce = BonjourIdentityTag.randomNonce()
        let tag = BonjourIdentityTag.tag(identityKey: key, nonce: nonce)
        XCTAssertEqual(tag.count, 16)
        XCTAssertTrue(BonjourIdentityTag.matches(tag: tag, nonce: nonce, identityKey: key))
        XCTAssertTrue(BonjourIdentityTag.matches(tag: tag.uppercased(), nonce: nonce, identityKey: key))
        XCTAssertFalse(BonjourIdentityTag.matches(tag: tag, nonce: nonce, identityKey: otherKey))
        XCTAssertFalse(BonjourIdentityTag.matches(tag: tag, nonce: BonjourIdentityTag.randomNonce(), identityKey: key))
        XCTAssertFalse(BonjourIdentityTag.matches(tag: "", nonce: nonce, identityKey: key))
    }

    func testANewNonceGivesAnUnlinkableTag() {
        let tags = Set((0..<50).map { _ in
            BonjourIdentityTag.tag(identityKey: key, nonce: BonjourIdentityTag.randomNonce())
        })
        XCTAssertEqual(tags.count, 50)
    }

    func testTheTagIsNotTheFingerprint() {
        let nonce = BonjourIdentityTag.randomNonce()
        let fingerprint = SecureChannel.fingerprint(key)
        XCTAssertNotEqual(BonjourIdentityTag.tag(identityKey: key, nonce: nonce), fingerprint)
    }

    func testNoncesAreSixteenHexCharacters() {
        let nonce = BonjourIdentityTag.randomNonce()
        XCTAssertEqual(nonce.count, 16)
        XCTAssertTrue(nonce.allSatisfy(\.isHexDigit))
    }
}
