import CoreGraphics

/// Incoming viewport geometry reported by an iPadOS client (fullscreen or multi-window).
public struct ViewportRequest: Equatable, Sendable {
    public let pixelWidth: UInt32
    public let pixelHeight: UInt32
    public let scale: UInt8
    public let isFullscreen: Bool

    public init(pixelWidth: UInt32, pixelHeight: UInt32, scale: UInt8, isFullscreen: Bool) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
        self.isFullscreen = isFullscreen
    }
}

/// Pure host-side decision for Layer 1 (Adaptive Viewport / iPadOS multi-window).
public enum ViewportDecision: Equatable, Sendable {
    case unchanged
    case restoreFullscreenSpace
    case resize(pixelWidth: UInt32, pixelHeight: UInt32, hiDPI: Bool)
}

/// Pure resolution policy for iPadOS freeform multi-window, Stage Manager, and Split View.
///
/// Proven on macOS 27 hardware (A-007): `CGVirtualDisplay` requires at least
/// `1280 x 1200 px` (`640 x 600 pt`, divisible by 4) to stay in 2x HiDPI; smaller
/// dimensions silently fall back to 1x. When an iPad window is smaller than that floor,
/// `resolve` scales both sides proportionally up so the aspect ratio stays identical
/// (0 letterbox) while macOS stays crisp at 2x Retina.
public enum ViewportPolicy {
    public static let minHiDPIPixelWidth: UInt32 = 1280
    public static let minHiDPIPixelHeight: UInt32 = 1200
    public static let min1xPixelWidth: UInt32 = 640
    public static let min1xPixelHeight: UInt32 = 480
    public static let maxPixelAxis: UInt32 = 8192
    /// Maximum axis allowed when scaling up a very narrow/short multi-window strip
    /// to meet the macOS 27 HiDPI floor, keeping it safely below the 4096 descriptor ceiling.
    public static let maxScaleUpAxis: UInt32 = 3440
    public static let minSignificantDeltaPx: UInt32 = 16

    /// Square-axis descriptor headroom so a virtual display created in a small multi-window
    /// can grow to fullscreen (including `DisplaySpace.most` 1.25x) via `applyConfig:`
    /// without destroying the display.
    public static func descriptorMaxPixelsHint(panelWidth: UInt32, panelHeight: UInt32) -> UInt32 {
        let longSide = max(panelWidth, panelHeight)
        guard longSide > 0 else { return 0 }
        let withMost = UInt32((Double(longSide) * DisplaySpace.most.factor).rounded(.up))
        let evenUp = (withMost + 1) & ~1
        return min(max(evenUp, minHiDPIPixelWidth), maxPixelAxis)
    }

    public static func resolve(
        request: ViewportRequest,
        autoFitEnabled: Bool,
        currentlyCustomViewport: Bool,
        currentPixelSize: (width: UInt32, height: UInt32)?
    ) -> ViewportDecision {
        if !autoFitEnabled || request.isFullscreen {
            return currentlyCustomViewport ? .restoreFullscreenSpace : .unchanged
        }

        guard request.pixelWidth > 0, request.pixelHeight > 0 else {
            return .unchanged
        }

        let hiDPI = request.scale >= 2
        let (targetW, targetH) = normalizedDimensions(
            width: request.pixelWidth,
            height: request.pixelHeight,
            hiDPI: hiDPI
        )

        if currentlyCustomViewport, let cur = currentPixelSize {
            let dw = targetW >= cur.width ? targetW - cur.width : cur.width - targetW
            let dh = targetH >= cur.height ? targetH - cur.height : cur.height - targetH
            if dw < minSignificantDeltaPx && dh < minSignificantDeltaPx {
                return .unchanged
            }
        }

        return .resize(pixelWidth: targetW, pixelHeight: targetH, hiDPI: hiDPI)
    }

    /// Proportionally clamps `(width, height)` into the macOS virtual-display safe range
    /// and aligns to multiples of 4 (HiDPI: even logical points) or 2 (1x).
    public static func normalizedDimensions(
        width: UInt32,
        height: UInt32,
        hiDPI: Bool
    ) -> (width: UInt32, height: UInt32) {
        let minW = Double(hiDPI ? minHiDPIPixelWidth : min1xPixelWidth)
        let minH = Double(hiDPI ? minHiDPIPixelHeight : min1xPixelHeight)
        let maxAxis = Double(maxPixelAxis)

        var w = Double(max(width, 1))
        var h = Double(max(height, 1))

        // Scale proportionally up if either axis is below the HiDPI/1x floor,
        // capping extreme narrow strips so they never exceed the descriptor ceiling.
        if w < minW || h < minH {
            let upScale = max(minW / w, minH / h)
            let cap = Double(max(maxScaleUpAxis, max(width, height)))
            w = min(w * upScale, cap)
            h = min(h * upScale, cap)
        }

        // Scale proportionally down if either axis exceeds the 8192 ceiling.
        if w > maxAxis || h > maxAxis {
            let downScale = min(maxAxis / w, maxAxis / h)
            w *= downScale
            h *= downScale
        }

        let step: UInt32 = hiDPI ? 4 : 2
        let floorW: UInt32 = hiDPI ? minHiDPIPixelWidth : min1xPixelWidth
        let floorH: UInt32 = hiDPI ? minHiDPIPixelHeight : min1xPixelHeight

        func align(_ value: Double, floor: UInt32) -> UInt32 {
            let clamped = min(max(value, Double(floor)), Double(maxPixelAxis))
            let rounded = UInt32((clamped / Double(step)).rounded()) * step
            return min(max(rounded, floor), maxPixelAxis - (maxPixelAxis % step))
        }

        return (align(w, floor: floorW), align(h, floor: floorH))
    }
}
