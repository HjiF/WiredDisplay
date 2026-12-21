import CVirtualDisplay
import CoreGraphics
import Foundation
import WDHostCore
import WDSession

/// Owns the virtual display for one session. It never changes the main display
/// or mirroring (D-015); on a headless Mac it is the only display, so macOS
/// makes it the main display by itself.
final class VirtualDisplayController {
    enum Error: Swift.Error, CustomStringConvertible {
        case unavailable(String)
        case createFailed(String)
        case notOnline(CGDirectDisplayID)

        var description: String {
            switch self {
            case .unavailable(let reason): return "virtual display API unavailable: \(reason)"
            case .createFailed(let reason): return "virtual display creation failed: \(reason)"
            case .notOnline(let id): return "virtual display \(id) did not come online"
            }
        }
    }

    private var handle: WDVirtualDisplayHandle?

    var displayID: CGDirectDisplayID? { handle.map(\.displayID) }

    typealias Space = DisplaySpace

    static func modeSizes(panelWidth: UInt32, panelHeight: UInt32, hiDPI: Bool) -> [Space: CGSize] {
        DisplaySpace.modeSizes(panelWidth: panelWidth, panelHeight: panelHeight, hiDPI: hiDPI)
    }

    private func makeConfig(for hello: Hello, refreshHz: Double, wideColor: Bool, space: Space,
                            serialNumber: UInt32, refreshDeadline: Double = 0) -> (config: WDVirtualDisplayConfig, width: UInt32, height: UInt32, hiDPI: Bool, sizes: [Space: CGSize], ordered: [Space]) {
        let width = UInt32(min(hello.pixelWidth, 8192)) & ~1
        let height = UInt32(min(hello.pixelHeight, 8192)) & ~1
        let hiDPI = hello.scale >= 2
        let config = WDVirtualDisplayConfig()
        config.name = "WiredDisplay (\(hello.deviceName.isEmpty ? "iPad" : hello.deviceName))"
        config.pixelsWide = width
        config.pixelsHigh = height
        config.sizeInMillimeters = DisplaySpace.safePhysicalSizeMillimeters(
            pixelWidth: width, pixelHeight: height, pixelsPerInch: hello.pixelsPerInch, hiDPI: hiDPI
        )
        config.hiDPI = hiDPI
        config.refreshRate = refreshHz
        config.refreshDeadline = refreshDeadline
        config.wideColor = wideColor // only with --color p3 (BUG-033)
        config.serialNumber = serialNumber
        // Ensure square headroom covers up to 4096 px so a display created in a small
        // multi-window can grow to fullscreen or extreme narrow strips via applyConfig:
        // without falling back to 1x or destroying the display.
        let panelHint = ViewportPolicy.descriptorMaxPixelsHint(panelWidth: width, panelHeight: height)
        config.maxPixelsHint = hiDPI ? max(panelHint, 4096) : panelHint
        let sizes = Self.modeSizes(panelWidth: width, panelHeight: height, hiDPI: hiDPI)
        let ordered = [space] + Space.allCases.filter { $0 != space }
        config.modeSizes = ordered.compactMap { sizes[$0] }.map { NSValue(size: $0) }
        return (config, width, height, hiDPI, sizes, ordered)
    }

