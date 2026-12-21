import Darwin
import Foundation

/// Development metrics: one JSON line per second on each side, in a file of its own.
///
/// - Host: `~/Library/Logs/WiredDisplayHost.metrics.jsonl`.
/// - iPad: `Documents/client.metrics.jsonl` (pull it with `scripts/metrics-report.py --pull`).
///
/// Off unless one of these, first match wins:
/// 1. `--dev-metrics` (host launch argument);
/// 2. user default `WDDevMetrics` (`-WDDevMetrics YES/NO` as launch argument);
/// 3. the marker file next to the metrics file (`WiredDisplayHost.metrics.on`,
///    iPad `Documents/client.metrics.on`). It survives rebuilds and app updates,
///    so the owner's Mac and iPad keep metrics in every build (P-065). The
///    install scripts put it there; release builds for others never have it;
/// 4. a Debug build.
/// Never in unit tests. When off, `shared` is nil and every call site costs one nil check.
///
/// Line types (`"type"`):
/// - `snapshot`: per-second window with `samples` (n, mean, p50, p95, p99, max),
///   `counts`, `gauges` (last, min, max), `ctx` (session facts) and `sys`
///   (CPU, memory, thermal state, Low Power Mode, plus each side's providers).
/// - `frame`: one sampled video frame (`DevMetrics.isFrameSampled`). Both sides pick
///   the same frames because they decide from the host send timestamp, which the
///   frame header carries (`host_ts`), so the report can join them.
/// - `event`: something that happened once (session start/end, keyframe request,
///   decoder stall, lane switch).
public final class DevMetrics: @unchecked Sendable {
    /// Nil when development metrics are off.
    public static let shared: DevMetrics? = {
        guard isEnabled, let url = defaultURL else { return nil }
        return DevMetrics(side: defaultSide, writer: JSONLWriter(url: url, maxBytes: maxFileBytes), interval: 1)
    }()

