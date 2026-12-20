import Foundation

/// Action waiting for a macOS restart to finish inside `sysextd` (M1 & M2).
public enum AudioExtensionPendingRestart: String, Sendable, Equatable {
    case activate
    case replace
    case deactivate
}

/// Seven explicit lifecycle states for the AudioDriverKit system extension
/// (`app.wireddisplay.host.audio.dext`), separating `sysextd` installation from
/// actual Core Audio device readiness (K-010 M1).
public enum AudioExtensionStatus: Sendable, Equatable {
    /// Not installed in `sysextd` and no pending request.
    case notInstalled
    /// Waiting for user approval in System Settings > Login Items & Extensions > Driver Extensions.
    case needsApproval
    /// Activation, replacement, or deactivation requires a Mac restart to complete.
    case needsRestart(pendingAction: AudioExtensionPendingRestart)
    /// Enabled in `sysextd`, but the `.dext` Core Audio devices are not yet available.
    case enabledDeviceUnavailable
    /// Enabled in `sysextd` and all `.dext` Core Audio devices are available.
    case ready
    /// Installed in `sysextd` but disabled by the user in System Settings.
    case disabledInSettings
    /// Failed (e.g. rejected by MDM/organization policy, standard account, or invalid bundle location).
    case failed(String)

    /// True only when Core Audio can actually route audio through the `.dext` devices.
    public var isReady: Bool {
        self == .ready
    }
}

/// Version pair (`CFBundleShortVersionString` + `CFBundleVersion`) used to
/// evaluate host <-> `.dext` upgrade/downgrade compatibility (K-010 M2).
public struct AudioExtensionVersion: Sendable, Equatable, Comparable {
    public let shortVersion: String
    public let buildVersion: String

    public init(shortVersion: String, buildVersion: String) {
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
    }

    public var displayString: String {
        "\(shortVersion) (\(buildVersion))"
    }

    public static func < (lhs: AudioExtensionVersion, rhs: AudioExtensionVersion) -> Bool {
        let lhsParts = numericComponents(lhs.shortVersion)
        let rhsParts = numericComponents(rhs.shortVersion)
        let maxCount = max(lhsParts.count, rhsParts.count)
        for i in 0..<maxCount {
            let a = i < lhsParts.count ? lhsParts[i] : 0
            let b = i < rhsParts.count ? rhsParts[i] : 0
            if a != b { return a < b }
        }
        if let lb = Int(lhs.buildVersion), let rb = Int(rhs.buildVersion), lb != rb {
            return lb < rb
        }
        return lhs.buildVersion < rhs.buildVersion
    }

    /// True only when the bundled `.dext` is strictly newer than the active one (M2).
    public static func shouldOfferUpdate(active: AudioExtensionVersion?, bundled: AudioExtensionVersion?) -> Bool {
        guard let active, let bundled else { return false }
        return bundled > active
    }

    /// True when the active `.dext` is newer than the bundled one (downgrade scenario, M2).
    public static func isDowngrade(active: AudioExtensionVersion?, bundled: AudioExtensionVersion?) -> Bool {
        guard let active, let bundled else { return false }
        return bundled < active
    }

    private static func numericComponents(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0) ?? 0 }
    }
}

/// Pure snapshot of `sysextd` properties + Core Audio availability used to
/// derive `AudioExtensionStatus` deterministically (unit-tested in `WDHostCoreTests`).
public struct AudioExtensionSnapshot: Sendable, Equatable {
    public var isEnabledInSystem: Bool
    public var isAwaitingApproval: Bool
    public var isUninstalling: Bool
    public var hasDisabledEntry: Bool
    public var devicesLoadedInCoreAudio: Bool
    public var pendingRestart: AudioExtensionPendingRestart?
    public var lastFailure: String?

