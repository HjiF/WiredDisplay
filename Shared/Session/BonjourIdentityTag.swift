import CryptoKit
import Foundation

/// The Bonjour TXT tag that lets a paired Mac recognise an iPad without the iPad broadcasting a
/// stable identifier (CL-005). Version 1 sent the key fingerprint itself (`id`), which tracked
/// the iPad across every network. Version 2 sends a random nonce `n` and
/// `t = SHA-256("WiredDisplay Bonjour v2" || identity key || nonce)`, first 8 bytes in hex. The
/// iPad picks a new nonce when it starts advertising and every `rotationInterval`. Only a Mac that
/// holds the iPad's identity key (a paired Mac) can match the tag. A device that connects and
/// reads the key in the handshake can still match it; this removes passive tracking only.
public enum BonjourIdentityTag {
    public static let version = "2"
    public static let rotationInterval: TimeInterval = 15 * 60
    private static let domain = Array("WiredDisplay Bonjour v2".utf8)

    public static func randomNonce() -> String {
        (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    public static func tag(identityKey: [UInt8], nonce: String) -> String {
        var hasher = SHA256()
        hasher.update(data: domain)
        hasher.update(data: identityKey)
        hasher.update(data: Array(nonce.utf8))
        return hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func matches(tag: String, nonce: String, identityKey: [UInt8]) -> Bool {
        !tag.isEmpty && !nonce.isEmpty && self.tag(identityKey: identityKey, nonce: nonce) == tag.lowercased()
    }
}
