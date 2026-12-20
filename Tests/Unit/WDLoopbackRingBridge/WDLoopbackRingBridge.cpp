#include "WDLoopbackRingBridge.h"
#include "../../../MacVirtualDevices/AudioDriverKit/LoopbackRing.hpp"

struct WDLoopbackRingHandle {
    wired_display::audio::LoopbackRing ring;
};

struct WDVolumeStateHandle {
    wired_display::audio::VolumeControlState state;
};

struct WDZeroTimestampClockHandle {
    wired_display::audio::ZeroTimestampClock clock;
};

extern "C" {

uint32_t wd_ring_frames(void) {
    return wired_display::audio::kRingFrames;
}

uint32_t wd_stream_frames(void) {
    return wired_display::audio::kStreamFrames;
}

uint32_t wd_ring_channels(void) {
    return wired_display::audio::kChannels;
}

WDLoopbackRingHandle* wd_ring_create(void) {
    auto* handle = new WDLoopbackRingHandle();
    handle->ring.Reset();
    return handle;
}

void wd_ring_destroy(WDLoopbackRingHandle* handle) {
    delete handle;
}

void wd_ring_reset(WDLoopbackRingHandle* handle) {
    if (!handle) return;
    handle->ring.Reset();
}

uint64_t wd_ring_written_end(const WDLoopbackRingHandle* handle) {
    if (!handle) return 0;
    return handle->ring.written_end.load(std::memory_order_acquire);
}

void wd_ring_write_from_stream(WDLoopbackRingHandle* handle,
                               const float* stream_ring,
                               uint64_t sample_time,
                               uint32_t frame_count,
                               float gain) {
    if (!handle) return;
    handle->ring.WriteFromStream(stream_ring, sample_time, frame_count, gain);
}

void wd_ring_read_into_stream(const WDLoopbackRingHandle* handle,
                              float* stream_ring,
                              uint64_t sample_time,
                              uint32_t frame_count) {
    if (!handle) return;
    handle->ring.ReadIntoStream(stream_ring, sample_time, frame_count);
}

float wd_volume_scalar_to_db(float scalar) {
    return wired_display::audio::ScalarToDecibel(scalar);
}

float wd_volume_db_to_scalar(float db) {
    return wired_display::audio::DecibelToScalar(db);
}

float wd_volume_linear_gain(float scalar, bool muted) {
    return wired_display::audio::LinearGain(scalar, muted);
}

WDVolumeStateHandle* wd_volume_state_create(void) {
    return new WDVolumeStateHandle();
}

void wd_volume_state_destroy(WDVolumeStateHandle* handle) {
    delete handle;
}

void wd_volume_state_set_scalar(WDVolumeStateHandle* handle, float scalar) {
    if (!handle) return;
    handle->state.SetScalar(scalar);
}

void wd_volume_state_set_db(WDVolumeStateHandle* handle, float db) {
    if (!handle) return;
    handle->state.SetDecibel(db);
}

void wd_volume_state_set_muted(WDVolumeStateHandle* handle, bool muted) {
    if (!handle) return;
    handle->state.SetMuted(muted);
}

float wd_volume_state_current_gain(const WDVolumeStateHandle* handle) {
    if (!handle) return 0.0f;
    return handle->state.CurrentGain();
}

WDZeroTimestampClockHandle* wd_clock_create(uint32_t timebase_numer, uint32_t timebase_denom) {
    auto* handle = new WDZeroTimestampClockHandle();
    handle->clock.Configure(timebase_numer, timebase_denom);
    return handle;
}

void wd_clock_destroy(WDZeroTimestampClockHandle* handle) {
    delete handle;
}

void wd_clock_start(WDZeroTimestampClockHandle* handle, uint64_t now_host_time) {
    if (!handle) return;
    handle->clock.Start(now_host_time);
}

bool wd_clock_advance(WDZeroTimestampClockHandle* handle,
                      uint64_t now_host_time,
                      uint64_t* out_sample_time,
                      uint64_t* out_host_time) {
    if (!handle) return false;
    uint64_t st = 0;
    uint64_t ht = 0;
    bool advanced = handle->clock.Advance(now_host_time, st, ht);
    if (out_sample_time) *out_sample_time = st;
    if (out_host_time) *out_host_time = ht;
    return advanced;
}

uint64_t wd_clock_next_wake(const WDZeroTimestampClockHandle* handle, uint64_t now_host_time) {
    if (!handle) return now_host_time;
    return handle->clock.NextWakeHostTime(now_host_time);
}

double wd_clock_ticks_per_ring(const WDZeroTimestampClockHandle* handle) {
    if (!handle) return 0.0;
    return handle->clock.ticks_per_period;
}

} // extern "C"
