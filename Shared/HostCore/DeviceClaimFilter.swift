import Foundation

/// Prevents an unbound wireless/auto `HostController` (`deviceSerial == nil`)
/// from dialing a cabled USB device or Bonjour Wi-Fi peer that another
/// controller in `HostFleet` is already serving (R-007).
public enum DeviceClaimFilter {
    public static func filterUSB<T>(
        _ devices: [T],
        serial: (T) -> String,
        boundSerial: String?,
        claimedByOthers: Set<String>
    ) -> [T] {
        if let boundSerial {
            return devices.filter { serial($0) == boundSerial }
        }
        guard !claimedByOthers.isEmpty else { return devices }
        return devices.filter { !claimedByOthers.contains(serial($0)) }
    }

    /// `isActive` recognises a receiver that advertises a rotating tag instead of a fingerprint
    /// prefix (CL-005); a peer it matches is served by another controller and is skipped.
    public static func filterWiFiPeers<T>(
        _ peers: [T],
        fingerprintPrefix: (T) -> String?,
        activePeerFingerprints: Set<String>,
        isActive: (T) -> Bool = { _ in false }
    ) -> [T] {
        guard !activePeerFingerprints.isEmpty else { return peers }
        return peers.filter { peer in
            if isActive(peer) { return false }
            guard let prefix = fingerprintPrefix(peer), !prefix.isEmpty else { return true }
            return !activePeerFingerprints.contains { active in
                !active.isEmpty && (active.hasPrefix(prefix) || prefix.hasPrefix(active))
            }
        }
    }
}
