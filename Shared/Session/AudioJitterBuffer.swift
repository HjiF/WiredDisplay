import Foundation
import os

/// Smooths network audio for a real-time render callback (spec §7).
///
/// - Producer: network thread pushes 16-bit interleaved packets.
/// - Consumer: the audio render thread pulls Float32 frames; it never blocks
///   for long (one short unfair lock) and never allocates.
/// - Starts output only after `targetFrames` are buffered (prebuffer), plays
///   silence on underrun and re-prebuffers, and drops the oldest audio when
///   more than `maxFrames` pile up, so latency stays bounded.
/// - Clock drift (Mac and iPad audio clocks differ by tens of ppm): when the
///   level leaves a band around the target, one frame per pull is skipped
///   (too full) or repeated (too empty) until it is back near the target.
///   Measured before (client.log): latency wandered 19-84 ms and a slow
///   drain ended in an underrun (30 ms gap, click) about every 10 minutes.
public final class AudioJitterBuffer: @unchecked Sendable {
    public struct Stats: Sendable, Equatable {
        public var underruns = 0
        public var droppedFrames = 0
        public var bufferedFrames = 0
        /// Frames skipped or repeated for drift correction.
        public var driftCorrections = 0
    }

    public struct Profile: Sendable, Equatable {
        public let targetFrames: Int
        public let maxFrames: Int

        public init(targetFrames: Int, maxFrames: Int) {
            precondition(targetFrames >= 1 && maxFrames >= targetFrames)
            self.targetFrames = targetFrames
            self.maxFrames = maxFrames
        }

        /// Low-latency USB-C profile (30 ms target / 100 ms cap at 48 kHz).
        public static let wired = Profile(targetFrames: 1440, maxFrames: 4800)

        /// Wi-Fi / Direct Wi-Fi (AWDL) profile (60 ms target / 240 ms cap at 48 kHz):
        /// absorbs periodic AWDL channel-hop pauses and TCP burst clumping without
        /// entering underrun/overflow oscillation.
        public static let wifi = Profile(targetFrames: 2880, maxFrames: 11520)
    }

    public let channels: Int
    public var targetFrames: Int { state.withLock { $0.targetFrames } }
    public var maxFrames: Int { state.withLock { $0.maxFrames } }

    private struct State {
        var targetFrames: Int
        var maxFrames: Int
        var capacity: Int
        /// Drift band: correct above `high` or below `low`, stop once within
        /// `settle` of the target.
        var high: Int
        var low: Int
        var settle: Int
        /// Short ramp (~0.67 ms at 48 kHz) to prevent audible clicks on underrun/recovery;
        /// disabled for tiny synthetic test buffers (`targetFrames < 64`).
        var fadeFrames: Int
        /// Crossfade length (~1.33 ms at 48 kHz) used when trimming stale audio during
        /// post-underrun recovery so splices remain smooth on tonal signals.
        var crossfadeFrames: Int
        /// Duration (in output frames, ~250 ms at 48 kHz) after an underrun during which
        /// burst arrivals above `high` are trimmed back to `targetFrames`.
        var recoveryWindowFrames: Int
        var ring: [Float]
        var readIndex = 0   // in frames
        var count = 0       // frames buffered
        var playing = false
        var accepting = true
        var stats = Stats()
        /// +1 skipping (too full), -1 repeating (too empty), 0 none.
        var correcting = 0
        /// Preallocated per-channel last output sample for click-free decay on underrun.
        var lastSample: [Float]
        /// Remaining fade-in frames after recovering from an underrun.
        var fadeInRemaining = 0
        var hadUnderrun = false
        /// Remaining playback frames in the post-underrun recovery trim window.
        var recoveryTrimRemaining = 0

