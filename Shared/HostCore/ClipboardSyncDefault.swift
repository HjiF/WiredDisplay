import Foundation

/// Whether Shared Clipboard starts on (owner decision P-050, audit B05b-03).
///
/// A new install starts with it off. An install that ran an earlier version, where
/// the switch was on by default, keeps it on until the person turns it off, so
/// an update does not change behaviour they already rely on.
public enum ClipboardSyncDefault {
    /// The value for an install that has never stored a choice.
    public static let newInstall = false

    /// UserDefaults keys that an earlier version writes during normal use.
    /// Any of them at launch means this Mac ran WiredDisplay before.
    public static let priorInstallMarkers: [String] = [
        "setupAssistant.seenVersion",
        "updateCheck.lastCheck",
        "loginItemConfigured",
        "displaySpaces",
        "displayPositions",
        "qualityPreset",
        "transportMode",
        "allowInput",
        "pamAllowWiFi",
    ]

    /// The value to store at launch, or nil when a choice is already stored.
    public static func valueToStore(stored: Bool?, storedKeys: Set<String>) -> Bool? {
        guard stored == nil else { return nil }
        let priorInstall = priorInstallMarkers.contains { storedKeys.contains($0) }
        return priorInstall ? true : newInstall
    }
}
