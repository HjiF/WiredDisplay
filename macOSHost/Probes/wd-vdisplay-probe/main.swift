import CVirtualDisplay
import CoreGraphics
import Foundation

// Phase 0 experiment E-03: does CGVirtualDisplay register a usable HiDPI display
// on this OS, and does WindowServer leave the existing arrangement alone?
//
//   wd-vdisplay-probe check
//       No side effects. Verifies the private API surface and ABI.
//   wd-vdisplay-probe create --confirm [--seconds N] [--width W --height H] [--no-hidpi]
//       Creates a virtual display, reports the display list before/during/after,
//       then removes it. Never changes the main display or mirroring itself.
//       If the main display or any pre-existing display changes while it is up,
//       it removes the display immediately and exits non-zero.

struct DisplayInfo: Equatable {
    var id: CGDirectDisplayID
    var isMain: Bool
    var mirrorsID: CGDirectDisplayID
    var bounds: CGRect
    var pixels: CGSize
    var modePixels: CGSize
}

/// nil when the display list cannot be read, so an error never looks like "no displays" (CR-028).
func trySnapshot() -> [DisplayInfo]? {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
    return ids.prefix(Int(count)).map { id in
        let mode = CGDisplayCopyDisplayMode(id)
        return DisplayInfo(id: id, isMain: CGDisplayIsMain(id) != 0, mirrorsID: CGDisplayMirrorsDisplay(id),
                           bounds: CGDisplayBounds(id),
                           pixels: CGSize(width: CGDisplayPixelsWide(id), height: CGDisplayPixelsHigh(id)),
                           modePixels: CGSize(width: mode?.pixelWidth ?? 0, height: mode?.pixelHeight ?? 0))
    }.sorted { $0.id < $1.id }
}

func snapshot() -> [DisplayInfo] {
    guard let displays = trySnapshot() else { fail("could not read the online display list", code: 7) }
    return displays
}

func describe(_ label: String, _ displays: [DisplayInfo]) {
    print("[\(label)] \(displays.count) online display(s)")
    for d in displays {
        let scale = d.bounds.width > 0 ? d.modePixels.width / d.bounds.width : 0
        print("  id=\(d.id) main=\(d.isMain) mirrors=\(d.mirrorsID) bounds=\(d.bounds) "
            + "modePixels=\(Int(d.modePixels.width))x\(Int(d.modePixels.height)) backingScale=\(scale)")
    }
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(code)
}

let commandLine = Array(CommandLine.arguments.dropFirst())
guard let command = commandLine.first else { fail("usage: wd-vdisplay-probe check | create --confirm [...]", code: 64) }
let arguments = Array(commandLine.dropFirst())

