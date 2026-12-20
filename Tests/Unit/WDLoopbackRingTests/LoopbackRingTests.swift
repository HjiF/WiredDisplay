import WDLoopbackRingBridge
import XCTest

final class LoopbackRingTests: XCTestCase {
    private var ring: OpaquePointer!
    private var ringFrames: Int!
    private var streamFrames: Int!
    private var channels: Int!

    override func setUp() {
        super.setUp()
        ring = wd_ring_create()
        ringFrames = Int(wd_ring_frames())
        streamFrames = Int(wd_stream_frames())
        channels = Int(wd_ring_channels())
    }

    override func tearDown() {
        wd_ring_destroy(ring)
        ring = nil
        super.tearDown()
    }

    private func makeStreamBuffer(fill: Float = 0) -> [Float] {
        [Float](repeating: fill, count: streamFrames * channels)
    }

    private func putFrames(into stream: inout [Float], startSample: UInt64, frames: Int, valueFor: (Int) -> (Float, Float)) {
        for i in 0..<frames {
            let idx = Int((startSample + UInt64(i)) & UInt64(streamFrames - 1)) * channels
            let (l, r) = valueFor(i)
            stream[idx] = l
            stream[idx + 1] = r
        }
    }

    private func extractFrames(from stream: [Float], startSample: UInt64, frames: Int) -> [(Float, Float)] {
        (0..<frames).map { i in
            let idx = Int((startSample + UInt64(i)) & UInt64(streamFrames - 1)) * channels
            return (stream[idx], stream[idx + 1])
        }
    }

    func testInitialGapAfterResetIsSilent() {
        // Fill ring with audio from a "previous session" across frames [0, 4096).
        var oldStream = makeStreamBuffer()
        for chunk in stride(from: 0, to: 4096, by: 512) {
            putFrames(into: &oldStream, startSample: UInt64(chunk), frames: 512) { _ in (0.75, -0.75) }
            wd_ring_write_from_stream(ring, oldStream, UInt64(chunk), 512, 1.0)
        }
        XCTAssertEqual(wd_ring_written_end(ring), 4096)

        // New session starts: Reset() must zero the sample buffer and written_end.
        wd_ring_reset(ring)
        XCTAssertEqual(wd_ring_written_end(ring), 0)

        // First write in the new session arrives after an initial gap at sample 2048.
        var newStream = makeStreamBuffer()
        putFrames(into: &newStream, startSample: 2048, frames: 512) { i in (Float(i) * 0.001, -Float(i) * 0.001) }
        wd_ring_write_from_stream(ring, newStream, 2048, 512, 1.0)

        // Reading the initial gap [0, 2048) must yield pure silence, not previous-session audio (BUG-028).
        var readStream = makeStreamBuffer(fill: 9.0)
        wd_ring_read_into_stream(ring, &readStream, 0, UInt32(streamFrames))
        let gapFrames = extractFrames(from: readStream, startSample: 0, frames: streamFrames)
        for (l, r) in gapFrames {
            XCTAssertEqual(l, 0)
            XCTAssertEqual(r, 0)
        }

        // Reading the newly written range [2048, 2560) returns the exact new audio.
        wd_ring_read_into_stream(ring, &readStream, 2048, 512)
        let audioFrames = extractFrames(from: readStream, startSample: 2048, frames: 512)
        for i in 0..<512 {
            XCTAssertEqual(audioFrames[i].0, Float(i) * 0.001, accuracy: 1e-6)
            XCTAssertEqual(audioFrames[i].1, -Float(i) * 0.001, accuracy: 1e-6)
        }
    }

