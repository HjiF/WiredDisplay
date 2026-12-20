// LoopbackRing.hpp — Pure C++ lock-free loopback ring buffer, volume/mute gain
// state, and stall-resilient zero-timestamp clock shared by
// WiredDisplayAudioDriver (AudioDriverKit .dext) and host unit tests.
//
// Zero DriverKit dependencies, zero locks, zero heap allocations on the RT path.
// Implements frame-by-frame validity [written_end - kRingFrames, written_end)
// matching HAL BUG-028 so a stopped writer reads as silence for any number of
// readers, and Reset() zeroes the sample buffer so an initial gap before the
// first write never leaks audio from a previous session.
//
// Stream DMA buffers use `kStreamFrames` (2048 frames = 42.67 ms @ 48 kHz) as
// the AudioDriverKit `in_zero_timestamp_period` so AudioDeviceStart (including
// PLW-06 on-demand resume) starts ~8x faster than a 16384-frame period while
// keeping the internal loopback history at `kRingFrames` (16384 frames = 341 ms).

#ifndef WIREDDISPLAY_LOOPBACK_RING_HPP
#define WIREDDISPLAY_LOOPBACK_RING_HPP

#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace wired_display::audio {

constexpr double kSampleRate = 48000.0;
constexpr uint32_t kChannels = 2;
constexpr uint32_t kBytesPerFrame = kChannels * sizeof(float);

// Internal loopback ring (~341.33 ms @ 48 kHz), matching HAL kRingFrames.
constexpr uint32_t kRingFrames = 16384;
constexpr uint32_t kRingMask = kRingFrames - 1;
constexpr uint64_t kRingBytes = static_cast<uint64_t>(kRingFrames) * kBytesPerFrame;

// Stream DMA ring & AudioDriverKit zero-timestamp period (2048 frames = 42.67 ms).
// Safe for all standard Core Audio IO buffer sizes (64..2048 frames) while keeping
// AudioDeviceStart / PLW-06 resume latency low.
constexpr uint32_t kStreamFrames = 2048;
constexpr uint32_t kStreamMask = kStreamFrames - 1;
constexpr uint64_t kStreamBytes = static_cast<uint64_t>(kStreamFrames) * kBytesPerFrame;

// Speaker volume range matching HAL WiredDisplayAudio.c (-48...0 dB perceptual quadratic taper).
// Matches macOS built-in speaker loudness: 20% -> -27.2 dB, 50% -> -11.9 dB, 100% -> 0 dB.
constexpr float kVolumeMinDB = -48.0f;
constexpr float kVolumeMaxDB = 0.0f;
constexpr float kVolumeMinGain = 0.0039810717f; // 10^(-48 / 20)

static_assert((kRingFrames & (kRingFrames - 1)) == 0, "kRingFrames must be a power of two");
static_assert((kStreamFrames & (kStreamFrames - 1)) == 0, "kStreamFrames must be a power of two");
static_assert(kStreamFrames <= kRingFrames, "kStreamFrames must not exceed kRingFrames");

inline float ClampScalar(float scalar) {
    if (std::isnan(scalar) || scalar <= 0.0f) return 0.0f;
    if (scalar >= 1.0f) return 1.0f;
    return scalar;
}

inline float ClampDecibel(float db) {
    if (std::isnan(db) || db <= kVolumeMinDB) return kVolumeMinDB;
    if (db >= kVolumeMaxDB) return kVolumeMaxDB;
    return db;
}

inline float ScalarToGain(float scalar) {
    float s = ClampScalar(scalar);
    if (s <= 0.0f) return kVolumeMinGain;
    if (s >= 1.0f) return 1.0f;
    return kVolumeMinGain + (1.0f - kVolumeMinGain) * s * s;
}

inline float ScalarToDecibel(float scalar) {
    float s = ClampScalar(scalar);
    if (s <= 0.0f) return kVolumeMinDB;
    if (s >= 1.0f) return kVolumeMaxDB;
    return 20.0f * std::log10(ScalarToGain(s));
}

inline float DecibelToScalar(float db) {
    float clamped = ClampDecibel(db);
    if (clamped <= kVolumeMinDB) return 0.0f;
    if (clamped >= kVolumeMaxDB) return 1.0f;
    float gain = std::pow(10.0f, clamped / 20.0f);
    float norm = (gain - kVolumeMinGain) / (1.0f - kVolumeMinGain);
    if (norm <= 0.0f) return 0.0f;
    if (norm >= 1.0f) return 1.0f;
    return std::sqrt(norm);
}

inline float LinearGain(float scalar, bool muted) {
    if (muted) return 0.0f;
    float s = ClampScalar(scalar);
    if (s <= 0.0f) return 0.0f;
    if (s >= 1.0f) return 1.0f;
    return ScalarToGain(s);
}

// Lock-free speaker volume & mute state updated from AudioDriverKit control
// callbacks (non-RT) and read in IOOperationHandler (RT).
struct VolumeControlState {
    std::atomic<float> scalar{1.0f};
    std::atomic<bool> muted{false};

