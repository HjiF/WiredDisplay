import Foundation

/// Pure guided-migration state for moving from the legacy HAL audio driver to
/// AudioDriverKit (K-010 B1.2 / M3). Never removes HAL automatically and never
/// blocks display or playback migration if the user skips Microphone permission.
public struct AudioMigrationGuide: Sendable, Equatable {
    public enum MicrophoneVerification: Sendable, Equatable {
        case pending
        case verified
        case skipped
    }

    public var playbackVerified: Bool
    public var microphone: MicrophoneVerification
    public var coexistenceAcknowledged: Bool

    public init(
        playbackVerified: Bool = false,
        microphone: MicrophoneVerification = .pending,
        coexistenceAcknowledged: Bool = false
    ) {
        self.playbackVerified = playbackVerified
        self.microphone = microphone
        self.coexistenceAcknowledged = coexistenceAcknowledged
    }

    public struct Evaluation: Sendable, Equatable {
        public let step1DriverKitReady: Bool
        public let step2PlaybackVerified: Bool
        public let step3MicrophoneDone: Bool
        public let step3MicrophoneSkipped: Bool
        public let step4CoexistenceDone: Bool
        public let canOfferHALRemoval: Bool
        public let halRemovalBlockedReason: String?
    }

    public func evaluate(
        halInstalled: Bool,
        driverKitStatus: AudioExtensionStatus,
        activeBackend: AudioDriverBackend,
        activeAudioSession: Bool
    ) -> Evaluation {
        let step1 = driverKitStatus.isReady
        let step2 = step1 && activeBackend == .driverKit && playbackVerified
        let step3Done = microphone != .pending
        let step3Skipped = microphone == .skipped
        let step4 = coexistenceAcknowledged

        let reason: String?
        if !halInstalled {
            reason = "Legacy HAL audio driver is already removed."
        } else if !step1 {
            reason = "Enable DriverKit Audio and wait until its status is Ready first."
        } else if activeBackend != .driverKit {
            reason = "Switch Audio Backend to DriverKit before verifying playback."
        } else if !playbackVerified {
            reason = "Verify that Mac sound plays cleanly on iPad Speaker (DriverKit) first."
        } else if !step3Done {
            reason = "Verify iPad Microphone (DriverKit) or choose Skip Microphone to continue without microphone access."
        } else if !step4 {
            reason = "Review the app-selection note before removing the legacy HAL driver."
        } else if activeAudioSession {
            reason = "Pause active audio or calls before removing the legacy HAL driver."
        } else {
            reason = nil
        }

        return Evaluation(
            step1DriverKitReady: step1,
            step2PlaybackVerified: step2,
            step3MicrophoneDone: step3Done,
            step3MicrophoneSkipped: step3Skipped,
            step4CoexistenceDone: step4,
            canOfferHALRemoval: reason == nil,
            halRemovalBlockedReason: reason
        )
    }

    /// Policy for direct Classic (HAL) Uninstall buttons outside the guided migration flow (K-010 M3).
    /// - HAL-only builds keep their existing direct Uninstall behavior unchanged.
    /// - Builds bundling DriverKit never let a direct Uninstall button bypass active-session checks,
    ///   playback verification, and explicit confirmation.
    public enum DirectHALUninstallDecision: Sendable, Equatable {
        case allowDirectUninstall
        case blockedActiveSession
        case requireGuidedMigration
    }

    public static func evaluateDirectHALUninstall(
        isDriverKitBundled: Bool,
        isCallOrRecordingActive: Bool
    ) -> DirectHALUninstallDecision {
        if isCallOrRecordingActive { return .blockedActiveSession }
        return isDriverKitBundled ? .requireGuidedMigration : .allowDirectUninstall
    }

    /// Footer caption for the popover's Classic audio card: never mentions a hidden
    /// Uninstall button when DriverKit is bundled.
    public static func classicPanelFooter(isDriverKitBundled: Bool) -> String {
        if isDriverKitBundled {
            return "Install opens Terminal and asks for your Mac password once. To remove Classic audio, use Settings > Audio. Mac sound stops for a second while Core Audio restarts."
        }
        return "Install and Uninstall open Terminal and ask for your Mac password once. Mac sound stops for a second while Core Audio restarts."
    }

    public static let coexistenceNote =
        "Video call and audio apps may still remember the Classic speaker or microphone. Pick the new entry in those apps if needed."

    public static let halRemovalConfirmationTitle = "Remove Classic audio driver?"

    public static let halRemovalConfirmationMessage =
        "Removing the Classic audio driver (HAL) opens Terminal, asks for your Mac password once, and restarts Core Audio, which pauses sound in other apps for a moment. WiredDisplay Camera and Touch ID are not affected. You can reinstall Classic audio at any time from Audio settings."
}
