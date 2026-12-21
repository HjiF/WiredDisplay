import XCTest
@testable import WDSession

/// CR-006: taking a frame for draw and caching `lastFrame` must be atomic under
/// the same lock so `flush(removingImage: true)` can never leave an old Mac's
/// picture in `lastFrame` for `setLens` to replay.
final class RendererFrameCacheTests: XCTestCase {
    /// Forces the exact CR-006 sequence:
    /// stage frame -> takeForDraw -> flush(removingImage: true) -> continue draw -> setLens.
    func testFlushRemovingImageDuringDrawPreventsCommitAndLensReplay() {
        var cache = RendererFrameCache<String>()
        let staged = cache.stageDecoded("mac-A-frame-1")
        XCTAssertTrue(staged.shouldScheduleDraw)
        XCTAssertNil(staged.replaced)

        // drawPending takes the frame atomically (also populating lastFrame in the same lock).
        let taken = try? XCTUnwrap(cache.takeForDraw())
        XCTAssertEqual(taken?.frame, "mac-A-frame-1")
        XCTAssertEqual(taken?.isReplay, false)
        XCTAssertEqual(taken?.generation, 0)
        XCTAssertEqual(cache.lastFrame, "mac-A-frame-1")

        // Disconnect / switch Mac: flush(removingImage: true) runs before drawPending commits.
        cache.flush(removingImage: true)
        XCTAssertNil(cache.pending)
        XCTAssertNil(cache.lastFrame, "flush(true) must clear lastFrame so no old session frame survives")
        XCTAssertEqual(cache.generation, 1)

        // drawPending reaches the commit check: generation mismatch blocks commit.
        XCTAssertFalse(cache.shouldCommit(renderGeneration: taken!.generation))

        // setLens runs after flush: must NOT schedule a replay of mac-A-frame-1.
        XCTAssertFalse(cache.requestLensReplay())
        XCTAssertNil(cache.pending)
        XCTAssertNil(cache.takeForDraw())
    }

    func testFlushRemovingImageBeforeTakeForDrawDropsPendingAndBlocksLensReplay() {
        var cache = RendererFrameCache<String>()
        cache.stageDecoded("mac-A-frame-1")
        cache.flush(removingImage: true)

        XCTAssertNil(cache.takeForDraw())
        XCTAssertNil(cache.lastFrame)
        XCTAssertFalse(cache.requestLensReplay())
    }

    /// Reconnect and switching from Mac A to Mac B: Mac A's frame can never
    /// reappear via lens replay after disconnect, and Mac B's frames cache normally.
    func testDisconnectAndSwitchMacNeverReplaysPreviousSessionFrame() {
        var cache = RendererFrameCache<String>()
        // Session 1: Mac A draws frame 1.
        cache.stageDecoded("mac-A-frame-1")
        let drawA = cache.takeForDraw()
        XCTAssertNotNil(drawA)
        XCTAssertTrue(cache.shouldCommit(renderGeneration: drawA!.generation))

        // Disconnect from Mac A.
        cache.flush(removingImage: true)
        XCTAssertFalse(cache.requestLensReplay())

        // Reconnect to Mac B, draw Mac B's first frame, then animate lens.
        cache.stageDecoded("mac-B-frame-1")
        let drawB = cache.takeForDraw()
        XCTAssertEqual(drawB?.frame, "mac-B-frame-1")
        XCTAssertEqual(drawB?.generation, 1)
        XCTAssertTrue(cache.shouldCommit(renderGeneration: drawB!.generation))

        XCTAssertTrue(cache.requestLensReplay())
        let lensDraw = cache.takeForDraw()
        XCTAssertEqual(lensDraw?.frame, "mac-B-frame-1")
        XCTAssertEqual(lensDraw?.isReplay, true)
        XCTAssertTrue(cache.shouldCommit(renderGeneration: lensDraw!.generation))
    }

    /// flush(removingImage: false) (e.g. codec/format reset within the same Mac
    /// session) cancels in-flight commits of the old generation while keeping
    /// `lastFrame` available for smooth lens redraws.
    func testFlushKeepingImageCancelsOldCommitButPreservesLastFrame() {
        var cache = RendererFrameCache<String>()
        cache.stageDecoded("mac-A-frame-1")
        let taken = cache.takeForDraw()!

        cache.flush(removingImage: false)
        XCTAssertFalse(cache.shouldCommit(renderGeneration: taken.generation))
        XCTAssertEqual(cache.lastFrame, "mac-A-frame-1")
        XCTAssertTrue(cache.requestLensReplay())
        let replay = cache.takeForDraw()
        XCTAssertEqual(replay?.frame, "mac-A-frame-1")
        XCTAssertEqual(replay?.isReplay, true)
        XCTAssertEqual(replay?.generation, cache.generation)
        XCTAssertTrue(cache.shouldCommit(renderGeneration: replay!.generation))
    }

    func testBackgroundedBlocksDrawCommitAndLensReplay() {
        var cache = RendererFrameCache<String>()
        cache.stageDecoded("mac-A-frame-1")
        let taken = cache.takeForDraw()!
        cache.setBackgrounded(true)

        XCTAssertFalse(cache.shouldCommit(renderGeneration: taken.generation))
        XCTAssertFalse(cache.requestLensReplay())
        XCTAssertNil(cache.takeForDraw())
    }
}
