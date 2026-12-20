/// Whether the current video session has handed a frame to an open transport.
/// Setup guidance reads it to tell "sending" from "waiting".
///
/// Each session gets a generation: an encoder callback from an earlier
/// session, arriving after `reset()`, cannot mark the new one. Only a frame
/// the transport accepted counts, not one refused by a closed socket (audit CR-015).
public struct FirstFrameMark: Sendable, Equatable {
    public private(set) var generation: UInt64 = 0
    public private(set) var sent = false

    public init() {}

    /// A video session ended; frames from it no longer count.
    public mutating func reset() {
        generation &+= 1
        sent = false
    }

    /// - Parameters:
    ///   - generation: the generation read when the session's encoder started.
    ///   - accepted: the transport queued the frame.
    public mutating func frameSent(generation: UInt64, accepted: Bool) {
        if accepted && generation == self.generation { sent = true }
    }
}
