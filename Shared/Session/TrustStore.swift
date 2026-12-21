import CryptoKit
import Foundation
import Security

/// Long-term identity and the list of trusted peers (D-023).
///
/// Production storage is the Keychain (generic password items, this device
/// only); tests use `MemoryStorage`. Peer public keys are not secret, but they
/// sit in the Keychain too so another app cannot quietly add a peer.
public final class TrustStore: @unchecked Sendable {
    public struct TrustedPeer: Codable, Sendable, Equatable {
        public var identityKey: [UInt8]
        public var name: String
        public var added: Date
        /// Model name ("iPad Air 13-inch (M2)"); nil for peers saved before it
        /// was recorded, or when the model could not be read.
        public var model: String? = nil
        /// Most recent successful connection timestamp; nil for peers saved
        /// before K-026 or not yet connected since upgrade.
        public var lastConnected: Date? = nil
        /// The iPad's Secure Enclave Face ID / Touch ID public key, pinned the
        /// first time this peer sends one; a different key needs the user's
        /// approval (CL-010). Nil for peers that never sent one.
        public var biometricKey: [UInt8]? = nil
        public var fingerprint: String { SecureChannel.fingerprint(identityKey) }

        public init(
            identityKey: [UInt8],
            name: String,
            added: Date,
            model: String? = nil,
            lastConnected: Date? = nil
        ) {
            self.identityKey = identityKey
            self.name = name
            self.added = added
            self.model = model
            self.lastConnected = lastConnected
        }
    }

    public protocol Storage: Sendable {
        func read(_ account: String) -> Data?
        func readStrict(_ account: String) throws -> Data?
        func write(_ account: String, _ data: Data) throws
        func delete(_ account: String)
    }

    private let storage: Storage
    private let lock = NSLock()
    private static let identityAccount = "identity.ed25519"
    private static let peersAccount = "trusted-peers"
    private static let confirmPairingAccount = "confirm-first-pairing"

    /// Set for the rest of this run once the user forgot a device, even if the
    /// marker could not be saved (CL-002, fail closed). Shared by every store,
    /// because each controller holds its own `TrustStore`.
    private static let confirmationLock = NSLock()
    nonisolated(unsafe) private static var confirmationRequiredThisRun = false

    public init(storage: Storage) { self.storage = storage }

    /// Keychain storage under `service` (e.g. "dev.wireddisplay.host").
    public convenience init(keychainService service: String) {
        self.init(storage: KeychainStorage(service: service))
    }

    /// Loads the identity, creating and saving one on first use (`errSecItemNotFound`).
    /// Never overwrites an existing identity if Keychain is locked or returns a read error.
    public func identity() throws -> Curve25519.Signing.PrivateKey {
        try lock.withLock {
            if let data = try storage.readStrict(Self.identityAccount) {
                return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
            }
            let key = Curve25519.Signing.PrivateKey()
            try storage.write(Self.identityAccount, key.rawRepresentation)
            return key
        }
    }

    public var peers: [TrustedPeer] {
        lock.withLock { (try? loadPeersStrict()) ?? [] }
    }

    /// The paired devices, or an error if storage could not be read. Use this for
    /// trust decisions: an unreadable list is not an empty list.
    public func peersStrict() throws -> [TrustedPeer] {
        try lock.withLock { try loadPeersStrict() }
    }

    public func isTrusted(_ identityKey: [UInt8]) -> Bool {
        lock.withLock { ((try? loadPeersStrict()) ?? []).contains { $0.identityKey == identityKey } }
    }

    public func trust(_ identityKey: [UInt8], name: String) throws {
        try lock.withLock {
            var peers = try loadPeersStrict().filter { $0.identityKey != identityKey }
            peers.append(TrustedPeer(identityKey: identityKey, name: name, added: Date()))
            try storage.write(Self.peersAccount, try JSONEncoder().encode(peers))
        }
    }

    /// Updates the display name of a trusted peer (names arrive after trust).
    public func rename(_ identityKey: [UInt8], to name: String) {
        lock.withLock {
            guard var peers = try? loadPeersStrict() else { return }
            guard let index = peers.firstIndex(where: { $0.identityKey == identityKey }), peers[index].name != name else { return }
            peers[index].name = name
            guard let encoded = try? JSONEncoder().encode(peers) else { return }
            try? storage.write(Self.peersAccount, encoded)
        }
    }

    /// Updates name and model together (the host reads both from the device).
    /// A nil `model` keeps the stored one.
    public func update(_ identityKey: [UInt8], name: String, model: String?) {
        lock.withLock {
            guard var peers = try? loadPeersStrict() else { return }
            guard let index = peers.firstIndex(where: { $0.identityKey == identityKey }) else { return }
            let newModel = model ?? peers[index].model
            guard peers[index].name != name || peers[index].model != newModel else { return }
            peers[index].name = name
            peers[index].model = newModel
            guard let encoded = try? JSONEncoder().encode(peers) else { return }
            try? storage.write(Self.peersAccount, encoded)
        }
    }