        mutating func apply(targetFrames: Int, maxFrames: Int, ring: [Float]) {
            self.targetFrames = targetFrames
            self.maxFrames = maxFrames
            self.capacity = maxFrames + SessionConstants.maxAudioFramesPerPacket
            self.high = targetFrames + max(targetFrames / 3, 1)
            self.low = targetFrames >= 64 ? (targetFrames * 2) / 3 : targetFrames / 2
            self.settle = max(targetFrames / 12, 1)
            self.fadeFrames = targetFrames >= 64 ? 32 : 0
            self.crossfadeFrames = targetFrames >= 64 ? min(64, targetFrames / 4) : 0
            self.recoveryWindowFrames = targetFrames >= 64 ? 12_000 : 0
            self.ring = ring
            self.readIndex = 0
            self.count = 0
            self.playing = false
            self.correcting = 0
            self.fadeInRemaining = 0
            self.hadUnderrun = false
            self.recoveryTrimRemaining = 0
            for i in 0..<lastSample.count { lastSample[i] = 0 }
        }
    }

    private let state: OSAllocatedUnfairLock<State>

    public convenience init(channels: Int, profile: Profile) {
        self.init(channels: channels, targetFrames: profile.targetFrames, maxFrames: profile.maxFrames)
    }

    public init(channels: Int, targetFrames: Int, maxFrames: Int) {
        precondition(channels >= 1 && targetFrames >= 1 && maxFrames >= targetFrames)
        self.channels = channels
        var initial = State(
            targetFrames: targetFrames,
            maxFrames: maxFrames,
            capacity: maxFrames + SessionConstants.maxAudioFramesPerPacket,
            high: targetFrames + max(targetFrames / 3, 1),
            low: targetFrames >= 64 ? (targetFrames * 2) / 3 : targetFrames / 2,
            settle: max(targetFrames / 12, 1),
            fadeFrames: targetFrames >= 64 ? 32 : 0,
            crossfadeFrames: targetFrames >= 64 ? min(64, targetFrames / 4) : 0,
            recoveryWindowFrames: targetFrames >= 64 ? 12_000 : 0,
            ring: [],
            lastSample: [Float](repeating: 0, count: channels))
        initial.ring = [Float](repeating: 0, count: initial.capacity * channels)
        state = OSAllocatedUnfairLock(initialState: initial)
    }

    /// Reconfigures target/cap headroom (e.g. switching between USB-C and Wi-Fi).
    /// No-op when the profile already matches. Allocates and frees the backing
    /// ring outside the unfair lock so the RT audio render thread never waits on
    /// heap operations. Call from the session queue, never from a render callback.
    public func configure(_ profile: Profile) {
        let needsUpdate = state.withLock {
            $0.targetFrames != profile.targetFrames || $0.maxFrames != profile.maxFrames
        }
        guard needsUpdate else { return }
        let newCapacity = profile.maxFrames + SessionConstants.maxAudioFramesPerPacket
        let newRing = [Float](repeating: 0, count: newCapacity * channels)
        let oldRing: [Float] = state.withLock { s in
            guard s.targetFrames != profile.targetFrames || s.maxFrames != profile.maxFrames else { return [] }
            let previous = s.ring
            s.apply(targetFrames: profile.targetFrames, maxFrames: profile.maxFrames, ring: newRing)
            return previous
        }
        _ = oldRing
    }

    public var stats: Stats { state.withLock { var s = $0.stats; s.bufferedFrames = $0.count; return s } }

    public func reset() {
        state.withLock {
            $0.readIndex = 0
            $0.count = 0
            $0.playing = false
            $0.correcting = 0
            $0.fadeInRemaining = 0
            $0.hadUnderrun = false
            $0.recoveryTrimRemaining = 0
            for i in 0..<$0.lastSample.count { $0.lastSample[i] = 0 }
        }
    }

    /// Pauses or resumes packet ingestion (e.g. while `AVAudioSession` reconfigures
    /// for a microphone toggle). Clearing on both transitions prevents stale packets
    /// from piling up into fake overflows/underruns while the audio engine is stopped.
    public func setAccepting(_ accepting: Bool) {
        state.withLock {
            $0.accepting = accepting
            $0.readIndex = 0
            $0.count = 0
            $0.playing = false
            $0.correcting = 0
            $0.fadeInRemaining = 0
            $0.hadUnderrun = false
            $0.recoveryTrimRemaining = 0
            for i in 0..<$0.lastSample.count { $0.lastSample[i] = 0 }
        }
    }

