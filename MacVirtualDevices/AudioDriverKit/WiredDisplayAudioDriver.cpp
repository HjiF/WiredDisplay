// WiredDisplayAudioDriver.cpp — AudioDriverKit virtual audio driver (K-010 Step 2c).
//
// Two one-way loopback channels, four IOUserAudioDevice instances (D-017, D-032):
//   Speaker channel: "iPad Speaker (DriverKit)" (output, visible, volume+mute)
//                 -> "iPad Speaker Tap (DriverKit)" (input, hidden)
//   Mic channel:     "iPad Microphone Feed (DriverKit)" (output, hidden)
//                 -> "iPad Microphone (DriverKit)" (input, visible)
//
// Fixed format: 48 kHz, 2 channels, Float32 interleaved.
// RT IO path (IOOperationHandler): zero locks, zero heap allocations, bounded
// copies via LoopbackRing.hpp (BUG-028 frame-validity window) with lock-free
// speaker volume/mute gain and stall-resilient zero-timestamp clocks.

#include "WiredDisplayAudioDriver.h"
#include "SpeakerVolumeControl.h"
#include "SpeakerMuteControl.h"
#include "LoopbackRing.hpp"

#include <AudioDriverKit/AudioDriverKit.h>
#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/IOMemoryMap.h>
#include <DriverKit/OSString.h>
#include <DriverKit/OSSharedPtr.h>

#include <atomic>
#include <cstring>

using wired_display::audio::kBytesPerFrame;
using wired_display::audio::kChannels;
using wired_display::audio::kSampleRate;
using wired_display::audio::kStreamBytes;
using wired_display::audio::kStreamFrames;
using wired_display::audio::kVolumeMaxDB;
using wired_display::audio::kVolumeMinDB;
using wired_display::audio::LoopbackRing;
using wired_display::audio::VolumeControlState;
using wired_display::audio::ZeroTimestampClock;

// MARK: - SpeakerVolumeControl

struct SpeakerVolumeControl_IVars {
    VolumeControlState* state = nullptr;
};

void SpeakerVolumeControl::free() {
    IOSafeDeleteNULL(ivars, SpeakerVolumeControl_IVars, 1);
    super::free();
}

void SpeakerVolumeControl::BindState(void* state_ptr) {
    if (!ivars) {
        ivars = IONewZero(SpeakerVolumeControl_IVars, 1);
    }
    if (ivars) {
        ivars->state = static_cast<VolumeControlState*>(state_ptr);
    }
}

kern_return_t SpeakerVolumeControl::HandleChangeDecibelValue(float in_decibel_value) {
    kern_return_t kr = super::HandleChangeDecibelValue(in_decibel_value);
    if (kr == kIOReturnSuccess && ivars && ivars->state) {
        ivars->state->SetDecibel(in_decibel_value);
    }
    return kr;
}

kern_return_t SpeakerVolumeControl::HandleChangeScalarValue(float in_scalar_value) {
    kern_return_t kr = super::HandleChangeScalarValue(in_scalar_value);
    if (kr == kIOReturnSuccess && ivars && ivars->state) {
        ivars->state->SetScalar(in_scalar_value);
    }
    return kr;
}

// MARK: - SpeakerMuteControl

struct SpeakerMuteControl_IVars {
    VolumeControlState* state = nullptr;
};

void SpeakerMuteControl::free() {
    IOSafeDeleteNULL(ivars, SpeakerMuteControl_IVars, 1);
    super::free();
}

void SpeakerMuteControl::BindState(void* state_ptr) {
    if (!ivars) {
        ivars = IONewZero(SpeakerMuteControl_IVars, 1);
    }
    if (ivars) {
        ivars->state = static_cast<VolumeControlState*>(state_ptr);
    }
}

kern_return_t SpeakerMuteControl::HandleChangeControlValue(bool in_control_value) {
    kern_return_t kr = super::HandleChangeControlValue(in_control_value);
    if (kr == kIOReturnSuccess && ivars && ivars->state) {
        ivars->state->SetMuted(in_control_value);
    }
    return kr;
}