    /// Creates a display matching the client's panel. Pixel dimensions are
    /// rounded down to even values (required for @2x modes). `space` picks the
    /// default mode; the others stay selectable in System Settings.
    func create(for hello: Hello, refreshHz: Double, wideColor: Bool, space: Space = .native,
                serialNumber: UInt32 = 1, refreshDeadline: Double = 0) throws -> StreamConfig {
        if let error = WDVirtualDisplayCheckAvailability() { throw Error.unavailable(error.localizedDescription) }

        // Retry with serial offsets if macOS poisoned the previous display identity
        // (e.g. after "Stop Extending" in system UI).
        let serialOffsets: [UInt32] = [0, 100, 200]
        var lastError: Swift.Error?
        for offset in serialOffsets {
            let candidateSerial = serialNumber &+ offset
            let built = makeConfig(for: hello, refreshHz: refreshHz, wideColor: wideColor, space: space,
                                   serialNumber: candidateSerial, refreshDeadline: refreshDeadline)
            let created: WDVirtualDisplayHandle
            do {
                created = try WDVirtualDisplayHandle.create(with: built.config)
            } catch {
                lastError = Error.createFailed(error.localizedDescription)
                continue
            }
            handle = created
            if waitUntilOnline(created.displayID, timeout: 3) {
                activeSerialNumber = candidateSerial
                if offset != 0 {
                    Log.warn("virtual display came online with fallback serial \(candidateSerial) (offset +\(offset))")
                }
                let points = built.sizes[space] ?? CGSize(width: Double(built.width / 2), height: Double(built.height / 2))
                let bounds = CGDisplayBounds(created.displayID)
                let deadlineText = refreshDeadline > 0
                    ? String(format: ", refreshDeadline %.1f ms (%@)", refreshDeadline * 1000,
                             created.appliedRefreshDeadline ? "applied" : "NOT available")
                    : ""
                Log.info("virtual display \(created.displayID) online: \(built.width)x\(built.height) px panel, default mode \(space) " +
                         "\(Int(points.width))x\(Int(points.height)) pt, modes \(built.ordered.compactMap { built.sizes[$0] }.map { "\(Int($0.width))x\(Int($0.height))" }), " +
                         "bounds now \(bounds), hiDPI \(built.hiDPI), " +
                         "Display P3 \(wideColor ? (created.appliedWideColor ? "applied" : "NOT available") : "off (sRGB)")\(deadlineText)")
                if Int(bounds.width.rounded()) != Int(points.width) {
                    Log.info("display bounds \(bounds.size) differ from the default \(points) pt mode (a remembered choice?)")
                }
                return StreamConfig(pixelWidth: built.width, pixelHeight: built.height, pointWidth: UInt32(points.width),
                                    pointHeight: UInt32(points.height), refreshHz: UInt16(refreshHz), codec: .h264)
            }
            let failedID = created.displayID
            destroy()
            lastError = Error.notOnline(failedID)
            Log.warn("virtual display \(failedID) (serial \(candidateSerial)) did not come online; retrying next serial offset")
        }
        throw lastError ?? Error.createFailed("unknown virtual display failure")
    }

    private var activeSerialNumber: UInt32 = 1

    /// Updates modes in place (preserving window placement across rotation).
    /// Returns nil if the handle is absent or macOS rejects the mode change.
    func resizeInPlace(for hello: Hello, refreshHz: Double, wideColor: Bool, space: Space = .native,
                       serialNumber: UInt32 = 1, refreshDeadline: Double = 0) -> StreamConfig? {
        guard let handle else { return nil }
        let built = makeConfig(for: hello, refreshHz: refreshHz, wideColor: wideColor, space: space,
                               serialNumber: activeSerialNumber, refreshDeadline: refreshDeadline)
        do {
            try handle.apply(built.config)
        } catch {
            Log.warn("in-place virtual display resize failed (\(error)); caller will rebuild")
            return nil
        }
        let points = built.sizes[space] ?? CGSize(width: Double(built.width / 2), height: Double(built.height / 2))
        Log.info("virtual display \(handle.displayID) resized in place to \(built.width)x\(built.height) px (\(Int(points.width))x\(Int(points.height)) pt)")
        return StreamConfig(pixelWidth: built.width, pixelHeight: built.height, pointWidth: UInt32(points.width),
                            pointHeight: UInt32(points.height), refreshHz: UInt16(refreshHz), codec: .h264)
    }

    /// Only ever called with WiredDisplay's own virtual display. It may be the
    /// main display when it is the Mac's only screen (D-043); a mirrored one is not changed.
    static func canChangeSpace(on displayID: CGDirectDisplayID) -> Bool {
        CGDisplayIsOnline(displayID) != 0 && CGDisplayIsInMirrorSet(displayID) == 0
    }

    func setSpace(_ space: Space, config: StreamConfig, hiDPI: Bool) -> Bool {
        guard let displayID, Self.canChangeSpace(on: displayID),
              let size = Self.modeSizes(panelWidth: config.pixelWidth, panelHeight: config.pixelHeight,
                                        hiDPI: hiDPI)[space],
              let current = CGDisplayCopyDisplayMode(displayID),
              let modes = CGDisplayCopyAllDisplayModes(displayID,
                    [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] else {
            return false
        }
        let width = Int(size.width), height = Int(size.height), scale = hiDPI ? 2 : 1
        guard let mode = modes.first(where: {
            $0.width == width && $0.height == height &&
                $0.pixelWidth == width * scale && $0.pixelHeight == height * scale &&
                abs($0.refreshRate - current.refreshRate) < 0.1
        }) else { return false }
        if mode.ioDisplayModeID == current.ioDisplayModeID { return true }

        var change: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&change) == .success, let change else { return false }
        guard CGConfigureDisplayWithDisplayMode(change, displayID, mode, nil) == .success,
              Self.canChangeSpace(on: displayID) else {
            CGCancelDisplayConfiguration(change)
            return false
        }
        return CGCompleteDisplayConfiguration(change, .forSession) == .success
    }