    public init(
        isEnabledInSystem: Bool = false,
        isAwaitingApproval: Bool = false,
        isUninstalling: Bool = false,
        hasDisabledEntry: Bool = false,
        devicesLoadedInCoreAudio: Bool = false,
        pendingRestart: AudioExtensionPendingRestart? = nil,
        lastFailure: String? = nil
    ) {
        self.isEnabledInSystem = isEnabledInSystem
        self.isAwaitingApproval = isAwaitingApproval
        self.isUninstalling = isUninstalling
        self.hasDisabledEntry = hasDisabledEntry
        self.devicesLoadedInCoreAudio = devicesLoadedInCoreAudio
        self.pendingRestart = pendingRestart
        self.lastFailure = lastFailure
    }

    public func resolvedStatus() -> AudioExtensionStatus {
        if let pendingRestart {
            return .needsRestart(pendingAction: pendingRestart)
        }
        if isAwaitingApproval {
            return .needsApproval
        }
        if isEnabledInSystem {
            return devicesLoadedInCoreAudio ? .ready : .enabledDeviceUnavailable
        }
        if hasDisabledEntry {
            return .disabledInSettings
        }
        if isUninstalling {
            return .needsRestart(pendingAction: .deactivate)
        }
        if let lastFailure, !lastFailure.isEmpty {
            return .failed(lastFailure)
        }
        // Cold-start before async sysextd propertiesRequest returns: Core Audio can only
        // publish all four `.dext` devices if sysextd already activated the extension.
        if devicesLoadedInCoreAudio {
            return .ready
        }
        return .notInstalled
    }
}

/// Bundle-location eligibility check required by macOS for System Extensions (M1).
public enum AudioExtensionLocationPolicy {
    /// macOS requires the host app to live in `/Applications/` to activate or
    /// deactivate System Extensions. Never silently move or delete app copies.
    public static func isEligible(bundlePath: String) -> Bool {
        bundlePath.hasPrefix("/Applications/")
    }

    /// User-facing guidance when the app is launched from a DMG, Downloads, or `~/Applications`.
    public static func guidance(for bundlePath: String) -> String? {
        guard !isEligible(bundlePath: bundlePath) else { return nil }
        return "Move WiredDisplayHost.app to /Applications and open that copy before enabling the DriverKit audio extension."
    }
}

/// Contextual user-facing message resolver for `OSSystemExtensionError.extensionNotFound`
/// (code 4), distinguishing a pending-termination / downgrade slot from a missing `.dext`
/// bundle or invalid app location (K-010 B0.1).
public enum AudioExtensionErrorAdvisor {
    public static func extensionNotFoundMessage(
        isBundledInApp: Bool,
        isInApplicationsFolder: Bool,
        isUninstalling: Bool,
        devicesLoadedInCoreAudio: Bool,
        activeVersion: AudioExtensionVersion?,
        bundledVersion: AudioExtensionVersion?
    ) -> String {
        if !isBundledInApp {
            return "The DriverKit audio extension is missing from this WiredDisplayHost.app bundle. Re-install WiredDisplayHost.app in /Applications and try again."
        }
        if !isInApplicationsFolder {
            return "Move WiredDisplayHost.app to /Applications and open that copy before enabling the DriverKit audio extension."
        }
        if isUninstalling || AudioExtensionVersion.isDowngrade(active: activeVersion, bundled: bundledVersion) {
            let activeText = activeVersion?.displayString ?? "a newer version"
            let bundledText = bundledVersion?.displayString ?? "this version"
            return "macOS cannot install DriverKit audio \(bundledText) while a previous version is still finishing removal (active: \(activeText)). Restart your Mac first, or keep using the currently active driver."
        }
        if devicesLoadedInCoreAudio {
            let bundledText = bundledVersion?.displayString ?? "this version"
            if let activeVersion, let bundledVersion, activeVersion == bundledVersion {
                return "WiredDisplay DriverKit audio \(bundledText) is already active in macOS. You can use it right away or click Re-check."
            }
            return "Another DriverKit audio version is already active in macOS, so \(bundledText) could not be installed right now. Keep using the active driver, or restart your Mac if a recent upgrade or removal is still pending."
        }
        return "macOS could not locate the DriverKit audio extension in WiredDisplayHost.app. Quit WiredDisplay, verify the app is in /Applications, and try again."
    }
}

