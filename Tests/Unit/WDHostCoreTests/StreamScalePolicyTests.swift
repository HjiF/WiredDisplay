import Testing
@testable import WDHostCore

@Suite("StreamScalePolicy (Layer 2 Wi-Fi Adaptive Stream Resolution)")
struct StreamScalePolicyTests {
    @Test("USB-C completely bypasses congestion scaling and immediately restores native")
    func usbBypass() {
        var policy = StreamScalePolicy()
        // Even severe drops at floor never step down on USB-C
        for t in stride(from: 0.0, through: 20.0, by: 0.5) {
            let next = policy.observe(
                isUSB: true, currentMbps: 12, minMbps: 12,
                droppedFrames: 5, skippedFrames: 2, queueDepth: 4,
                queuingDelayMs: 80, targetDelayMs: 10, now: t
            )
            #expect(next == nil)
            #expect(policy.currentTier == .native)
        }

        // Step down on Wi-Fi first...
        _ = policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 2, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 100)
        let down = policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 2, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 103.5)
        #expect(down == .reduced75)

        // ...then switching to USB-C immediately restores .native
        let restored = policy.observe(isUSB: true, currentMbps: 80, minMbps: 30, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 1, targetDelayMs: 5, now: 104.0)
        #expect(restored == .native)
        #expect(policy.currentTier == .native)
    }

    @Test("Congestion above bitrate floor does not trigger resolution drop (lets ABR work first)")
    func waitsForBitrateFloor() {
        var policy = StreamScalePolicy()
        for t in stride(from: 0.0, through: 10.0, by: 0.5) {
            let next = policy.observe(
                isUSB: false, currentMbps: 24, minMbps: 12,
                droppedFrames: 1, skippedFrames: 1, queueDepth: 3,
                queuingDelayMs: 50, targetDelayMs: 10, now: t
            )
            #expect(next == nil)
        }
        #expect(policy.currentTier == .native)
    }

    @Test("Sustained congestion at floor steps native -> 75% -> 60% respecting cooldown")
    func stepsDownWithCooldown() {
        var policy = StreamScalePolicy()
        // 0s..2.5s: not yet 3s
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 0.0) == nil)
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 2.5) == nil)
        // 3.0s: steps down to 75%
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 3.0) == .reduced75)

        // During 8s cooldown (3.0 -> 10.5s), must NOT step down again even if congested >= 3s
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 4.0) == nil)
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 10.5) == nil)

        // At 11.0s (>= 8s since 3.0s and >= 3s congested since 4.0s): steps down to 60%
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 11.0) == .reduced60)
        #expect(policy.currentTier == .reduced60)
    }

    @Test("Recovery requires bitrate headroom and 12s uninterrupted health to avoid ping-pong")
    func recoversSlowlyWithoutPingPong() {
        var policy = StreamScalePolicy()
        _ = policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 0.0)
        #expect(policy.observe(isUSB: false, currentMbps: 12, minMbps: 12, droppedFrames: 1, skippedFrames: 0, queueDepth: 2, queuingDelayMs: 50, targetDelayMs: 10, now: 3.0) == .reduced75)

        // Healthy at 15 Mbps (< 12 + 6 headroom): must not upgrade
        #expect(policy.observe(isUSB: false, currentMbps: 15, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 20.0) == nil)
        #expect(policy.observe(isUSB: false, currentMbps: 15, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 35.0) == nil)

        // Healthy at 20 Mbps (>= 18), starts healthy timer at t=40, interrupted at t=48 by a delay spike
        #expect(policy.observe(isUSB: false, currentMbps: 20, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 40.0) == nil)
        #expect(policy.observe(isUSB: false, currentMbps: 20, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 25, targetDelayMs: 10, now: 48.0) == nil)
        // Timer reset; 55s is only 7s after 48s, so still nil
        #expect(policy.observe(isUSB: false, currentMbps: 20, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 50.0) == nil)
        #expect(policy.observe(isUSB: false, currentMbps: 20, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 61.5) == nil)
        // At 62.0s (12s uninterrupted since 50.0s): upgrades back to .native
        #expect(policy.observe(isUSB: false, currentMbps: 20, minMbps: 12, droppedFrames: 0, skippedFrames: 0, queueDepth: 0, queuingDelayMs: 2, targetDelayMs: 10, now: 62.0) == .native)
    }

    @Test("Tier scaledSize produces even dimensions and respects 640x480 minimum")
    func scaledDimensions() {
        #expect(StreamScaleTier.native.scaledSize(for: 2388, height: 1668) == (2388, 1668))
        let s75 = StreamScaleTier.reduced75.scaledSize(for: 2388, height: 1668)
        #expect(s75.width == 1790 && s75.height == 1250)
        #expect(s75.width % 2 == 0 && s75.height % 2 == 0)

        let s60 = StreamScaleTier.reduced60.scaledSize(for: 2388, height: 1668)
        #expect(s60.width == 1432 && s60.height == 1000)
        #expect(s60.width % 2 == 0 && s60.height % 2 == 0)

        let tiny = StreamScaleTier.reduced60.scaledSize(for: 800, height: 600)
        #expect(tiny.width >= 640 && tiny.height >= 480)
    }
}
