import WDHostCore
import XCTest

/// CR-008: stale backlog retries and delayed GPU/direct completions after a
/// newer capture must never regress output order or lose a `force`-keyframe.
final class EncoderPipelineQueueTests: XCTestCase {
    private struct TestJob: EncoderQueueItem, Equatable {
        let id: String
        let generation: UInt64
        let isReplay: Bool
        let forceKeyframe: Bool

        func withForcedKeyframe(_ also: Bool) -> TestJob {
            TestJob(id: id, generation: generation, isReplay: isReplay, forceKeyframe: forceKeyframe || also)
        }
    }

    /// Scenario 1: Hold retry A (gen 1, force=true), advance B (gen 2, force=false)
    /// into `waitingSubmit` while a prior submit is busy, then release A.
    /// A must be rejected and B must inherit A's force-keyframe.
    func testStaleRetryRejectedWhileNewerFrameWaitsInSubmitPreservingKeyframe() {
        var submit = EncoderSubmitQueue<TestJob>()
        let prior = TestJob(id: "prior", generation: 1, isReplay: false, forceKeyframe: false)
        guard case .startNow = submit.schedule(prior) else {
            return XCTFail("expected prior frame to start")
        }

        // Hold A (gen 2, force=true) due to send backlog, then pop it as retryHeldFrame() does.
        let frameA = TestJob(id: "A", generation: 2, isReplay: false, forceKeyframe: true)
        guard case .held(nil, startRetry: true) = submit.holdForBacklog(frameA) else {
            return XCTFail("expected A to be held for backlog")
        }
        let poppedA = submit.takeHeldForRetry()
        XCTAssertEqual(poppedA, frameA)

        // Before retryHeldFrame() calls schedule(A), newer capture B (gen 3, force=false) arrives.
        let frameB = TestJob(id: "B", generation: 3, isReplay: false, forceKeyframe: false)
        guard case .queued(nil, nil) = submit.schedule(frameB) else {
            return XCTFail("expected B to enter waitingSubmit")
        }

        // Now release delayed retry A (gen 2, force=true).
        guard case .rejectedStale(nil, restoreKeyframe: false) = submit.schedule(poppedA!) else {
            return XCTFail("expected stale retry A to be rejected without needing delayed restore")
        }

        // B stays in waitingSubmit and inherits A's force-keyframe immediately.
        let next = submit.nextAfterSubmit()
        XCTAssertEqual(next?.id, "B")
        XCTAssertEqual(next?.generation, 3)
        XCTAssertEqual(next?.forceKeyframe, true)
    }

    /// Scenario 2: Hold retry A (gen 1, force=true), advance B (gen 2, force=false)
    /// all the way into GPU conversion / encoder (`waitingSubmit == nil`), then release A.
    /// Before this fix, A slipped past `schedule()` into `submit()` when `waitingSubmit`
    /// was empty and could race ahead of B's async GPU conversion.
    func testStaleRetryAfterNewerFrameEnteredEncoderIsRejectedAndRestoresKeyframe() {
        var submit = EncoderSubmitQueue<TestJob>()
        var prepared = EncoderPreparedQueue<TestJob>()

        // Hold A (gen 1, force=true) for backlog, then pop for retry.
        let frameA = TestJob(id: "A", generation: 1, isReplay: false, forceKeyframe: true)
        _ = submit.holdForBacklog(frameA)
        let poppedA = submit.takeHeldForRetry()!

        // Newer capture B (gen 2, force=false) starts immediately and finishes submit -> GPU/direct -> encoder.
        let frameB = TestJob(id: "B", generation: 2, isReplay: false, forceKeyframe: false)
        guard case .startNow(let startedB, nil) = submit.schedule(frameB) else {
            return XCTFail("expected B to start immediately")
        }
        XCTAssertNil(submit.nextAfterSubmit()) // submit queue now idle (`submitting == false`)

        guard case .startNow(let encodedB) = prepared.enqueue(startedB, maxInFlightEncode: 2) else {
            return XCTFail("expected B to enter encoder")
        }
        XCTAssertEqual(encodedB.generation, 2)

        // Release stale retry A now that B is already in the encoder and submit is idle.
        guard case .rejectedStale(nil, restoreKeyframe: true) = submit.schedule(poppedA) else {
            return XCTFail("expected stale retry A to be rejected and request restoreKeyframe")
        }
        XCTAssertFalse(submit.submitting, "stale retry must never start a submit")
        XCTAssertNil(submit.waitingSubmit)
    }

