import WDSession

/// One unit of work moving through `VideoEncoder`'s submit and prepared queues.
public protocol EncoderQueueItem {
    var generation: UInt64 { get }
    var isReplay: Bool { get }
    var forceKeyframe: Bool { get }
    func withForcedKeyframe(_ also: Bool) -> Self
}

/// Pure state machine for `VideoEncoder`'s Stage 1 (`heldForBacklog` + `waitingSubmit`)
/// under `stateLock` (audit CR-008).
///
/// Guarantees:
/// 1. A delayed backlog retry (`A`) released after a newer capture (`B`) has
///    entered `waitingSubmit`, conversion (GPU or direct), or `encodeQueue` can
///    never enter conversion or regress frame order.
/// 2. Any `forceKeyframe` carried by a superseded or rejected item—including one
///    inherited from a cleared `heldForBacklog`—is preserved either on the newer
///    queued item or via `restoreKeyframe == true`.
public struct EncoderSubmitQueue<Item: EncoderQueueItem> {
    public enum HoldOutcome {
        case rejected
        case held(replaced: Item?, startRetry: Bool)
    }

    public enum ScheduleOutcome {
        case rejectedByBacklog
        case rejectedStale(replacedBacklog: Item?, restoreKeyframe: Bool)
        case rejectedByWaiting(replacedBacklog: Item?)
        case queued(replacedBacklog: Item?, replacedWaiting: Item?)
        case startNow(Item, replacedBacklog: Item?)
    }

    public private(set) var submitting: Bool = false
    public private(set) var inFlightGPU: Int = 0
    public private(set) var waitingSubmit: Item?
    public private(set) var heldForBacklog: Item?
    public private(set) var backlogRetryScheduled: Bool = false
    public private(set) var latestScheduledGeneration: UInt64 = 0

    public init() {}

    /// Holds an item while the send queue is at or above `backlogLimit`.
    public mutating func holdForBacklog(_ item: Item) -> HoldOutcome {
        if let held = heldForBacklog,
           !FrameSampling.mayReplace(current: held.generation, currentReplay: held.isReplay,
                                     incoming: item.generation, incomingReplay: item.isReplay) {
            heldForBacklog = held.withForcedKeyframe(item.forceKeyframe)
            return .rejected
        }
        let replaced = heldForBacklog
        heldForBacklog = item.withForcedKeyframe(replaced?.forceKeyframe ?? false)
        guard !backlogRetryScheduled else {
            return .held(replaced: replaced, startRetry: false)
        }
        backlogRetryScheduled = true
        return .held(replaced: replaced, startRetry: true)
    }

    /// Pops the held backlog frame when `retryHeldFrame()` wakes up.
    public mutating func takeHeldForRetry() -> Item? {
        backlogRetryScheduled = false
        defer { heldForBacklog = nil }
        return heldForBacklog
    }

    /// Clears held backlog on invalidation.
    public mutating func clearBacklogOnInvalidate() {
        heldForBacklog = nil
        backlogRetryScheduled = false
    }

    /// Schedules an item into Stage 1 when send backlog has room.
    public mutating func schedule(_ item: Item, maxInFlightGPU: Int = 2) -> ScheduleOutcome {
        let staleHeld = heldForBacklog
        if let staleHeld,
           !FrameSampling.mayReplace(current: staleHeld.generation, currentReplay: staleHeld.isReplay,
                                     incoming: item.generation, incomingReplay: item.isReplay) {
            heldForBacklog = staleHeld.withForcedKeyframe(item.forceKeyframe)
            return .rejectedByBacklog
        }
        heldForBacklog = nil
        let effective = item.withForcedKeyframe(staleHeld?.forceKeyframe ?? false)

        // CR-008: reject any stale retry/capture older than the newest generation
        // already accepted into submit/conversion so it can never race ahead of a
        // newer frame's async GPU conversion or waste work.
        if effective.generation < latestScheduledGeneration {
            if let waiting = waitingSubmit {
                waitingSubmit = waiting.withForcedKeyframe(effective.forceKeyframe)
                return .rejectedStale(replacedBacklog: staleHeld, restoreKeyframe: false)
            }
            return .rejectedStale(replacedBacklog: staleHeld, restoreKeyframe: effective.forceKeyframe)
        }

        if submitting || inFlightGPU >= maxInFlightGPU {
            if let replaced = waitingSubmit {
                if !FrameSampling.mayReplace(current: replaced.generation, currentReplay: replaced.isReplay,
                                             incoming: effective.generation, incomingReplay: effective.isReplay) {
                    // Carry `effective.forceKeyframe` (not just `item.forceKeyframe`) so a
                    // keyframe request inherited from `staleHeld` is never lost (CR-008).
                    waitingSubmit = replaced.withForcedKeyframe(effective.forceKeyframe)
                    return .rejectedByWaiting(replacedBacklog: staleHeld)
                }
                waitingSubmit = effective.withForcedKeyframe(replaced.forceKeyframe)
                latestScheduledGeneration = max(latestScheduledGeneration, effective.generation)
                return .queued(replacedBacklog: staleHeld, replacedWaiting: replaced)
            }
            waitingSubmit = effective
            latestScheduledGeneration = max(latestScheduledGeneration, effective.generation)
            return .queued(replacedBacklog: staleHeld, replacedWaiting: nil)
        }

        submitting = true
        latestScheduledGeneration = max(latestScheduledGeneration, effective.generation)
        return .startNow(effective, replacedBacklog: staleHeld)
    }