    void SetScalar(float s) {
        scalar.store(ClampScalar(s), std::memory_order_release);
    }

    void SetDecibel(float db) {
        scalar.store(DecibelToScalar(db), std::memory_order_release);
    }

    void SetMuted(bool m) {
        muted.store(m, std::memory_order_release);
    }

    float CurrentGain() const {
        return LinearGain(scalar.load(std::memory_order_acquire),
                          muted.load(std::memory_order_acquire));
    }
};

// Stall-resilient monotonic zero-timestamp clock.
// Computes period index directly from (now - anchor) / ticks_per_period in double
// precision (matching HAL GetZeroTimeStamp), using `kStreamFrames` (42.67 ms) per
// zero-timestamp period so stalls or sleep/wake jumps advance in one step without
// falling behind or accumulating integer truncation drift.
struct ZeroTimestampClock {
    double ticks_per_period = 0.0;
    uint64_t half_period_ticks = 0;
    std::atomic<uint64_t> anchor_host_time{0};
    std::atomic<uint64_t> last_period_index{0};

    void Configure(uint32_t timebase_numer, uint32_t timebase_denom) {
        double period_ns = (static_cast<double>(kStreamFrames) / kSampleRate) * 1e9;
        if (timebase_numer == 0 || timebase_denom == 0) {
            ticks_per_period = period_ns;
        } else {
            ticks_per_period = period_ns * (static_cast<double>(timebase_denom) / static_cast<double>(timebase_numer));
        }
        half_period_ticks = static_cast<uint64_t>(ticks_per_period * 0.5);
        if (half_period_ticks == 0) half_period_ticks = 1;
    }

    void Start(uint64_t now_host_time) {
        anchor_host_time.store(now_host_time, std::memory_order_release);
        last_period_index.store(0, std::memory_order_release);
    }

    void Current(uint64_t& out_sample_time, uint64_t& out_host_time) const {
        uint64_t anchor = anchor_host_time.load(std::memory_order_acquire);
        uint64_t count = last_period_index.load(std::memory_order_acquire);
        out_sample_time = count * kStreamFrames;
        out_host_time = anchor + static_cast<uint64_t>(static_cast<double>(count) * ticks_per_period);
    }

    bool Advance(uint64_t now_host_time, uint64_t& out_sample_time, uint64_t& out_host_time) {
        uint64_t anchor = anchor_host_time.load(std::memory_order_acquire);
        if (now_host_time < anchor || ticks_per_period <= 0.0) {
            Current(out_sample_time, out_host_time);
            return false;
        }
        uint64_t count = static_cast<uint64_t>(static_cast<double>(now_host_time - anchor) / ticks_per_period);
        uint64_t prev = last_period_index.load(std::memory_order_acquire);
        while (count > prev &&
               !last_period_index.compare_exchange_weak(
                   prev, count, std::memory_order_release, std::memory_order_relaxed)) {}
        if (count > prev) {
            out_sample_time = count * kStreamFrames;
            out_host_time = anchor + static_cast<uint64_t>(static_cast<double>(count) * ticks_per_period);
            return true;
        }
        Current(out_sample_time, out_host_time);
        return false;
    }

    uint64_t NextWakeHostTime(uint64_t now_host_time) const {
        uint64_t anchor = anchor_host_time.load(std::memory_order_acquire);
        if (ticks_per_period <= 0.0 || now_host_time < anchor) {
            return now_host_time + half_period_ticks;
        }
        uint64_t count = static_cast<uint64_t>(static_cast<double>(now_host_time - anchor) / ticks_per_period);
        uint64_t next_boundary = anchor + static_cast<uint64_t>(static_cast<double>(count + 1) * ticks_per_period) + 1;
        uint64_t half_step = now_host_time + half_period_ticks;
        if (next_boundary <= now_host_time) return half_step;
        return (next_boundary < half_step) ? next_boundary : half_step;
    }
};

// Writes `frame_count` silent frames into a power-of-two circular buffer of `ring_frames`.
inline void ZeroCircularRange(float* ring, uint32_t ring_frames, uint64_t sample_start, uint32_t frame_count) {
    if (frame_count == 0) return;
    const uint32_t mask = ring_frames - 1;
    uint32_t start = static_cast<uint32_t>(sample_start & mask);
    uint32_t first = ring_frames - start;
    if (first > frame_count) first = frame_count;
    std::memset(&ring[start * kChannels], 0, first * kBytesPerFrame);
    if (frame_count > first) {
        std::memset(&ring[0], 0, (frame_count - first) * kBytesPerFrame);
    }
}

