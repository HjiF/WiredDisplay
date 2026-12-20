import WDSession
import XCTest

/// CL-010: a paired iPad's Face ID key is pinned on first use; a change needs approval.
final class BiometricKeyPinTests: XCTestCase {
    func testFirstKeyIsPinned() {
        XCTAssertEqual(BiometricKeyPin.evaluate(pinned: nil, offered: [1, 2]), .pinFirst)
    }

    func testSameKeyMatches() {
        XCTAssertEqual(BiometricKeyPin.evaluate(pinned: [1, 2], offered: [1, 2]), .matches)
    }

    func testDifferentKeyIsAChange() {
        XCTAssertEqual(BiometricKeyPin.evaluate(pinned: [1, 2], offered: [3, 4]), .changed)
    }

    func testTrustStorePinsPerPeerAndSurvivesReload() throws {
        let storage = MemoryStorage()
        let store = TrustStore(storage: storage)
        let peer: [UInt8] = Array(repeating: 7, count: 32)
        try store.trust(peer, name: "iPad")
        let fingerprint = SecureChannel.fingerprint(peer)
        XCTAssertNil(store.pinnedBiometricKey(fingerprint: fingerprint))
        XCTAssertTrue(store.pinBiometricKey([9, 9], fingerprint: fingerprint))
        XCTAssertEqual(TrustStore(storage: storage).pinnedBiometricKey(fingerprint: fingerprint), [9, 9])
        XCTAssertFalse(store.pinBiometricKey([1], fingerprint: "unknown"))
    }
}

/// CL-002: after the user forgets a device, the next pairing always asks.
final class PairingConfirmationTests: XCTestCase {
    func testAutoPairOnlyOnFirstUSBUseBeforeAnyForget() {
        XCTAssertTrue(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: false, needsConfirmation: false))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: false, needsConfirmation: true))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: true, needsConfirmation: false))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: false, hasPeers: false, needsConfirmation: false))
    }

    func testForgetMarkIsStored() {
        let storage = MemoryStorage()
        XCTAssertFalse(TrustStore(storage: storage).pairingNeedsConfirmation)
        TrustStore(storage: storage).requirePairingConfirmation()
        XCTAssertTrue(TrustStore(storage: storage).pairingNeedsConfirmation)
    }
}