    /// CR-018: after the ring has wrapped, frames the producer skipped read as
    /// silence, not as audio from one ring length earlier.
    func testSkippedFramesAfterWrapReadAsSilence() {
        var stream = makeStreamBuffer()
        let chunk = 512
        for start in stride(from: 0, to: ringFrames, by: chunk) {
            putFrames(into: &stream, startSample: UInt64(start), frames: chunk) { _ in (0.75, -0.75) }
            wd_ring_write_from_stream(ring, stream, UInt64(start), UInt32(chunk), 1.0)
        }
        // Skip 512 frames, then resume.
        let resume = UInt64(ringFrames + chunk)
        putFrames(into: &stream, startSample: resume, frames: chunk) { _ in (0.25, -0.25) }
        wd_ring_write_from_stream(ring, stream, resume, UInt32(chunk), 1.0)
        XCTAssertEqual(wd_ring_written_end(ring), resume + UInt64(chunk))

        var read = makeStreamBuffer(fill: 9)
        wd_ring_read_into_stream(ring, &read, UInt64(ringFrames), UInt32(chunk))
        for (l, r) in extractFrames(from: read, startSample: UInt64(ringFrames), frames: chunk) {
            XCTAssertEqual(l, 0)
            XCTAssertEqual(r, 0)
        }
        wd_ring_read_into_stream(ring, &read, resume, UInt32(chunk))
        for (l, r) in extractFrames(from: read, startSample: resume, frames: chunk) {
            XCTAssertEqual(l, 0.25)
            XCTAssertEqual(r, -0.25)
        }
        // History before the gap is kept.
        wd_ring_read_into_stream(ring, &read, UInt64(ringFrames - chunk), UInt32(chunk))
        for (l, _) in extractFrames(from: read, startSample: UInt64(ringFrames - chunk), frames: chunk) {
            XCTAssertEqual(l, 0.75)
        }
    }

    /// A gap longer than the ring leaves only silence before the new audio.
    func testGapLongerThanRingReadsAsSilence() {
        var stream = makeStreamBuffer()
        putFrames(into: &stream, startSample: 0, frames: 512) { _ in (0.5, 0.5) }
        wd_ring_write_from_stream(ring, stream, 0, 512, 1.0)
        let resume = UInt64(ringFrames * 3)
        putFrames(into: &stream, startSample: resume, frames: 512) { _ in (0.1, 0.1) }
        wd_ring_write_from_stream(ring, stream, resume, 512, 1.0)
        var read = makeStreamBuffer(fill: 9)
        wd_ring_read_into_stream(ring, &read, resume - 512, 512)
        for (l, _) in extractFrames(from: read, startSample: resume - 512, frames: 512) {
            XCTAssertEqual(l, 0)
        }
    }

    func testWrapAroundStreamAndRingBoundaries() {
        // 1. Wrap across kStreamFrames (2048) inside kRingFrames.
        let streamWrapStart = UInt64(streamFrames - 184)
        let count = 512
        var writeStream = makeStreamBuffer()
        putFrames(into: &writeStream, startSample: streamWrapStart, frames: count) { i in
            (Float(i + 1) / 1000.0, -Float(i + 1) / 2000.0)
        }
        wd_ring_write_from_stream(ring, writeStream, streamWrapStart, UInt32(count), 1.0)

        var readStream = makeStreamBuffer(fill: -5.0)
        wd_ring_read_into_stream(ring, &readStream, streamWrapStart, UInt32(count))
        let streamOut = extractFrames(from: readStream, startSample: streamWrapStart, frames: count)
        for i in 0..<count {
            XCTAssertEqual(streamOut[i].0, Float(i + 1) / 1000.0, accuracy: 1e-6)
            XCTAssertEqual(streamOut[i].1, -Float(i + 1) / 2000.0, accuracy: 1e-6)
        }

        // 2. Wrap across kRingFrames (16384) and kStreamFrames simultaneously.
        let ringWrapStart = UInt64(ringFrames - 184) // 16200 -> wraps across 16384 to 328
        putFrames(into: &writeStream, startSample: ringWrapStart, frames: count) { i in
            (Float(i + 1) / 1500.0, -Float(i + 1) / 2500.0)
        }
        wd_ring_write_from_stream(ring, writeStream, ringWrapStart, UInt32(count), 1.0)

        readStream = makeStreamBuffer(fill: -5.0)
        wd_ring_read_into_stream(ring, &readStream, ringWrapStart, UInt32(count))
        let out = extractFrames(from: readStream, startSample: ringWrapStart, frames: count)
        for i in 0..<count {
            XCTAssertEqual(out[i].0, Float(i + 1) / 1500.0, accuracy: 1e-6)
            XCTAssertEqual(out[i].1, -Float(i + 1) / 2500.0, accuracy: 1e-6)
        }
    }

