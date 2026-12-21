import WDSession
import XCTest

/// CR-001: a steady rate reads the same in every window, not one frame less after the first.
final class FrameRateMeterTests: XCTestCase {
    private func reports(rate: Double, windows: Int) -> [Double] {
        let meter = FrameRateMeter(windowSeconds: 5)
        let step = UInt64(1_000_000_000 / rate)
        var now: UInt64 = 1_000_000_000
        var fps: [Double] = []
        while fps.count < windows {
            if let report = meter.tick(now: now) { fps.append(report.fps) }
            now += step
        }
        return fps
    }

    func testSteadySixtyHertzReadsSixtyInEveryWindow() {
        for fps in reports(rate: 60, windows: 3) { XCTAssertEqual(fps, 60, accuracy: 0.05) }
    }

    func testSteadyOneTwentyHertzReadsOneTwentyInEveryWindow() {
        for fps in reports(rate: 120, windows: 3) { XCTAssertEqual(fps, 120, accuracy: 0.05) }
    }
}
