import Foundation

/// Stream encode resolution tier for Layer 2 (Wi-Fi congestion protection).
///
/// Scaling changes only the capture/encode pixel dimensions — the Mac's virtual
/// display logical resolution (`CGVirtualDisplay`) stays untouched so macOS windows
/// never move or reflow.
public enum StreamScaleTier: UInt8, CaseIterable, Equatable, Sendable {
    case native = 100
    case reduced75 = 75
    case reduced60 = 60

    public var factor: Double {
        Double(rawValue) / 100.0
    }

    public var isCongestionScaled: Bool {
        self != .native
    }

    public var steppedDown: StreamScaleTier? {
        switch self {
        case .native: return .reduced75
        case .reduced75: return .reduced60
        case .reduced60: return nil
        }
    }

    public var steppedUp: StreamScaleTier? {
        switch self {
        case .native: return nil
        case .reduced75: return .native
        case .reduced60: return .reduced75
        }
    }

    /// Computes even encode pixel dimensions for this tier, clamped to at least 640x480.
    public func scaledSize(for baseWidth: UInt32, height baseHeight: UInt32) -> (width: UInt32, height: UInt32) {
        guard self != .native else { return (baseWidth, baseHeight) }
        let w = max(640, UInt32((Double(baseWidth) * factor).rounded())) & ~1
        let h = max(480, UInt32((Double(baseHeight) * factor).rounded())) & ~1
        return (min(w, baseWidth), min(h, baseHeight))
    }
}

/// Hysteresis state machine for Wi-Fi adaptive stream resolution.
///
/// Zero-impact contract:
/// - Completely bypassed on USB-C (`isUSB == true` always locks to `.native`).
/// - Only steps down after `AdaptiveBitrateController` has already hit `minMbps` AND
///   congestion persists for `downgradeHoldSeconds` (default 3 s).
/// - Steps back up only after bitrate recovers above `minMbps + upgradeHeadroomMbps`
///   and the link stays healthy for `upgradeHoldSeconds` (default 12 s).
/// - Enforces `cooldownSeconds` (default 8 s) between any two tier switches to avoid ping-pong.
public struct StreamScalePolicy: Sendable {
    public struct Config: Equatable, Sendable {
        public let downgradeHoldSeconds: TimeInterval
        public let upgradeHoldSeconds: TimeInterval
        public let cooldownSeconds: TimeInterval
        public let upgradeHeadroomMbps: Int

        public init(
            downgradeHoldSeconds: TimeInterval = 3.0,
            upgradeHoldSeconds: TimeInterval = 12.0,
            cooldownSeconds: TimeInterval = 8.0,
            upgradeHeadroomMbps: Int = 6
        ) {
            self.downgradeHoldSeconds = max(0.5, downgradeHoldSeconds)
            self.upgradeHoldSeconds = max(1.0, upgradeHoldSeconds)
            self.cooldownSeconds = max(1.0, cooldownSeconds)
            self.upgradeHeadroomMbps = max(1, upgradeHeadroomMbps)
        }
    }

    public let config: Config
    public private(set) var currentTier: StreamScaleTier = .native
    private var congestedSince: TimeInterval?
    private var healthySince: TimeInterval?
    private var lastSwitchTime: TimeInterval = -.infinity

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        currentTier = .native
        congestedSince = nil
        healthySince = nil
        lastSwitchTime = -.infinity
    }

    /// Evaluates one telemetry sample (piggybacking on `AdaptiveBitrateController`'s 0.5 s pong).
    /// Returns the new tier only when a tier transition should occur.
    public mutating func observe(
        isUSB: Bool,
        currentMbps: Int,
        minMbps: Int,
        droppedFrames: Int,
        skippedFrames: Int,
        queueDepth: Int,
        queuingDelayMs: Double,
        targetDelayMs: Double,
        now: TimeInterval
    ) -> StreamScaleTier? {
        // Hard USB-C bypass: USB-C never scales down.
        if isUSB {
            congestedSince = nil
            healthySince = nil
            guard currentTier != .native else { return nil }
            currentTier = .native
            lastSwitchTime = now
            return .native
        }

        let atFloor = currentMbps <= minMbps
        let congested = droppedFrames > 0 || skippedFrames > 0 || queueDepth >= 2

        if atFloor && congested {
            healthySince = nil
            if congestedSince == nil {
                congestedSince = now
            }
            if let since = congestedSince,
               now - since >= config.downgradeHoldSeconds,
               now - lastSwitchTime >= config.cooldownSeconds,
               let next = currentTier.steppedDown {
                currentTier = next
                lastSwitchTime = now
                congestedSince = nil
                healthySince = nil
                return next
            }
            return nil
        }

        congestedSince = nil

        guard currentTier != .native else {
            healthySince = nil
            return nil
        }

        let healthy = currentMbps >= minMbps + config.upgradeHeadroomMbps
            && droppedFrames == 0
            && skippedFrames == 0
            && queueDepth <= 1
            && queuingDelayMs <= targetDelayMs

        if healthy {
            if healthySince == nil {
                healthySince = now
            }
            if let since = healthySince,
               now - since >= config.upgradeHoldSeconds,
               now - lastSwitchTime >= config.cooldownSeconds,
               let next = currentTier.steppedUp {
                currentTier = next
                lastSwitchTime = now
                healthySince = nil
                congestedSince = nil
                return next
            }
        } else {
            healthySince = nil
        }

        return nil
    }
}
