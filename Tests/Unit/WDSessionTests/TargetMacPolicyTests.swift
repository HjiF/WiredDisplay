import CryptoKit
import Foundation
import XCTest
@testable import WDSession

final class TargetMacPolicyTests: XCTestCase {
    private let fpA = "AAAA1111BBBB2222"
    private let fpB = "CCCC3333DDDD4444"
    private let fpC = "EEEE5555FFFF6666"

    // MARK: - Initial Mode (0-1 Mac vs Multi-Mac)

    func testZeroOrOneMacStartsInAutoAndMultiMacStartsInIdle() {
        XCTAssertEqual(TargetMacPolicy(pairedCount: 0).target, .auto)
        XCTAssertEqual(TargetMacPolicy(pairedCount: 1).target, .auto)
        XCTAssertEqual(TargetMacPolicy(pairedCount: 2).target, .idle)
        XCTAssertEqual(TargetMacPolicy(pairedCount: 4).target, .idle)
    }

    func testIdleMultiMacRejectsSilentAutoHijackButRecordsVerifiedAvailability() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var policy = TargetMacPolicy(pairedCount: 2)

        let decision = policy.evaluateIncomingOffer(
            fingerprint: fpA,
            isTrusted: true,
            transport: .wifi,
            now: t0
        )
        XCTAssertEqual(decision, .rejectWithBye("waiting for selection"))
        XCTAssertEqual(policy.availability(for: fpA, now: t0), .available(.wifi))
        XCTAssertEqual(policy.availability(for: fpB, now: t0), .notDetected)
    }

    // MARK: - Target Locking & Non-Hijack (A -> B -> A)

    func testSwitchMacAToMacBLocksTargetAndRejectsMacAReconnect() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        var policy = TargetMacPolicy(pairedCount: 2)

        policy.selectMac(fingerprint: fpA)
        XCTAssertEqual(policy.evaluateIncomingOffer(fingerprint: fpA, isTrusted: true, transport: .usb, now: t0), .accept)
        policy.didConnect(fingerprint: fpA, transport: .usb, now: t0)
        XCTAssertEqual(policy.availability(for: fpA, now: t0), .connected(.usb))

        // Switch from Mac A to Mac B
        policy.selectMac(fingerprint: fpB)
        XCTAssertEqual(policy.target, .specific(fingerprint: fpB, fallbackFingerprint: fpA))
        policy.didDisconnect(fingerprint: fpA)

        // Mac A tries to reconnect over USB-C and Wi-Fi while switching to Mac B: must NOT hijack
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpA, isTrusted: true, transport: .usb, now: t0 + 1),
            .rejectWithBye("targeting another Mac")
        )
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpA, isTrusted: true, transport: .wifi, now: t0 + 2),
            .rejectWithBye("targeting another Mac")
        )
        XCTAssertEqual(policy.availability(for: fpA, now: t0 + 2), .available(.wifi))

        // Mac B arrives: accepted
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpB, isTrusted: true, transport: .wifi, now: t0 + 3),
            .accept
        )
        policy.didConnect(fingerprint: fpB, transport: .wifi, now: t0 + 3)
        XCTAssertEqual(policy.target, .specific(fingerprint: fpB, fallbackFingerprint: nil))
        XCTAssertEqual(policy.availability(for: fpB, now: t0 + 3), .connected(.wifi))
    }

    // MARK: - Cancel Preserves Previous Target & Rejects Late Offers (PM #1)

    func testCancelSwitchRestoresMacAExplicitlyAndRejectsLateOfferFromMacB() {
        let t0 = Date(timeIntervalSince1970: 3_000)
        var policy = TargetMacPolicy(pairedCount: 2)

        policy.selectMac(fingerprint: fpA)
        policy.didConnect(fingerprint: fpA, transport: .usb, now: t0)

        // Start switching A -> B, A disconnects, then user taps Cancel
        policy.selectMac(fingerprint: fpB)
        policy.didDisconnect(fingerprint: fpA)
        policy.cancelSelection(pairedFingerprints: [fpA, fpB])

        // Must restore Mac A explicitly — NEVER silently fall back to .auto
        XCTAssertEqual(policy.target, .specific(fingerprint: fpA, fallbackFingerprint: nil))

        // Late offer from Mac B after Cancel must be rejected
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpB, isTrusted: true, transport: .wifi, now: t0 + 4),
            .rejectWithBye("targeting another Mac")
        )

        // Mac A reconnecting is accepted
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpA, isTrusted: true, transport: .usb, now: t0 + 5),
            .accept
        )
    }

    func testCancelFromIdleSelectionOnMultiMacReturnsToIdleNotAuto() {
        var policy = TargetMacPolicy(pairedCount: 2)
        policy.selectMac(fingerprint: fpB)
        policy.cancelSelection(pairedFingerprints: [fpA, fpB])
        XCTAssertEqual(policy.target, .idle)
    }

    // MARK: - Connect a New Mac Over USB-C While Mac A Active (PM #1)

    func testPairNewOverUSBWhileMacAActiveRedirectsExistingMacAndCancelRestoresMacA() {
        let t0 = Date(timeIntervalSince1970: 4_000)
        var policy = TargetMacPolicy(pairedCount: 2)

        policy.selectMac(fingerprint: fpA)
        policy.didConnect(fingerprint: fpA, transport: .wifi, now: t0)

        policy.beginPairNewOverUSB()
        XCTAssertEqual(policy.target, .pairNewOverUSB(previousFingerprint: fpA))

        // Wi-Fi offers rejected while pairing new Mac over USB-C
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpB, isTrusted: true, transport: .wifi, now: t0 + 1),
            .rejectWithBye("pairing new Mac over USB-C")
        )
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpC, isTrusted: false, transport: .wifi, now: t0 + 1),
            .rejectWithBye("pairing new Mac over USB-C")
        )

        // Existing paired Mac A plugged in over USB-C redirects user to its card
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpA, isTrusted: true, transport: .usb, now: t0 + 2),
            .redirectToExistingCard(fingerprint: fpA)
        )

        // Brand-new untrusted Mac C over USB-C is accepted
        XCTAssertEqual(
            policy.evaluateIncomingOffer(fingerprint: fpC, isTrusted: false, transport: .usb, now: t0 + 3),
            .accept
        )

        // Cancel restores Mac A explicitly
        policy.cancelSelection(pairedFingerprints: [fpA, fpB])
        XCTAssertEqual(policy.target, .specific(fingerprint: fpA, fallbackFingerprint: nil))
    }

    // MARK: - Verified Availability TTL (PM #2)

    func testAvailabilityExpiresAfterTTLWithoutFreshVerifiedObservation() {
        let t0 = Date(timeIntervalSince1970: 5_000)
        var policy = TargetMacPolicy(pairedCount: 2, observationTTL: 15.0)

        XCTAssertEqual(policy.availability(for: fpA, now: t0), .notDetected)

        policy.recordVerifiedObservation(fingerprint: fpA, transport: .wifi, now: t0)
        XCTAssertEqual(policy.availability(for: fpA, now: t0 + 14.9), .available(.wifi))
        XCTAssertEqual(policy.availability(for: fpA, now: t0 + 15.1), .notDetected)
    }

    // MARK: - Identical Mac Name Disambiguation

    func testDisambiguatorUsesModelWhenDistinctAndShortIDWhenIdenticalOrMissing() {
        let key1 = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let key2 = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let key3 = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)

        let unique = TrustStore.TrustedPeer(identityKey: key1, name: "Mac mini", added: Date(), model: "M4 Pro")
        let dup1 = TrustStore.TrustedPeer(identityKey: key2, name: "MacBook Pro", added: Date(), model: "14-inch M4")
        let dup2 = TrustStore.TrustedPeer(identityKey: key3, name: "macbook pro ", added: Date(), model: "14-inch M4")

        let all = [unique, dup1, dup2]
        XCTAssertEqual(MacDisplayFormatter.disambiguator(for: unique, among: all), "M4 Pro")
        XCTAssertEqual(
            MacDisplayFormatter.disambiguator(for: dup1, among: all),
            "14-inch M4 · ID \(MacDisplayFormatter.shortID(for: dup1.fingerprint))"
        )
        XCTAssertEqual(
            MacDisplayFormatter.disambiguator(for: dup2, among: all),
            "14-inch M4 · ID \(MacDisplayFormatter.shortID(for: dup2.fingerprint))"
        )

        // Distinct models with identical name use model without needing ID suffix
        let dupDifferentModel = TrustStore.TrustedPeer(identityKey: key3, name: "MacBook Pro", added: Date(), model: "16-inch M3")
        XCTAssertEqual(MacDisplayFormatter.disambiguator(for: dup1, among: [dup1, dupDifferentModel]), "14-inch M4")
        XCTAssertEqual(MacDisplayFormatter.disambiguator(for: dupDifferentModel, among: [dup1, dupDifferentModel]), "16-inch M3")

        // Nil models with identical name fall back to ID suffix
        let noModel1 = TrustStore.TrustedPeer(identityKey: key1, name: "Studio Mac", added: Date(), model: nil)
        let noModel2 = TrustStore.TrustedPeer(identityKey: key2, name: "Studio Mac", added: Date(), model: nil)
        XCTAssertEqual(
            MacDisplayFormatter.disambiguator(for: noModel1, among: [noModel1, noModel2]),
            "ID \(MacDisplayFormatter.shortID(for: noModel1.fingerprint))"
        )
    }

    // MARK: - TrustStore Remove, Persistence, Keychain Failure & Legacy Decode (PM #3)

    private final class FailingWriteStorage: TrustStore.Storage, @unchecked Sendable {
        struct WriteFailure: Error {}
        private let backing = MemoryStorage()
        private let lock = NSLock()
        var failWrites = false

        func read(_ account: String) -> Data? { backing.read(account) }
        func readStrict(_ account: String) throws -> Data? { try backing.readStrict(account) }
        func write(_ account: String, _ data: Data) throws {
            let shouldFail = lock.withLock { failWrites }
            if shouldFail { throw WriteFailure() }
            try backing.write(account, data)
        }
        func delete(_ account: String) { backing.delete(account) }
    }

    func testTrustStoreRemovePersistsAcrossRelaunchAndKeepsOtherPeersIntact() throws {
        let storage = MemoryStorage()
        let store1 = TrustStore(storage: storage)
        let keyA = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let keyB = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)

        try store1.trust(keyA, name: "MacBook Pro")
        try store1.trust(keyB, name: "Mac mini")
        let connectedAt = Date(timeIntervalSince1970: 9_000)
        store1.touchLastConnected(keyB, at: connectedAt)

        let peerA = try XCTUnwrap(store1.peers.first { $0.identityKey == keyA })
        let peerB = try XCTUnwrap(store1.peers.first { $0.identityKey == keyB })
        XCTAssertEqual(peerB.lastConnected, connectedAt)

        // Remove Mac A
        XCTAssertTrue(try store1.remove(fingerprint: peerA.fingerprint))
        XCTAssertFalse(store1.isTrusted(keyA))
        XCTAssertTrue(store1.isTrusted(keyB))

        // Simulate app relaunch with same backing storage
        let store2 = TrustStore(storage: storage)
        XCTAssertEqual(store2.peers.map(\.fingerprint), [peerB.fingerprint])
        XCTAssertEqual(store2.peer(fingerprint: peerB.fingerprint)?.lastConnected, connectedAt)
        XCTAssertNil(store2.peer(fingerprint: peerA.fingerprint))

        // Removed Mac A attempting Wi-Fi reconnect is rejected as unpaired
        var policy = TargetMacPolicy(pairedCount: store2.peers.count)
        XCTAssertEqual(
            policy.evaluateIncomingOffer(
                fingerprint: peerA.fingerprint,
                isTrusted: store2.isTrusted(keyA),
                transport: .wifi
            ),
            .rejectWithBye("unpaired")
        )
    }

    func testTrustStoreRemoveFailureThrowsAndPreservesExistingPeers() throws {
        let storage = FailingWriteStorage()
        let store = TrustStore(storage: storage)
        let keyA = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let keyB = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)

        try store.trust(keyA, name: "MacBook Pro")
        try store.trust(keyB, name: "Mac mini")
        let fpA = try XCTUnwrap(store.peers.first { $0.identityKey == keyA }?.fingerprint)

        storage.failWrites = true
        XCTAssertThrowsError(try store.remove(fingerprint: fpA))

        // Both peers remain completely intact after write failure
        XCTAssertEqual(store.peers.count, 2)
        XCTAssertTrue(store.isTrusted(keyA))
        XCTAssertTrue(store.isTrusted(keyB))
    }

    func testRemoveActiveMacClearsTargetWithoutSilentlySelectingAnotherMac() {
        let t0 = Date(timeIntervalSince1970: 6_000)
        var policy = TargetMacPolicy(pairedCount: 3)
        policy.selectMac(fingerprint: fpA)
        policy.didConnect(fingerprint: fpA, transport: .usb, now: t0)

        // Remove active Mac A while 2 other Macs (B, C) remain
        policy.didRemoveMac(fingerprint: fpA, remainingCount: 2)
        XCTAssertNil(policy.connectedFingerprint)
        XCTAssertEqual(policy.target, .idle)
        XCTAssertEqual(policy.availability(for: fpA, now: t0), .notDetected)

        // Removing a non-active Mac C while Mac B is active keeps Mac B untouched
        policy.selectMac(fingerprint: fpB)
        policy.didConnect(fingerprint: fpB, transport: .wifi, now: t0 + 1)
        policy.didRemoveMac(fingerprint: fpC, remainingCount: 1)
        XCTAssertEqual(policy.connectedFingerprint, fpB)
        XCTAssertEqual(policy.target, .specific(fingerprint: fpB, fallbackFingerprint: nil))
    }

    func testLegacyTrustedPeerJSONWithoutLastConnectedDecodesCleanly() throws {
        let key = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let legacyJSON = """
        [{"identityKey":\(key),"name":"Legacy Mac","added":1000}]
        """
        let decoded = try JSONDecoder().decode([TrustStore.TrustedPeer].self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].name, "Legacy Mac")
        XCTAssertNil(decoded[0].model)
        XCTAssertNil(decoded[0].lastConnected)
    }
}