    /// Regression for the `staleHeld` force-keyframe leak in `VideoEncoder.schedule`:
    /// `staleHeld` (gen 1, force=true) is superseded by `incoming` (gen 2, force=false),
    /// which is then rejected by a newer `waitingSubmit` (gen 3, force=false).
    /// `waitingSubmit` must inherit `staleHeld.forceKeyframe == true`.
    func testSupersededBacklogKeyframeSurvivesWhenIncomingIsRejectedByWaitingSubmit() {
        var submit = EncoderSubmitQueue<TestJob>()
        let busy = TestJob(id: "busy", generation: 1, isReplay: false, forceKeyframe: false)
        _ = submit.schedule(busy)

        // Frame C (gen 3, force=false) waits in waitingSubmit.
        let frameC = TestJob(id: "C", generation: 3, isReplay: false, forceKeyframe: false)
        _ = submit.schedule(frameC)

        // Frame H (gen 1, force=true) sits in heldForBacklog.
        let held = TestJob(id: "H", generation: 1, isReplay: false, forceKeyframe: true)
        _ = submit.holdForBacklog(held)

        // Frame M (gen 2, force=false) clears heldForBacklog (inheriting force=true),
        // then loses to C (gen 3) in waitingSubmit.
        let mid = TestJob(id: "M", generation: 2, isReplay: false, forceKeyframe: false)
        guard case .rejectedStale(let replacedBacklog, restoreKeyframe: false) = submit.schedule(mid) else {
            return XCTFail("expected M to be rejected while transferring force to waitingSubmit")
        }
        XCTAssertEqual(replacedBacklog?.id, "H")
        XCTAssertNil(submit.heldForBacklog)

        let next = submit.nextAfterSubmit()
        XCTAssertEqual(next?.id, "C")
        XCTAssertEqual(next?.forceKeyframe, true, "force-keyframe from superseded heldForBacklog must not be lost")
    }

    /// Scenario 3 (GPU async + direct paths): A (gen 1, force=true) entered GPU
    /// conversion before B (gen 2, force=false) completed on the direct or faster GPU
    /// path. When A later finishes conversion and calls `enqueuePrepared`:
    /// - If B is already encoding (`pendingEncode == nil`), A is rejected and triggers `restoreKeyframe`.
    /// - If B is waiting in `pendingEncode`, A is rejected and B immediately inherits `forceKeyframe`.
    func testOutOfOrderGPUAndDirectCompletionsNeverRegressOrderAndPreserveKeyframe() {
        // Subcase 3a: B (direct path) already entered VideoToolbox; delayed GPU A (force=true) arrives later.
        do {
            var prepared = EncoderPreparedQueue<TestJob>()
            let frameB = TestJob(id: "B-direct", generation: 2, isReplay: false, forceKeyframe: false)
            let frameA = TestJob(id: "A-gpu", generation: 1, isReplay: false, forceKeyframe: true)

            var encodedOrder: [UInt64] = []
            guard case .startNow(let first) = prepared.enqueue(frameB, maxInFlightEncode: 2) else {
                return XCTFail("expected B to start encoding")
            }
            encodedOrder.append(first.generation)

            guard case .rejected(restoreKeyframe: true) = prepared.enqueue(frameA, maxInFlightEncode: 2) else {
                return XCTFail("expected delayed GPU A to be rejected with restoreKeyframe=true")
            }
            XCTAssertEqual(encodedOrder, [2], "output order must never regress to gen 1")
            XCTAssertNil(prepared.pendingEncode)
        }

        // Subcase 3b: encoder busy with gen 1, B (gen 3, force=false) queued in pendingEncode,
        // delayed GPU A (gen 2, force=true) arrives -> rejected, B inherits force=true immediately.
        do {
            var prepared = EncoderPreparedQueue<TestJob>()
            let running = TestJob(id: "F1", generation: 1, isReplay: false, forceKeyframe: false)
            let frameB = TestJob(id: "B-gpu-fast", generation: 3, isReplay: false, forceKeyframe: false)
            let frameA = TestJob(id: "A-gpu-slow", generation: 2, isReplay: false, forceKeyframe: true)

            guard case .startNow = prepared.enqueue(running, maxInFlightEncode: 1) else {
                return XCTFail("expected F1 to start")
            }
            guard case .queued(nil) = prepared.enqueue(frameB, maxInFlightEncode: 1) else {
                return XCTFail("expected B to queue in pendingEncode")
            }
            guard case .rejected(restoreKeyframe: false) = prepared.enqueue(frameA, maxInFlightEncode: 1) else {
                return XCTFail("expected stale A to be rejected and hand force to B")
            }

            // drainEncodes finishes submitting F1 (still in-flight in VideoToolbox),
            // then the VT output callback calls releaseEncodeSlot().
            XCTAssertNil(prepared.nextAfterEncode(maxInFlightEncode: 1))
            let next = prepared.releaseEncodeSlot(maxInFlightEncode: 1)
            XCTAssertEqual(next?.id, "B-gpu-fast")
            XCTAssertEqual(next?.generation, 3)
            XCTAssertEqual(next?.forceKeyframe, true)
        }
    }

