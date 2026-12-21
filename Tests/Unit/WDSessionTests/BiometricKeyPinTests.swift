import Foundation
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
        XCTAssertNil(try store.pinnedBiometricKey(fingerprint: fingerprint))
        XCTAssertTrue(store.pinFirstBiometricKey([9, 9], fingerprint: fingerprint))
        XCTAssertEqual(try TrustStore(storage: storage).pinnedBiometricKey(fingerprint: fingerprint), [9, 9])
        XCTAssertFalse(store.pinBiometricKey([1], fingerprint: "unknown"))
        XCTAssertThrowsError(try store.pinnedBiometricKey(fingerprint: "unknown"))
    }

    func testFirstPinNeverReplacesAPinnedKey() throws {
        let store = TrustStore(storage: MemoryStorage())
        let peer: [UInt8] = Array(repeating: 6, count: 32)
        try store.trust(peer, name: "iPad")
        let fingerprint = SecureChannel.fingerprint(peer)
        XCTAssertTrue(store.pinFirstBiometricKey([1], fingerprint: fingerprint))
        XCTAssertFalse(store.pinFirstBiometricKey([2], fingerprint: fingerprint))
        XCTAssertEqual(try store.pinnedBiometricKey(fingerprint: fingerprint), [1])
    }

    /// Review of 0.5.19: a read error must not look like "no key pinned yet".
    func testUnreadablePinIsNotFirstUse() throws {
        let storage = FailingReads()
        let store = TrustStore(storage: storage)
        let peer: [UInt8] = Array(repeating: 8, count: 32)
        try store.trust(peer, name: "iPad")
        let fingerprint = SecureChannel.fingerprint(peer)
        XCTAssertTrue(store.pinFirstBiometricKey([1], fingerprint: fingerprint))
        storage.failReads = 1
        XCTAssertThrowsError(try store.pinnedBiometricKey(fingerprint: fingerprint))
        storage.failReads = 1
        XCTAssertFalse(store.pinFirstBiometricKey([2], fingerprint: fingerprint))
        XCTAssertEqual(try store.pinnedBiometricKey(fingerprint: fingerprint), [1])
    }
}

/// Storage whose next reads or chosen writes fail, like a locked Keychain.
final class FailingReads: TrustStore.Storage, @unchecked Sendable {
    let memory = MemoryStorage()
    var failReads = 0
    var failWritesTo: Set<String> = []
    func read(_ account: String) -> Data? { try? readStrict(account) }
    func readStrict(_ account: String) throws -> Data? {
        if failReads > 0 { failReads -= 1; throw NSError(domain: "test", code: 1) }
        return memory.read(account)
    }
    func write(_ account: String, _ data: Data) throws {
        if failWritesTo.contains(account) { throw NSError(domain: "test", code: 2) }
        try memory.write(account, data)
    }
    func delete(_ account: String) { memory.delete(account) }
}

/// CL-002: after the user forgets a device, the next pairing always asks.
final class PairingConfirmationTests: XCTestCase {
    func testAutoPairOnlyOnFirstUSBUseBeforeAnyForget() {
        XCTAssertTrue(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: false, needsConfirmation: false))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: false, needsConfirmation: true))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: true, hasPeers: true, needsConfirmation: false))
        XCTAssertFalse(TrustStore.pairsWithoutAsking(overUSB: false, hasPeers: false, needsConfirmation: false))
    }

    override func setUp() { TrustStore.resetConfirmationForTesting() }
    override func tearDown() { TrustStore.resetConfirmationForTesting() }

    func testForgetMarkIsStored() throws {
        let storage = MemoryStorage()
        XCTAssertFalse(TrustStore(storage: storage).pairingNeedsConfirmation)
        try TrustStore(storage: storage).requirePairingConfirmation()
        TrustStore.resetConfirmationForTesting()
        XCTAssertTrue(TrustStore(storage: storage).pairingNeedsConfirmation)
    }

    /// Review of 0.5.19: if the marker cannot be saved, this run still asks,
    /// and the caller learns about it before removing anything.
    func testUnsavedMarkStillAsksThisRun() {
        let storage = FailingReads()
        storage.failWritesTo = ["confirm-first-pairing"]
        let store = TrustStore(storage: storage)
        XCTAssertThrowsError(try store.requirePairingConfirmation())
        XCTAssertTrue(store.pairingNeedsConfirmation)
        XCTAssertTrue(TrustStore(storage: MemoryStorage()).pairingNeedsConfirmation)
    }

    func testUnreadableMarkAsks() {
        let storage = FailingReads()
        storage.failReads = 1
        XCTAssertTrue(TrustStore(storage: storage).pairingNeedsConfirmation)
    }

    func testUnreadablePeerListIsNotEmpty() throws {
        let storage = FailingReads()
        let store = TrustStore(storage: storage)
        try store.trust(Array(repeating: 5, count: 32), name: "iPad")
        storage.failReads = 1
        XCTAssertThrowsError(try store.peersStrict())
    }
}
