import Foundation

/// Outcome of an explicit user request to switch the active virtual audio backend
/// between legacy HAL and opt-in AudioDriverKit (K-010 M1 & M2).
public enum AudioBackendSwitchDecision: Sendable, Equatable {
    /// Target backend is already active.
    case alreadyActive
    /// Switch is permitted. `microphonePermissionNeeded` is reported separately
    /// because DriverKit approval does not replace macOS Microphone TCC (M1).
    case allow(microphonePermissionNeeded: Bool)
    /// Blocked because a call or recording / active audio stream is in progress (M2).
    case blockedActiveSession
    /// Blocked because the target DriverKit extension is not `.ready` (M1).
    case blockedDriverKitNotReady(AudioExtensionStatus)
    /// Blocked because legacy HAL is not installed or loaded; caller should offer
    /// falling back to a physical Mac device rather than promising instant HAL rollback (M1).
    case blockedHALUnavailable

    public var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }
}

/// Action taken when Core Audio or `sysextd` reports a runtime change while a
/// backend is active (K-010 M1 & M2).
public enum AudioBackendReconcileAction: Sendable, Equatable {
    /// Current backend is still healthy; keep using it.
    case keep
    /// Active `.driverKit` backend became unavailable and legacy HAL is loaded; fall back to `.hal`.
    case fallbackToHAL
    /// Active `.driverKit` backend became unavailable and HAL is not loaded; restore physical Mac audio.
    case restorePhysicalDevice
}

/// Outcome of an explicit user request to disable/deactivate AudioDriverKit
/// (`uninstall()`), ensuring active calls are never cut off and users without
/// legacy HAL are explicitly warned before iPad audio disappears (K-010 B1).
public enum AudioDriverKitDisableDecision: Sendable, Equatable {
    /// Blocked because a call, recording, or active audio stream is running.
    case blockedActiveSession
    /// DriverKit is currently active and legacy HAL is loaded: switch to HAL first, then uninstall.
    case switchToHALThenUninstall
    /// DriverKit is currently active and legacy HAL is NOT loaded: require explicit confirmation
    /// before restoring physical Mac audio and uninstalling.
    case requiresConfirmationNoHAL
    /// HAL is already active (or DriverKit is not carrying audio): safe to uninstall directly.
    case uninstallDirectly
}

/// Pure M1 & M2 decision rules for switching and resolving the effective audio backend.
public enum AudioBackendSwitchPolicy {
    /// Evaluates whether the host may disable/uninstall AudioDriverKit right now.
    public static func evaluateDriverKitDisable(
        activeBackend: AudioDriverBackend,
        halLoaded: Bool,
        isCallOrRecordingActive: Bool
    ) -> AudioDriverKitDisableDecision {
        if isCallOrRecordingActive { return .blockedActiveSession }
        guard activeBackend == .driverKit else { return .uninstallDirectly }
        return halLoaded ? .switchToHALThenUninstall : .requiresConfirmationNoHAL
    }

    /// Evaluates whether the host may switch from `current` to `target`.
    public static func evaluateSwitch(
        from current: AudioDriverBackend,
        to target: AudioDriverBackend,
        backends: AudioBackendsStatus,
        isCallOrRecordingActive: Bool,
        microphonePermissionGranted: Bool
    ) -> AudioBackendSwitchDecision {
        if current == target { return .alreadyActive }
        if isCallOrRecordingActive { return .blockedActiveSession }

        switch target {
        case .driverKit:
            guard backends.driverKit.isReady else {
                return .blockedDriverKitNotReady(backends.driverKit)
            }
            return .allow(microphonePermissionNeeded: !microphonePermissionGranted)
        case .hal:
            guard backends.hal.loaded else {
                return .blockedHALUnavailable
            }
            return .allow(microphonePermissionNeeded: !microphonePermissionGranted)
        }
    }

    /// Resolves which backend should actually carry audio at startup or session begin.
    /// Never routes audio to `.driverKit` unless `.driverKit` is `.ready`; falls back
    /// safely to `.hal` (which remains the Phase A default).
    public static func effectiveBackend(
        preferred: AudioDriverBackend,
        backends: AudioBackendsStatus
    ) -> AudioDriverBackend {
        switch preferred {
        case .hal:
            return .hal
        case .driverKit:
            return backends.driverKit.isReady ? .driverKit : .hal
        }
    }

    /// Runtime reconciliation when `sysextd` state or Core Audio devices change.
    /// If `.driverKit` was active and is no longer `.ready`, fall back to `.hal`
    /// when HAL is loaded, or restore physical Mac audio when HAL is unavailable.
    public static func reconcileActiveBackend(
        active: AudioDriverBackend,
        backends: AudioBackendsStatus
    ) -> AudioBackendReconcileAction {
        guard active == .driverKit else { return .keep }
        if backends.driverKit.isReady { return .keep }
        return backends.hal.loaded ? .fallbackToHAL : .restorePhysicalDevice
    }
}