    public mutating func nextAfterSubmit(maxInFlightGPU: Int = 2) -> Item? {
        guard inFlightGPU < maxInFlightGPU, let waiting = waitingSubmit else {
            submitting = false
            return nil
        }
        waitingSubmit = nil
        return waiting
    }

    public mutating func noteGPUStarted() {
        inFlightGPU += 1
    }

    public mutating func releaseGPUSlot(maxInFlightGPU: Int = 2) -> Item? {
        inFlightGPU = max(0, inFlightGPU - 1)
        guard !submitting, inFlightGPU < maxInFlightGPU, let waiting = waitingSubmit else { return nil }
        waitingSubmit = nil
        submitting = true
        return waiting
    }

    public mutating func clearPendingOnInvalidate() {
        waitingSubmit = nil
        heldForBacklog = nil
    }
}

/// Pure state machine for `VideoEncoder`'s Stage 2 (`pendingEncode` + `latestPreparedGeneration`)
/// under `encodeHandoffLock` (audit CR-008).
public struct EncoderPreparedQueue<Item: EncoderQueueItem> {
    public enum EnqueueOutcome {
        case rejected(restoreKeyframe: Bool)
        case queued(replaced: Item?)
        case startNow(Item)
    }

    public private(set) var encodeRunning: Bool = false
    public private(set) var inFlightEncode: Int = 0
    public private(set) var pendingEncode: Item?
    public private(set) var latestPreparedGeneration: UInt64 = 0

    public init() {}

    public mutating func enqueue(_ item: Item, maxInFlightEncode: Int) -> EnqueueOutcome {
        let allowed = item.generation >= latestPreparedGeneration &&
            (pendingEncode.map {
                FrameSampling.mayReplace(current: $0.generation, currentReplay: $0.isReplay,
                                         incoming: item.generation, incomingReplay: item.isReplay)
            } ?? true)
        guard allowed else {
            if let pending = pendingEncode {
                // Attach the rejected item's keyframe request directly to the newer
                // pending frame so recovery happens immediately without a 100 ms wait.
                pendingEncode = pending.withForcedKeyframe(item.forceKeyframe)
                return .rejected(restoreKeyframe: false)
            }
            return .rejected(restoreKeyframe: item.forceKeyframe)
        }
        latestPreparedGeneration = item.generation
        if encodeRunning || inFlightEncode >= maxInFlightEncode {
            let replaced = pendingEncode
            pendingEncode = item.withForcedKeyframe(replaced?.forceKeyframe ?? false)
            return .queued(replaced: replaced)
        }
        encodeRunning = true
        inFlightEncode += 1
        return .startNow(item)
    }

    public mutating func nextAfterEncode(maxInFlightEncode: Int) -> Item? {
        if inFlightEncode < maxInFlightEncode, let next = pendingEncode {
            pendingEncode = nil
            inFlightEncode += 1
            return next
        }
        encodeRunning = false
        return nil
    }

    public mutating func releaseEncodeSlot(maxInFlightEncode: Int) -> Item? {
        inFlightEncode = max(0, inFlightEncode - 1)
        guard !encodeRunning, inFlightEncode < maxInFlightEncode, let pending = pendingEncode else { return nil }
        pendingEncode = nil
        encodeRunning = true
        inFlightEncode += 1
        return pending
    }

    public mutating func clearPendingOnInvalidate() {
        pendingEncode = nil
    }
}

extension EncoderSubmitQueue: Sendable where Item: Sendable {}
extension EncoderPreparedQueue: Sendable where Item: Sendable {}
