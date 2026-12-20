/// What the encoder does when a frame it accepted never reaches the iPad.
///
/// VideoToolbox reports some failures only in the output callback, after the
/// frame was taken off the queue and its keyframe request cleared. Without a
/// new request the iPad keeps a broken reference chain, or keeps showing the
/// last desktop image when the lost frame was the black frame sent on lock
/// (audit CR-009). Requests are spaced so a failing encoder cannot loop.
public struct EncodeFailureRecovery: Sendable, Equatable {
    public enum Failure: Sendable, Equatable {
        /// The encoder reported an error: the frame may still be referenced.
        case encoderError
        /// The encoder dropped the frame without output.
        case noOutput
        /// The frame was encoded but could not be packaged for sending.
        case packaging
    }

    /// Shortest time between two recovery keyframe requests.
    public let minimumInterval: Double
    private var lastRequest: Double?

    public init(minimumInterval: Double = 0.25) {
        self.minimumInterval = minimumInterval
    }

    /// Whether to ask for a fresh keyframe now.
    /// - Parameters:
    ///   - forced: the lost frame was a requested keyframe.
    ///   - currentLane: the frame belongs to the lane still in use.
    ///   - now: seconds on a monotonic clock.
    public mutating func shouldRequestKeyframe(after failure: Failure, forced: Bool, currentLane: Bool,
                                               now: Double) -> Bool {
        guard currentLane else { return false } // a lane switch sends its own keyframe
        let chainBroken = failure != .noOutput
        guard chainBroken || forced else { return false }
        if let lastRequest, now - lastRequest < minimumInterval { return false }
        lastRequest = now
        return true
    }
}
