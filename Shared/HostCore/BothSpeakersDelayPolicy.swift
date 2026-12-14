import Foundation

/// Pure policy for per-transport Both Speakers sync delay and one-time migration
/// from the legacy single `bothSpeakersDelayMs` preference.
public enum BothSpeakersDelayPolicy {
    public static let maxDelayMs: Double = 120
    /// Threshold separating a legacy USB-C tuning (<55 ms) from a legacy Wi-Fi tuning (>=55 ms).
    public static let legacyWiFiSplitMs: Double = 55

    public struct Resolved: Sendable, Equatable {
        public let usbMs: Double
        public let wifiMs: Double
        public let migratedFromLegacy: Bool
    }

    public static func clamp(_ delayMs: Double) -> Double {
        min(max(delayMs, 0), maxDelayMs)
    }

    /// Resolves independent USB-C and Wi-Fi delays. When neither per-transport key
    /// exists yet and a legacy global value is present, routes legacy values `>= 55 ms`
    /// (e.g. `65 ms` tuned for Wi-Fi) to Wi-Fi only so USB-C stays at its `45 ms` default,
    /// and routes `< 55 ms` to USB-C only so Wi-Fi stays at its `65 ms` default.
    public static func resolve(
        usbStored: Double?,
        wifiStored: Double?,
        legacyStored: Double?,
        migrated: Bool
    ) -> Resolved {
        let defaultUSB = AcousticStageDSP.recommendedSyncDelayMs(isWiFi: false)
        let defaultWiFi = AcousticStageDSP.recommendedSyncDelayMs(isWiFi: true)

        if !migrated, usbStored == nil, wifiStored == nil, let legacy = legacyStored {
            let clamped = clamp(legacy)
            if clamped >= legacyWiFiSplitMs {
                return Resolved(usbMs: defaultUSB, wifiMs: clamped, migratedFromLegacy: true)
            } else {
                return Resolved(usbMs: clamped, wifiMs: defaultWiFi, migratedFromLegacy: true)
            }
        }

        return Resolved(
            usbMs: clamp(usbStored ?? defaultUSB),
            wifiMs: clamp(wifiStored ?? defaultWiFi),
            migratedFromLegacy: false
        )
    }
}