// MARK: - Driver internals

namespace {

constexpr size_t kDeviceCount = 4;

IOUserAudioStreamBasicDescription MakeStreamFormat() {
    IOUserAudioStreamBasicDescription fmt{};
    fmt.mSampleRate = kSampleRate;
    fmt.mFormatID = IOUserAudioFormatID::LinearPCM;
    fmt.mFormatFlags = static_cast<IOUserAudioFormatFlags>(FormatFlagsNativeFloatPacked);
    fmt.mBytesPerPacket = kBytesPerFrame;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = kBytesPerFrame;
    fmt.mChannelsPerFrame = kChannels;
    fmt.mBitsPerChannel = 32;
    return fmt;
}

struct LoopbackChannel {
    std::atomic<uint32_t> active_devices{0};
    ZeroTimestampClock clock;
    LoopbackRing ring;
};

struct DeviceSlot {
    OSSharedPtr<IOUserAudioDevice> device;
    OSSharedPtr<IOUserAudioStream> stream;
    OSSharedPtr<IOBufferMemoryDescriptor> buffer;
    OSSharedPtr<IOMemoryMap> mapping;
    float* stream_samples = nullptr;
    LoopbackChannel* channel = nullptr;
    IOUserAudioObjectID object_id = 0;
    bool is_input = false;
    std::atomic<bool> running{false};

    void Reset() {
        stream_samples = nullptr;
        channel = nullptr;
        object_id = 0;
        is_input = false;
        running.store(false, std::memory_order_relaxed);
        stream.reset();
        mapping.reset();
        buffer.reset();
        device.reset();
    }
};

} // namespace

struct WiredDisplayAudioDriver_IVars {
    OSSharedPtr<IODispatchQueue> work_queue;

    LoopbackChannel speaker_channel;
    LoopbackChannel mic_channel;

    VolumeControlState speaker_volume_state;
    OSSharedPtr<SpeakerVolumeControl> speaker_volume_control;
    OSSharedPtr<SpeakerMuteControl> speaker_mute_control;

    // Indices: 0 = speaker, 1 = speakerTap, 2 = microphone, 3 = microphoneFeed.
    DeviceSlot devices[kDeviceCount];

    OSSharedPtr<IOTimerDispatchSource> clock_timer;
    OSSharedPtr<OSAction> clock_action;

    mach_timebase_info_data_t timebase{};
    std::atomic<uint32_t> total_active_devices{0};
};

bool WiredDisplayAudioDriver::init() {
    if (!super::init()) return false;
    ivars = IONewZero(WiredDisplayAudioDriver_IVars, 1);
    if (!ivars) return false;
    mach_timebase_info(&ivars->timebase);
    ivars->speaker_channel.clock.Configure(ivars->timebase.numer, ivars->timebase.denom);
    ivars->mic_channel.clock.Configure(ivars->timebase.numer, ivars->timebase.denom);
    return true;
}

void WiredDisplayAudioDriver::free() {
    if (ivars) {
        if (ivars->clock_timer) {
            ivars->clock_timer->Cancel(nullptr);
        }
        ivars->clock_action.reset();
        ivars->clock_timer.reset();
        if (ivars->speaker_volume_control) ivars->speaker_volume_control->BindState(nullptr);
        if (ivars->speaker_mute_control) ivars->speaker_mute_control->BindState(nullptr);
        ivars->speaker_volume_control.reset();
        ivars->speaker_mute_control.reset();
        for (size_t i = 0; i < kDeviceCount; ++i) {
            ivars->devices[i].Reset();
        }
        ivars->work_queue.reset();
        IOSafeDeleteNULL(ivars, WiredDisplayAudioDriver_IVars, 1);
    }
    super::free();
}

