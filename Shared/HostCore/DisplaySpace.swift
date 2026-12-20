import CoreGraphics

/// "Looks like" sizes offered for the virtual display (5-step Retina scaling ladder, capped at
/// 1.25x to preserve 60/120 Hz GPU/encode headroom): `largest` (~0.75x) and `larger` (~0.86x,
/// snapping 1:1 to physical pixels on iPads using iPadOS Display Zoom: More Space) enlarge UI;
/// `native` is the panel at @2x; `more` and `most` scale the UI down.
public enum DisplaySpace: String, CaseIterable, Sendable {
    case largest, larger, native, more, most

    public var title: String {
        switch self {
        case .largest: return "Largest"
        case .larger: return "Larger"
        case .native: return "Default"
        case .more: return "More"
        case .most: return "Most"
        }
    }

    public var factor: Double {
        switch self {
        case .largest: return 0.75
        case .larger: return 0.8591
        case .native: return 1
        case .more: return 1.125
        case .most: return 1.25
        }
    }

    /// Stable wire identifier for `.displaySpace(UInt8)` so older iPad clients keep
    /// 0 = Default, 1 = More, 2 = Most, 3 = Larger, while newer clients also understand 4 = Largest.
    public var wireID: UInt8 {
        switch self {
        case .native: return 0
        case .more: return 1
        case .most: return 2
        case .larger: return 3
        case .largest: return 4
        }
    }

    public init?(wireID: UInt8) {
        switch wireID {
        case 0: self = .native
        case 1: self = .more
        case 2: self = .most
        case 3: self = .larger
        case 4: self = .largest
        default: return nil
        }
    }

    /// Exact @2x physical panel point sizes for iPads reporting expanded backing pixels under
    /// iPadOS Display Zoom: More Space (verified against Apple's iPadOS 27 MobileGestalt table),
    /// so `Larger` aligns 1:1 with the physical display pixels without a fractional resample
    /// (e.g. 3200x2400 -> 1376x1032 pt = 2752x2064 px on iPad Pro 13" M4/M5).
    private static func exactLargerPointSize(panelWidth: UInt32, panelHeight: UInt32, hiDPI: Bool) -> CGSize? {
        guard hiDPI else { return nil }
        let portrait = panelHeight > panelWidth
        let longSide = max(panelWidth, panelHeight)
        let shortSide = min(panelWidth, panelHeight)
        let physicalPoints: (Double, Double)?
        switch (longSide, shortSide) {
        case (3200, 2400): physicalPoints = (1376, 1032) // iPad Pro 13" (M4/M5): 2752x2064 px
        case (3180, 2384): physicalPoints = (1366, 1024) // iPad Pro 12.9" / iPad Air 13": 2732x2048 px
        case (2816, 1940): physicalPoints = (1210, 834)  // iPad Pro 11" (M4/M5): 2420x1668 px
        case (2778, 1940): physicalPoints = (1194, 834)  // iPad Pro 11" (1st-4th gen / M1/M2): 2388x1668 px
        case (2746, 1908): physicalPoints = (1180, 820)  // iPad Air 11" (5th gen / M2/M3/M4): 2360x1640 px
        default: physicalPoints = nil
        }
        guard let (longPt, shortPt) = physicalPoints else { return nil }
        return portrait ? CGSize(width: shortPt, height: longPt) : CGSize(width: longPt, height: shortPt)
    }

    /// Physical raster for a known expanded fullscreen backing size. Unknown sizes
    /// retain their negotiated raster; never infer a panel from an arbitrary viewport.
    public static func physicalPanelSize(panelWidth: UInt32, panelHeight: UInt32, hiDPI: Bool) -> CGSize? {
        exactLargerPointSize(panelWidth: panelWidth, panelHeight: panelHeight, hiDPI: hiDPI).map {
            CGSize(width: $0.width * 2, height: $0.height * 2)
        }
    }

    /// Point sizes for every space: exact 1:1 @2x for `native` (so odd-point HiDPI panels like
    /// iPad mini 6/A17 Pro 2266x1488 -> 1133x744 pt stay pixel-exact instead of rounding to 1134x744),
    /// exact physical-panel snap for `larger` on More Space iPads, and even-sided aspect-locked modes otherwise.
    public static func modeSizes(panelWidth: UInt32, panelHeight: UInt32, hiDPI: Bool) -> [DisplaySpace: CGSize] {
        let divisor = hiDPI ? 2.0 : 1.0
        var sizes: [DisplaySpace: CGSize] = [:]
        for space in allCases {
            if space == .native, hiDPI, panelWidth % 2 == 0, panelHeight % 2 == 0 {
                sizes[space] = CGSize(width: Double(panelWidth / 2), height: Double(panelHeight / 2))
                continue
            }
            if space == .larger, let exact = exactLargerPointSize(panelWidth: panelWidth, panelHeight: panelHeight, hiDPI: hiDPI) {
                sizes[space] = exact
                continue
            }
            let width = (Double(panelWidth) / divisor * space.factor / 2).rounded() * 2
            let height = (width * Double(panelHeight) / Double(panelWidth) / 2).rounded() * 2
            sizes[space] = CGSize(width: width, height: height)
        }
        return sizes
    }