    /// Network side. Packets whose channel count does not match are ignored.
    public func push(_ packet: AudioPacket) {
        guard Int(packet.channels) == channels else { return }
        let frames = packet.frameCount
        guard frames > 0 else { return }
        guard state.withLock({ $0.accepting }) else { return }
        // Pre-convert Int16 -> Float outside the RT lock so the audio render thread never waits on conversion.
        let sampleCount = frames * channels
        let converted = [Float](unsafeUninitializedCapacity: sampleCount) { dst, initialized in
            for i in 0..<sampleCount {
                dst[i] = Float(packet.samples[i]) * (1.0 / 32768.0)
            }
            initialized = sampleCount
        }
        state.withLock { s in
            guard s.accepting else { return }
            let capacity = s.capacity
            for frame in 0..<frames {
                let write = (s.readIndex + s.count) % capacity
                let dstBase = write * channels
                let srcBase = frame * channels
                for channel in 0..<channels {
                    s.ring[dstBase + channel] = converted[srcBase + channel]
                }
                if s.count < capacity {
                    s.count += 1
                } else {
                    s.readIndex = (s.readIndex + 1) % capacity
                    s.stats.droppedFrames += 1
                }
            }
            let wasPlaying = s.playing
            if s.count > s.maxFrames {
                // Too far behind real time: drop down to the target latency.
                let drop = s.count - s.targetFrames
                Self.trimOldest(&s, drop: drop, channels: channels, smooth: wasPlaying)
            } else if s.recoveryTrimRemaining > 0 && s.count > s.high {
                // Within the post-underrun recovery window (~250 ms): a radio pause burst
                // arrived right after silence. Trim stale queued audio back to target with
                // an in-place crossfade so Both Speakers returns to sync immediately.
                let drop = s.count - s.targetFrames
                Self.trimOldest(&s, drop: drop, channels: channels, smooth: wasPlaying)
            }
            if !s.playing && s.count >= s.targetFrames {
                s.playing = true
                if s.hadUnderrun {
                    s.fadeInRemaining = s.fadeFrames
                    s.hadUnderrun = false
                }
            }
        }
    }

    /// Drops `drop` oldest frames from the ring. When `smooth` is true and playback
    /// is live, linearly crossfades the departing audio into the new read head in-place
    /// (zero allocations) so the splice does not click on tonal audio.
    private static func trimOldest(_ s: inout State, drop: Int, channels: Int, smooth: Bool) {
        guard drop > 0, drop < s.count else { return }
        let capacity = s.capacity
        let newRead = (s.readIndex + drop) % capacity
        if smooth && s.crossfadeFrames > 0 {
            let xfade = min(s.crossfadeFrames, min(drop, s.count - drop))
            if xfade > 0 {
                let denom = Float(xfade + 1)
                for i in 0..<xfade {
                    let t = Float(i + 1) / denom
                    let oldBase = ((s.readIndex + i) % capacity) * channels
                    let newBase = ((newRead + i) % capacity) * channels
                    for c in 0..<channels {
                        s.ring[newBase + c] = s.ring[oldBase + c] * (1.0 - t) + s.ring[newBase + c] * t
                    }
                }
            }
        }
        s.readIndex = newRead
        s.count -= drop
        s.stats.droppedFrames += drop
    }

    /// Render side: fills `frames` frames into per-channel (deinterleaved)
    /// buffers. Missing channels in `buffers` are skipped; extra output
    /// channels get the last source channel (mono -> stereo).
    public func pull(into buffers: [UnsafeMutablePointer<Float>], frames: Int) {
        guard !buffers.isEmpty, frames > 0 else { return }
        // Unchecked: the closure runs synchronously under the lock; the raw
        // output pointers never escape it.
        state.withLockUnchecked { s in
            fill(&s, count: buffers.count, frames: frames) { buffers[$0] }
        }
    }

    /// Same as `pull(into:frames:)` for up to two output channels, without
    /// building an array: for render callbacks, which must not allocate.
    public func pull(_ first: UnsafeMutablePointer<Float>?, _ second: UnsafeMutablePointer<Float>?, frames: Int) {
        let count = first == nil ? 0 : second == nil ? 1 : 2
        guard count > 0, frames > 0 else { return }
        state.withLockUnchecked { s in
            fill(&s, count: count, frames: frames) { $0 == 0 ? first! : second! }
        }
    }