static bool CreateLoopbackDevice(
    WiredDisplayAudioDriver* driver,
    const char* name_cstr,
    const char* uid_cstr,
    bool is_input,
    bool is_hidden,
    LoopbackChannel* channel,
    const VolumeControlState* volume_state,
    DeviceSlot& slot) {

    auto uid = OSSharedPtr(OSString::withCString(uid_cstr), OSNoRetain);
    auto model_uid = OSSharedPtr(OSString::withCString("app.wireddisplay.dext.audio.model"), OSNoRetain);
    auto mfg_uid = OSSharedPtr(OSString::withCString("WiredDisplay"), OSNoRetain);
    auto name = OSSharedPtr(OSString::withCString(name_cstr), OSNoRetain);
    if (!uid || !model_uid || !mfg_uid || !name) return false;

    auto device = IOUserAudioDevice::Create(driver, false, uid.get(), model_uid.get(), mfg_uid.get(), kStreamFrames);
    if (!device) return false;

    device->SetName(name.get());
    constexpr auto kTransportVirtual = static_cast<IOUserAudioTransportType>('virt');
    device->SetTransportType(kTransportVirtual);
    device->SetIsHidden(is_hidden);
    device->SetCanBeDefaultOutputDevice(!is_input && !is_hidden);
    device->SetCanBeDefaultInputDevice(is_input && !is_hidden);
    device->SetCanBeDefaultSystemOutputDevice(false);

    const double rates[] = {kSampleRate};
    device->SetAvailableSampleRates(rates, 1);
    device->SetSampleRate(kSampleRate);

    IOBufferMemoryDescriptor* raw_buf = nullptr;
    kern_return_t kr = IOBufferMemoryDescriptor::Create(
        kIOMemoryDirectionInOut, kStreamBytes, 0, &raw_buf);
    if (kr != kIOReturnSuccess || !raw_buf) return false;
    auto buffer = OSSharedPtr(raw_buf, OSNoRetain);
    buffer->SetLength(kStreamBytes);

    IOMemoryMap* raw_map = nullptr;
    kr = buffer->CreateMapping(0, 0, 0, 0, 0, &raw_map);
    if (kr != kIOReturnSuccess || !raw_map) return false;
    auto mapping = OSSharedPtr(raw_map, OSNoRetain);
    if (mapping->GetAddress() == 0 || mapping->GetLength() < kStreamBytes) return false;
    float* stream_ptr = reinterpret_cast<float*>(mapping->GetAddress());
    std::memset(stream_ptr, 0, kStreamBytes);

    auto direction = is_input ? IOUserAudioStreamDirection::Input : IOUserAudioStreamDirection::Output;
    auto stream = IOUserAudioStream::Create(driver, direction, buffer.get());
    if (!stream) return false;

    auto fmt = MakeStreamFormat();
    stream->SetAvailableStreamFormats(&fmt, 1);
    stream->SetCurrentStreamFormat(&fmt);

    if (device->AddStream(stream.get()) != kIOReturnSuccess) return false;

    // Real-time IO handler: captures raw pointers owned by ivars (lifetime >= device).
    // Zero locks, zero heap allocations, bounded ring copies.
    if (!is_input) {
        device->SetIOOperationHandler(^kern_return_t(IOUserAudioObjectID,
                                                     IOUserAudioIOOperation in_io_operation,
                                                     uint32_t in_io_buffer_frame_size,
                                                     uint64_t in_sample_time,
                                                     uint64_t) {
            if (in_io_operation != IOUserAudioIOOperationWriteEnd) return kIOReturnSuccess;
            float gain = volume_state ? volume_state->CurrentGain() : 1.0f;
            channel->ring.WriteFromStream(stream_ptr, in_sample_time, in_io_buffer_frame_size, gain);
            return kIOReturnSuccess;
        });
    } else {
        device->SetIOOperationHandler(^kern_return_t(IOUserAudioObjectID,
                                                     IOUserAudioIOOperation in_io_operation,
                                                     uint32_t in_io_buffer_frame_size,
                                                     uint64_t in_sample_time,
                                                     uint64_t) {
            if (in_io_operation != IOUserAudioIOOperationBeginRead) return kIOReturnSuccess;
            channel->ring.ReadIntoStream(stream_ptr, in_sample_time, in_io_buffer_frame_size);
            return kIOReturnSuccess;
        });
    }

    if (driver->AddObject(device.get()) != kIOReturnSuccess) return false;

    slot.device = std::move(device);
    slot.stream = std::move(stream);
    slot.buffer = std::move(buffer);
    slot.mapping = std::move(mapping);
    slot.stream_samples = stream_ptr;
    slot.channel = channel;
    slot.object_id = slot.device->GetObjectID();
    slot.is_input = is_input;
    slot.running.store(false, std::memory_order_relaxed);
    return true;
}