    func testStoppedWriterReadsAsSilence() {
        var writeStream = makeStreamBuffer()
        putFrames(into: &writeStream, startSample: 0, frames: 512) { _ in (0.5, -0.5) }
        wd_ring_write_from_stream(ring, writeStream, 0, 512, 1.0)

        // Writer stops at 512. Both immediate next window and wrapped ring-period-later window must be silent.
        var readStream = makeStreamBuffer(fill: 3.0)
        wd_ring_read_into_stream(ring, &readStream, 512, 512)
        for (l, r) in extractFrames(from: readStream, startSample: 512, frames: 512) {
            XCTAssertEqual(l, 0)
            XCTAssertEqual(r, 0)
        }

        wd_ring_read_into_stream(ring, &readStream, UInt64(ringFrames), 512)
        for (l, r) in extractFrames(from: readStream, startSample: UInt64(ringFrames), frames: 512) {
            XCTAssertEqual(l, 0)
            XCTAssertEqual(r, 0)
        }
    }

    func testTwoReadersReceiveIdenticalAudio() {
        let start: UInt64 = 1000
        let count = 240
        var writeStream = makeStreamBuffer()
        putFrames(into: &writeStream, startSample: start, frames: count) { i in
            (Float(i) * 0.002, Float(count - i) * 0.002)
        }
        wd_ring_write_from_stream(ring, writeStream, start, UInt32(count), 1.0)

        var readerA = makeStreamBuffer(fill: -1.0)
        var readerB = makeStreamBuffer(fill: -2.0)
        wd_ring_read_into_stream(ring, &readerA, start, UInt32(count))
        wd_ring_read_into_stream(ring, &readerB, start, UInt32(count))

        let outA = extractFrames(from: readerA, startSample: start, frames: count)
        let outB = extractFrames(from: readerB, startSample: start, frames: count)
        for i in 0..<count {
            XCTAssertEqual(outA[i].0, Float(i) * 0.002, accuracy: 1e-6)
            XCTAssertEqual(outA[i].1, Float(count - i) * 0.002, accuracy: 1e-6)
            XCTAssertEqual(outB[i].0, outA[i].0)
            XCTAssertEqual(outB[i].1, outA[i].1)
        }
    }

    func testPartialLeadAndTailSilence() {
        // 1. Partial tail: writer published [1000, 1200), reader asks for [1000, 1400).
        var writeStream = makeStreamBuffer()
        putFrames(into: &writeStream, startSample: 1000, frames: 200) { _ in (0.4, -0.4) }
        wd_ring_write_from_stream(ring, writeStream, 1000, 200, 1.0)

        var readStream = makeStreamBuffer(fill: 7.0)
        wd_ring_read_into_stream(ring, &readStream, 1000, 400)
        let tailOut = extractFrames(from: readStream, startSample: 1000, frames: 400)
        for i in 0..<200 {
            XCTAssertEqual(tailOut[i].0, 0.4, accuracy: 1e-6)
            XCTAssertEqual(tailOut[i].1, -0.4, accuracy: 1e-6)
        }
        for i in 200..<400 {
            XCTAssertEqual(tailOut[i].0, 0)
            XCTAssertEqual(tailOut[i].1, 0)
        }

        // 2. Partial lead: advance writer to sample 20000 -> oldest valid = 20000 - 16384 = 3616.
        // Write valid samples covering [3616, 4000) and then advance written_end to 20000.
        putFrames(into: &writeStream, startSample: 3616, frames: 384) { _ in (0.25, -0.25) }
        wd_ring_write_from_stream(ring, writeStream, 3616, 384, 1.0)
        putFrames(into: &writeStream, startSample: 19900, frames: 100) { _ in (0.6, -0.6) }
        wd_ring_write_from_stream(ring, writeStream, 19900, 100, 1.0)
        XCTAssertEqual(wd_ring_written_end(ring), 20000)

        // Reader lags behind oldest: asks for [3500, 3800) -> [3500, 3616) silent, [3616, 3800) valid.
        readStream = makeStreamBuffer(fill: 8.0)
        wd_ring_read_into_stream(ring, &readStream, 3500, 300)
        let leadOut = extractFrames(from: readStream, startSample: 3500, frames: 300)
        for i in 0..<116 {
            XCTAssertEqual(leadOut[i].0, 0)
            XCTAssertEqual(leadOut[i].1, 0)
        }
        for i in 116..<300 {
            XCTAssertEqual(leadOut[i].0, 0.25, accuracy: 1e-6)
            XCTAssertEqual(leadOut[i].1, -0.25, accuracy: 1e-6)
        }
    }