    private func fill(_ s: inout State, count outputs: Int, frames: Int,
                      buffer: (Int) -> UnsafeMutablePointer<Float>) {
        var produced = 0
        let capacity = s.capacity
        let fadeFrames = s.fadeFrames
        if s.playing {
            // Drift correction: at most one frame per pull, so it is inaudible.
            if s.count > s.high { s.correcting = 1 } else if s.count < s.low { s.correcting = -1 }
            else if abs(s.count - s.targetFrames) <= s.settle { s.correcting = 0 }
            let repeatLast = s.correcting < 0 && frames > 1 && s.count > 0
            let wanted = repeatLast ? frames - 1 : frames
            produced = min(wanted, s.count)
            for frame in 0..<produced {
                let read = (s.readIndex + frame) % capacity
                for index in 0..<outputs {
                    buffer(index)[frame] = s.ring[read * channels + min(index, channels - 1)]
                }
            }
            s.readIndex = (s.readIndex + produced) % capacity
            s.count -= produced
            if repeatLast, produced == wanted, produced > 0 {
                for index in 0..<outputs { buffer(index)[produced] = buffer(index)[produced - 1] }
                produced += 1
                s.stats.driftCorrections += 1
            } else if s.correcting > 0, s.count > 1 {
                s.readIndex = (s.readIndex + 1) % capacity // skip one frame
                s.count -= 1
                s.stats.driftCorrections += 1
            }
            if s.recoveryTrimRemaining > 0 && produced > 0 {
                s.recoveryTrimRemaining = max(0, s.recoveryTrimRemaining - produced)
            }
            // Smooth fade-in when resuming after a dropout.
            if s.fadeInRemaining > 0 && produced > 0 && fadeFrames > 0 {
                let ramp = min(produced, s.fadeInRemaining)
                let startStep = fadeFrames - s.fadeInRemaining
                for i in 0..<ramp {
                    let gain = Float(startStep + i + 1) / Float(fadeFrames)
                    for index in 0..<outputs { buffer(index)[i] *= gain }
                }
                s.fadeInRemaining -= ramp
            }
            if produced > 0 {
                for c in 0..<channels {
                    s.lastSample[c] = buffer(min(c, outputs - 1))[produced - 1]
                }
            }
            if produced < frames {
                s.playing = false // re-prebuffer before resuming
                s.correcting = 0
                s.stats.underruns += 1
                s.recoveryTrimRemaining = s.recoveryWindowFrames
                if fadeFrames > 0 {
                    s.hadUnderrun = true
                    if produced > 0 {
                        // Ramp the tail of produced audio smoothly down to zero.
                        let ramp = min(produced, fadeFrames)
                        let start = produced - ramp
                        for i in 0..<ramp {
                            let gain = Float(ramp - 1 - i) / Float(ramp)
                            for index in 0..<outputs { buffer(index)[start + i] *= gain }
                        }
                    } else {
                        // Buffer was already empty: decay smoothly from lastSample to zero.
                        let ramp = min(frames, fadeFrames)
                        for i in 0..<ramp {
                            let gain = Float(ramp - 1 - i) / Float(ramp)
                            for index in 0..<outputs {
                                buffer(index)[i] = s.lastSample[min(index, channels - 1)] * gain
                            }
                        }
                        produced = ramp
                    }
                    for c in 0..<channels { s.lastSample[c] = 0 }
                }
            }
        }
        for index in 0..<outputs where produced < frames {
            (buffer(index) + produced).update(repeating: 0, count: frames - produced)
        }
    }
}

public enum PCM {
    /// Float [-1, 1] (deinterleaved, one pointer per channel) -> Int16 interleaved, clipped.
    public static func interleave(_ channels: [UnsafePointer<Float>], frames: Int) -> [Int16] {
        var out = [Int16](repeating: 0, count: frames * channels.count)
        for frame in 0..<frames {
            for (index, channel) in channels.enumerated() {
                let value = max(-1, min(1, channel[frame]))
                out[frame * channels.count + index] = Int16((value * 32767).rounded())
            }
        }
        return out
    }
}
