/// Which iPad capture devices the user turned on, and for which Mac (P-057).
///
/// Consent applies only to the Mac it was given for and only while the app
/// stays in front. Turning a device on while no Mac is connected applies it to
/// the next Mac that connects. Another Mac connecting, or the app leaving the
/// foreground, ends the consent: the user turns the device on again. The app
/// does not persist this, so a relaunch also starts with nothing on
/// (audit CR-035, CR-037).
public struct CaptureConsent: Sendable, Equatable {
    public enum Device: Sendable, Hashable, CaseIterable {
        case microphone, camera
    }

    /// The Mac fingerprint a grant belongs to; nil while it waits for the next Mac.
    private var grants: [Device: String?] = [:]

    public init() {}

    public func isGranted(_ device: Device) -> Bool { grants[device] != nil }

    /// Waiting for a Mac to connect before the device starts.
    public func isPending(_ device: Device, connectedMac: String?) -> Bool {
        isGranted(device) && connectedMac == nil
    }

    /// The user (or the connected Mac) turned `device` on.
    public mutating func grant(_ device: Device, connectedMac: String?) {
        grants[device] = .some(connectedMac)
    }

    public mutating func revoke(_ device: Device) {
        grants[device] = nil
    }

    /// A Mac session started. Grants waiting for a Mac bind to it; grants for
    /// another Mac end. Returns the devices that may start for this Mac.
    @discardableResult
    public mutating func macConnected(_ mac: String) -> Set<Device> {
        var allowed = Set<Device>()
        for (device, owner) in grants {
            switch owner {
            case .none:
                grants[device] = .some(mac)
                allowed.insert(device)
            case .some(let owner) where owner == mac:
                allowed.insert(device)
            default:
                grants[device] = nil
            }
        }
        return allowed
    }

    /// The app left the foreground: every grant ends.
    public mutating func leftForeground() {
        grants.removeAll()
    }
}