    public static var isEnabled: Bool {
        // Not in unit tests: transport tests would write into the real host file.
        if isUnitTest { return false }
        if CommandLine.arguments.contains("--dev-metrics") { return true }
        if UserDefaults.standard.object(forKey: "WDDevMetrics") != nil {
            return UserDefaults.standard.bool(forKey: "WDDevMetrics")
        }
        if let marker = markerURL, FileManager.default.fileExists(atPath: marker.path) { return true }
        if Bundle.main.object(forInfoDictionaryKey: "WDDevMetricsDefault") as? Bool == true { return true }
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static var isUnitTest: Bool {
        let info = ProcessInfo.processInfo
        return info.environment["XCTestConfigurationFilePath"] != nil || info.processName == "xctest"
            || info.processName.hasSuffix("PackageTests")
    }

    /// `<name>.metrics.on` next to `<name>.metrics.jsonl`.
    public static var markerURL: URL? {
        defaultURL.map { $0.deletingPathExtension().appendingPathExtension("on") }
    }

    /// Past this size the file becomes `*.old.jsonl` and a new one starts. The iPad's
    /// file stays under 10 MB: `devicectl device copy from` stops there without an error.
    #if os(macOS)
    public static let maxFileBytes: UInt64 = 20 * 1024 * 1024
    #else
    public static let maxFileBytes: UInt64 = 8 * 1024 * 1024
    #endif

    /// One frame in `frameSampleEvery` gets a `frame` line on both sides (~2 per second at 60 Hz).
    public static let frameSampleEvery: UInt64 = 30

    /// Decided from the host send timestamp in microseconds (the clock moves in
    /// 41.67 ns steps on Apple silicon, see `FrameSampling`), hashed so a steady
    /// frame period cannot line up with the modulus.
    public static func isFrameSampled(_ hostTimestampNanos: UInt64) -> Bool {
        (((hostTimestampNanos / 1_000) &* 0x9E37_79B9_7F4A_7C15) >> 40) % frameSampleEvery == 0
    }

    #if os(macOS)
    static let defaultSide = "host"
    public static var metricsFileURL: URL? { defaultURL }
    static var defaultURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/WiredDisplayHost.metrics.jsonl")
    }
    #else
    static let defaultSide = "client"
    static var defaultURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("client.metrics.jsonl")
    }
    #endif

    public let side: String
    private let writer: JSONLWriter
    private let lock = NSLock()
    private var samples: [String: SampleWindow] = [:]
    private var counts: [String: Int] = [:]
    private var gauges: [String: Gauge] = [:]
    private var context: [String: Any] = [:]
    private var providers: [(String, @Sendable () -> [String: Any])] = []
    private var sessionID: String?
    private var windowStart: UInt64
    private var process = ProcessSampler() // guarded by processLock
    private let processLock = NSLock()
    private var timer: DispatchSourceTimer?
    /// Peer clock minus local clock (CLOCK_UPTIME_RAW nanoseconds). The iPad sets it
    /// from the host's pings so it can express its own times on the host clock.
    private var peerOffset: Int64?

    init(side: String, writer: JSONLWriter, interval: TimeInterval?) {
        self.side = side
        self.writer = writer
        windowStart = Self.now()
        writer.write(["type": "start", "side": side, "pid": Int(getpid()),
                      "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
                      "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                      "os": ProcessInfo.processInfo.operatingSystemVersionString,
                      "cpus": ProcessInfo.processInfo.activeProcessorCount,
                      "mono_ns": windowStart, "t": Self.wallClock()])
        if let interval {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "wireddisplay.devmetrics", qos: .utility))
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
            timer.setEventHandler { [weak self] in self?.flush() }
            timer.resume()
            self.timer = timer
        }
    }

    deinit { timer?.cancel() }

    public static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    // MARK: Recording (any thread)

    /// A value for the window's distribution, usually milliseconds.
    public func sample(_ name: String, _ value: Double) {
        guard value.isFinite else { return }
        lock.lock()
        samples[name, default: SampleWindow()].add(value)
        lock.unlock()
    }

    /// Milliseconds between two CLOCK_UPTIME_RAW readings.
    public func sample(_ name: String, from start: UInt64, to end: UInt64) {
        guard end >= start else { return }
        sample(name, Double(end - start) / 1e6)
    }

    public func count(_ name: String, _ amount: Int = 1) {
        lock.lock()
        counts[name, default: 0] += amount
        lock.unlock()
    }

    public func gauge(_ name: String, _ value: Double) {
        guard value.isFinite else { return }
        lock.lock()
        gauges[name, default: Gauge()].set(value)
        lock.unlock()
    }

    /// A session fact repeated in every snapshot (codec, size, fps, transport). Nil removes it.
    public func setContext(_ key: String, _ value: Any?) {
        lock.lock()
        context[key] = value
        lock.unlock()
    }

    /// Extra `sys` fields read once per snapshot on the metrics queue.
    public func addProvider(_ name: String, _ provider: @escaping @Sendable () -> [String: Any]) {
        lock.lock()
        providers.append((name, provider))
        lock.unlock()
    }

    public var peerClockOffsetNanos: Int64? {
        get { lock.withLock { peerOffset } }
        set { lock.withLock { peerOffset = newValue } }
    }

    /// Local CLOCK_UPTIME_RAW nanoseconds expressed on the peer's clock.
    public func onPeerClock(_ localNanos: UInt64) -> Int64? {
        guard let offset = peerClockOffsetNanos else { return nil }
        return Int64(bitPattern: localNanos) &+ offset
    }

    /// Starts a session: writes an event and tags later lines with `id` (hex).
    public func beginSession(_ id: UInt64, _ fields: [String: Any] = [:]) {
        let hex = String(format: "%016llx", id)
        lock.withLock {
            sessionID = hex
            context = [:]
            peerOffset = nil
        }
        event("session-start", fields)
    }

    /// Writes the current window first so the session's last second is kept.
    public func endSession(_ fields: [String: Any] = [:]) {
        flush()
        event("session-end", fields)
        lock.withLock { sessionID = nil; context = [:]; peerOffset = nil }
    }

    public var currentSessionID: String? { lock.withLock { sessionID } }

    public func event(_ name: String, _ fields: [String: Any] = [:]) {
        var line = fields
        line["type"] = "event"
        line["name"] = name
        stamp(&line)
        writer.write(line)
    }

    /// A sampled frame; `hostTimestampNanos` is the frame header timestamp.
    public func frame(hostTimestampNanos: UInt64, _ fields: [String: Any]) {
        var line = fields
        line["type"] = "frame"
        line["host_ts"] = hostTimestampNanos
        stamp(&line)
        writer.write(line)
    }

    private func stamp(_ line: inout [String: Any]) {
        line["side"] = side
        line["mono_ns"] = Self.now()
        line["t"] = Self.wallClock()
        if let session = currentSessionID { line["session"] = session }
    }

    // MARK: Snapshot

    /// Closes the current window and writes it. Called by the timer every second.
    public func flush() {
        writer.write(snapshot(now: Self.now()))
    }

    /// Closes the current window and returns its line (tested directly).
    func snapshot(now: UInt64) -> [String: Any] {
        let taken: (samples: [String: SampleWindow], counts: [String: Int], gauges: [String: Gauge],
                    context: [String: Any], providers: [(String, @Sendable () -> [String: Any])],
                    session: String?, start: UInt64, offset: Int64?) = lock.withLock {
            let result = (samples, counts, gauges, context, providers, sessionID, windowStart, peerOffset)
            samples = [:]; counts = [:]; gauges = [:]
            windowStart = now
            return result
        }
        let window = Double(now &- taken.start) / 1e9
        var line: [String: Any] = ["type": "snapshot", "side": side, "mono_ns": now, "t": Self.wallClock(),
                                   "window_s": (window * 1000).rounded() / 1000]
        if let session = taken.session { line["session"] = session }
        if !taken.samples.isEmpty { line["samples"] = taken.samples.mapValues { $0.summary() } }
        if !taken.counts.isEmpty { line["counts"] = taken.counts }
        if !taken.gauges.isEmpty { line["gauges"] = taken.gauges.mapValues { $0.summary() } }
        var ctx = taken.context
        if let offset = taken.offset { ctx["peer_offset_ns"] = offset }
        if !ctx.isEmpty { line["ctx"] = ctx }
        var sys = processLock.withLock { process.sample(now: now) }
        for (name, provider) in taken.providers {
            for (key, value) in provider() { sys[name.isEmpty ? key : "\(name).\(key)"] = value }
        }
        line["sys"] = sys
        return line
    }

    static func wallClock() -> String {
        var tv = timeval()
        gettimeofday(&tv, nil)
        var time = tv.tv_sec
        var parts = tm()
        localtime_r(&time, &parts)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d",
                      parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
                      parts.tm_hour, parts.tm_min, parts.tm_sec, Int(tv.tv_usec / 1000))
    }
}

