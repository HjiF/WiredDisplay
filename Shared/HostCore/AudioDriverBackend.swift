import Foundation

/// Virtual audio driver backend used to route audio between macOS and iPad.
///
/// During the opt-in AudioDriverKit migration (K-010), `.hal` remains the
/// default backend until `.driverKit` parity is verified and approved.
public enum AudioDriverBackend: String, CaseIterable, Sendable, Equatable, Hashable, Codable {
    /// Legacy Core Audio HAL plug-in (`/Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver`).
    case hal
    /// Bundled AudioDriverKit System Extension (`app.wireddisplay.host.audio.dext`).
    case driverKit

    /// Default backend when no explicit opt-in preference is stored.
    public static let defaultBackend: AudioDriverBackend = .hal

    /// UserDefaults key for the opt-in backend preference (`.hal` by default).
    public static let preferenceKey = "audioDriverBackend"

    /// Bundle identifier of the AudioDriverKit system extension.
    public static let driverKitExtensionBundleID = "app.wireddisplay.host.audio"

    /// Resolves a stored preference string safely, falling back to `.hal` for
    /// missing or unrecognized values so the default is never silently flipped.
    public static func resolved(from storedRawValue: String?) -> AudioDriverBackend {
        guard let storedRawValue, let backend = AudioDriverBackend(rawValue: storedRawValue) else {
            return defaultBackend
        }
        return backend
    }

    /// Reverse-DNS prefix used for this backend's Core Audio device UIDs.
    public var uidPrefix: String {
        switch self {
        case .hal: return "dev.wireddisplay.audio"
        case .driverKit: return "app.wireddisplay.dext.audio"
        }
    }

    /// Core Audio device UID for a given role on this backend.
    public func uid(for role: WiredAudioDeviceRole) -> String {
        "\(uidPrefix).\(role.uidSuffix)"
    }

    /// Human-readable device name published by this backend for a given role.
    public func displayName(for role: WiredAudioDeviceRole) -> String {
        switch self {
        case .hal: return role.baseDisplayName
        case .driverKit: return "\(role.baseDisplayName) (DriverKit)"
        }
    }

    /// All four Core Audio device UIDs owned by this backend.
    public var allUIDs: [String] {
        WiredAudioDeviceRole.allCases.map { uid(for: $0) }
    }

    /// Returns the role if `uid` belongs to this backend, or `nil` otherwise.
    public func role(forUID uid: String) -> WiredAudioDeviceRole? {
        WiredAudioDeviceRole.allCases.first { self.uid(for: $0) == uid }
    }

    /// True when `uid` is one of this backend's four virtual audio devices.
    public func owns(uid: String) -> Bool {
        role(forUID: uid) != nil
    }

    /// Identifies which backend and role own a Core Audio device UID, if any.
    public static func match(uid: String) -> (backend: AudioDriverBackend, role: WiredAudioDeviceRole)? {
        for backend in AudioDriverBackend.allCases {
            if let role = backend.role(forUID: uid) {
                return (backend, role)
            }
        }
        return nil
    }

    /// True when `uid` belongs to any WiredDisplay virtual audio backend (HAL or DriverKit).
    public static func isWiredDisplayDevice(uid: String) -> Bool {
        match(uid: uid) != nil
    }
}

/// The four one-way virtual audio device roles published by each backend (D-017, D-032).
public enum WiredAudioDeviceRole: String, CaseIterable, Sendable, Equatable, Hashable {
    /// Output only, visible: apps play Mac audio here.
    case speaker
    /// Input only, hidden: the host taps what apps played into `speaker`.
    case speakerTap
    /// Input only, visible: apps record the iPad microphone here.
    case microphone
    /// Output only, hidden: the host feeds iPad microphone audio here.
    case microphoneFeed

    /// Whether the device is hidden from System Settings -> Sound.
    public var isHidden: Bool {
        switch self {
        case .speaker, .microphone: return false
        case .speakerTap, .microphoneFeed: return true
        }
    }

    fileprivate var uidSuffix: String {
        switch self {
        case .speaker: return "speaker"
        case .speakerTap: return "speaker.tap"
        case .microphone: return "microphone"
        case .microphoneFeed: return "microphone.feed"
        }
    }

    fileprivate var baseDisplayName: String {
        switch self {
        case .speaker: return "iPad Speaker"
        case .speakerTap: return "iPad Speaker Tap"
        case .microphone: return "iPad Microphone"
        case .microphoneFeed: return "iPad Microphone Feed"
        }
    }
}
