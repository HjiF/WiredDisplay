import Darwin
import WDProtocol
import WDSession

/// Dev metrics for frames leaving a transport (`DevMetrics`): bytes and frames per
/// stream, and for video the wait in the send queue and the time to write it.
enum TransportMetrics {
    private static let bytesKey: [StreamType: String] = Dictionary(uniqueKeysWithValues:
        StreamType.allCases.map { ($0, "tx.bytes.\($0)") })
    private static let framesKey: [StreamType: String] = Dictionary(uniqueKeysWithValues:
        StreamType.allCases.map { ($0, "tx.frames.\($0)") })

    /// `start` is when the write began; for video `timestampNanos` is when the
    /// frame entered the send queue (the host's `sent`).
    static func wrote(_ pending: PendingFrame, bytes: Int, start: UInt64, metrics: DevMetrics) {
        let done = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if let key = bytesKey[pending.stream] { metrics.count(key, bytes) }
        if let key = framesKey[pending.stream] { metrics.count(key) }
        guard pending.stream == .video, let queued = pending.timestampNanos, start >= queued else { return }
        if let trace = DevTrace.shared {
            var written = TraceFrame(kind: .write)
            written.wts = TraceFrame.nanos(queued)
            written.d7 = TraceFrame.nanos(done)
            trace.record(written)
        }
        metrics.sample("tx.video_queue_ms", from: queued, to: start)
        metrics.sample("tx.video_write_ms", from: start, to: done)
        if pending.isKeyframe { metrics.count("tx.video_keyframes") }
        if DevMetrics.isFrameSampled(queued) {
            metrics.frame(hostTimestampNanos: queued, [
                "stage": "tx", "bytes": bytes, "keyframe": pending.isKeyframe,
                "queue_ms": Double(start - queued) / 1e6, "write_ms": Double(done - start) / 1e6,
            ])
        }
    }
}