/// Values of one metric in one window. Capacity is fixed after the first window,
/// so steady-state recording does not allocate. Past `capacity` values the
/// percentiles come from the latest `capacity`; count, mean and max stay exact.
struct SampleWindow {
    static let capacity = 1024
    private(set) var values: [Double] = []
    private(set) var count = 0
    private var sum = 0.0
    private var maximum = -Double.infinity

    mutating func add(_ value: Double) {
        if values.count < Self.capacity {
            if values.capacity == 0 { values.reserveCapacity(128) }
            values.append(value)
        } else {
            values[count % Self.capacity] = value
        }
        count += 1
        sum += value
        maximum = max(maximum, value)
    }

    func summary() -> [String: Any] {
        guard count > 0 else { return ["n": 0] }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double {
            let index = min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.down)))
            return Self.round(sorted[index])
        }
        return ["n": count, "mean": Self.round(sum / Double(count)), "p50": percentile(0.5),
                "p95": percentile(0.95), "p99": percentile(0.99), "max": Self.round(maximum)]
    }

    static func round(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}

struct Gauge {
    private var last = 0.0, low = Double.infinity, high = -Double.infinity

    mutating func set(_ value: Double) {
        last = value
        low = min(low, value)
        high = max(high, value)
    }

    func summary() -> [String: Any] {
        ["last": SampleWindow.round(last), "min": SampleWindow.round(low), "max": SampleWindow.round(high)]
    }
}

