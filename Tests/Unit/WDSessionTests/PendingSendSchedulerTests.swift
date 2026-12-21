import WDProtocol
import WDSession
import XCTest

/// CR-010: the transport sends through `PendingSendScheduler`; test it directly.
final class PendingSendSchedulerTests: XCTestCase {
    private func frame(_ stream: StreamType, _ tag: UInt8, keyframe: Bool = false) -> PendingFrame {
        PendingFrame(stream: stream, payload: [tag], isKeyframe: keyframe)
    }

    func testPriorityControlCursorInputAudioVideo() {
        var scheduler = PendingSendScheduler()
        scheduler.enqueue(video: frame(.video, 1, keyframe: true))
        scheduler.enqueue(urgent: frame(.speaker, 2))
        scheduler.enqueue(urgent: frame(.input, 3))
        scheduler.enqueue(urgent: frame(.control, 13))
        scheduler.enqueue(urgent: frame(.control, 4))
        var order: [StreamType] = []
        while let next = scheduler.next() { order.append(next.stream) }
        XCTAssertEqual(order, [.control, .control, .input, .speaker, .video])
        XCTAssertTrue(scheduler.isEmpty)
    }

    func testCursorMovesCoalesceToTheNewest() {
        var scheduler = PendingSendScheduler()
        scheduler.enqueue(urgent: PendingFrame(stream: .control, payload: [13, 1]))
        scheduler.enqueue(urgent: PendingFrame(stream: .control, payload: [13, 2]))
        scheduler.enqueue(urgent: PendingFrame(stream: .control, payload: [13, 3]))
        XCTAssertEqual(scheduler.queuedControlFrames, 0)
        XCTAssertEqual(scheduler.next()?.payload, [13, 3])
        XCTAssertNil(scheduler.next())
    }

    func testUrgentQueueKeepsTheNewestWithinItsCap() {
        var scheduler = PendingSendScheduler(maxVideoFrames: 3, maxUrgentFrames: 2)
        for tag: UInt8 in 1...4 { scheduler.enqueue(urgent: frame(.input, tag)) }
        XCTAssertEqual(scheduler.stats.urgentDropped, 2)
        XCTAssertEqual(scheduler.next()?.payload, [3])
        XCTAssertEqual(scheduler.next()?.payload, [4])
    }

    func testAudioQueueIsBounded() {
        var scheduler = PendingSendScheduler()
        for _ in 0..<(SendScheduler.maxAudioPackets + 5) { scheduler.enqueue(urgent: frame(.speaker, 0)) }
        XCTAssertEqual(scheduler.stats.audioDropped, 5)
    }

    func testFullVideoQueueDropsUntilTheNextKeyframe() {
        var scheduler = PendingSendScheduler(maxVideoFrames: 2)
        XCTAssertFalse(scheduler.enqueue(video: frame(.video, 0, keyframe: true)))
        XCTAssertFalse(scheduler.enqueue(video: frame(.video, 1)))
        XCTAssertTrue(scheduler.enqueue(video: frame(.video, 2)), "a full queue asks for a keyframe")
        XCTAssertEqual(scheduler.queuedVideoFrames, 0)
        XCTAssertEqual(scheduler.stats.videoCongestionDropped, 3)
        XCTAssertFalse(scheduler.enqueue(video: frame(.video, 3)))
        XCTAssertEqual(scheduler.queuedVideoFrames, 0, "delta frames wait for a keyframe")
        XCTAssertFalse(scheduler.enqueue(video: frame(.video, 4, keyframe: true)))
        XCTAssertEqual(scheduler.next()?.payload, [4])
    }

    func testDiscardedReferenceWaitsForAKeyframe() {
        var scheduler = PendingSendScheduler()
        scheduler.enqueue(video: frame(.video, 0, keyframe: true))
        scheduler.discardVideoReference()
        XCTAssertEqual(scheduler.stats.videoDropped, 2)
        scheduler.enqueue(video: frame(.video, 1))
        XCTAssertTrue(scheduler.isEmpty)
    }
}