// Copies `frame_count` frames between two power-of-two circular buffers of
// potentially different lengths (`dst_frames` and `src_frames`), optionally scaling
// each sample by `gain`. Bounded to at most 3 contiguous chunks; zero locks/allocs.
inline void CopyBetweenRings(float* dst_ring,
                             uint32_t dst_frames,
                             const float* src_ring,
                             uint32_t src_frames,
                             uint64_t sample_start,
                             uint32_t frame_count,
                             float gain = 1.0f) {
    if (frame_count == 0) return;
    if (gain == 0.0f) {
        ZeroCircularRange(dst_ring, dst_frames, sample_start, frame_count);
        return;
    }
    const uint32_t dst_mask = dst_frames - 1;
    const uint32_t src_mask = src_frames - 1;
    uint32_t remaining = frame_count;
    uint64_t pos = sample_start;
    while (remaining > 0) {
        uint32_t dst_idx = static_cast<uint32_t>(pos & dst_mask);
        uint32_t src_idx = static_cast<uint32_t>(pos & src_mask);
        uint32_t chunk = remaining;
        uint32_t dst_avail = dst_frames - dst_idx;
        uint32_t src_avail = src_frames - src_idx;
        if (dst_avail < chunk) chunk = dst_avail;
        if (src_avail < chunk) chunk = src_avail;

        float* dst = &dst_ring[dst_idx * kChannels];
        const float* src = &src_ring[src_idx * kChannels];
        if (gain == 1.0f) {
            std::memcpy(dst, src, chunk * kBytesPerFrame);
        } else {
            const uint32_t n = chunk * kChannels;
            for (uint32_t i = 0; i < n; ++i) {
                dst[i] = src[i] * gain;
            }
        }
        pos += chunk;
        remaining -= chunk;
    }
}

struct LoopbackRing {
    // Exclusive end (in sample time) of frames published into `samples`.
    // Readers only copy frames inside [written_end - kRingFrames, written_end);
    // everything else reads as silence (BUG-028).
    std::atomic<uint64_t> written_end{0};
    // Single producer (WriteFromStream), any number of readers (ReadIntoStream).
    float samples[kRingFrames * kChannels];

    // Non-RT lifecycle reset: clears prior-session audio and resets written_end
    // so any initial gap before the first write in a new session reads as silence.
    void Reset() {
        written_end.store(0, std::memory_order_release);
        std::memset(samples, 0, sizeof(samples));
    }

    // RT-safe write from a `kStreamFrames` stream DMA buffer into this `kRingFrames` ring.
    void WriteFromStream(const float* stream_ring,
                         uint64_t sample_time,
                         uint32_t frame_count,
                         float gain = 1.0f) {
        if (!stream_ring || frame_count == 0 || frame_count > kStreamFrames) return;

        uint64_t end = sample_time + frame_count;
        uint64_t prev = written_end.load(std::memory_order_relaxed);
        // CR-018: frames the producer skipped, [prev, sample_time), become part of the
        // valid window once `end` is published. Their slots still hold audio from one
        // ring length ago, so write silence there first. Only the part that lands
        // inside the new window is cleared: at most kRingFrames - frame_count frames,
        // a bounded memset with no locks or allocation, and only when a gap occurs.
        if (sample_time > prev) {
            uint64_t window_start = (end > kRingFrames) ? (end - kRingFrames) : 0;
            uint64_t gap_start = (prev > window_start) ? prev : window_start;
            if (sample_time > gap_start) {
                ZeroCircularRange(samples, kRingFrames, gap_start, static_cast<uint32_t>(sample_time - gap_start));
            }
        }
        CopyBetweenRings(samples, kRingFrames, stream_ring, kStreamFrames, sample_time, frame_count, gain);

        while (end > prev &&
               !written_end.compare_exchange_weak(
                   prev, end, std::memory_order_release, std::memory_order_relaxed)) {}
    }

    // RT-safe non-destructive read from this `kRingFrames` ring into a `kStreamFrames` stream DMA buffer.
    void ReadIntoStream(float* stream_ring, uint64_t sample_time, uint32_t frame_count) const {
        if (!stream_ring || frame_count == 0 || frame_count > kStreamFrames) return;

        uint64_t end = written_end.load(std::memory_order_acquire);
        uint64_t oldest = (end > kRingFrames) ? (end - kRingFrames) : 0;
        uint64_t req_start = sample_time;
        uint64_t req_end = req_start + frame_count;
        uint64_t valid_start = (req_start > oldest) ? req_start : oldest;
        uint64_t valid_end = (req_end < end) ? req_end : end;

        if (valid_start >= valid_end) {
            ZeroCircularRange(stream_ring, kStreamFrames, req_start, frame_count);
            return;
        }

        uint32_t lead = static_cast<uint32_t>(valid_start - req_start);
        uint32_t valid_count = static_cast<uint32_t>(valid_end - valid_start);
        uint32_t tail = frame_count - lead - valid_count;
        if (lead > 0) ZeroCircularRange(stream_ring, kStreamFrames, req_start, lead);
        CopyBetweenRings(stream_ring, kStreamFrames, samples, kRingFrames, valid_start, valid_count, 1.0f);
        if (tail > 0) ZeroCircularRange(stream_ring, kStreamFrames, valid_end, tail);
    }
};

} // namespace wired_display::audio

#endif /* WIREDDISPLAY_LOOPBACK_RING_HPP */