/// Pure UI presentation model for the 7 AudioDriverKit states and optional backend
/// controls (K-010 B1.1, M1/M2). Keeps all copy friendly, concise, actionable, and
/// free of raw system error codes, double parentheses, or em dashes.
public struct AudioDriverKitPresentation: Sendable, Equatable {
    public enum PrimaryAction: Sendable, Equatable {
        case none
        case enableDriverKit
        case useDriverKit
        case openSystemSettings
        case recheck
    }

    public let title: String
    public let detail: String
    public let badge: String
    public let isReady: Bool
    public let isAttention: Bool
    public let primaryAction: PrimaryAction
    public let primaryActionTitle: String?
    public let canSelectDriverKit: Bool
    public let canDeactivate: Bool
    public let locationNotice: String?
    public let microphoneNotice: String?
    public let manualSettingsPath: String?

    public static let manualExtensionsPath = "System Settings > General > Login Items & Extensions > Driver Extensions"

    public static func make(
        status: AudioExtensionStatus,
        activeBackend: AudioDriverBackend = .hal,
        isBundledInApp: Bool,
        isInApplicationsFolder: Bool,
        microphoneAllowed: Bool,
        activeAudioSession: Bool
    ) -> AudioDriverKitPresentation {
        let locationNotice = isInApplicationsFolder
            ? nil
            : "Move WiredDisplayHost.app to /Applications and open that copy first."
        let micNotice = microphoneAllowed
            ? nil
            : "Microphone access is separate. Allow it for Mac audio; display works without it."

        if !isBundledInApp && status == .notInstalled {
            return AudioDriverKitPresentation(
                title: "Unavailable in this build",
                detail: "Classic audio remains available.",
                badge: "Unavailable",
                isReady: false,
                isAttention: false,
                primaryAction: .none,
                primaryActionTitle: nil,
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: nil
            )
        }

        switch status {
        case .notInstalled:
            return AudioDriverKitPresentation(
                title: "Off",
                detail: "New macOS audio driver. Adds iPad Speaker and iPad Microphone without a separate installer.",
                badge: "Off",
                isReady: false,
                isAttention: false,
                primaryAction: isInApplicationsFolder ? .enableDriverKit : .none,
                primaryActionTitle: isInApplicationsFolder ? "Enable…" : nil,
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: nil
            )
        case .needsApproval:
            return AudioDriverKitPresentation(
                title: "Waiting for macOS approval",
                detail: "Allow WiredDisplay Audio in System Settings to finish setup.",
                badge: "Waiting",
                isReady: false,
                isAttention: true,
                primaryAction: .openSystemSettings,
                primaryActionTitle: "Open Settings…",
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: Self.manualExtensionsPath
            )
        case .needsRestart(let action):
            let detail: String = switch action {
            case .activate:
                "Installed and waiting for a Mac restart. Sound pauses briefly when you restart."
            case .replace:
                "Update installed and waiting for a Mac restart. Sound pauses briefly when you restart."
            case .deactivate:
                "Removal finishes after you restart your Mac. Sound pauses briefly when you restart."
            }
            return AudioDriverKitPresentation(
                title: "Restart Mac to finish",
                detail: detail,
                badge: "Restart",
                isReady: false,
                isAttention: true,
                primaryAction: .recheck,
                primaryActionTitle: "Re-check",
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: nil
            )
        case .enabledDeviceUnavailable:
            return AudioDriverKitPresentation(
                title: "Starting audio device",
                detail: "macOS enabled the driver, but the audio device is still loading. Try Re-check in a moment.",
                badge: "Loading",
                isReady: false,
                isAttention: true,
                primaryAction: .recheck,
                primaryActionTitle: "Re-check",
                canSelectDriverKit: false,
                canDeactivate: isInApplicationsFolder,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: nil
            )
        case .ready:
            let usingNew = activeBackend == .driverKit
            let detail: String
            if activeAudioSession {
                detail = "Ready. Pause active audio or calls before switching drivers."
            } else if usingNew {
                detail = "Active for Mac sound and iPad microphone."
            } else {
                detail = "Ready to use. Classic audio is currently selected."
            }
            return AudioDriverKitPresentation(
                title: usingNew ? "New Audio Driver" : "Ready to use",
                detail: detail,
                badge: usingNew ? "Active" : "Ready",
                isReady: true,
                isAttention: false,
                primaryAction: usingNew ? .none : .useDriverKit,
                primaryActionTitle: usingNew ? nil : "Use New Driver",
                canSelectDriverKit: !activeAudioSession,
                canDeactivate: isInApplicationsFolder && !activeAudioSession,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: nil
            )
        case .disabledInSettings:
            return AudioDriverKitPresentation(
                title: "Disabled in System Settings",
                detail: "Turn WiredDisplay Audio back on in System Settings, or keep using Classic audio.",
                badge: "Disabled",
                isReady: false,
                isAttention: true,
                primaryAction: .openSystemSettings,
                primaryActionTitle: "Open Settings…",
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: Self.manualExtensionsPath
            )
        case .failed(let message):
            return AudioDriverKitPresentation(
                title: "Needs attention",
                detail: message.isEmpty ? "Could not enable the new audio driver. Classic audio remains available." : message,
                badge: "Attention",
                isReady: false,
                isAttention: true,
                primaryAction: isInApplicationsFolder ? .enableDriverKit : .recheck,
                primaryActionTitle: isInApplicationsFolder ? "Try Again…" : "Re-check",
                canSelectDriverKit: false,
                canDeactivate: false,
                locationNotice: locationNotice,
                microphoneNotice: micNotice,
                manualSettingsPath: Self.manualExtensionsPath
            )
        }
    }