    func testZeroAndOversizedFrameCountsAreSafeNoOps() {
        let writeStream = makeStreamBuffer(fill: 0.5)
        wd_ring_write_from_stream(ring, writeStream, 0, 0, 1.0)
        wd_ring_write_from_stream(ring, writeStream, 0, UInt32(streamFrames + 1), 1.0)
        XCTAssertEqual(wd_ring_written_end(ring), 0)

        var readStream = makeStreamBuffer(fill: 0.25)
        wd_ring_read_into_stream(ring, &readStream, 0, 0)
        wd_ring_read_into_stream(ring, &readStream, 0, UInt32(streamFrames + 1))
        XCTAssertEqual(readStream[0], 0.25)
    }

    func testCopyScaledRingRangeGainZeroOneAndFractionalIncludingWrap() {
        let start = UInt64(ringFrames - 120) // wraps across both 2048 and 16384 boundaries
        let count = 300
        var writeStream = makeStreamBuffer()
        putFrames(into: &writeStream, startSample: start, frames: count) { i in
            (Float(i + 1) * 0.002, -Float(i + 1) * 0.003)
        }

        for gain: Float in [0.0, 0.25, 0.5, 1.0] {
            wd_ring_reset(ring)
            wd_ring_write_from_stream(ring, writeStream, start, UInt32(count), gain)

            var readStream = makeStreamBuffer(fill: 9.0)
            wd_ring_read_into_stream(ring, &readStream, start, UInt32(count))
            let out = extractFrames(from: readStream, startSample: start, frames: count)
            for i in 0..<count {
                let expectedL = Float(i + 1) * 0.002 * gain
                let expectedR = -Float(i + 1) * 0.003 * gain
                XCTAssertEqual(out[i].0, expectedL, accuracy: 1e-6, "gain=\(gain) frame=\(i) L")
                XCTAssertEqual(out[i].1, expectedR, accuracy: 1e-6, "gain=\(gain) frame=\(i) R")
            }
        }
    }

