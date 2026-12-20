import Foundation

/// Two-step first-run onboarding state machine for WiredDisplay (K-021).
/// Keeps onboarding focused solely on reaching the first live Mac desktop on iPad
/// (Screen Recording + USB-C connection), deferring all optional features (Audio,
/// Accessibility/Input, Microphone, Touch ID/Face ID, Camera, Wi-Fi) to Settings.
public enum FirstRunStep: Int, Sendable, CaseIterable, Equatable {
    case screenAccess
    case connectIPad
    case done
}

/// Live readiness signals observed on the Mac host (no protocol changes).
public struct FirstRunReadiness: Sendable, Equatable {
    /// True when WiredDisplayHost.app is launched from `/Applications/`.
    public var inApplications: Bool
    /// Live `CGPreflightScreenCaptureAccess()` state.
    public var screenRecording: Bool
    /// Number of already-paired iPads in Keychain TrustStore.
    public var pairedCount: Int
    /// True only once `HostController` is `.streaming` AND the first video frame has been sent.
    public var firstFrameSent: Bool
    /// Active 6-digit pairing code when Mac confirmation is required (e.g. second iPad).
    public var pairingCode: String?
    /// Name of the iPad awaiting pairing confirmation, if any.
    public var pairingDeviceName: String?

    public init(
        inApplications: Bool = true,
        screenRecording: Bool,
        pairedCount: Int = 0,
        firstFrameSent: Bool = false,
        pairingCode: String? = nil,
        pairingDeviceName: String? = nil
    ) {
        self.inApplications = inApplications
        self.screenRecording = screenRecording
        self.pairedCount = pairedCount
        self.firstFrameSent = firstFrameSent
        self.pairingCode = pairingCode
        self.pairingDeviceName = pairingDeviceName
    }

    /// The single active step determined purely from live host state.
    public var activeStep: FirstRunStep {
        if !screenRecording { return .screenAccess }
        if firstFrameSent { return .done }
        return .connectIPad
    }

    /// True when the wizard should show the calm DMG/Downloads location banner.
    public var needsApplicationsBanner: Bool { !inApplications }

    /// True when a pairing request requires matching a 6-digit code on Mac & iPad.
    public var isAwaitingCodeConfirmation: Bool {
        guard let code = pairingCode else { return false }
        return !code.isEmpty
    }
}

/// Launch gating rules for Mac first-run onboarding and iPad What's New.
public enum FirstRunLaunchPolicy {
    /// Existing users who already completed onboarding OR already have Screen Recording
    /// granted and at least one paired iPad are never forced through first-run again.
    public static func shouldShowMacFirstRun(
        seenVersion: Int,
        currentVersion: Int,
        readiness: FirstRunReadiness
    ) -> Bool {
        if seenVersion >= currentVersion { return false }
        if readiness.screenRecording && readiness.pairedCount > 0 { return false }
        if readiness.firstFrameSent { return false }
        return true
    }

    /// iPad What's New sheet only appears for returning users who upgraded from a
    /// previous version (`!lastSeenVersion.isEmpty`), never interrupting a new user's
    /// first connection to their Mac.
    public static func shouldShowIPadWhatsNew(
        onboardingDone: Bool,
        lastSeenVersion: String,
        currentVersion: String
    ) -> Bool {
        guard onboardingDone else { return false }
        guard !lastSeenVersion.isEmpty else { return false }
        return lastSeenVersion != currentVersion
    }

    /// Initial version stamp written when a brand-new iPad user finishes Welcome
    /// so What's New does not pop up right before their first Mac connection.
    public static func initialWhatsNewStamp(
        existingStamp: String,
        currentVersion: String
    ) -> String {
        existingStamp.isEmpty ? currentVersion : existingStamp
    }
}

/// English-only UI copy for K-021 first-run onboarding (P-043; free of technical
/// acronyms, free/gratis P-002 terms, notarized P-011 terms, and em dashes).
public enum FirstRunCopy {
    public static let macDoneTitle = "Mac screen is being sent to your iPad"

    public static let macDoneBody =
        "Check your iPad to confirm your Mac desktop appears. You can add sound, touch control, Touch ID, or iPad camera later in Settings."

    public static let macScreenRecordingNoticeForIPad =
        "Allow Screen Recording for WiredDisplay on your Mac (System Settings > Privacy & Security). Your desktop starts automatically once allowed."
}
