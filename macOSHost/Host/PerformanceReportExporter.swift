import AppKit
import Foundation
import UniformTypeIdentifiers
import WDHostCore
import WDSession

/// Packages sanitized performance telemetry (`DevMetrics` + latest `DevTrace` parts +
/// a human-readable `summary.txt`) into a single `.zip` archive for sharing in bug reports
/// and performance discussions. Never includes screen pixels, window titles, filenames,
/// clipboard contents, keystrokes, hostnames, or user names.
enum PerformanceReportExporter {
    enum ExportError: LocalizedError {
        case archiveFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .archiveFailed(let status):
                return "Could not create report archive (ditto exited \(status))."
            }
        }
    }

    /// Maximum bytes copied from `WiredDisplayHost.metrics.jsonl` (tail-trimmed on a line boundary).
    private static let maxMetricsBytes: Int = 8 * 1024 * 1024
    /// Maximum recent `DevTrace` part files (`trace-*.jsonl`, <= 8 MB each) included in the archive.
    private static let maxTraceParts: Int = 2

    @MainActor
    static func exportInteractive(summaryText: String, completion: @escaping @MainActor (Result<URL?, Error>) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Share Performance Report"
        panel.message = "Saves a sanitized .zip containing frame timing metrics and system specs (no screen content, window titles, or personal files)."
        panel.prompt = "Save Report"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "WiredDisplay-Report-\(timestampString()).zip"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser

        let response = panel.runModal()
        guard response == .OK, let destination = panel.url else {
            completion(.success(nil))
            return
        }

        let summary = summaryText
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try buildArchive(summaryText: summary, destinationZip: destination)
                Task { @MainActor in
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                    completion(.success(destination))
                }
            } catch {
                Task { @MainActor in
                    completion(.failure(error))
                }
            }
        }
    }

    static func buildSummaryText(snapshot: PanelSnapshot) -> String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? snapshot.version
        let buildNumber = info?["CFBundleVersion"] as? String ?? "?"
        let power = HostDevMetrics.powerSource()
        let acText: String = {
            if let ac = power["ac"] as? Bool { return ac ? "AC Power" : "Battery" }
            return "Unknown"
        }()
        let battText = (power["batt"] as? Int).map { "\($0)%" } ?? "n/a"
        let lpmText = (power["lpm"] as? Bool == true) ? "On" : "Off"
        let thermalText: String = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
        let metricsActive = DevMetrics.shared != nil
        let traceActive = DevTrace.shared != nil

        let lines: [String] = [
            "WiredDisplay Performance Report",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "Version: \(shortVersion) (build \(buildNumber))",
            "Mac Model: \(MacSpeakerProfile.currentMacModelIdentifier())",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "CPU Cores: \(ProcessInfo.processInfo.activeProcessorCount)",
            "Thermal State: \(thermalText)",
            "Power: \(acText) (Battery: \(battText), Low Power Mode: \(lpmText))",
            "Telemetry: metrics=\(metricsActive ? "on" : "off"), trace=\(traceActive ? "on" : "off")",
            "",
            "Live Session Snapshot:",
            "  State: \(snapshot.diagnosticStateText)",
            "  Transport: \(snapshot.transportLabel ?? "n/a")\(snapshot.transportDetail.map { " (\($0))" } ?? "")",
            "  Display: \(snapshot.looksLike ?? "n/a") (\(snapshot.pixels ?? "n/a"))",
            "  Encoding: \(snapshot.encoding ?? "n/a")",
            String(format: "  Performance: %.1f fps · encode p50 %.1f ms · RTT %@ · drops %d",
                   snapshot.liveFPS,
                   snapshot.liveEncodeP50Ms,
                   snapshot.liveRTTMs.map { String(format: "%.1f ms", $0) } ?? "n/a",
                   snapshot.videoDropped),
            snapshot.iPadBatteryLevel.map { "  iPad Battery: \($0)%\(snapshot.iPadBatteryCharging ? " (Charging)" : "")" } ?? "  iPad Battery: n/a",
            "",
            "Privacy: Contains frame timing metrics and hardware/display specs only.",
            "No screen pixels, window titles, app/file names, clipboard text, or keystrokes are included."
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static func buildArchive(summaryText: String, destinationZip: URL,
                             metricsURL: URL? = DevMetrics.metricsFileURL,
                             traceFolder: URL? = DevTrace.traceFolderURL) throws {
        DevMetrics.shared?.flush()
        DevTrace.shared?.flushNow()

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("wd-report-\(UUID().uuidString)", isDirectory: true)
        let folderName = destinationZip.deletingPathExtension().lastPathComponent
        let stageDir = tempRoot.appendingPathComponent(folderName.isEmpty ? "WiredDisplay-Report" : folderName, isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try summaryText.write(to: stageDir.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)

        if let metricsURL, fm.fileExists(atPath: metricsURL.path) {
            try copyTailJSONL(from: metricsURL, to: stageDir.appendingPathComponent("WiredDisplayHost.metrics.jsonl"),
                              maxBytes: maxMetricsBytes)
        }

        if let traceFolder, fm.fileExists(atPath: traceFolder.path) {
            let candidates = (try? fm.contentsOfDirectory(at: traceFolder,
                                                          includingPropertiesForKeys: [.contentModificationDateKey],
                                                          options: [.skipsHiddenFiles])) ?? []
            let traceFiles = candidates
                .filter { $0.lastPathComponent.hasPrefix("trace-") && $0.pathExtension == "jsonl" }
                .sorted { lhs, rhs in
                    let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return d1 > d2
                }
                .prefix(maxTraceParts)
            if !traceFiles.isEmpty {
                let traceDest = stageDir.appendingPathComponent("trace", isDirectory: true)
                try fm.createDirectory(at: traceDest, withIntermediateDirectories: true)
                for file in traceFiles {
                    try fm.copyItem(at: file, to: traceDest.appendingPathComponent(file.lastPathComponent))
                }
            }
        }

        if fm.fileExists(atPath: destinationZip.path) {
            try fm.removeItem(at: destinationZip)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", stageDir.path, destinationZip.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ExportError.archiveFailed(proc.terminationStatus)
        }
    }

    private static func copyTailJSONL(from source: URL, to destination: URL, maxBytes: Int) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let fileSize = (attrs[.size] as? Int) ?? 0
        if fileSize <= maxBytes {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(fileSize - maxBytes))
        var data = handle.readDataToEndOfFile()
        if let newlineIdx = data.firstIndex(of: 0x0A), newlineIdx + 1 < data.count {
            data = data.subdata(in: (newlineIdx + 1)..<data.count)
        }
        try data.write(to: destination, options: .atomic)
    }

    private static func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