    /// True when our virtual display is online, not mirrored, and there is at least one
    /// other display (i.e. Extended Display mode, not headless single-screen).
    var isExtendedDisplay: Bool {
        guard let displayID, Self.canChangeSpace(on: displayID) else { return false }
        let mainID = CGMainDisplayID()
        guard displayID != mainID else { return false }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return false }
        return count > 1
    }

    enum MirrorOptimize: String, CaseIterable, Sendable, Equatable {
        case mac
        case iPad

        var title: String {
            switch self {
            case .mac:  return "Mac"
            case .iPad: return "iPad"
            }
        }
    }

    /// Returns the other display in our mirror set (whether we mirror it or it mirrors us).
    private func mirrorPartnerDisplayID() -> CGDirectDisplayID? {
        guard let displayID, CGDisplayIsOnline(displayID) != 0, CGDisplayIsInMirrorSet(displayID) != 0 else { return nil }
        let primary = CGDisplayPrimaryDisplay(displayID)
        if primary != displayID && primary != kCGNullDirectDisplay { return primary }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return nil }
        for id in ids.prefix(Int(count)) where id != displayID && id != kCGNullDirectDisplay {
            if CGDisplayMirrorsDisplay(id) == displayID || CGDisplayPrimaryDisplay(id) == displayID {
                return id
            }
        }
        return nil
    }

    /// True when the virtual display is currently in a mirror set with another display
    /// (both "Optimize for Mac" and "Optimize for iPad").
    var isMirroringMainDisplay: Bool {
        mirrorPartnerDisplayID() != nil
    }

    /// Which display drives the shared resolution when mirroring is active.
    var mirrorOptimizeTarget: MirrorOptimize {
        guard let displayID, isMirroringMainDisplay else { return .mac }
        return CGDisplayPrimaryDisplay(displayID) == displayID ? .iPad : .mac
    }

    /// True when another display exists alongside WiredDisplay's virtual display,
    /// so mirroring is safe (never available on a headless single-display Mac).
    var canMirrorMainDisplay: Bool {
        guard let displayID, CGDisplayIsOnline(displayID) != 0 else { return false }
        if isMirroringMainDisplay { return true }
        return isExtendedDisplay
    }

    /// Infers where our virtual display sits relative to the main display (nil if headless/mirrored).
    func currentPosition() -> DisplayPosition? {
        currentPlacement()?.edge
    }

    /// Infers the exact edge + along-edge alignment of our virtual display relative to the main display.
    func currentPlacement() -> DisplayPlacement? {
        guard let displayID, isExtendedDisplay else { return nil }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let virtualBounds = CGDisplayBounds(displayID)
        return DisplayPlacement.infer(displayBounds: virtualBounds, relativeTo: mainBounds)
    }

    /// Point sizes of the Mac's main display and WiredDisplay's virtual display for visual arrangement.
    func displayGeometry() -> (mainSize: CGSize, virtualSize: CGSize)? {
        guard let displayID, CGDisplayIsOnline(displayID) != 0 else { return nil }
        let mainSize = CGDisplayBounds(CGMainDisplayID()).size
        let virtualSize = CGDisplayBounds(displayID).size
        guard mainSize.width > 0, mainSize.height > 0, virtualSize.width > 0, virtualSize.height > 0 else { return nil }
        return (mainSize, virtualSize)
    }

    /// Moves ONLY WiredDisplay's own virtual display relative to the main display.
    /// Never changes the main display or mirroring (D-015).
    @discardableResult
    func setPosition(_ position: DisplayPosition) -> Bool {
        setPlacement(.centered(position))
    }

    /// Moves ONLY WiredDisplay's own virtual display to the given edge and along-edge alignment.
    @discardableResult
    func setPlacement(_ placement: DisplayPlacement) -> Bool {
        guard let displayID, isExtendedDisplay else { return false }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let virtualBounds = CGDisplayBounds(displayID)
        let origin = placement.origin(for: virtualBounds.size, relativeTo: mainBounds)
        guard origin.x.isFinite, origin.y.isFinite,
              abs(origin.x) < Double(Int32.max / 2), abs(origin.y) < Double(Int32.max / 2) else { return false }
        var change: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&change) == .success, let change else { return false }
        guard CGConfigureDisplayOrigin(change, displayID, Int32(origin.x), Int32(origin.y)) == .success,
              isExtendedDisplay else {
            CGCancelDisplayConfiguration(change)
            return false
        }
        let ok = CGCompleteDisplayConfiguration(change, .forSession) == .success
        if ok {
            Log.info("virtual display \(displayID) positioned \(placement.edge.rawValue) (align \(String(format: "%.2f", placement.alignment))) of main display at (\(Int(origin.x)), \(Int(origin.y)))")
        }
        return ok
    }

    /// Unmirrors `displayID` and any display mirroring it, restoring `restoreMainID`
    /// to origin `(0, 0)` when `displayID` had temporarily been the mirror primary.
    @discardableResult
    private func unmirrorAll(for displayID: CGDirectDisplayID, restoreMainID: CGDirectDisplayID?) -> Bool {
        var change: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&change) == .success, let change else { return false }
        var status: CGError = .success
        if CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay {
            status = CGConfigureDisplayMirrorOfDisplay(change, displayID, kCGNullDirectDisplay)
        }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        if status == .success, CGGetOnlineDisplayList(32, &ids, &count) == .success {
            for id in ids.prefix(Int(count)) where id != displayID && CGDisplayMirrorsDisplay(id) == displayID {
                status = CGConfigureDisplayMirrorOfDisplay(change, id, kCGNullDirectDisplay)
                if status != .success { break }
            }
        }
        if status == .success, let restoreMainID, restoreMainID != displayID, restoreMainID != kCGNullDirectDisplay {
            // Ensure the Mac's physical/main display returns to (0, 0) as CGMainDisplayID()
            // after Optimize for iPad had temporarily made displayID the mirror primary.
            _ = CGConfigureDisplayOrigin(change, restoreMainID, 0, 0)
        }
        guard status == .success else {
            CGCancelDisplayConfiguration(change)
            return false
        }
        return CGCompleteDisplayConfiguration(change, .forSession) == .success
    }

    /// Toggles mirroring between the Mac's main display and WiredDisplay's own virtual display
    /// (owner decision P-070). `optimizeFor == .iPad` makes the iPad's virtual display the mirror
    /// primary so the iPad fills its 4:3 HiDPI panel without letterboxing; turning mirroring off
    /// or ending the session always unmirrors cleanly and restores the Mac display to `(0, 0)`.
    @discardableResult
    func setMirrorMainDisplay(_ enabled: Bool, optimizeFor: MirrorOptimize = .mac) -> Bool {
        guard let displayID, canMirrorMainDisplay else { return false }
        let currentlyMirroring = isMirroringMainDisplay
        let currentTarget = mirrorOptimizeTarget
        if enabled == currentlyMirroring && (!enabled || currentTarget == optimizeFor) {
            return true
        }
        let partnerID = mirrorPartnerDisplayID() ?? CGMainDisplayID()
        guard partnerID != displayID && partnerID != kCGNullDirectDisplay else { return false }

        if !enabled {
            let ok = unmirrorAll(for: displayID, restoreMainID: currentTarget == .iPad ? partnerID : nil)
            if ok { Log.info("virtual display \(displayID) mirroring partner \(partnerID): off") }
            return ok
        }

        // Switching direction (Mac <-> iPad) uses two separate transactions so WindowServer
        // commits the unmirror before applying the reversed mirror relationship.
        if currentlyMirroring && currentTarget != optimizeFor {
            guard unmirrorAll(for: displayID, restoreMainID: currentTarget == .iPad ? partnerID : nil) else {
                return false
            }
        }

        var change: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&change) == .success, let change else { return false }
        let status: CGError = optimizeFor == .iPad
            ? CGConfigureDisplayMirrorOfDisplay(change, partnerID, displayID)
            : CGConfigureDisplayMirrorOfDisplay(change, displayID, partnerID)
        guard status == .success else {
            CGCancelDisplayConfiguration(change)
            return false
        }
        let ok = CGCompleteDisplayConfiguration(change, .forSession) == .success
        if ok {
            Log.info("virtual display \(displayID) mirroring partner \(partnerID): on (optimize for \(optimizeFor.rawValue))")
        }
        return ok
    }

    func destroy() {
        guard let handle else { return }
        let id = handle.displayID
        if CGDisplayIsInMirrorSet(id) != 0 {
            let partner = mirrorPartnerDisplayID()
            let wasPrimary = CGDisplayPrimaryDisplay(id) == id
            _ = unmirrorAll(for: id, restoreMainID: wasPrimary ? partner : nil)
        }
        handle.invalidate()
        self.handle = nil
        Log.info("virtual display \(id) released")
    }

    private func waitUntilOnline(_ id: CGDirectDisplayID, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            var count: UInt32 = 0
            var ids = [CGDirectDisplayID](repeating: 0, count: 32)
            if CGGetOnlineDisplayList(32, &ids, &count) == .success, ids.prefix(Int(count)).contains(id) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return false
    }
}
