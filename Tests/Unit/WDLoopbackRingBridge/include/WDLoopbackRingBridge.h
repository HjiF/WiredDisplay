#ifndef WD_LOOPBACK_RING_BRIDGE_H
#define WD_LOOPBACK_RING_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#include "WDAudioClientPolicyBridge.h"
#include "WDAdminReasonBridge.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WDLoopbackRingHandle WDLoopbackRingHandle;
typedef struct WDVolumeStateHandle WDVolumeStateHandle;
typedef struct WDZeroTimestampClockHandle WDZeroTimestampClockHandle;

uint32_t wd_ring_frames(void);
uint32_t wd_stream_frames(void);
uint32_t wd_ring_channels(void);

WDLoopbackRingHandle* wd_ring_create(void);
void wd_ring_destroy(WDLoopbackRingHandle* handle);
void wd_ring_reset(WDLoopbackRingHandle* handle);
uint64_t wd_ring_written_end(const WDLoopbackRingHandle* handle);

void wd_ring_write_from_stream(WDLoopbackRingHandle* handle,
                               const float* stream_ring,
                               uint64_t sample_time,
                               uint32_t frame_count,
                               float gain);

void wd_ring_read_into_stream(const WDLoopbackRingHandle* handle,
                              float* stream_ring,
                              uint64_t sample_time,
                              uint32_t frame_count);

// Volume/mute helpers (Step 2c)
float wd_volume_scalar_to_db(float scalar);
float wd_volume_db_to_scalar(float db);
float wd_volume_linear_gain(float scalar, bool muted);

WDVolumeStateHandle* wd_volume_state_create(void);
void wd_volume_state_destroy(WDVolumeStateHandle* handle);
void wd_volume_state_set_scalar(WDVolumeStateHandle* handle, float scalar);
void wd_volume_state_set_db(WDVolumeStateHandle* handle, float db);
void wd_volume_state_set_muted(WDVolumeStateHandle* handle, bool muted);
float wd_volume_state_current_gain(const WDVolumeStateHandle* handle);

// Zero-timestamp clock helpers (Step 2c)
WDZeroTimestampClockHandle* wd_clock_create(uint32_t timebase_numer, uint32_t timebase_denom);
void wd_clock_destroy(WDZeroTimestampClockHandle* handle);
void wd_clock_start(WDZeroTimestampClockHandle* handle, uint64_t now_host_time);
bool wd_clock_advance(WDZeroTimestampClockHandle* handle,
                      uint64_t now_host_time,
                      uint64_t* out_sample_time,
                      uint64_t* out_host_time);
uint64_t wd_clock_next_wake(const WDZeroTimestampClockHandle* handle, uint64_t now_host_time);
double wd_clock_ticks_per_ring(const WDZeroTimestampClockHandle* handle);

#ifdef __cplusplus
}
#endif

#endif /* WD_LOOPBACK_RING_BRIDGE_H */
