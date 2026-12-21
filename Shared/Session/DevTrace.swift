import Darwin
import Foundation
import os
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Development trace: one record per video frame on each side (TELEMETRY_P0_PLAN v4.1).
///
/// - Host: `~/Library/Logs/WiredDisplayHost.trace/`, iPad: `Documents/trace/`.
/// - Files: `trace-<yyyyMMdd-HHmmss>-<sid>-<part>.jsonl`, at most 8 MB each, so
///   `devicectl device copy from` always gets a whole file.
/// - On whenever `DevMetrics` is on, unless `WDDevTrace NO` (user default or
///   `-WDDevTrace NO`) or the host's `--dev-trace off`.
/// - Storage is capped (owner decision P-066, `Budget`): the folder never grows past
///   4 GB on the Mac and 3 GB on the iPad, parts older than 14 days are deleted, and
///   the trace pauses while the volume runs low on free space.
///
/// Hot path: `record`, `open` and `fill` copy a fixed-size struct under a lock and
/// never allocate. JSON is built once a second on a utility queue.
///
/// Line types: `meta` (first line of every part), `f` (frame: host or iPad, see the
/// part's `meta.dev`), `w` (host: the transport finished writing a frame), `ev`.
/// Times are `CLOCK_UPTIME_RAW` nanoseconds of the side that wrote them.
public final class DevTrace: @unchecked Sendable {
    /// Nil when the trace is off.
    public static let shared: DevTrace? = {
        guard isEnabled, let folder = defaultFolder else { return nil }
        let trace = DevTrace(side: DevMetrics.defaultSide,
                             store: TraceStore(folder: folder, budget: .default, freeSpace: TraceStore.volumeFreeSpace),
                             interval: 1)
        DevMetrics.shared?.addProvider("trace") { [weak trace] in trace?.status() ?? [:] }
        return trace
    }()

    public static var isEnabled: Bool {
        guard DevMetrics.isEnabled else { return false }
        return !switchedOff(arguments: CommandLine.arguments, defaults: .standard)
    }

    /// `--dev-trace off` (host) or the `WDDevTrace` default set to NO.
    static func switchedOff(arguments: [String], defaults: UserDefaults) -> Bool {
        if let index = arguments.firstIndex(of: "--dev-trace"), index + 1 < arguments.count,
           ["off", "no", "0"].contains(arguments[index + 1].lowercased()) { return true }
        if defaults.object(forKey: "WDDevTrace") != nil { return !defaults.bool(forKey: "WDDevTrace") }
        return false
    }

    public static var defaultFolderPath: String { defaultFolder?.path ?? "?" }
    public static var traceFolderURL: URL? { defaultFolder }

    static var defaultFolder: URL? {
        #if os(macOS)
        DevMetrics.defaultURL?.deletingLastPathComponent().appendingPathComponent("WiredDisplayHost.trace", isDirectory: true)
        #else
        DevMetrics.defaultURL?.deletingLastPathComponent().appendingPathComponent("trace", isDirectory: true)
        #endif
    }

    /// Records the ring holds between two flushes (about 34 s of host frames at 120 Hz).
    static let ringCapacity = 8192
    /// Frames being completed at the same time (`open`/`fill`).
    static let slotCount = 256
    /// A frame still open after this is written as it is (iPad: `shown = false`).
    static let openTimeoutNanos: UInt64 = 2_000_000_000
    /// One `record`/`open`/`fill` call in this many is timed (`trace.record_ns`).
    static let costSampleEvery = 64
    /// Events waiting for the writer; more are counted as dropped.
    static let maxEvents = 1024

    public let side: String
    private let store: TraceStore
    private let queue = DispatchQueue(label: "wireddisplay.devtrace.write", qos: .utility)
    private var timer: DispatchSourceTimer?

    private struct Slot: Sendable {
        var used = false
        var opened: UInt64 = 0
        var needs: TraceFrame.Steps = []
        var done: TraceFrame.Steps = []
        var frame = TraceFrame(kind: .client)
    }

