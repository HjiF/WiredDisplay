import Foundation
@testable import WDSession
import XCTest

final class DevMetricsTests: XCTestCase {
    private func makeMetrics() throws -> (DevMetrics, JSONLWriter) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let writer = JSONLWriter(url: dir.appendingPathComponent("m.jsonl"), maxBytes: 1 << 20)
        return (DevMetrics(side: "test", writer: writer, interval: nil), writer)
    }

    private func lines(_ writer: JSONLWriter) throws -> [[String: Any]] {
        writer.drain()
        let text = try String(contentsOf: writer.url, encoding: .utf8)
        return try text.split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testWindowPercentiles() {
        var window = SampleWindow()
        for value in 1...100 { window.add(Double(value)) }
        let summary = window.summary()
        XCTAssertEqual(summary["n"] as? Int, 100)
        XCTAssertEqual(summary["p50"] as? Double, 51)
        XCTAssertEqual(summary["p95"] as? Double, 96)
        XCTAssertEqual(summary["max"] as? Double, 100)
        XCTAssertEqual(summary["mean"] as? Double, 50.5)
    }

    func testWindowOverCapacityKeepsExactCountAndMax() {
        var window = SampleWindow()
        for value in 0..<(SampleWindow.capacity * 2) { window.add(Double(value)) }
        window.add(1e6)
        let summary = window.summary()
        XCTAssertEqual(summary["n"] as? Int, SampleWindow.capacity * 2 + 1)
        XCTAssertEqual(summary["max"] as? Double, 1e6)
        XCTAssertEqual(window.values.count, SampleWindow.capacity)
    }

    func testSnapshotResetsWindowAndCarriesContext() throws {
        let (metrics, _) = try makeMetrics()
        metrics.beginSession(0xABC)
        metrics.sample("encode_ms", 2)
        metrics.sample("encode_ms", 4)
        metrics.count("frames", 3)
        metrics.gauge("queue", 1)
        metrics.gauge("queue", 5)
        metrics.setContext("codec", "hevc")
        metrics.peerClockOffsetNanos = -42
        let first = metrics.snapshot(now: DevMetrics.now())
        XCTAssertEqual(first["session"] as? String, "0000000000000abc")
        let encode = try XCTUnwrap((first["samples"] as? [String: Any])?["encode_ms"] as? [String: Any])
        XCTAssertEqual(encode["n"] as? Int, 2)
        XCTAssertEqual((first["counts"] as? [String: Int])?["frames"], 3)
        let queue = try XCTUnwrap((first["gauges"] as? [String: Any])?["queue"] as? [String: Double])
        XCTAssertEqual(queue["last"], 5)
        XCTAssertEqual(queue["min"], 1)
        let ctx = try XCTUnwrap(first["ctx"] as? [String: Any])
        XCTAssertEqual(ctx["codec"] as? String, "hevc")
        XCTAssertEqual(ctx["peer_offset_ns"] as? Int64, -42)
        XCTAssertNotNil((first["sys"] as? [String: Any])?["thermal"])

        let second = metrics.snapshot(now: DevMetrics.now())
        XCTAssertNil(second["samples"])
        XCTAssertNil(second["counts"])
        XCTAssertEqual((second["ctx"] as? [String: Any])?["codec"] as? String, "hevc")
    }

    func testProvidersAreNamespaced() {
        let metrics = DevMetrics(side: "t", writer: JSONLWriter(
            url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl"),
            maxBytes: 1 << 20), interval: nil)
        metrics.addProvider("gpu") { ["util_pct": 12] }
        let sys = metrics.snapshot(now: DevMetrics.now())["sys"] as? [String: Any]
        XCTAssertEqual(sys?["gpu.util_pct"] as? Int, 12)
    }

    func testFileHasStartEventFrameAndSessionEnd() throws {
        let (metrics, writer) = try makeMetrics()
        metrics.beginSession(1, ["transport": "usb"])
        metrics.frame(hostTimestampNanos: 30_000, ["stage_ms": 1.5])
        metrics.endSession()
        let types = try lines(writer).map { ($0["type"] as? String ?? "") + ":" + ($0["name"] as? String ?? "") }
        XCTAssertEqual(types, ["start:", "event:session-start", "frame:", "snapshot:", "event:session-end"])
        let frame = try lines(writer)[2]
        XCTAssertEqual(frame["host_ts"] as? UInt64, 30_000)
        XCTAssertEqual(frame["session"] as? String, "0000000000000001")
    }

    func testWriterRotates() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        let writer = JSONLWriter(url: url, maxBytes: 200)
        for index in 0..<20 { writer.write(["index": index, "padding": String(repeating: "x", count: 20)]) }
        writer.drain()
        XCTAssertTrue(FileManager.default.fileExists(atPath: writer.oldURL.path))
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64)
        XCTAssertLessThanOrEqual(size, 200)
    }

    func testNumbersAreWrittenShort() throws {
        let (_, writer) = try makeMetrics()
        writer.write(["a": 665.33799999999997, "b": ["c": 0.1 + 0.2], "n": 3, "flag": true])
        writer.drain()
        let text = try String(contentsOf: writer.url, encoding: .utf8)
        XCTAssertTrue(text.contains(#""a":665.338"#), text)
        XCTAssertTrue(text.contains(#""c":0.3"#), text)
        XCTAssertTrue(text.contains(#""flag":true"#), text)
        XCTAssertTrue(text.contains(#""n":3"#), text)
    }

    func testFrameSamplingMatchesOnBothSides() {
        // The same microsecond gives the same answer on both sides.
        for ts in stride(from: UInt64(5_000_000_000), to: 5_000_100_000, by: 997) {
            XCTAssertEqual(DevMetrics.isFrameSampled(ts), DevMetrics.isFrameSampled(ts / 1_000 * 1_000 + 999))
        }
        // About 1 in 30 at a steady 60 Hz and 120 Hz period.
        for period: UInt64 in [16_666_667, 8_333_333] {
            let sampled = (0..<30_000).filter { DevMetrics.isFrameSampled(7_000_000_000 + UInt64($0) * period) }.count
            XCTAssertEqual(Double(sampled), 1000, accuracy: 150, "period \(period)")
        }
    }

    func testMarkerSitsNextToTheFileAndTestsStayOff() throws {
        let marker = try XCTUnwrap(DevMetrics.markerURL)
        XCTAssertEqual(marker.deletingLastPathComponent(), DevMetrics.defaultURL?.deletingLastPathComponent())
        XCTAssertTrue(marker.lastPathComponent.hasSuffix(".metrics.on"))
        XCTAssertTrue(DevMetrics.isUnitTest)
        XCTAssertFalse(DevMetrics.isEnabled)
        XCTAssertNil(DevMetrics.shared)
    }

    func testPeerClock() throws {
        let (metrics, _) = try makeMetrics()
        XCTAssertNil(metrics.onPeerClock(100))
        metrics.peerClockOffsetNanos = 50
        XCTAssertEqual(metrics.onPeerClock(100), 150)
    }
}
