import Foundation
import IOKit
import IOKit.ps
import WDHostCore
import WDSession
import WDTransport

/// Host side of `DevMetrics` (`--dev-metrics`): GPU load and memory, the Mac's
/// power source, and helpers for the capture and send paths.
enum HostDevMetrics {
    static func install() {
        guard let metrics = DevMetrics.shared else { return }
        Log.info("dev metrics on: \(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?.path ?? "~/Library")/Logs/WiredDisplayHost.metrics.jsonl")
        metrics.addProvider("gpu") { gpuStatistics() }
        metrics.addProvider("power") { powerSource() }
        if let trace = DevTrace.shared {
            Log.info("dev trace on: \(DevTrace.defaultFolderPath)")
            TraceObservers.start(trace)
        }
    }

    /// The `meta` facts known when a session starts (DevTrace).
    static func traceMeta(transport: ActiveTransportKind) -> [String: Any] {
        let info = Bundle.main.infoDictionary
        let facts: [String: Any] = ["app_version": info?["CFBundleShortVersionString"] as? String ?? NSNull(),
                "build": info?["CFBundleVersion"] as? String ?? NSNull(),
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "model": MacSpeakerProfile.currentMacModelIdentifier(),
                "transport": transport == .usb ? "usb" : "wifi",
                "thermal": ProcessInfo.processInfo.thermalState.rawValue]
        return facts.merging(powerSource()) { first, _ in first }
    }

    /// `ac` (on AC power) and `batt` (internal battery percent, null without one).
    static func powerSource() -> [String: Any] {
        var out: [String: Any] = ["ac": NSNull(), "batt": NSNull(),
                                  "lpm": ProcessInfo.processInfo.isLowPowerModeEnabled]
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return out }
        if let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            out["ac"] = providing == kIOPMACPowerKey
        }
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            out["batt"] = Int((Double(current) / Double(maximum) * 100).rounded())
        }
        return out
    }

    /// Power source, Low Power Mode, thermal state and memory pressure changes as
    /// DevTrace events. Started only while the trace is on.
    enum TraceObservers {
        nonisolated(unsafe) private static var tokens: [NSObjectProtocol] = []
        nonisolated(unsafe) private static var memory: DispatchSourceMemoryPressure?
        nonisolated(unsafe) private static var lastPower: [String: Any] = [:]

        static func start(_ trace: DevTrace) {
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                                             object: nil, queue: .main) { _ in
                trace.event("power_source", reason: "low_power_mode", fields: powerSource())
            })
            tokens.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                             object: nil, queue: .main) { _ in
                trace.event("thermal", to: "\(ProcessInfo.processInfo.thermalState.rawValue)")
            })
            let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
            pressure.setEventHandler { [weak pressure] in
                guard let pressure else { return }
                let level = pressure.data.contains(.critical) ? "critical" : pressure.data.contains(.warning) ? "warning" : "normal"
                trace.event("memory_pressure", to: level)
            }
            pressure.resume()
            memory = pressure
            lastPower = powerSource()
            // Power source changes (AC <-> battery, battery level) on the main run loop.
            if let source = IOPSNotificationCreateRunLoopSource({ _ in
                guard let trace = DevTrace.shared else { return }
                let now = HostDevMetrics.powerSource()
                let old = TraceObservers.lastPower
                TraceObservers.lastPower = now
                if "\(old["ac"] ?? "")" != "\(now["ac"] ?? "")" {
                    trace.event("power_source", from: "\(old["ac"] ?? "nil")", to: "\(now["ac"] ?? "nil")", reason: "ac",
                                fields: now)
                }
            }, nil)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            }
        }
    }

    /// Frames delivered by ScreenCaptureKit and the gap between them.
    final class Cadence: @unchecked Sendable {
        private let lock = NSLock()
        private var last: UInt64 = 0
        private let interval: String, frames: String

        init(interval: String, frames: String) {
            self.interval = interval
            self.frames = frames
        }

        func tick(_ metrics: DevMetrics) {
            let now = DevMetrics.now()
            let previous = lock.withLock { () -> UInt64 in
                defer { last = now }
                return last
            }
            metrics.count(frames)
            // A gap over 1 s is an idle screen, not a slow capture.
            if previous > 0, now &- previous < 1_000_000_000 {
                metrics.sample(interval, from: previous, to: now)
            }
        }
    }

    static func videoSent(_ result: FramedSocket.VideoResult, bytes: Int, queued: Int, metrics: DevMetrics) {
        switch result {
        case .queued: metrics.count("tx.video_accepted")
        case .needKeyframe: metrics.count("tx.video_need_keyframe")
        case .closed: metrics.count("tx.video_after_close")
        }
        metrics.gauge("tx.video_queue_depth", Double(queued))
    }

    /// Device, renderer and tiler utilization and in-use GPU memory from the
    /// IOAccelerator registry entry (Apple silicon and AMD report these keys).
    static func gpuStatistics() -> [String: Any] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }
        var out: [String: Any] = [:]
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
            guard out.isEmpty,
                  let value = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue(),
                  let stats = value as? [String: Any] else { continue }
            let keys = ["Device Utilization %": "util_pct", "Renderer Utilization %": "renderer_pct",
                        "Tiler Utilization %": "tiler_pct"]
            for (source, target) in keys { if let number = stats[source] as? NSNumber { out[target] = number.intValue } }
            if let bytes = (stats["In use system memory"] ?? stats["inUseVidMemoryBytes"]) as? NSNumber {
                out["mem_mb"] = bytes.int64Value / 1_048_576
            }
        }
        return out
    }
}