    func testVolumeScalarDecibelAndMuteGainMapping() {
        XCTAssertEqual(wd_volume_scalar_to_db(0.0), -48.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_scalar_to_db(1.0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_scalar_to_db(-0.5), -48.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_scalar_to_db(2.0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_scalar_to_db(.nan), -48.0, accuracy: 1e-5)

        // Perceptual loudness checkpoints: 20% clearly audible (~-27 dB), 50% true half-loudness (~-12 dB).
        let db20 = wd_volume_scalar_to_db(0.2)
        let db50 = wd_volume_scalar_to_db(0.5)
        XCTAssertGreaterThan(db20, -29.0)
        XCTAssertLessThan(db20, -25.0)
        XCTAssertGreaterThan(db50, -13.0)
        XCTAssertLessThan(db50, -11.0)

        // Exact scalar <-> dB round-trip across the entire slider range.
        for s: Float in [0.0, 0.1, 0.2, 0.35, 0.5, 0.75, 1.0] {
            XCTAssertEqual(wd_volume_db_to_scalar(wd_volume_scalar_to_db(s)), s, accuracy: 1e-4)
        }
        XCTAssertEqual(wd_volume_db_to_scalar(-48.0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_db_to_scalar(0.0), 1.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_db_to_scalar(-120.0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_db_to_scalar(12.0), 1.0, accuracy: 1e-5)
        XCTAssertEqual(wd_volume_db_to_scalar(.nan), 0.0, accuracy: 1e-5)

        XCTAssertEqual(wd_volume_linear_gain(1.0, false), 1.0, accuracy: 1e-6)
        XCTAssertEqual(wd_volume_linear_gain(0.0, false), 0.0, accuracy: 1e-6)
        XCTAssertEqual(wd_volume_linear_gain(1.0, true), 0.0, accuracy: 1e-6)
        let expectedHalf = powf(10.0, db50 / 20.0)
        XCTAssertEqual(wd_volume_linear_gain(0.5, false), expectedHalf, accuracy: 1e-5)
        XCTAssertGreaterThan(wd_volume_linear_gain(0.2, false), 0.04)

        let state = wd_volume_state_create()!
        defer { wd_volume_state_destroy(state) }
        XCTAssertEqual(wd_volume_state_current_gain(state), 1.0, accuracy: 1e-6)

        wd_volume_state_set_db(state, db50)
        XCTAssertEqual(wd_volume_state_current_gain(state), expectedHalf, accuracy: 1e-5)

        wd_volume_state_set_muted(state, true)
        XCTAssertEqual(wd_volume_state_current_gain(state), 0.0, accuracy: 1e-6)

        wd_volume_state_set_muted(state, false)
        XCTAssertEqual(wd_volume_state_current_gain(state), expectedHalf, accuracy: 1e-5)

        wd_volume_state_set_scalar(state, 1.0)
        XCTAssertEqual(wd_volume_state_current_gain(state), 1.0, accuracy: 1e-6)
    }

    func testZeroTimestampClockNormalAdvanceAndLongStallRecovery() {
        // Apple Silicon mach timebase: 125/3 ns per tick (24 MHz).
        let clock = wd_clock_create(125, 3)!
        defer { wd_clock_destroy(clock) }

        let ticksPerPeriod = wd_clock_ticks_per_ring(clock)
        // 2048 / 48000 s * 24_000_000 ticks/s = 1_024_000 ticks exactly (42.67 ms).
        XCTAssertEqual(ticksPerPeriod, 1_024_000.0, accuracy: 1e-3)

        let anchor: UInt64 = 1_000_000_000
        wd_clock_start(clock, anchor)

        var st: UInt64 = 0
        var ht: UInt64 = 0

        // Before anchor: never moves backwards.
        XCTAssertFalse(wd_clock_advance(clock, anchor - 100, &st, &ht))
        XCTAssertEqual(st, 0)
        XCTAssertEqual(ht, anchor)

        // Halfway through period 0: does not advance yet; next wake is strictly in the future.
        let half = anchor + UInt64(ticksPerPeriod * 0.5)
        XCTAssertFalse(wd_clock_advance(clock, half, &st, &ht))
        XCTAssertEqual(st, 0)
        XCTAssertGreaterThan(wd_clock_next_wake(clock, half), half)

        // Just past period 1 boundary.
        let p1 = anchor + UInt64(ticksPerPeriod) + 10
        XCTAssertTrue(wd_clock_advance(clock, p1, &st, &ht))
        XCTAssertEqual(st, UInt64(streamFrames))
        XCTAssertEqual(ht, anchor + UInt64(ticksPerPeriod))
        XCTAssertLessThanOrEqual(ht, p1)

        // Repeated call within period 1 is idempotent.
        XCTAssertFalse(wd_clock_advance(clock, p1 + 500, &st, &ht))
        XCTAssertEqual(st, UInt64(streamFrames))

        // Long stall: 100 periods (~4.27 s) elapse without a single timer callback.
        let stall100 = anchor + UInt64(ticksPerPeriod * 100.25)
        XCTAssertTrue(wd_clock_advance(clock, stall100, &st, &ht))
        XCTAssertEqual(st, 100 * UInt64(streamFrames))
        XCTAssertEqual(ht, anchor + UInt64(100.0 * ticksPerPeriod))
        XCTAssertLessThanOrEqual(ht, stall100)
        let wakeAfterStall = wd_clock_next_wake(clock, stall100)
        XCTAssertGreaterThan(wakeAfterStall, stall100)

        // Very long stall / wake from sleep: 8000 periods (~5.7 min).
        let stall8000 = anchor + UInt64(ticksPerPeriod * 8000.1)
        XCTAssertTrue(wd_clock_advance(clock, stall8000, &st, &ht))
        XCTAssertEqual(st, 8000 * UInt64(streamFrames))
        XCTAssertEqual(ht, anchor + UInt64(8000.0 * ticksPerPeriod))
        XCTAssertLessThanOrEqual(ht, stall8000)
        XCTAssertGreaterThan(wd_clock_next_wake(clock, stall8000), stall8000)
    }
}