@MainActor
func value(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

if let error = WDVirtualDisplayCheckAvailability() {
    fail("CGVirtualDisplay unavailable, failing closed: \(error.localizedDescription)", code: 2)
}
print("CGVirtualDisplay private surface present with expected ABI")

switch command {
case "check":
    describe("current", snapshot())
case "create":
    guard arguments.contains("--confirm") else {
        fail("create adds a display to the live WindowServer session; pass --confirm to proceed", code: 64)
    }
    let seconds = min(max(Int(value("--seconds") ?? "8") ?? 8, 2), 60)
    let config = WDVirtualDisplayConfig()
    config.name = "WiredDisplay Probe"
    // iPad Air 13-inch (M2) panel: 2732 x 2048 px, 264 ppi => 262.9 x 197.1 mm.
    config.pixelsWide = UInt32(value("--width") ?? "2732") ?? 2732
    config.pixelsHigh = UInt32(value("--height") ?? "2048") ?? 2048
    config.sizeInMillimeters = CGSize(width: 262.9, height: 197.1)
    config.hiDPI = !arguments.contains("--no-hidpi")
    config.refreshRate = 60

    let before = snapshot()
    describe("before", before)

    let handle: WDVirtualDisplayHandle
    do {
        handle = try WDVirtualDisplayHandle.create(with: config)
    } catch {
        fail("create failed: \(error.localizedDescription)", code: 3)
    }
    print("created virtual display id=\(handle.displayID); holding for \(seconds)s")

    var disturbed = false
    var unreadable = false
    var observed = false // the new display was seen online at the requested size (CR-028)
    for tick in 0..<(seconds * 2) {
        Thread.sleep(forTimeInterval: 0.5)
        guard let now = trySnapshot() else { unreadable = true; break }
        if tick == 1 { describe("during", now) }
        if let mine = now.first(where: { $0.id == handle.displayID }), handle.displayID != 0,
           !before.contains(where: { $0.id == handle.displayID }),
           [mine.modePixels, mine.pixels].contains(CGSize(width: Int(config.pixelsWide), height: Int(config.pixelsHigh))) {
            observed = true
        }
        // Rollback trigger: every display that existed before must be unchanged.
        let survivors = now.filter { $0.id != handle.displayID }
        if survivors != before {
            describe("DISTURBED", now)
            disturbed = true
            break
        }
    }
    handle.invalidate()
    Thread.sleep(forTimeInterval: 1.5)
    let after = snapshot()
    describe("after", after)
    if after != before { fail("display arrangement did not return to the initial state", code: 4) }
    if disturbed { fail("existing displays changed while the virtual display was up; removed it", code: 5) }
    if unreadable { fail("the display list could not be read while the virtual display was up; removed it", code: 7) }
    if !observed { fail("the new display id=\(handle.displayID) never appeared at \(config.pixelsWide)x\(config.pixelsHigh)", code: 6) }
    print("RESULT: virtual display registered and removed; existing arrangement untouched")
case "resize-test":
    guard arguments.contains("--confirm") else {
        fail("resize-test adds a temporary display to WindowServer; pass --confirm to proceed", code: 64)
    }
    let before = snapshot()
    describe("before", before)

    func makeProbeConfig(w: UInt32, h: UInt32, maxHint: UInt32 = 3000) -> WDVirtualDisplayConfig {
        let c = WDVirtualDisplayConfig()
        c.name = "WiredDisplay Resize Probe"
        c.pixelsWide = w
        c.pixelsHigh = h
        c.maxPixelsHint = maxHint
        c.serialNumber = 9999
        c.hiDPI = true
        c.refreshRate = 60
        // Safe physical mm floor (matching DisplaySpace.safePhysicalSizeMillimeters)
        let mmW = max(Double(w) / 264.0 * 25.4, 175.0)
        let mmH = max(Double(h) / 264.0 * 25.4, 16500.0 / mmW)
        c.sizeInMillimeters = CGSize(width: mmW, height: mmH)
        c.modeSizes = [NSValue(size: CGSize(width: Double(w / 2), height: Double(h / 2)))]
        return c
    }

    let handle: WDVirtualDisplayHandle
    do {
        handle = try WDVirtualDisplayHandle.create(with: makeProbeConfig(w: 1200, h: 1000))
    } catch {
        fail("create failed: \(error.localizedDescription)", code: 3)
    }
    Thread.sleep(forTimeInterval: 0.4)
    let id = handle.displayID
    print("created probe display id=\(id) at initial 1200x1000 (maxPixelsHint=3000)")

    let targets: [(String, UInt32, UInt32)] = [
        ("div4 1344x1128 (672x564 pt)", 1344, 1128),
        ("div4 1440x1080 (720x540 pt)", 1440, 1080),
        ("div4 1600x1200 (800x600 pt)", 1600, 1200),
        ("div4 1600x960 (800x480 pt)", 1600, 960),
        ("div4 1280x1600 (640x800 pt)", 1280, 1600),
        ("div4 1668x2388 (834x1194 pt)", 1668, 2388),
        ("div4 2388x1668 (1194x834 pt)", 2388, 1668),
    ]
    var allOK = true
    for (label, w, h) in targets {
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
            try handle.apply(makeProbeConfig(w: w, h: h))
            let applyMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            Thread.sleep(forTimeInterval: 0.25)
            let bounds = CGDisplayBounds(id)
            let isHiDPI = Int(bounds.width.rounded()) == Int(w / 2) && Int(bounds.height.rounded()) == Int(h / 2)
            if !isHiDPI { allOK = false }
            print(String(format: "  [%@] %@ -> apply=%.1f ms bounds=%dx%d",
                         isHiDPI ? "2x HiDPI" : "1x FALLBACK", label, applyMs, Int(bounds.width), Int(bounds.height)))
        } catch {
            allOK = false
            print("  [FAIL] \(label) -> \(error.localizedDescription)")
        }
    }
    handle.invalidate()
    Thread.sleep(forTimeInterval: 0.8)
    // A failed resize must fail the command, not only change the text.
    guard allOK else { fail("RESULT: some of the \(targets.count) resizes differed or failed", code: 1) }
    print("RESULT: all \(targets.count) in-place resizes passed at 2.0x HiDPI")
default:
    fail("unknown command \(command)", code: 64)
}