static bool AttachSpeakerControls(WiredDisplayAudioDriver* driver,
                                  WiredDisplayAudioDriver_IVars* ivars,
                                  IOUserAudioDevice* speaker_device) {
    // Volume control: -64...0 dB on main output element (matching HAL).
    auto vol = OSSharedPtr(OSTypeAlloc(SpeakerVolumeControl), OSNoRetain);
    if (!vol) return false;
    IOUserAudioLevelControlRange db_range{kVolumeMinDB, kVolumeMaxDB};
    if (!vol->init(driver,
                   /*in_is_settable=*/true,
                   /*in_decibel_value=*/kVolumeMaxDB,
                   db_range,
                   IOUserAudioObjectPropertyElementMain,
                   IOUserAudioObjectPropertyScope::Output,
                   IOUserAudioClassID::VolumeControl)) {
        return false;
    }
    vol->BindState(&ivars->speaker_volume_state);
    if (speaker_device->AddControl(vol.get()) != kIOReturnSuccess) return false;

    // Mute control: boolean on main output element (matching HAL).
    auto mute = OSSharedPtr(OSTypeAlloc(SpeakerMuteControl), OSNoRetain);
    if (!mute) return false;
    if (!mute->init(driver,
                    /*in_is_settable=*/true,
                    /*in_control_value=*/false,
                    IOUserAudioObjectPropertyElementMain,
                    IOUserAudioObjectPropertyScope::Output,
                    IOUserAudioClassID::MuteControl)) {
        return false;
    }
    mute->BindState(&ivars->speaker_volume_state);
    if (speaker_device->AddControl(mute.get()) != kIOReturnSuccess) return false;

    ivars->speaker_volume_control = std::move(vol);
    ivars->speaker_mute_control = std::move(mute);
    return true;
}

static DeviceSlot* FindSlot(WiredDisplayAudioDriver_IVars* ivars, IOUserAudioObjectID object_id) {
    for (size_t i = 0; i < kDeviceCount; ++i) {
        if (ivars->devices[i].device && ivars->devices[i].object_id == object_id) {
            return &ivars->devices[i];
        }
    }
    return nullptr;
}

static void BroadcastZeroTimestamp(WiredDisplayAudioDriver_IVars* ivars,
                                   LoopbackChannel* channel,
                                   uint64_t sample_time,
                                   uint64_t host_time) {
    for (size_t i = 0; i < kDeviceCount; ++i) {
        if (ivars->devices[i].device && ivars->devices[i].channel == channel) {
            ivars->devices[i].device->UpdateCurrentZeroTimestamp(sample_time, host_time);
        }
    }
}

static uint64_t ComputeNextWakeDeadline(WiredDisplayAudioDriver_IVars* ivars, uint64_t now) {
    uint64_t best = UINT64_MAX;
    if (ivars->speaker_channel.active_devices.load(std::memory_order_acquire) > 0) {
        uint64_t w = ivars->speaker_channel.clock.NextWakeHostTime(now);
        if (w < best) best = w;
    }
    if (ivars->mic_channel.active_devices.load(std::memory_order_acquire) > 0) {
        uint64_t w = ivars->mic_channel.clock.NextWakeHostTime(now);
        if (w < best) best = w;
    }
    if (best == UINT64_MAX) {
        best = now + ivars->speaker_channel.clock.half_period_ticks;
    }
    return best;
}