    /// The space whose size is exactly these points, if any (a size the user set by hand is none).
    public static func matching(points: CGSize, panelWidth: UInt32, panelHeight: UInt32, hiDPI: Bool) -> DisplaySpace? {
        let sizes = modeSizes(panelWidth: panelWidth, panelHeight: panelHeight, hiDPI: hiDPI)
        return allCases.first { sizes[$0] == points }
    }

    /// Physical display dimensions in millimeters that macOS 26.1/27 will bring online at HiDPI.
    /// macOS 26.1 refuses virtual displays under ~160 cm^2 with >2000 px descriptors, and
    /// macOS 27 falls back to 1x when width < 166 mm (common in portrait).
    public static func safePhysicalSizeMillimeters(pixelWidth: UInt32, pixelHeight: UInt32,
                                                   pixelsPerInch: UInt16, hiDPI: Bool) -> CGSize {
        let w = Double(max(pixelWidth, 1))
        let h = Double(max(pixelHeight, 1))
        let ppi = Double(pixelsPerInch == 0 ? 264 : pixelsPerInch)
        var mmW = w / ppi * 25.4
        var mmH = h / ppi * 25.4

        guard hiDPI else { return CGSize(width: mmW, height: mmH) }

        let minWidthMm = 175.0
        let minAreaMm2 = 16_500.0
        if mmW < minWidthMm {
            let scale = minWidthMm / mmW
            mmW *= scale
            mmH *= scale
        }
        let area = mmW * mmH
        if area < minAreaMm2 {
            let scale = (minAreaMm2 / area).squareRoot()
            mmW *= scale
            mmH *= scale
        }
        return CGSize(width: mmW, height: mmH)
    }
}

/// What ScreenCaptureKit should deliver and what VideoEncoder should encode.
public enum CaptureSizing {
    private static func validSameAspect(_ source: CGSize, panel: CGSize) -> Bool {
        source.width >= 640 && source.height >= 480 &&
        source.width <= 8192 && source.height <= 8192 &&
        panel.width > 0 && panel.height > 0 &&
        abs(source.width / source.height - panel.width / panel.height) < 0.005
    }

    /// What ScreenCaptureKit should deliver:
    /// - `More`/`Most` (`framebuffer > panel`): full HiDPI framebuffer when `wantsBGRA`, so
    ///   `ChromaConverter` downscales on the GPU with its area filter instead of SCK's scaler.
    /// - `Larger` (`framebuffer < panel`): full HiDPI framebuffer (for all lanes), so macOS's
    ///   native 1:1 pixels are captured and encoded directly without host-side upscaling.
    /// - Otherwise: panel size.
    public static func size(panel: CGSize, framebuffer: CGSize?, ownDownscale: Bool, wantsBGRA: Bool) -> CGSize {
        guard ownDownscale, let source = framebuffer,
              source.width != panel.width || source.height != panel.height,
              validSameAspect(source, panel: panel) else { return panel }
        if source.width < panel.width && source.height < panel.height {
            return CGSize(width: Double(Int(source.width) & ~1), height: Double(Int(source.height) & ~1))
        }
        guard wantsBGRA else { return panel }
        return source
    }

    /// What VideoEncoder should encode:
    /// - `Larger` (`framebuffer < panel`): encode the native HiDPI framebuffer 1:1 (no pre-encode
    ///   upscale blur, +35% bits/pixel, lower latency); the iPad Metal renderer upscales directly
    ///   to the panel in one sharp pass.
    /// - `Default`, `More`, `Most`: encode at the panel's native pixel dimensions.
    public static func encodeSize(panel: CGSize, framebuffer: CGSize?, ownDownscale: Bool) -> CGSize {
        guard ownDownscale, let source = framebuffer,
              source.width < panel.width && source.height < panel.height,
              validSameAspect(source, panel: panel) else { return panel }
        let w = Int(source.width) & ~1
        let h = Int(source.height) & ~1
        guard w >= 640, h >= 480 else { return panel }
        return CGSize(width: Double(w), height: Double(h))
    }
}
