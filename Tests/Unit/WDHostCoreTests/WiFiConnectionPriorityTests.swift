import XCTest
import WDHostCore

final class WiFiConnectionPriorityTests: XCTestCase {
    private let routerOnly = WiFiConnectionPriority.Candidate(id: "first-by-name", hasDirectLink: false)
    private let direct = WiFiConnectionPriority.Candidate(id: "second-by-name", hasDirectLink: true)

    func testRouterPeerDiscoveredLongAfterBrowserStartupStillGetsDirectGrace() {
        let peerDiscoveredAt = 120.0
        XCTAssertTrue(WiFiConnectionPriority.shouldWaitForDirect([routerOnly], elapsed: 120.1 - peerDiscoveredAt))
        XCTAssertFalse(WiFiConnectionPriority.shouldWaitForDirect([routerOnly], elapsed: 123.0 - peerDiscoveredAt))
    }

    func testReconnectGetsItsOwnDiscoveryGrace() {
        XCTAssertFalse(WiFiConnectionPriority.shouldWaitForDirect([routerOnly], elapsed: 8))
        XCTAssertTrue(WiFiConnectionPriority.shouldWaitForDirect([routerOnly], elapsed: 0))
    }

    func testOneDirectPeerIsEnoughToStartWithoutWaitingForRouterPeers() {
        XCTAssertFalse(WiFiConnectionPriority.shouldWaitForDirect([routerOnly, direct], elapsed: 0.1))
        XCTAssertFalse(WiFiConnectionPriority.shouldWaitForDirect([], elapsed: 0))
    }

    func testEveryDirectAttemptPrecedesAnyRouterFallback() {
        let anotherDirect = WiFiConnectionPriority.Candidate(id: "third-by-name", hasDirectLink: true)
        let attempts = WiFiConnectionPriority.attempts(for: [routerOnly, direct, anotherDirect])
        XCTAssertEqual(attempts.map(\.peerID), [direct.id, anotherDirect.id, routerOnly.id, direct.id, anotherDirect.id])
        XCTAssertEqual(attempts.map(\.direct), [true, true, false, false, false])
    }

    func testRouterFallbackRemainsAvailableWhenDirectIsAbsentOrFails() {
        let routerAttempts = WiFiConnectionPriority.attempts(for: [routerOnly])
        XCTAssertEqual(routerAttempts.map(\.peerID), [routerOnly.id])
        XCTAssertEqual(routerAttempts.map(\.direct), [false])

        let directAttempts = WiFiConnectionPriority.attempts(for: [direct])
        XCTAssertEqual(directAttempts.map(\.peerID), [direct.id, direct.id])
        XCTAssertEqual(directAttempts.map(\.direct), [true, false])
    }

    func testPreferRouterSkipsDirectGraceAndTriesRouterBeforeDirectFallback() {
        XCTAssertFalse(WiFiConnectionPriority.shouldWaitForDirect([routerOnly], elapsed: 0, preferDirect: false))
        let attempts = WiFiConnectionPriority.attempts(for: [routerOnly, direct], preferDirect: false)
        XCTAssertEqual(attempts.map(\.peerID), [routerOnly.id, direct.id, direct.id])
        XCTAssertEqual(attempts.map(\.direct), [false, false, true])
    }

    func testDirectWiFiUpgradePolicyExponentialBackoffOnStallsAndStableReset() {
        var policy = DirectWiFiUpgradePolicy()
        XCTAssertTrue(policy.allowsDirect(now: 100, autoUpgradeEnabled: true))
        XCTAssertFalse(policy.allowsDirect(now: 100, autoUpgradeEnabled: false))

        // 1st AWDL 6s stall after 2 min -> 5 min (300 s) cooldown
        let cd1 = policy.recordSessionEnd(duration: 120, reason: "no traffic from client for 6 s", now: 1000)
        XCTAssertEqual(cd1, 300)
        XCTAssertFalse(policy.allowsDirect(now: 1299, autoUpgradeEnabled: true))
        XCTAssertTrue(policy.allowsDirect(now: 1300, autoUpgradeEnabled: true))

        // 2nd consecutive stall -> 15 min (900 s) cooldown
        let cd2 = policy.recordSessionEnd(duration: 90, reason: "no traffic from client for 6 s", now: 1400)
        XCTAssertEqual(cd2, 900)
        XCTAssertFalse(policy.allowsDirect(now: 2299, autoUpgradeEnabled: true))
        XCTAssertTrue(policy.allowsDirect(now: 2300, autoUpgradeEnabled: true))

        // 3rd consecutive failure -> capped at 30 min (1800 s) cooldown
        let cd3 = policy.recordFailure(now: 2500)
        XCTAssertEqual(cd3, 1800)
        XCTAssertEqual(policy.recordFailure(now: 5000), 1800)

        // Intentional teardown (e.g., USB-C plugged in) does not add cooldown
        XCTAssertNil(policy.recordSessionEnd(duration: 60, reason: "USB-C connected", now: 7000))
        XCTAssertTrue(policy.allowsDirect(now: 7000, autoUpgradeEnabled: true))

        // Stable 10+ min session resets backoff back to 5 min for any future stall
        XCTAssertNil(policy.recordSessionEnd(duration: 650, reason: "peer closed", now: 8000))
        XCTAssertEqual(policy.consecutiveFailures, 0)
        XCTAssertEqual(policy.recordSessionEnd(duration: 45, reason: "no traffic from client for 6 s", now: 9000), 300)
    }
}