    private struct State: @unchecked Sendable {
        var ring: UnsafeMutablePointer<TraceFrame>
        var count = 0
        var dropped = 0
        var slots: [Slot]
        var events: [[String: Any]] = []
        var calls = 0
        var session: UInt64?
        var meta: [String: Any] = [:]
    }
    private let state: OSAllocatedUnfairLock<State>
    /// Writer-queue only.
    private let drained: UnsafeMutablePointer<TraceFrame>
    private var line: [UInt8] = []
    private var totalDropped = 0
    private var totalBytes: UInt64 = 0
    /// Swapped with `State.events` at each flush (writer queue only).
    private var spareEvents: [[String: Any]] = []

    init(side: String, store: TraceStore, interval: TimeInterval?) {
        self.side = side
        self.store = store
        let ring = UnsafeMutablePointer<TraceFrame>.allocate(capacity: Self.ringCapacity)
        ring.initialize(repeating: TraceFrame(kind: .client), count: Self.ringCapacity)
        drained = UnsafeMutablePointer<TraceFrame>.allocate(capacity: Self.ringCapacity)
        drained.initialize(repeating: TraceFrame(kind: .client), count: Self.ringCapacity)
        state = OSAllocatedUnfairLock(uncheckedState: State(ring: ring, slots: Array(repeating: Slot(), count: Self.slotCount)))
        line.reserveCapacity(1024)
        spareEvents.reserveCapacity(Self.maxEvents)
        state.withLockUnchecked { $0.events.reserveCapacity(Self.maxEvents) }
        if let interval {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.flushOnQueue() }
            timer.resume()
            self.timer = timer
        }
    }

    deinit {
        timer?.cancel()
        state.withLockUnchecked { $0.ring.deallocate() }
        drained.deallocate()
    }

    // MARK: Recording (any thread, no allocation)

    /// A finished frame record (`w`, or a host frame dropped before it got a wire timestamp).
    public func record(_ frame: TraceFrame) {
        let start = DevMetrics.now()
        let timed = state.withLockUnchecked { s -> Bool in
            guard s.session != nil else { return false }
            Self.append(frame, to: &s)
            return Self.tick(&s)
        }
        if timed { noteCost(since: start) }
    }

    /// Starts a frame that later calls complete with `fill`. The record is written once
    /// every step in `needs` is done, on a `fill(finish: true)`, or after 2 s.
    public func open(_ frame: TraceFrame, needs: TraceFrame.Steps) {
        let start = DevMetrics.now()
        let timed = state.withLockUnchecked { s -> Bool in
            guard s.session != nil else { return false }
            let index: Int
            if let free = s.slots.firstIndex(where: { !$0.used }) {
                index = free
            } else {
                // Full: the oldest open frame goes out as evicted.
                var oldest = 0
                for i in 1..<s.slots.count where s.slots[i].opened < s.slots[oldest].opened { oldest = i }
                var evicted = s.slots[oldest].frame
                if evicted.drop == .none { evicted.drop = .evicted }
                Self.append(evicted, to: &s)
                index = oldest
            }
            s.slots[index] = Slot(used: true, opened: start, needs: needs, done: [], frame: frame)
            return Self.tick(&s)
        }
        if timed { noteCost(since: start) }
    }

    /// Adds to an open frame. Nothing happens when no such frame is open.
    public func fill(_ kind: TraceFrame.Kind, wts: Int64, done step: TraceFrame.Steps = [], finish: Bool = false,
                     _ body: (inout TraceFrame) -> Void) {
        let start = DevMetrics.now()
        let timed = state.withLockUnchecked { s -> Bool in
            guard let i = s.slots.firstIndex(where: { $0.used && $0.frame.wts == wts && $0.frame.kind == kind }) else {
                return false
            }
            body(&s.slots[i].frame)
            s.slots[i].done.formUnion(step)
            if finish || s.slots[i].done.isSuperset(of: s.slots[i].needs) {
                Self.append(s.slots[i].frame, to: &s)
                s.slots[i].used = false
            }
            return Self.tick(&s)
        }
        if timed { noteCost(since: start) }
    }

    private static func append(_ frame: TraceFrame, to s: inout State) {
        if s.count < ringCapacity {
            s.ring[s.count] = frame
            s.count += 1
        } else {
            s.dropped += 1
        }
    }

    private static func tick(_ s: inout State) -> Bool {
        s.calls &+= 1
        return s.calls % costSampleEvery == 0
    }

    private func noteCost(since start: UInt64) {
        DevMetrics.shared?.sample("trace.record_ns", Double(DevMetrics.now() &- start))
    }

    // MARK: Sessions and events (rare)

    /// Opens a new part series. `meta` becomes the `meta` line of every part.
    /// One session at a time: while another session is traced this returns false and
    /// records nothing new (a second iPad is not traced; its host frames may still join
    /// the first session's records).
    @discardableResult
    public func beginSession(_ id: UInt64, meta fields: [String: Any]) -> Bool {
        let now = DevMetrics.now()
        let started = state.withLockUnchecked { s -> Bool in
            guard s.session == nil else { return false }
            s.session = id
            for i in s.slots.indices { s.slots[i].used = false }
            s.meta = fields
            s.meta["sid"] = String(format: "%016llx", id)
            s.meta["t0"] = now
            return true
        }
        guard started else { return false }
        let prefix = TraceStore.seriesPrefix(date: Date(), sessionID: id)
        queue.async { [self] in store.startSeries(prefix: prefix) }
        var check: [String: Any] = ["uptime_raw": now]
        #if canImport(QuartzCore)
        let media = CACurrentMediaTime()
        let after = DevMetrics.now()
        check["media_ns"] = Int64(media * 1e9)
        check["diff_ns"] = Int64(media * 1e9) - Int64((now + after) / 2)
        #endif
        event("session_start", fields: check.merging(["sid": String(format: "%016llx", id)]) { a, _ in a })
        event("clock_check", fields: check)
        return true
    }

    /// A session fact that changed (lane, size, fps). Written into the next part's `meta`.
    public func setMeta(_ key: String, _ value: Any?) {
        state.withLockUnchecked { $0.meta[key] = value ?? NSNull() }
    }

    /// Ends session `id` (nothing happens for any other id). Writes it out before
    /// returning, so the next session's lines never land in this series.
    public func endSession(_ id: UInt64) {
        var line: [String: Any] = ["type": "ev", "kind": "session_end", "t": DevMetrics.now()]
        line["sid"] = String(format: "%016llx", id)
        let ended = state.withLockUnchecked { s -> Bool in
            guard s.session == id else { return false }
            if s.events.count < Self.maxEvents { s.events.append(line) } else { s.dropped += 1 }
            for i in s.slots.indices where s.slots[i].used {
                Self.append(s.slots[i].frame, to: &s)
                s.slots[i].used = false
            }
            s.session = nil
            return true
        }
        guard ended else { return }
        queue.sync {
            flushOnQueue()
            store.endSeries()
        }
    }

    /// Synchronously drains buffered frames and events to disk (used before exporting a report).
    public func flushNow() {
        queue.sync { flushOnQueue() }
    }

    /// `kind` from the plan's event list; `from`/`to`/`reason` when they apply.
    public func event(_ kind: String, from: String? = nil, to: String? = nil, reason: String? = nil,
                      fields: [String: Any] = [:]) {
        var line = fields
        line["type"] = "ev"
        line["kind"] = kind
        line["t"] = DevMetrics.now()
        if let from { line["from"] = from }
        if let to { line["to"] = to }
        if let reason { line["reason"] = reason }
        state.withLockUnchecked { s in
            guard s.session != nil else { return }
            if s.events.count < Self.maxEvents { s.events.append(line) } else { s.dropped += 1 }
        }
    }

    // MARK: Writing (queue)

    /// Writes everything recorded so far (tests call it; the timer calls it every second).
    func flush() { queue.sync { flushOnQueue() } }

    private func flushOnQueue() {
        let start = DevMetrics.now()
        let (count, dropped, events, meta) = state.withLockUnchecked { s -> (Int, Int, [[String: Any]], [String: Any]) in
            // Frames open past the timeout go out as they are.
            for i in s.slots.indices where s.slots[i].used && start &- s.slots[i].opened > Self.openTimeoutNanos {
                var frame = s.slots[i].frame
                if frame.kind == .client, frame.shown == .unknown { frame.shown = .no }
                Self.append(frame, to: &s)
                s.slots[i].used = false
            }
            let n = s.count
            drained.update(from: s.ring, count: n)
            s.count = 0
            let d = s.dropped
            s.dropped = 0
            // Swap with the spare array: no copy, no allocation under the lock.
            var e = spareEvents
            swap(&e, &s.events)
            return (n, d, e, s.meta)
        }
        totalDropped += dropped
        store.tick()
        let metaLine = { [side] (part: Int) -> [UInt8] in
            var m = meta
            m["type"] = "meta"
            m["dev"] = side
            m["schema"] = 1
            m["clock"] = "uptime_raw"
            m["part"] = part
            return Self.json(m)
        }
        for event in events { store.appendLine(Self.json(event), meta: metaLine) }
        var spent = events
        spent.removeAll(keepingCapacity: true)
        spareEvents = spent
        if dropped > 0 {
            store.appendLine(Self.json(["type": "ev", "kind": "recorder_overflow", "t": start, "dropped": dropped]),
                             meta: metaLine)
        }
        for i in 0..<count {
            line.removeAll(keepingCapacity: true)
            Self.encode(drained[i], into: &line)
            store.appendLine(line, meta: metaLine)
        }
        for note in store.takeNotes() { store.appendLine(Self.json(note), meta: metaLine) }
        totalBytes = store.writtenBytes
        store.commit()
        DevMetrics.shared?.sample("trace.writer_ms", Double(DevMetrics.now() &- start) / 1e6)
    }

    /// For the DevMetrics snapshot.
    func status() -> [String: Any] {
        queue.sync {
            ["folder_mb": Double(store.folderBytes) / 1_048_576, "free_gb": store.lastFreeGB ?? NSNull(),
             "paused": store.paused, "dropped": totalDropped + store.pausedLines, "bytes": totalBytes]
        }
    }

    static func json(_ object: [String: Any]) -> [UInt8] {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return [] }
        return [UInt8](data)
    }

    // MARK: Frame lines

    static func encode(_ f: TraceFrame, into out: inout [UInt8]) {
        out.append(contentsOf: #"{"type":""#.utf8)
        out.append(contentsOf: (f.kind == .write ? "w" : "f").utf8)
        out.append(UInt8(ascii: "\""))
        field("wts", f.wts, &out)
        switch f.kind {
        case .write:
            field("d7", f.d7, &out)
        case .host:
            text("lane", f.lane.text, &out)
            flag("key", f.key, &out)
            flag("replay", f.replay, &out)
            field("bytes", f.bytes, &out)
            if f.dirtyPPM == .null { field("dirty", .null, &out) } else { fraction("dirty", f.dirtyPPM, &out) }
            field("cap_pts", f.capPTS, &out)
            field("d1", f.d1, &out); field("d2", f.d2, &out); field("d3", f.d3, &out)
            field("d4", f.d4, &out); field("d5", f.d5, &out); field("d6", f.d6, &out)
            field("qd", f.qd, &out)
            text("drop", f.drop.text, &out)
        case .client:
            field("d8", f.d8, &out)
            text("path", f.path.text, &out)
            field("d9", f.d9, &out); field("d10", f.d10, &out)
            field("dreq", f.dreq, &out); field("dacq", f.dacq, &out)
            field("d11", f.d11, &out)
            field("g0", f.g0, &out); field("g1", f.g1, &out)
            field("d13", f.d13, &out)
            switch f.shown {
            case .unknown: out.append(contentsOf: #","shown":null"#.utf8)
            case .yes: flag("shown", true, &out)
            case .no: flag("shown", false, &out)
            }
            text("drop", f.drop.text, &out)
        }
        out.append(UInt8(ascii: "}"))
    }

    private static func key(_ name: String, _ out: inout [UInt8]) {
        out.append(contentsOf: #",""#.utf8)
        out.append(contentsOf: name.utf8)
        out.append(contentsOf: #"":"#.utf8)
    }

    private static func field(_ name: String, _ value: Int64, _ out: inout [UInt8]) {
        key(name, &out)
        if value == .null { out.append(contentsOf: "null".utf8) } else { integer(value, &out) }
    }

    private static func flag(_ name: String, _ value: Bool, _ out: inout [UInt8]) {
        key(name, &out)
        out.append(contentsOf: (value ? "true" : "false").utf8)
    }

    private static func text(_ name: String, _ value: StaticString?, _ out: inout [UInt8]) {
        key(name, &out)
        guard let value else { out.append(contentsOf: "null".utf8); return }
        out.append(UInt8(ascii: "\""))
        value.withUTF8Buffer { out.append(contentsOf: $0) }
        out.append(UInt8(ascii: "\""))
    }

    /// Parts per million as a decimal fraction with six digits.
    private static func fraction(_ name: String, _ ppm: Int64, _ out: inout [UInt8]) {
        key(name, &out)
        let v = max(0, ppm)
        integer(v / 1_000_000, &out)
        out.append(UInt8(ascii: "."))
        var rest = v % 1_000_000
        let start = out.count
        for _ in 0..<6 { out.append(UInt8(ascii: "0") + UInt8(rest % 10)); rest /= 10 }
        out[start...].reverse()
    }

    private static func integer(_ value: Int64, _ out: inout [UInt8]) {
        if value == 0 { out.append(UInt8(ascii: "0")); return }
        var v = value.magnitude
        if value < 0 { out.append(UInt8(ascii: "-")) }
        let start = out.count
        while v > 0 { out.append(UInt8(ascii: "0") + UInt8(v % 10)); v /= 10 }
        out[start...].reverse()
    }
}

extension Int64 {
    /// A trace field with no value; written as `null`.
    public static let null = Int64.min
}

/// One trace record: fixed size, numbers and small enums only (no text, no pixels).
public struct TraceFrame: Sendable {
    public enum Kind: UInt8, Sendable { case host, write, client }

    public enum Lane: UInt8, Sendable {
        case unknown, c420x8, c420x10, c444x8, c444x10
        /// From `VideoEncoder`'s lane label ("4:2:0", "4:4:4/10", ...).
        public init(label: String) {
            switch label {
            case "4:2:0": self = .c420x8
            case "4:2:0/10": self = .c420x10
            case "4:4:4": self = .c444x8
            case "4:4:4/10": self = .c444x10
            default: self = .unknown
            }
        }
        var text: StaticString? {
            switch self {
            case .unknown: nil
            case .c420x8: "420/8"
            case .c420x10: "420/10"
            case .c444x8: "444/8"
            case .c444x10: "444/10"
            }
        }
    }

    /// Only reasons the pipeline already has (its `trace(...)` labels), plus `evicted`
    /// (the trace's own). `decode_rejected`, `decode_superseded` and `render_failed`
    /// are pipeline reasons the plan's list did not name.
    public enum Drop: UInt8, Sendable {
        case none, conversionFailed, encoderFailed, laneSuperseded, sendRejected, sendNeedKeyframe
        case decodeFailed, decodeStale, decodeRejected, decodeSuperseded, noDrawable, renderFailed, renderSuperseded
        case replacedBeforeShown, backgrounded, evicted
        var text: StaticString? {
            switch self {
            case .none: nil
            case .conversionFailed: "conversion_failed"
            case .encoderFailed: "encoder_failed"
            case .laneSuperseded: "lane_superseded"
            case .sendRejected: "send_rejected"
            case .sendNeedKeyframe: "send_need_keyframe"
            case .decodeFailed: "decode_failed"
            case .decodeStale: "decode_stale"
            case .decodeRejected: "decode_rejected"
            case .decodeSuperseded: "decode_superseded"
            case .noDrawable: "no_drawable"
            case .renderFailed: "render_failed"
            case .renderSuperseded: "render_superseded"
            case .replacedBeforeShown: "replaced_before_shown"
            case .backgrounded: "backgrounded"
            case .evicted: "evicted"
            }
        }
    }

    public enum Path: UInt8, Sendable {
        case unknown, metal, layer
        var text: StaticString? {
            switch self { case .unknown: nil; case .metal: "metal"; case .layer: "layer" }
        }
    }

    public enum Shown: UInt8, Sendable { case unknown, yes, no }

    /// What still has to happen before an open frame is written.
    public struct Steps: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// Host: the send result is known.
        public static let sent = Steps(rawValue: 1 << 0)
        /// iPad: the presented handler ran.
        public static let presented = Steps(rawValue: 1 << 1)
        /// iPad: the GPU completed handler ran.
        public static let gpu = Steps(rawValue: 1 << 2)
    }

    public var kind: Kind
    public var lane: Lane = .unknown
    public var path: Path = .unknown
    public var drop: Drop = .none
    public var shown: Shown = .unknown
    public var key = false
    public var replay = false
    public var wts: Int64 = .null
    // Host
    public var bytes: Int64 = .null
    public var dirtyPPM: Int64 = .null
    public var capPTS: Int64 = .null
    public var d1: Int64 = .null, d2: Int64 = .null, d3: Int64 = .null
    public var d4: Int64 = .null, d5: Int64 = .null, d6: Int64 = .null
    public var qd: Int64 = .null
    public var d7: Int64 = .null
    // iPad
    public var d8: Int64 = .null, d9: Int64 = .null, d10: Int64 = .null
    public var dreq: Int64 = .null, dacq: Int64 = .null, d11: Int64 = .null
    public var g0: Int64 = .null, g1: Int64 = .null, d13: Int64 = .null

    public init(kind: Kind) { self.kind = kind }

    /// Seconds on the CoreAnimation/Metal host clock to trace nanoseconds.
    public static func nanos(seconds: Double) -> Int64 {
        seconds > 0 && seconds.isFinite ? Int64(seconds * 1e9) : .null
    }

    public static func nanos(_ value: UInt64) -> Int64 { Int64(bitPattern: value) }
}

// MARK: - Storage

/// Part files of the trace folder, with the hard storage budget (P-066).
/// Writer-queue only.
final class TraceStore {
    struct Budget: Sendable {
        /// One part; under the 10,000,000-byte `devicectl` limit seen in P1-337.
        var partBytes: UInt64
        /// The whole folder, all sessions.
        var totalBytes: UInt64
        var maxAge: TimeInterval
        /// The trace pauses below this much free space on the volume (capacity in, bytes out).
        var minFree: @Sendable (UInt64) -> UInt64
        /// ...and resumes once free space is this much above it.
        var resumeMargin: UInt64
        /// How often free space is checked while writing.
        var freeCheckInterval: TimeInterval

        static let gb: UInt64 = 1_073_741_824

        #if os(macOS)
        static let `default` = Budget(partBytes: 8 * 1_048_576, totalBytes: 4 * gb, maxAge: 14 * 86_400,
                                      minFree: { max(20 * gb, $0 / 10) }, resumeMargin: 2 * gb, freeCheckInterval: 60)
        #else
        static let `default` = Budget(partBytes: 8 * 1_048_576, totalBytes: 3 * gb, maxAge: 14 * 86_400,
                                      minFree: { max(10 * gb, $0 / 10) }, resumeMargin: 2 * gb, freeCheckInterval: 60)
        #endif
    }

    let folder: URL
    let budget: Budget
    private let freeSpace: () -> (available: UInt64, capacity: UInt64)?
    private let now: () -> Date

    private(set) var folderBytes: UInt64 = 0
    private(set) var paused = false
    private(set) var pausedLines = 0
    private(set) var writtenBytes: UInt64 = 0
    private(set) var lastFreeGB: Double?
    private var scanned = false
    private var prefix: String?
    private var part = 0
    private var handle: FileHandle?
    private var partWritten: UInt64 = 0
    private var chunk: [UInt8] = []
    private var lastFreeCheck: Date?
    private var lastAgeCheck: Date?
    /// Writes one chunk; tests replace it to make writes fail.
    var write: (FileHandle, [UInt8]) throws -> Void = { try $0.write(contentsOf: $1) }
    private var notes: [[String: Any]] = []

    init(folder: URL, budget: Budget, freeSpace: @escaping () -> (available: UInt64, capacity: UInt64)?,
         now: @escaping () -> Date = Date.init) {
        self.folder = folder
        self.budget = budget
        self.freeSpace = freeSpace
        self.now = now
        chunk.reserveCapacity(64 * 1024)
    }

    static func volumeFreeSpace(at folder: URL) -> (available: UInt64, capacity: UInt64)? {
        // The folder may not exist yet; its parent's volume is the same.
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                              .volumeTotalCapacityKey]),
              let available = values.volumeAvailableCapacityForImportantUsage,
              let capacity = values.volumeTotalCapacity else { return nil }
        return (UInt64(max(0, available)), UInt64(max(0, capacity)))
    }

    static func volumeFreeSpace() -> (available: UInt64, capacity: UInt64)? {
        DevTrace.defaultFolder.flatMap { volumeFreeSpace(at: $0) }
    }

    static func seriesPrefix(date: Date, sessionID: UInt64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // UTC: deletion goes by name order, which local time breaks at a DST or zone change.
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "trace-\(formatter.string(from: date))-\(String(format: "%016llx", sessionID))"
    }

    /// Only these names are ever deleted.
    static func isPart(_ name: String) -> Bool {
        name.range(of: #"^trace-\d{8}-\d{6}-[0-9a-f]{16}-\d{4,}\.jsonl$"#, options: .regularExpression) != nil
    }

    func startSeries(prefix: String) {
        closePart()
        self.prefix = prefix
        part = 0
    }

    func endSeries() {
        commit()
        closePart()
        prefix = nil
    }

    func takeNotes() -> [[String: Any]] {
        defer { notes.removeAll() }
        return notes
    }

    /// Called once per flush: free-space check and the pause/resume decision.
    func tick() {
        let date = now()
        // Parts past maxAge go even when no part opens (a host with no sessions).
        if lastAgeCheck.map({ date.timeIntervalSince($0) >= 3600 }) ?? true {
            lastAgeCheck = date
            if FileManager.default.fileExists(atPath: folder.path) { enforceBudget(reserve: 0) }
        }
        if let last = lastFreeCheck, date.timeIntervalSince(last) < budget.freeCheckInterval { return }
        checkFreeSpace(date)
    }

    private func checkFreeSpace(_ date: Date) {
        lastFreeCheck = date
        guard let space = freeSpace() else { return }
        lastFreeGB = Double(space.available) / Double(Budget.gb)
        let floor = budget.minFree(space.capacity)
        if !paused, space.available < floor {
            commit()
            closePart()
            paused = true
            notes.append(["type": "ev", "kind": "storage_low", "t": DevMetrics.now(),
                          "free_bytes": space.available, "floor_bytes": floor])
        } else if paused, space.available >= floor + budget.resumeMargin {
            paused = false
            notes.append(["type": "ev", "kind": "storage_ok", "t": DevMetrics.now(),
                          "free_bytes": space.available, "skipped_lines": pausedLines])
        }
    }

    /// Adds one line to the current part, starting a new part (with its `meta` line)
    /// when this one would pass `partBytes`.
    func appendLine(_ line: [UInt8], meta: (Int) -> [UInt8]) {
        guard !line.isEmpty else { return }
        guard prefix != nil else { pausedLines += 1; return }
        let size = UInt64(line.count + 1)
        guard size < budget.partBytes / 2 else { return }
        if paused { pausedLines += 1; return }
        if handle == nil || partWritten + UInt64(chunk.count) + size > budget.partBytes {
            commit()
            guard openPart(meta: meta) else { pausedLines += 1; return }
        }
        chunk.append(contentsOf: line)
        chunk.append(0x0A)
    }

    /// Writes the buffered lines.
    func commit() {
        guard !chunk.isEmpty else { return }
        defer { chunk.removeAll(keepingCapacity: true) }
        guard let handle else { return }
        do {
            try write(handle, chunk)
            let n = UInt64(chunk.count)
            partWritten += n
            folderBytes += n
            writtenBytes += n
        } catch {
            notes.append(["type": "ev", "kind": "storage_cap", "t": DevMetrics.now(), "reason": "write_failed"])
            closePart()
            // Back off until the next free-space check instead of a new part every second.
            paused = true
            lastFreeCheck = now()
        }
    }

    private func closePart() {
        try? handle?.close()
        handle = nil
        partWritten = 0
    }

    private func openPart(meta: (Int) -> [UInt8]) -> Bool {
        closePart()
        guard let prefix else { return false }
        let fm = FileManager.default
        if !scanned || part == 0 {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            checkFreeSpace(now())
            if paused { return false }
        }
        enforceBudget(reserve: budget.partBytes)
        if folderBytes + budget.partBytes > budget.totalBytes { return false }
        part += 1
        let url = folder.appendingPathComponent(String(format: "%@-%04d.jsonl", prefix, part))
        guard fm.createFile(atPath: url.path, contents: nil), let file = try? FileHandle(forWritingTo: url) else {
            return false
        }
        handle = file
        partWritten = 0
        var first = meta(part)
        first.append(0x0A)
        chunk.append(contentsOf: first)
        if part > 1 {
            notes.append(["type": "ev", "kind": "file_rotate", "t": DevMetrics.now(), "part": part])
        }
        return true
    }

    /// Deletes parts past `maxAge`, then the oldest parts until `reserve` more bytes fit.
    /// The folder size comes from the disk, so a crash or an older session is counted.
    private func enforceBudget(reserve: UInt64) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter(Self.isPart).sorted()
        var parts: [(url: URL, size: UInt64, date: Date)] = names.map { name in
            let url = folder.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, UInt64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        scanned = true
        let date = now()
        var removed = 0
        var removedBytes: UInt64 = 0
        parts.removeAll { item in
            guard date.timeIntervalSince(item.date) > budget.maxAge else { return false }
            if (try? fm.removeItem(at: item.url)) != nil { removed += 1; removedBytes += item.size; return true }
            return false
        }
        var total = parts.reduce(0) { $0 + $1.size }
        while total + reserve > budget.totalBytes, let oldest = parts.first {
            parts.removeFirst()
            if (try? fm.removeItem(at: oldest.url)) != nil {
                total -= oldest.size
                removed += 1
                removedBytes += oldest.size
            }
        }
        folderBytes = total
        if removed > 0 {
            notes.append(["type": "ev", "kind": "storage_cap", "t": DevMetrics.now(),
                          "removed_parts": removed, "removed_bytes": removedBytes, "folder_bytes": total])
        }
    }
}