kern_return_t IMPL(WiredDisplayAudioDriver, Start) {
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;

    ivars->work_queue = GetWorkQueue();
    if (!ivars->work_queue) return kIOReturnNoResources;

    auto driver_name = OSSharedPtr(OSString::withCString("WiredDisplay Audio (DriverKit)"), OSNoRetain);
    if (driver_name) SetName(driver_name.get());
    SetTransportType(static_cast<IOUserAudioTransportType>('virt'));

    // Speaker channel: visible output (with volume/mute) -> hidden tap input.
    if (!CreateLoopbackDevice(this,
                              "iPad Speaker (DriverKit)",
                              "app.wireddisplay.dext.audio.speaker",
                              /*is_input=*/false,
                              /*is_hidden=*/false,
                              &ivars->speaker_channel,
                              &ivars->speaker_volume_state,
                              ivars->devices[0])) {
        return kIOReturnNoResources;
    }

    if (!AttachSpeakerControls(this, ivars, ivars->devices[0].device.get())) {
        return kIOReturnNoResources;
    }

    if (!CreateLoopbackDevice(this,
                              "iPad Speaker Tap (DriverKit)",
                              "app.wireddisplay.dext.audio.speaker.tap",
                              /*is_input=*/true,
                              /*is_hidden=*/true,
                              &ivars->speaker_channel,
                              nullptr,
                              ivars->devices[1])) {
        return kIOReturnNoResources;
    }

    // Microphone channel: hidden feed output -> visible microphone input.
    if (!CreateLoopbackDevice(this,
                              "iPad Microphone (DriverKit)",
                              "app.wireddisplay.dext.audio.microphone",
                              /*is_input=*/true,
                              /*is_hidden=*/false,
                              &ivars->mic_channel,
                              nullptr,
                              ivars->devices[2])) {
        return kIOReturnNoResources;
    }

    if (!CreateLoopbackDevice(this,
                              "iPad Microphone Feed (DriverKit)",
                              "app.wireddisplay.dext.audio.microphone.feed",
                              /*is_input=*/false,
                              /*is_hidden=*/true,
                              &ivars->mic_channel,
                              nullptr,
                              ivars->devices[3])) {
        return kIOReturnNoResources;
    }

    // Shared periodic zero-timestamp timer for active channels.
    IOTimerDispatchSource* raw_timer = nullptr;
    kr = IOTimerDispatchSource::Create(ivars->work_queue.get(), &raw_timer);
    if (kr != kIOReturnSuccess || !raw_timer) return kr;
    ivars->clock_timer = OSSharedPtr(raw_timer, OSNoRetain);

    OSAction* raw_action = nullptr;
    kr = CreateActionClockTimerFired(0, &raw_action);
    if (kr != kIOReturnSuccess || !raw_action) return kr;
    ivars->clock_action = OSSharedPtr(raw_action, OSNoRetain);
    ivars->clock_timer->SetHandler(ivars->clock_action.get());

    return RegisterService();
}