    /// Replay frame (e.g. idle refinement or keyframe-retry) at the same generation
    /// must never displace a live frame waiting in `waitingSubmit` or `pendingEncode`,
    /// while still handing over its `forceKeyframe`.
    func testReplayNeverDisplacesLiveFrameAndTransfersKeyframe() {
        var submit = EncoderSubmitQueue<TestJob>()
        _ = submit.schedule(TestJob(id: "busy", generation: 1, isReplay: false, forceKeyframe: false))

        let live = TestJob(id: "live-2", generation: 2, isReplay: false, forceKeyframe: false)
        _ = submit.schedule(live)

        let replay = TestJob(id: "replay-2", generation: 2, isReplay: true, forceKeyframe: true)
        guard case .rejectedByWaiting(nil) = submit.schedule(replay) else {
            return XCTFail("replay must not displace live frame in waitingSubmit")
        }
        let next = submit.nextAfterSubmit()
        XCTAssertEqual(next?.id, "live-2")
        XCTAssertEqual(next?.forceKeyframe, true)

        // Same invariant on Stage 2 (`pendingEncode`).
        var prepared = EncoderPreparedQueue<TestJob>()
        _ = prepared.enqueue(TestJob(id: "enc-1", generation: 1, isReplay: false, forceKeyframe: false), maxInFlightEncode: 1)
        _ = prepared.enqueue(live, maxInFlightEncode: 1)
        guard case .rejected(restoreKeyframe: false) = prepared.enqueue(replay, maxInFlightEncode: 1) else {
            return XCTFail("replay must not displace live frame in pendingEncode")
        }
        XCTAssertNil(prepared.nextAfterEncode(maxInFlightEncode: 1))
        let nextEnc = prepared.releaseEncodeSlot(maxInFlightEncode: 1)
        XCTAssertEqual(nextEnc?.id, "live-2")
        XCTAssertEqual(nextEnc?.forceKeyframe, true)
    }

    /// Two concurrent in-flight GPU conversions completing out of order:
    /// gen 2 (GPU slot 0) finishes after gen 3 (GPU slot 1). Output order stays monotonic.
    func testConcurrentInFlightGPUOutOfOrderCompletionMaintainsMonotonicOrder() {
        var submit = EncoderSubmitQueue<TestJob>()
        var prepared = EncoderPreparedQueue<TestJob>()

        let g2 = TestJob(id: "g2", generation: 2, isReplay: false, forceKeyframe: true)
        let g3 = TestJob(id: "g3", generation: 3, isReplay: false, forceKeyframe: false)

        guard case .startNow(let s2, nil) = submit.schedule(g2) else { return XCTFail() }
        submit.noteGPUStarted() // GPU slot 0 for g2
        XCTAssertNil(submit.nextAfterSubmit())

        guard case .startNow(let s3, nil) = submit.schedule(g3) else { return XCTFail() }
        submit.noteGPUStarted() // GPU slot 1 for g3
        XCTAssertNil(submit.nextAfterSubmit())

        // g3 finishes GPU conversion first and enters encoder.
        _ = submit.releaseGPUSlot()
        guard case .startNow(let enc1) = prepared.enqueue(s3, maxInFlightEncode: 2) else { return XCTFail() }
        XCTAssertEqual(enc1.generation, 3)

        // g2 (carrying forceKeyframe=true) finishes GPU conversion second -> rejected, restoreKeyframe=true.
        _ = submit.releaseGPUSlot()
        guard case .rejected(restoreKeyframe: true) = prepared.enqueue(s2, maxInFlightEncode: 2) else {
            return XCTFail("older GPU completion must be rejected and restore its keyframe request")
        }
        XCTAssertEqual(prepared.latestPreparedGeneration, 3)
    }
}
