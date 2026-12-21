import Foundation
@testable import WDSession
import XCTest

final class DevTraceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devtrace-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Free: @unchecked Sendable {
        var available: UInt64 = 500 * TraceStore.Budget.gb
        var capacity: UInt64 = 1000 * TraceStore.Budget.gb
    }

    private func budget(part: UInt64 = 1 << 20, total: UInt64 = 1 << 30) -> TraceStore.Budget {
        TraceStore.Budget(partBytes: part, totalBytes: total, maxAge: 14 * 86_400,
                          minFree: { max(10 * TraceStore.Budget.gb, $0 / 10) }, resumeMargin: 2 * TraceStore.Budget.gb,
                          freeCheckInterval: 0)
    }

    private func makeTrace(_ budget: TraceStore.Budget, free: Free = Free(), now: @escaping () -> Date = Date.init) -> DevTrace {
        let store = TraceStore(folder: folder, budget: budget,
                               freeSpace: { (free.available, free.capacity) }, now: now)
        return DevTrace(side: "host", store: store, interval: nil)
    }

    private func parts() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { TraceStore.isPart($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func lines(_ url: URL) throws -> [[String: Any]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    private func allLines() throws -> [[String: Any]] { try parts().flatMap { try lines($0) } }

    private func size(_ url: URL) -> UInt64 {
        UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func hostFrame(_ wts: Int64) -> TraceFrame {
        var f = TraceFrame(kind: .host)
        f.wts = wts
        f.lane = .c444x10
        f.key = true
        f.bytes = 123_456
        f.dirtyPPM = 250_000
        f.d1 = 1; f.d2 = 2; f.d3 = 3; f.d4 = 4; f.d5 = 5; f.d6 = wts
        return f
    }

    // MARK: Switch

    func testOffInUnitTestsAndBySwitch() throws {
        XCTAssertFalse(DevTrace.isEnabled)
        XCTAssertNil(DevTrace.shared)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "devtrace-\(UUID().uuidString)"))
        XCTAssertFalse(DevTrace.switchedOff(arguments: ["app"], defaults: defaults))
        XCTAssertTrue(DevTrace.switchedOff(arguments: ["app", "--dev-trace", "off"], defaults: defaults))
        defaults.set(false, forKey: "WDDevTrace")
        XCTAssertTrue(DevTrace.switchedOff(arguments: ["app"], defaults: defaults))
        defaults.set(true, forKey: "WDDevTrace")
        XCTAssertFalse(DevTrace.switchedOff(arguments: ["app"], defaults: defaults))
    }

    func testNothingOnDiskWithoutASession() {
        let trace = makeTrace(budget())
        trace.record(hostFrame(10))
        trace.event("lane")
        trace.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Lines

    func testLinesMatchTheSchema() throws {
        let trace = makeTrace(budget())
        trace.beginSession(0xABC, meta: ["preset": "pro", "fps_target": 60])
        trace.record(hostFrame(1_000))
        var write = TraceFrame(kind: .write)
        write.wts = 1_000
        write.d7 = 1_500
        trace.record(write)
        var dropped = TraceFrame(kind: .host)
        dropped.drop = .laneSuperseded
        trace.record(dropped)
        var client = TraceFrame(kind: .client)
        client.wts = 1_000
        client.d8 = 7
        client.path = .metal
        trace.open(client, needs: [.presented, .gpu])
        trace.fill(.client, wts: 1_000, done: .presented) { $0.d13 = 99; $0.shown = .yes }
        trace.fill(.client, wts: 1_000, done: .gpu) { $0.g0 = 50; $0.g1 = 60 }
        trace.flush()

        let all = try allLines()
        let meta = try XCTUnwrap(all.first)
        XCTAssertEqual(meta["type"] as? String, "meta")
        XCTAssertEqual(meta["dev"] as? String, "host")
        XCTAssertEqual(meta["schema"] as? Int, 1)
        XCTAssertEqual(meta["part"] as? Int, 1)
        XCTAssertEqual(meta["sid"] as? String, "0000000000000abc")
        XCTAssertEqual(meta["fps_target"] as? Int, 60)

        let events = all.filter { $0["type"] as? String == "ev" }.compactMap { $0["kind"] as? String }
        XCTAssertTrue(events.contains("session_start"))
        let check = try XCTUnwrap(all.first { $0["kind"] as? String == "clock_check" })
        XCTAssertNotNil(check["uptime_raw"])

        let frames = all.filter { $0["type"] as? String == "f" }
        let host = try XCTUnwrap(frames.first { $0["lane"] as? String == "444/10" })
        XCTAssertEqual(host["wts"] as? Int, 1_000)
        XCTAssertEqual(host["key"] as? Bool, true)
        XCTAssertEqual(host["bytes"] as? Int, 123_456)
        XCTAssertEqual(host["dirty"] as? Double, 0.25)
        XCTAssertTrue(host["cap_pts"] is NSNull)
        XCTAssertTrue(host["qd"] is NSNull)
        XCTAssertTrue(host["drop"] is NSNull)
        for key in ["d1", "d2", "d3", "d4", "d5", "d6"] { XCTAssertNotNil(host[key] as? Int, key) }

        let superseded = try XCTUnwrap(frames.first { $0["drop"] as? String == "lane_superseded" })
        XCTAssertTrue(superseded["wts"] is NSNull)

        let w = try XCTUnwrap(all.first { $0["type"] as? String == "w" })
        XCTAssertEqual(w["d7"] as? Int, 1_500)

        let c = try XCTUnwrap(frames.first { $0["path"] as? String == "metal" })
        XCTAssertEqual(c["d13"] as? Int, 99)
        XCTAssertEqual(c["g1"] as? Int, 60)
        XCTAssertEqual(c["shown"] as? Bool, true)
        XCTAssertTrue(c["d9"] is NSNull)
        XCTAssertEqual(Set(c.keys), ["type", "wts", "d8", "path", "d9", "d10", "dreq", "dacq", "d11",
                                     "g0", "g1", "d13", "shown", "drop"])
    }

    func testOpenFrameWaitsForEveryStepUnlessFinished() throws {
        let trace = makeTrace(budget())
        trace.beginSession(1, meta: [:])
        var c = TraceFrame(kind: .client)
        c.wts = 5
        trace.open(c, needs: [.presented, .gpu])
        trace.fill(.client, wts: 5, done: .presented) { $0.d13 = 1 }
        trace.flush()
        XCTAssertTrue(try allLines().filter { $0["type"] as? String == "f" }.isEmpty)
        trace.fill(.client, wts: 5, finish: true) { $0.drop = .noDrawable }
        trace.flush()
        let frame = try XCTUnwrap(try allLines().first { $0["type"] as? String == "f" })
        XCTAssertEqual(frame["drop"] as? String, "no_drawable")
        // A fill for a frame that is not open does nothing.
        trace.fill(.client, wts: 6, finish: true) { $0.d13 = 1 }
        trace.flush()
        XCTAssertEqual(try allLines().filter { $0["type"] as? String == "f" }.count, 1)
    }

    func testFullSlotTableEvictsTheOldestFrame() throws {
        let trace = makeTrace(budget())
        trace.beginSession(1, meta: [:])
        for i in 0...DevTrace.slotCount {
            var c = TraceFrame(kind: .client)
            c.wts = Int64(i)
            trace.open(c, needs: .presented)
        }
        trace.flush()
        let frames = try allLines().filter { $0["type"] as? String == "f" }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?["wts"] as? Int, 0)
        XCTAssertEqual(frames.first?["drop"] as? String, "evicted")
    }

    func testFullRingCountsOverflowWithoutBlocking() throws {
        let trace = makeTrace(budget(part: 8 << 20, total: 1 << 30))
        trace.beginSession(1, meta: [:])
        for i in 0..<(DevTrace.ringCapacity + 10) { trace.record(hostFrame(Int64(i))) }
        trace.flush()
        let all = try allLines()
        XCTAssertEqual(all.filter { $0["type"] as? String == "f" }.count, DevTrace.ringCapacity)
        let overflow = try XCTUnwrap(all.first { $0["kind"] as? String == "recorder_overflow" })
        XCTAssertEqual(overflow["dropped"] as? Int, 10)
    }

    // MARK: Storage budget (A8)

    func testPartsRotateWithAMetaLineAndStayUnderThePartSize() throws {
        let part: UInt64 = 4_096
        let trace = makeTrace(budget(part: part, total: 1 << 20))
        trace.beginSession(1, meta: ["preset": "pro"])
        for i in 0..<200 { trace.record(hostFrame(Int64(i))) }
        trace.flush()
        let files = parts()
        XCTAssertGreaterThan(files.count, 3)
        for (n, file) in files.enumerated() {
            XCTAssertLessThanOrEqual(size(file), part, file.lastPathComponent)
            let first = try XCTUnwrap(try lines(file).first)
            XCTAssertEqual(first["type"] as? String, "meta")
            XCTAssertEqual(first["part"] as? Int, n + 1)
        }
        XCTAssertTrue(try allLines().contains { $0["kind"] as? String == "file_rotate" })
        XCTAssertEqual(try allLines().filter { $0["type"] as? String == "f" }.count, 200)
    }

    func testWritingTenTimesTheBudgetNeverPassesIt() throws {
        let part: UInt64 = 4_096, total: UInt64 = 32_768
        let trace = makeTrace(budget(part: part, total: total))
        trace.beginSession(1, meta: [:])
        var written: UInt64 = 0
        var wts: Int64 = 0
        while written < total * 10 {
            for _ in 0..<50 { trace.record(hostFrame(wts)); wts += 1 }
            trace.flush()
            written += 50 * 250
            let folderSize = parts().reduce(0) { $0 + size($1) }
            XCTAssertLessThanOrEqual(folderSize, total)
            for file in parts() { XCTAssertLessThanOrEqual(size(file), part) }
        }
        XCTAssertTrue(try allLines().contains { $0["kind"] as? String == "storage_cap" })
        // The newest frames survive.
        let last = try allLines().compactMap { $0["wts"] as? Int }.max()
        XCTAssertEqual(last, Int(wts - 1))
    }

    func testOldPartsGoAndOtherFilesStay() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("trace-20261201-120000-0000000000000001-0001.jsonl")
        let recent = folder.appendingPathComponent("trace-20261220-120000-0000000000000002-0001.jsonl")
        let other = folder.appendingPathComponent("notes.txt")
        for url in [old, recent, other] { FileManager.default.createFile(atPath: url.path, contents: Data("x\n".utf8)) }
        let longAgo = Date().addingTimeInterval(-15 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: old.path)
        try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: other.path)

        let trace = makeTrace(budget())
        trace.beginSession(3, meta: [:])
        trace.record(hostFrame(1))
        trace.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testLowFreeSpacePausesAndRecoveryResumes() throws {
        let free = Free()
        free.available = 5 * TraceStore.Budget.gb // under the 100 GB floor (10% of 1 TB)
        let trace = makeTrace(budget(), free: free)
        trace.beginSession(1, meta: [:])
        trace.record(hostFrame(1))
        trace.flush()
        XCTAssertTrue(parts().isEmpty)
        XCTAssertEqual(trace.status()["paused"] as? Bool, true)

        free.available = 101 * TraceStore.Budget.gb // above the floor but inside the 2 GB margin
        trace.record(hostFrame(2))
        trace.flush()
        XCTAssertTrue(parts().isEmpty)

        free.available = 200 * TraceStore.Budget.gb
        trace.record(hostFrame(3))
        trace.flush()
        let all = try allLines()
        XCTAssertEqual(all.compactMap { $0["wts"] as? Int }, [3])
        XCTAssertTrue(all.contains { $0["kind"] as? String == "storage_ok" })
        XCTAssertEqual(trace.status()["paused"] as? Bool, false)
    }

    func testFolderSizeIsReadFromDiskAfterACrash() throws {
        let part: UInt64 = 4_096, total: UInt64 = 16_384
        do {
            let first = makeTrace(budget(part: part, total: total))
            first.beginSession(1, meta: [:])
            for i in 0..<80 { first.record(hostFrame(Int64(i))) }
            first.flush()
        }
        let before = parts().reduce(0) { $0 + size($1) }
        XCTAssertGreaterThan(before, total / 2)
        // A new process on the same folder counts the old parts before it writes.
        let second = makeTrace(budget(part: part, total: total))
        second.beginSession(2, meta: [:])
        for i in 0..<80 { second.record(hostFrame(Int64(1_000 + i))) }
        second.flush()
        XCTAssertLessThanOrEqual(parts().reduce(0) { $0 + size($1) }, total)
    }

    func testEndingASessionKeepsTheNextOneAndOnlyTheOwnerEndsIt() throws {
        let trace = makeTrace(budget())
        XCTAssertTrue(trace.beginSession(1, meta: [:]))
        trace.record(hostFrame(10))
        // A second iPad while the first is traced: not taken over.
        XCTAssertFalse(trace.beginSession(2, meta: [:]))
        trace.endSession(2)
        trace.record(hostFrame(11))
        trace.endSession(1)
        // The next session starts at once and records.
        XCTAssertTrue(trace.beginSession(3, meta: [:]))
        trace.record(hostFrame(20))
        trace.flush()
        let byPart = try parts().map { try lines($0) }
        XCTAssertEqual(byPart.count, 2)
        XCTAssertEqual(byPart[0].compactMap { $0["wts"] as? Int }, [10, 11])
        XCTAssertTrue(byPart[0].contains { $0["kind"] as? String == "session_end" })
        XCTAssertEqual(byPart[1].first?["sid"] as? String, "0000000000000003")
        XCTAssertEqual(byPart[1].compactMap { $0["wts"] as? Int }, [20])
        XCTAssertFalse(byPart[1].contains { $0["kind"] as? String == "session_end" })
    }

    func testFailedWriteBacksOffInsteadOfANewPartEverySecond() throws {
        let clock = Clock()
        let b = TraceStore.Budget(partBytes: 1 << 20, totalBytes: 1 << 30, maxAge: 14 * 86_400,
                                  minFree: { _ in 0 }, resumeMargin: 0, freeCheckInterval: 60)
        let store = TraceStore(folder: folder, budget: b, freeSpace: { (500 * TraceStore.Budget.gb, 1000 * TraceStore.Budget.gb) },
                               now: { clock.date })
        let trace = DevTrace(side: "host", store: store, interval: nil)
        trace.beginSession(1, meta: [:])
        trace.record(hostFrame(1))
        trace.flush()
        XCTAssertEqual(parts().count, 1)
        // Every write fails from now on (a full or failing disk).
        store.write = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        for second in 0..<10 {
            clock.date = clock.date.addingTimeInterval(1)
            trace.record(hostFrame(Int64(100 + second)))
            trace.flush()
        }
        XCTAssertEqual(trace.status()["paused"] as? Bool, true)
        XCTAssertLessThanOrEqual(parts().count, 2)
    }

    private final class Clock: @unchecked Sendable { var date = Date() }

    func testNamesAndLaneLabels() {
        XCTAssertTrue(TraceStore.isPart("trace-20261221-101500-00000000000000ff-0003.jsonl"))
        XCTAssertTrue(TraceStore.isPart("trace-20261221-101500-00000000000000ff-10000.jsonl"))
        let winter = Date(timeIntervalSince1970: 1_798_000_000) // 2026-12-23 04:26:40 UTC
        XCTAssertEqual(TraceStore.seriesPrefix(date: winter, sessionID: 0xff),
                       "trace-20261223-042640-00000000000000ff")
        XCTAssertFalse(TraceStore.isPart("client.metrics.jsonl"))
        XCTAssertFalse(TraceStore.isPart("trace-x.jsonl"))
        XCTAssertEqual(TraceFrame.Lane(label: "4:2:0"), .c420x8)
        XCTAssertEqual(TraceFrame.Lane(label: "4:2:0/10"), .c420x10)
        XCTAssertEqual(TraceFrame.Lane(label: "4:4:4"), .c444x8)
        XCTAssertEqual(TraceFrame.Lane(label: "4:4:4/10"), .c444x10)
        XCTAssertEqual(TraceFrame.nanos(seconds: 0), .null)
        XCTAssertEqual(TraceFrame.nanos(seconds: 1.5), 1_500_000_000)
    }
}
