import Testing
@testable import WDHostCore

@Suite("ViewportPolicy (Layer 1 Adaptive Viewport)")
struct ViewportPolicyTests {
    @Test("Fullscreen request when not in custom viewport is a no-op")
    func fullscreenNoOp() {
        let decision = ViewportPolicy.resolve(
            request: ViewportRequest(pixelWidth: 2388, pixelHeight: 1668, scale: 2, isFullscreen: true),
            autoFitEnabled: true,
            currentlyCustomViewport: false,
            currentPixelSize: (2388, 1668)
        )
        #expect(decision == .unchanged)
    }

    @Test("Returning to fullscreen or turning off auto-fit restores remembered DisplaySpace")
    func restoresFullscreenSpace() {
        let toFull = ViewportPolicy.resolve(
            request: ViewportRequest(pixelWidth: 2388, pixelHeight: 1668, scale: 2, isFullscreen: true),
            autoFitEnabled: true,
            currentlyCustomViewport: true,
            currentPixelSize: (1600, 1200)
        )
        #expect(toFull == .restoreFullscreenSpace)

        let turnedOff = ViewportPolicy.resolve(
            request: ViewportRequest(pixelWidth: 1600, pixelHeight: 1200, scale: 2, isFullscreen: false),
            autoFitEnabled: false,
            currentlyCustomViewport: true,
            currentPixelSize: (1600, 1200)
        )
        #expect(turnedOff == .restoreFullscreenSpace)
    }

    @Test("Small multi-window scales proportionally up to macOS 27 2x HiDPI floor (1280x1200, div 4)")
    func scalesSmallWindowToHiDPIFloor() {
        let decision = ViewportPolicy.resolve(
            request: ViewportRequest(pixelWidth: 1000, pixelHeight: 800, scale: 2, isFullscreen: false),
            autoFitEnabled: true,
            currentlyCustomViewport: false,
            currentPixelSize: nil
        )
        guard case .resize(let w, let h, let hiDPI) = decision else {
            Issue.record("Expected resize decision, got \(decision)")
            return
        }
        #expect(hiDPI == true)
        #expect(w >= ViewportPolicy.minHiDPIPixelWidth)
        #expect(h >= ViewportPolicy.minHiDPIPixelHeight)
        #expect(w % 4 == 0 && h % 4 == 0)
        // Original aspect ratio 1000/800 = 1.25 -> 1500x1200
        #expect(w == 1500 && h == 1200)
    }

    @Test("Narrow Split View preserves aspect ratio while meeting 1280px HiDPI width floor")
    func narrowSplitViewPreservesAspect() {
        let (w, h) = ViewportPolicy.normalizedDimensions(width: 700, height: 1400, hiDPI: true)
        #expect(w == 1280)
        #expect(h == 2560)
        #expect(w % 4 == 0 && h % 4 == 0)
    }

    @Test("Odd pixel dimensions align cleanly to multiples of 4 in HiDPI and 2 in 1x")
    func alignsOddDimensions() {
        let hi = ViewportPolicy.normalizedDimensions(width: 1777, height: 1333, hiDPI: true)
        #expect(hi.width % 4 == 0 && hi.height % 4 == 0)
        #expect(hi.width == 1776 && hi.height == 1332)

        let lo = ViewportPolicy.normalizedDimensions(width: 901, height: 601, hiDPI: false)
        #expect(lo.width % 2 == 0 && lo.height % 2 == 0)
        #expect(lo.width == 902 && lo.height == 602)
    }

    @Test("Sub-16px jitter in multi-window mode is ignored")
    func ignoresSmallJitter() {
        let decision = ViewportPolicy.resolve(
            request: ViewportRequest(pixelWidth: 1608, pixelHeight: 1208, scale: 2, isFullscreen: false),
            autoFitEnabled: true,
            currentlyCustomViewport: true,
            currentPixelSize: (1600, 1200)
        )
        #expect(decision == .unchanged)
    }

    @Test("Oversized input clamps proportionally to 8192 ceiling")
    func clampsOversizedInput() {
        let (w, h) = ViewportPolicy.normalizedDimensions(width: 10000, height: 5000, hiDPI: true)
        #expect(w == 8192)
        #expect(h == 4096)
    }

    @Test("Very narrow Slide Over strip caps scale-up at 3440px to stay 2x HiDPI inside 4096 ceiling")
    func veryNarrowStripCapsScaleUp() {
        let (w, h) = ViewportPolicy.normalizedDimensions(width: 644, height: 2048, hiDPI: true)
        #expect(w == 1280)
        #expect(h == 3440)
        #expect(w % 4 == 0 && h % 4 == 0)
    }

    @Test("Descriptor headroom covers DisplaySpace.most 1.25x on the long side")
    func descriptorHeadroom() {
        let hint = ViewportPolicy.descriptorMaxPixelsHint(panelWidth: 2388, panelHeight: 1668)
        #expect(hint == 2986)
        #expect(hint % 2 == 0)
    }
}