    /// True when the currently selected audio backend is ready to carry Mac sound,
    /// allowing DriverKit-only setups (without HAL) to show Active in the UI.
    public static func isEffectiveAudioDriverReady(
        activeBackend: AudioDriverBackend,
        halStatus: AudioDriverSetup.Status,
        driverKitStatus: AudioExtensionStatus
    ) -> Bool {
        switch activeBackend {
        case .hal:
            return halStatus == .installed
        case .driverKit:
            return driverKitStatus.isReady
        }
    }
}

/// Combined dual-backend status reported by `AudioDriverProbe` (HAL + DriverKit, M1 & M2).
public struct AudioBackendsStatus: Sendable, Equatable {
    public let hal: AudioDriverSetup
    public let driverKit: AudioExtensionStatus
    public let driverKitBundledVersion: AudioExtensionVersion?
    public let driverKitActiveVersion: AudioExtensionVersion?
    public let selectedBackend: AudioDriverBackend
    public let activeStreamingBackend: AudioDriverBackend?

    public init(
        hal: AudioDriverSetup,
        driverKit: AudioExtensionStatus,
        driverKitBundledVersion: AudioExtensionVersion?,
        driverKitActiveVersion: AudioExtensionVersion?,
        selectedBackend: AudioDriverBackend = .hal,
        activeStreamingBackend: AudioDriverBackend? = nil
    ) {
        self.hal = hal
        self.driverKit = driverKit
        self.driverKitBundledVersion = driverKitBundledVersion
        self.driverKitActiveVersion = driverKitActiveVersion
        self.selectedBackend = selectedBackend
        self.activeStreamingBackend = activeStreamingBackend
    }

    /// Never switch audio routing to a backend until it is actually ready (M1).
    public func isReady(backend: AudioDriverBackend) -> Bool {
        switch backend {
        case .hal: return hal.loaded
        case .driverKit: return driverKit.isReady
        }
    }

    /// Structured diagnostic line required by M2 (bundled version, active version,
    /// selected backend, and currently streaming backend).
    public var diagnosticSummary: String {
        let bundled = driverKitBundledVersion?.displayString ?? "none"
        let active = driverKitActiveVersion?.displayString ?? "none"
        let streaming = activeStreamingBackend?.rawValue ?? "none"
        return "audio-backends: selected=\(selectedBackend.rawValue) streaming=\(streaming) hal=\(hal.status) dext=\(driverKit) bundled=\(bundled) active=\(active)"
    }
}
