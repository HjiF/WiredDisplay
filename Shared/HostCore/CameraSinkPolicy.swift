import Foundation

/// Who may feed frames into the WiredDisplay virtual camera (CL-021). The camera extension
/// compiles this file as well (scripts/build-camera-extension.sh), so it stays plain Foundation.
///
/// - A client whose code signature names another app is refused. The extension runs as
///   `_cmiodalassistants` and sees no signing ID for the host, so a client without one is still
///   accepted: an unsigned process can become the sink while the host is not streaming.
/// - One sink owner at a time. A second client cannot take over the host's stream, and its
///   stop cannot end it; ownership ends when the owner stops or disconnects.
public struct CameraSinkPolicy: Sendable, Equatable {
    public let hostSigningIDs: Set<String>
    public private(set) var ownerID: UUID?

    public init(hostSigningIDs: Set<String>) {
        self.hostSigningIDs = hostSigningIDs
    }

    /// The host IDs for an extension whose bundle ID is `<host>.camera`.
    public static func hostSigningIDs(forExtensionBundleID bundleID: String?) -> Set<String> {
        var ids: Set<String> = ["dev.wireddisplay.host"]
        if let bundleID, bundleID.hasSuffix(".camera") {
            ids.insert(String(bundleID.dropLast(".camera".count)))
        }
        return ids
    }

    public mutating func authorize(clientID: UUID, signingID: String?) -> Bool {
        if let signingID, !signingID.isEmpty, !hostSigningIDs.contains(signingID) { return false }
        if let ownerID, ownerID != clientID { return false }
        ownerID = clientID
        return true
    }

    /// Ends ownership for `clientID`, or for the current owner when nil (a stop has no client).
    public mutating func release(clientID: UUID?) {
        guard let clientID else { ownerID = nil; return }
        if ownerID == clientID { ownerID = nil }
    }
}
