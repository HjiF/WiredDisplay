/// Owns the renderer's `pending` frame slot, `lastFrame` lens-replay cache,
/// background gate, and flush `generation` as one state machine so taking a
/// frame to draw and caching it as `lastFrame` happen atomically under the
/// same lock (audit CR-006).
///
/// Before CR-006, `MetalVideoRenderer.drawPending()` took `(pending, generation)`
/// in one lock and updated `lastFrame` in a second lock without re-checking
/// `generation`. A `flush(removingImage: true)` between those two locks cleared
/// `lastFrame` and bumped `generation`, only for the second lock to write the
/// stale session's frame back into `lastFrame`; a later `setLens(...)` then
/// replayed the previous Mac's image under the new generation.
public struct RendererFrameCache<Frame> {
    public struct Pending {
        public let frame: Frame
        public let isReplay: Bool

        public init(frame: Frame, isReplay: Bool) {
            self.frame = frame
            self.isReplay = isReplay
        }
    }

    public private(set) var pending: Pending?
    public private(set) var lastFrame: Frame?
    public private(set) var generation: Int = 0
    public private(set) var backgrounded: Bool = false

    public init() {}

    public mutating func setBackgrounded(_ isBackground: Bool) {
        backgrounded = isBackground
        if isBackground { pending = nil }
    }

    /// Stages a freshly decoded frame for presentation.
    /// Returns whether the caller must schedule a new draw pass and any live
    /// frame that was replaced before reaching the screen.
    @discardableResult
    public mutating func stageDecoded(_ frame: Frame) -> (shouldScheduleDraw: Bool, replaced: Frame?) {
        let had = pending != nil
        let replaced = (pending?.isReplay == false) ? pending?.frame : nil
        pending = Pending(frame: frame, isReplay: false)
        return (!had, replaced)
    }

    /// Takes the pending frame for drawing and caches it as `lastFrame` (when
    /// live) in a single atomic transition, returning the `generation` that
    /// must still match when committing the Metal command buffer.
    public mutating func takeForDraw() -> (frame: Frame, isReplay: Bool, generation: Int)? {
        guard !backgrounded, let current = pending else { return nil }
        pending = nil
        if !current.isReplay {
            lastFrame = current.frame
        }
        return (current.frame, current.isReplay, generation)
    }

    /// Drops the currently pending frame (for example after drawable timeout retries).
    @discardableResult
    public mutating func dropPending() -> Pending? {
        defer { pending = nil }
        return pending
    }

    /// Schedules a replay of `lastFrame` for a lens transition when no newer
    /// frame is already waiting.
    public mutating func requestLensReplay() -> Bool {
        guard !backgrounded, pending == nil, let cached = lastFrame else { return false }
        pending = Pending(frame: cached, isReplay: true)
        return true
    }

    /// Flushes queued frames and advances `generation`. When `removingImage` is
    /// true (disconnect or switching Mac), `lastFrame` is also cleared so no
    /// subsequent lens replay can resurrect a previous session's picture.
    public mutating func flush(removingImage: Bool) {
        pending = nil
        if removingImage { lastFrame = nil }
        generation &+= 1
    }

    /// Whether a frame taken at `renderGeneration` may still be committed.
    public func shouldCommit(renderGeneration: Int) -> Bool {
        !backgrounded && generation == renderGeneration
    }
}

extension RendererFrameCache.Pending: Sendable where Frame: Sendable {}
extension RendererFrameCache: Sendable where Frame: Sendable {}
