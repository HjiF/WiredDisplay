import Foundation

/// Pure display status for the host's "iPad Audio Stream" indicators.
/// Prevents "Mac Sound on iPad" from showing "On" when the iPad toggle is
/// armed by default but the feature is not actually active on the Mac.
public enum AudioStreamStatus {
    public static func macSoundActive(
        iPadSpeakerEnabled: Bool,
        driverLoaded: Bool,
        microphonePermission: Bool,
        macOutputIsIPad: Bool
    ) -> Bool {
        iPadSpeakerEnabled && driverLoaded && microphonePermission && macOutputIsIPad
    }

    public static func iPadMicrophoneActive(
        iPadMicrophoneEnabled: Bool,
        driverLoaded: Bool
    ) -> Bool {
        iPadMicrophoneEnabled && driverLoaded
    }
}