    public func peer(fingerprint: String) -> TrustedPeer? {
        lock.withLock { ((try? loadPeersStrict()) ?? []).first { $0.fingerprint == fingerprint } }
    }

    /// Updates the display name of a trusted peer by fingerprint (persists across relaunch).
    public func rename(fingerprint: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            guard var peers = try? loadPeersStrict() else { return }
            guard let index = peers.firstIndex(where: { $0.fingerprint == fingerprint }),
                  peers[index].name != trimmed else { return }
            peers[index].name = trimmed
            guard let encoded = try? JSONEncoder().encode(peers) else { return }
            try? storage.write(Self.peersAccount, encoded)
        }
    }

    public func touchLastConnected(_ identityKey: [UInt8], at date: Date = Date()) {
        lock.withLock {
            guard var peers = try? loadPeersStrict() else { return }
            guard let index = peers.firstIndex(where: { $0.identityKey == identityKey }) else { return }
            peers[index].lastConnected = date
            guard let encoded = try? JSONEncoder().encode(peers) else { return }
            try? storage.write(Self.peersAccount, encoded)
        }
    }

    /// Removes a single trusted peer by fingerprint and persists the updated list.
    /// Throws if storage read or write fails so callers keep UI state consistent.
    /// Returns `true` if a peer was removed, `false` if no peer matched.
    @discardableResult
    public func remove(fingerprint: String) throws -> Bool {
        try lock.withLock {
            let existing = try loadPeersStrict()
            let remaining = existing.filter { $0.fingerprint != fingerprint }
            guard remaining.count != existing.count else { return false }
            let encoded = try JSONEncoder().encode(remaining)
            try storage.write(Self.peersAccount, encoded)
            return true
        }
    }

    public enum PinError: Error { case peerNotTrusted }

    /// The biometric key pinned for a peer, or nil if none was pinned (CL-010).
    /// Throws if storage could not be read or the peer is no longer trusted, so a
    /// read error is never taken for "no key pinned yet".
    public func pinnedBiometricKey(fingerprint: String) throws -> [UInt8]? {
        try lock.withLock {
            guard let peer = try loadPeersStrict().first(where: { $0.fingerprint == fingerprint }) else {
                throw PinError.peerNotTrusted
            }
            return peer.biometricKey
        }
    }

    /// Pins a peer's first biometric key. Reads storage again under the lock and
    /// refuses if a key is already pinned or storage could not be read (CL-010).
    @discardableResult
    public func pinFirstBiometricKey(_ key: [UInt8], fingerprint: String) -> Bool {
        lock.withLock {
            guard var peers = try? loadPeersStrict(),
                  let index = peers.firstIndex(where: { $0.fingerprint == fingerprint }),
                  peers[index].biometricKey == nil else { return false }
            peers[index].biometricKey = key
            guard let encoded = try? JSONEncoder().encode(peers) else { return false }
            return (try? storage.write(Self.peersAccount, encoded)) != nil
        }
    }

    /// Pins (or, after the user approved a change, replaces) a peer's biometric key.
    /// Returns false if the peer is no longer trusted or storage failed.
    @discardableResult
    public func pinBiometricKey(_ key: [UInt8], fingerprint: String) -> Bool {
        lock.withLock {
            guard var peers = try? loadPeersStrict(),
                  let index = peers.firstIndex(where: { $0.fingerprint == fingerprint }) else { return false }
            peers[index].biometricKey = key
            guard let encoded = try? JSONEncoder().encode(peers) else { return false }
            return (try? storage.write(Self.peersAccount, encoded)) != nil
        }
    }

    /// Set once the user forgets a paired device: from then on even the first
    /// iPad after an empty list asks the user to confirm its code (CL-002).
    /// Fails closed: true if the marker is set, was set during this run, or
    /// cannot be read.
    public var pairingNeedsConfirmation: Bool {
        if Self.confirmationLock.withLock({ Self.confirmationRequiredThisRun }) { return true }
        return lock.withLock {
            do { return try storage.readStrict(Self.confirmPairingAccount) != nil } catch { return true }
        }
    }

    /// Call before removing a device. Confirmation is required for the rest of
    /// this run even if saving fails; the error tells the caller not to go on.
    public func requirePairingConfirmation() throws {
        Self.confirmationLock.withLock { Self.confirmationRequiredThisRun = true }
        try lock.withLock { try storage.write(Self.confirmPairingAccount, Data([1])) }
    }

    /// Only for tests: forget the in-memory marker.
    public static func resetConfirmationForTesting() {
        confirmationLock.withLock { confirmationRequiredThisRun = false }
    }

    /// Whether an unknown iPad may be paired without asking (D-023, CL-002):
    /// only over USB-C, only with no paired device, and only before the user
    /// has ever forgotten one.
    public static func pairsWithoutAsking(overUSB: Bool, hasPeers: Bool, needsConfirmation: Bool) -> Bool {
        overUSB && !hasPeers && !needsConfirmation
    }

    public func forgetAllPeers() {
        lock.withLock { storage.delete(Self.peersAccount) }
    }

    private func loadPeersStrict() throws -> [TrustedPeer] {
        guard let data = try storage.readStrict(Self.peersAccount) else { return [] }
        return try JSONDecoder().decode([TrustedPeer].self, from: data)
    }
}