kern_return_t IMPL(WiredDisplayAudioDriver, Stop) {
    if (ivars && ivars->clock_timer) {
        ivars->clock_timer->SetEnable(false);
        ivars->clock_timer->Cancel(nullptr);
    }
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t WiredDisplayAudioDriver::StartDevice(IOUserAudioObjectID in_object_id,
                                                   IOUserAudioStartStopFlags in_flags) {
    kern_return_t kr = super::StartDevice(in_object_id, in_flags);
    if (kr != kIOReturnSuccess) return kr;

    DeviceSlot* slot = FindSlot(ivars, in_object_id);
    if (!slot || !slot->channel) return kIOReturnSuccess;
    if (slot->running.exchange(true, std::memory_order_acq_rel)) return kIOReturnSuccess;

    LoopbackChannel* ch = slot->channel;
    uint32_t prev_ch = ch->active_devices.fetch_add(1, std::memory_order_acq_rel);
    uint64_t now = mach_absolute_time();

    if (prev_ch == 0) {
        // First active device on this channel establishes the shared timeline and
        // zeroes the ring buffer (matching HAL StartIO) so any initial gap before
        // the first write cannot leak audio from a previous session (BUG-028).
        ch->ring.Reset();
        ch->clock.Start(now);
        BroadcastZeroTimestamp(ivars, ch, 0, now);
    } else {
        // Partner device already running: advance if a boundary just passed, then
        // align immediately to the channel's current zero-timestamp.
        uint64_t sample_time = 0;
        uint64_t host_time = 0;
        if (ch->clock.Advance(now, sample_time, host_time)) {
            BroadcastZeroTimestamp(ivars, ch, sample_time, host_time);
        } else {
            slot->device->UpdateCurrentZeroTimestamp(sample_time, host_time);
        }
    }

    if (ivars->total_active_devices.fetch_add(1, std::memory_order_acq_rel) == 0 && ivars->clock_timer) {
        uint64_t next_wake = ComputeNextWakeDeadline(ivars, now);
        ivars->clock_timer->WakeAtTime(kIOTimerClockMachAbsoluteTime, next_wake, 0);
        ivars->clock_timer->SetEnable(true);
    }
    return kIOReturnSuccess;
}

kern_return_t WiredDisplayAudioDriver::StopDevice(IOUserAudioObjectID in_object_id,
                                                  IOUserAudioStartStopFlags in_flags) {
    DeviceSlot* slot = FindSlot(ivars, in_object_id);
    if (slot && slot->channel && slot->running.exchange(false, std::memory_order_acq_rel)) {
        LoopbackChannel* ch = slot->channel;
        uint32_t prev_ch = ch->active_devices.load(std::memory_order_acquire);
        while (prev_ch > 0 &&
               !ch->active_devices.compare_exchange_weak(
                   prev_ch, prev_ch - 1, std::memory_order_acq_rel, std::memory_order_relaxed)) {}
        if (prev_ch == 1) {
            ch->ring.Reset();
        }

        uint32_t prev_total = ivars->total_active_devices.load(std::memory_order_acquire);
        while (prev_total > 0 &&
               !ivars->total_active_devices.compare_exchange_weak(
                   prev_total, prev_total - 1, std::memory_order_acq_rel, std::memory_order_relaxed)) {}
        if (prev_total == 1 && ivars->clock_timer) {
            ivars->clock_timer->SetEnable(false);
        }
    }
    return super::StopDevice(in_object_id, in_flags);
}

static void AdvanceChannelClock(WiredDisplayAudioDriver_IVars* ivars,
                                LoopbackChannel* ch,
                                uint64_t now) {
    if (ch->active_devices.load(std::memory_order_acquire) == 0) return;
    uint64_t sample_time = 0;
    uint64_t host_time = 0;
    if (ch->clock.Advance(now, sample_time, host_time)) {
        BroadcastZeroTimestamp(ivars, ch, sample_time, host_time);
    }
}

void IMPL(WiredDisplayAudioDriver, ClockTimerFired) {
    (void)action;
    (void)time;
    if (!ivars || ivars->total_active_devices.load(std::memory_order_acquire) == 0) return;
    uint64_t now = mach_absolute_time();
    AdvanceChannelClock(ivars, &ivars->speaker_channel, now);
    AdvanceChannelClock(ivars, &ivars->mic_channel, now);

    uint64_t next_wake = ComputeNextWakeDeadline(ivars, now);
    ivars->clock_timer->WakeAtTime(kIOTimerClockMachAbsoluteTime, next_wake, 0);
}