/// This process's CPU share, memory footprint, thread count, thermal state and
/// Low Power Mode, for the `sys` part of a snapshot.
struct ProcessSampler {
    private var lastCPU: Double?
    private var lastWall: UInt64 = 0

    mutating func sample(now: UInt64) -> [String: Any] {
        var out: [String: Any] = [:]
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            if let lastCPU, now > lastWall {
                // 100 = one core fully busy.
                out["cpu_pct"] = SampleWindow.round((cpu - lastCPU) / (Double(now - lastWall) / 1e9) * 100)
            }
            lastCPU = cpu
            lastWall = now
        }
        var info = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
            }
        }
        if status == KERN_SUCCESS { out["mem_mb"] = SampleWindow.round(Double(info.phys_footprint) / 1_048_576) }
        var threads: thread_act_array_t?
        var threadCount = mach_msg_type_number_t(0)
        if task_threads(mach_task_self_, &threads, &threadCount) == KERN_SUCCESS, let threads {
            out["threads"] = Int(threadCount)
            for index in 0..<Int(threadCount) { mach_port_deallocate(mach_task_self_, threads[index]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)),
                          vm_size_t(Int(threadCount) * MemoryLayout<thread_act_t>.stride))
        }
        out["thermal"] = Self.thermalName(ProcessInfo.processInfo.thermalState)
        out["low_power"] = ProcessInfo.processInfo.isLowPowerModeEnabled
        return out
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

/// Appends JSON lines on its own queue and rotates past `maxBytes`
/// (`name.jsonl` -> `name.old.jsonl`, keeping one previous file).
final class JSONLWriter: @unchecked Sendable {
    let url: URL
    private let maxBytes: UInt64
    private let queue = DispatchQueue(label: "wireddisplay.devmetrics.write", qos: .utility)
    private var handle: FileHandle?
    private var written: UInt64 = 0

    init(url: URL, maxBytes: UInt64) {
        self.url = url
        self.maxBytes = maxBytes
        queue.sync { open() }
    }

    var oldURL: URL { url.deletingPathExtension().appendingPathExtension("old.jsonl") }

    private func open() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        written = (try? handle?.seekToEnd()) ?? 0
    }

    func write(_ object: [String: Any]) {
        let object = Self.compact(object) as? [String: Any] ?? object
        guard JSONSerialization.isValidJSONObject(object),
              var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        let data = line
        queue.async { [self] in
            if written + UInt64(data.count) > maxBytes {
                try? handle?.close()
                try? FileManager.default.removeItem(at: oldURL)
                try? FileManager.default.moveItem(at: url, to: oldURL)
                open()
            }
            try? handle?.write(contentsOf: data)
            written += UInt64(data.count)
        }
    }

    /// Doubles to at most 3 decimals: JSONSerialization prints 665.338 as 665.33799999999997.
    static func compact(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]: return dictionary.mapValues(compact)
        case let array as [Any]: return array.map(compact)
        case let number as Double where number.isFinite && number != number.rounded():
            return NSDecimalNumber(string: String(format: "%.3f", number), locale: Locale(identifier: "en_US_POSIX"))
        default: return value
        }
    }

    /// Waits for queued lines (tests).
    func drain() { queue.sync {} }
}