public extension TrustStore.Storage {
    func readStrict(_ account: String) throws -> Data? { read(account) }
}

public final class MemoryStorage: TrustStore.Storage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    public init() {}
    public func read(_ account: String) -> Data? { lock.withLock { items[account] } }
    public func write(_ account: String, _ data: Data) throws { lock.withLock { items[account] = data } }
    public func delete(_ account: String) { _ = lock.withLock { items.removeValue(forKey: account) } }
}

public struct KeychainStorage: TrustStore.Storage {
    public struct Failure: Error, CustomStringConvertible {
        public let status: OSStatus
        public var description: String { "Keychain error \(status)" }
    }

    public let service: String
    #if os(macOS)
    public let useDataProtectionKeychain: Bool

    /// True only when this binary carries a provisioning-backed Data Protection Keychain
    /// entitlement (`com.apple.application-identifier`, `keychain-access-groups`, or
    /// `com.apple.security.application-groups`). Source builds without a provisioning profile
    /// lack these entitlements: `SecItemAdd(kSecUseDataProtectionKeychain: true)` returns
    /// `errSecMissingEntitlement` and falls back to the legacy login Keychain, whereas
    /// `SecItemCopyMatching(kSecUseDataProtectionKeychain: true)` returns `errSecItemNotFound`
    /// on macOS 27.3 (BUG-042). Checking entitlements once keeps release builds exclusively on
    /// Data Protection Keychain (preventing blocking login Keychain ACL dialogs on headless
    /// Macs) while keeping source builds consistent on the legacy login Keychain.
    public static let hasDataProtectionEntitlement: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return false }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
            return false
        }
        return entitlements["com.apple.application-identifier"] != nil
            || entitlements["keychain-access-groups"] != nil
            || entitlements["com.apple.security.application-groups"] != nil
    }()

    public init(service: String, useDataProtectionKeychain: Bool = KeychainStorage.hasDataProtectionEntitlement) {
        self.service = service
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }
    #else
    public init(service: String) { self.service = service }
    #endif

    private func query(_ account: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        if dataProtection {
            q[kSecUseDataProtectionKeychain as String] = true
        }
        #endif
        return q
    }

    public func read(_ account: String) -> Data? {
        try? readStrict(account)
    }

    /// Distinguishes `errSecItemNotFound` (returns `nil`) from genuine Keychain errors
    /// (throws `Failure`), preventing transient/locked Keychain errors from overwriting secrets.
    public func readStrict(_ account: String) throws -> Data? {
        #if os(macOS)
        if useDataProtectionKeychain {
            var dpReq = query(account, dataProtection: true)
            dpReq[kSecReturnData as String] = true
            dpReq[kSecMatchLimit as String] = kSecMatchLimitOne
            var dpResult: CFTypeRef?
            let dpStatus = SecItemCopyMatching(dpReq as CFDictionary, &dpResult)
            if dpStatus == errSecSuccess {
                return dpResult as? Data
            }
            if dpStatus == errSecItemNotFound {
                return nil
            }
            // Only fall back to legacy login Keychain if DP Keychain itself reports missing entitlement.
            if dpStatus != errSecMissingEntitlement {
                throw Failure(status: dpStatus)
            }
        }
        #endif
        var request = query(account, dataProtection: false)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess { return result as? Data }
        if status == errSecItemNotFound { return nil }
        throw Failure(status: status)
    }

    public func write(_ account: String, _ data: Data) throws {
        #if os(macOS)
        if useDataProtectionKeychain {
            let dpStatus = SecItemUpdate(query(account, dataProtection: true) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if dpStatus == errSecSuccess { return }
            if dpStatus == errSecItemNotFound {
                var dpItem = query(account, dataProtection: true)
                dpItem[kSecValueData as String] = data
                dpItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let added = SecItemAdd(dpItem as CFDictionary, nil)
                if added == errSecSuccess { return }
                if added != errSecMissingEntitlement { throw Failure(status: added) }
            } else if dpStatus != errSecMissingEntitlement {
                throw Failure(status: dpStatus)
            }
        }
        #endif
        let status = SecItemUpdate(query(account, dataProtection: false) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw Failure(status: status) }
        var item = query(account, dataProtection: false)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }

    public func delete(_ account: String) {
        #if os(macOS)
        SecItemDelete(query(account, dataProtection: true) as CFDictionary)
        #endif
        SecItemDelete(query(account, dataProtection: false) as CFDictionary)
    }
}
