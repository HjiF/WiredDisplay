import Foundation
import os
import UIKit
import WDSession

/// Appends to Documents/client.log (pulled from the Mac with
/// `devicectl device copy from --domain-type appDataContainer`) and NSLog.
/// Console capture over devicectl proved unreliable for diagnosis.
enum ClientLog {
    private static let queue = DispatchQueue(label: "wireddisplay.client.log")
    nonisolated(unsafe) private static var handle: FileHandle? = {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("client.log") else { return nil }
        // Past 2 MB the log moves to client.old.log, so the previous run stays readable.
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 2_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("client.old.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }()
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func write(_ message: String) {
        NSLog("WiredDisplay: %@", message)
        let date = Date()
        queue.async {
            let line = "\(stamp.string(from: date)) \(message)\n"
            try? handle?.write(contentsOf: Data(line.utf8))
        }
    }
}

/// iPad side of `DevMetrics` (`-WDDevMetrics YES`, on in Debug builds): battery,
/// screen brightness, refresh rate and app state, cached on the main thread
/// every 2 s because UIKit is main-thread only and the snapshot runs elsewhere.
@MainActor
enum ClientDevMetrics {
    nonisolated private static let cache = OSAllocatedUnfairLock<[String: Any]>(uncheckedState: [:])
    private static var timer: Timer?

    static func install() {
        guard let metrics = DevMetrics.shared, timer == nil else { return }
        ClientLog.write("dev metrics on: Documents/client.metrics.jsonl")
        metrics.addProvider("ipad") { cache.withLockUnchecked { $0 } }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { refresh() }
        }
        if let trace = DevTrace.shared {
            ClientLog.write("dev trace on: Documents/trace")
            observeForTrace(trace)
        }
    }

    private static var traceObservers: [NSObjectProtocol] = []

    /// Battery state, Low Power Mode and thermal changes as DevTrace events.
    private static func observeForTrace(_ trace: DevTrace) {
        let center = NotificationCenter.default
        traceObservers.append(center.addObserver(forName: UIDevice.batteryStateDidChangeNotification,
                                                 object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let device = UIDevice.current
                let charging = device.batteryState == .charging || device.batteryState == .full
                trace.event("power_source", to: charging ? "ac" : "battery", reason: "battery_state",
                            fields: ["batt": device.batteryLevel >= 0 ? Int((device.batteryLevel * 100).rounded()) : -1])
            }
        })
        traceObservers.append(center.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                                                 object: nil, queue: .main) { _ in
            trace.event("power_source", to: ProcessInfo.processInfo.isLowPowerModeEnabled ? "lpm_on" : "lpm_off",
                        reason: "low_power_mode")
        })
        traceObservers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                 object: nil, queue: .main) { _ in
            trace.event("thermal", to: "\(ProcessInfo.processInfo.thermalState.rawValue)")
        })
    }

    private static func refresh() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        var values: [String: Any] = [
            "battery_pct": device.batteryLevel >= 0 ? Int((device.batteryLevel * 100).rounded()) : -1,
            "charging": device.batteryState == .charging || device.batteryState == .full,
            "app_state": { switch UIApplication.shared.applicationState {
                case .active: return "active"
                case .inactive: return "inactive"
                case .background: return "background"
                @unknown default: return "unknown"
            } }(),
        ]
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if let screen = scene?.screen {
            values["brightness"] = (Double(screen.brightness) * 100).rounded() / 100
            values["max_fps"] = screen.maximumFramesPerSecond
        }
        cache.withLockUnchecked { $0 = values }
    }
}
