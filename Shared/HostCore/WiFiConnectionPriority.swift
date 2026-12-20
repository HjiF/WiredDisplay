import Foundation

public enum WiFiConnectionPriority {
    public static let directDiscoveryGrace: TimeInterval = 3

    public struct Candidate: Sendable {
        public let id: String
        public let hasDirectLink: Bool

        public init(id: String, hasDirectLink: Bool) {
            self.id = id
            self.hasDirectLink = hasDirectLink
        }
    }

    public struct Attempt: Sendable, Equatable {
        public let peerID: String
        public let direct: Bool
    }

    /// The grace period starts when a peer appears on this connection attempt,
    /// including reconnects, rather than when the Bonjour browser was created.
    /// Skipped immediately when `preferDirect` is false (cooldown active or router preferred).
    public static func shouldWaitForDirect(_ candidates: [Candidate], elapsed: TimeInterval, preferDirect: Bool = true) -> Bool {
        preferDirect && !candidates.isEmpty && !candidates.contains(where: \.hasDirectLink)
            && elapsed < directDiscoveryGrace
    }

    /// Orders connection attempts: direct (`awdl0`) first when `preferDirect` is true;
    /// router path (`direct: false`) first with direct fallback when `preferDirect` is false.
    public static func attempts(for candidates: [Candidate], preferDirect: Bool = true) -> [Attempt] {
        let directAttempts = candidates.filter(\.hasDirectLink).map { Attempt(peerID: $0.id, direct: true) }
        let routerAttempts = candidates.map { Attempt(peerID: $0.id, direct: false) }
        return preferDirect ? (directAttempts + routerAttempts) : (routerAttempts + directAttempts)
    }
}

/// Exponential backoff policy for Direct Wi-Fi (`awdl0`) auto-upgrade and dial priority (BUG-043).
///
/// When `awdl0` shares the radio with a router on a non-AWDL channel, it can connect cleanly
/// and then stall 1-2 minutes later ("no traffic from client for 6 s"). Tracking stalls and
/// short-lived drops with escalating cooldowns keeps the host on stable router Wi-Fi (`en1`)
/// instead of repeatedly tearing down the session to re-upgrade to `awdl0`.
public struct DirectWiFiUpgradePolicy: Sendable, Equatable {
    /// Escalating cooldowns after consecutive `awdl0` failures/stalls: 5 min -> 15 min -> 30 min.
    public static let cooldownSteps: [TimeInterval] = [300, 900, 1800]
    /// An `awdl0` session must run cleanly for at least 10 minutes before resetting backoff.
    public static let stableSessionDuration: TimeInterval = 600

    public private(set) var consecutiveFailures: Int = 0
    public private(set) var cooldownUntil: TimeInterval = -.infinity

    public init() {}

    /// True when `awdl0` is allowed to be preferred (for initial dial grace or router -> AWDL upgrade).
    public func allowsDirect(now: TimeInterval, autoUpgradeEnabled: Bool) -> Bool {
        autoUpgradeEnabled && now >= cooldownUntil
    }

    /// Records a failed `awdl0` dial or a stalled/unexpectedly dropped `awdl0` session.
    /// Returns the applied cooldown duration in seconds.
    @discardableResult
    public mutating func recordFailure(now: TimeInterval) -> TimeInterval {
        consecutiveFailures += 1
        let idx = min(consecutiveFailures - 1, Self.cooldownSteps.count - 1)
        let cooldown = Self.cooldownSteps[idx]
        cooldownUntil = now + cooldown
        return cooldown
    }

    /// Evaluates a completed `awdl0` session and updates backoff:
    /// - Intentional teardown (USB plugged in, Mac sleep, stopping, mode switch, clean peer close):
    ///   resets backoff if the session ran stably (>= 10 min); otherwise leaves backoff unchanged.
    /// - Stall / timeout (`no traffic`, `timed out`, `write`, `reset`, etc.) or unexpected drop
    ///   before 10 minutes: escalates exponential backoff (5 m -> 15 m -> 30 m).
    @discardableResult
    public mutating func recordSessionEnd(duration: TimeInterval, reason: String, now: TimeInterval) -> TimeInterval? {
        if Self.isIntentionalTeardown(reason) {
            if duration >= Self.stableSessionDuration {
                reset()
            }
            return nil
        }
        if Self.isStallOrNetworkDrop(reason) || duration < Self.stableSessionDuration {
            return recordFailure(now: now)
        }
        reset()
        return nil
    }

    public mutating func reset() {
        consecutiveFailures = 0
        cooldownUntil = -.infinity
    }

    public static func isIntentionalTeardown(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("stopping")
            || lower.contains("asleep")
            || lower.contains("usb")
            || lower.contains("transport mode")
            || lower.contains("upgrading")
            || lower.contains("peer closed")
            || lower.contains("rejected")
    }

    public static func isStallOrNetworkDrop(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("no traffic")
            || lower.contains("timed out")
            || lower.contains("timeout")
            || lower.contains("write")
            || lower.contains("reset")
            || lower.contains("broken pipe")
            || lower.contains("unreachable")
    }
}
