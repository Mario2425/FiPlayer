#include "FiPlayerOutputMonitor.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct FiPlayerOutputMonitor {
    _Atomic uint64_t frames[FI_SCOPE_CAPACITY];
    _Atomic uint64_t version;
    _Atomic uint64_t end;
    FiPlayerPeakMeterState* meter;
};

FiPlayerOutputMonitor* fi_output_monitor_create(void) {
    FiPlayerOutputMonitor* monitor = calloc(1, sizeof(*monitor));
    if (!monitor) return NULL;
    atomic_init(&monitor->version, 0);
    atomic_init(&monitor->end, 0);
    for (size_t index = 0; index < FI_SCOPE_CAPACITY; ++index) {
        atomic_init(&monitor->frames[index], 0);
    }
    return monitor;
}

void fi_output_monitor_destroy(FiPlayerOutputMonitor* monitor) {
    free(monitor);
}

void fi_output_monitor_write(FiPlayerOutputMonitor* monitor, const float* left, const float* right,
                             uint32_t stride, uint32_t count) {
    if (!monitor || !count) return;
    uint64_t start = atomic_load_explicit(&monitor->end, memory_order_relaxed);
    atomic_fetch_add_explicit(&monitor->version, 1, memory_order_acq_rel);
    float left_peak = 0, right_peak = 0;
    for (uint32_t index = 0; index < count; ++index) {
        FiPlayerScopeFrame frame = {
            left ? left[(size_t)index * stride] : 0,
            right ? right[(size_t)index * stride] : 0
        };
        if (!isfinite(frame.left)) frame.left = 0;
        if (!isfinite(frame.right)) frame.right = 0;
        left_peak = fmaxf(left_peak, fabsf(frame.left));
        right_peak = fmaxf(right_peak, fabsf(frame.right));
        uint64_t bits;
        memcpy(&bits, &frame, sizeof(bits));
        atomic_store_explicit(&monitor->frames[(start + index) % FI_SCOPE_CAPACITY], bits, memory_order_relaxed);
    }
    atomic_store_explicit(&monitor->end, start + count, memory_order_release);
    atomic_fetch_add_explicit(&monitor->version, 1, memory_order_release);
    fi_peak_meter_record_output(monitor->meter, left_peak, right_peak);
}

uint64_t fi_output_monitor_cursor(FiPlayerOutputMonitor* monitor) {
    return monitor ? atomic_load_explicit(&monitor->end, memory_order_acquire) : 0;
}

uint32_t fi_output_monitor_read(FiPlayerOutputMonitor* monitor, FiPlayerScopeFrame* target,
                                uint32_t limit, uint32_t minimum, uint64_t floor, uint64_t* cursor) {
    if (!monitor || !target || !cursor) return 0;
    uint64_t version = atomic_load_explicit(&monitor->version, memory_order_acquire);
    if (version & 1) return 0;

    uint64_t end = fi_output_monitor_cursor(monitor);
    if (end <= *cursor || end <= floor) return 0;
    if (limit > FI_SCOPE_CAPACITY) limit = FI_SCOPE_CAPACITY;
    uint32_t count = end - floor < limit ? (uint32_t)(end - floor) : limit;
    if (count < minimum) return 0;

    for (uint32_t index = 0; index < count; ++index) {
        uint64_t bits = atomic_load_explicit(
            &monitor->frames[(end - count + index) % FI_SCOPE_CAPACITY], memory_order_relaxed
        );
        memcpy(&target[index], &bits, sizeof(bits));
    }
    // A concurrent render can overwrite the oldest samples. Retry next refresh instead of drawing a torn trace.
    atomic_thread_fence(memory_order_acquire);
    if (version != atomic_load_explicit(&monitor->version, memory_order_relaxed)) return 0;
    *cursor = end;
    return count;
}

static OSStatus observe_output(void* context, AudioUnitRenderActionFlags* flags,
                               const AudioTimeStamp* time, UInt32 bus, UInt32 count, AudioBufferList* data) {
    if (bus != 0 || !(*flags & kAudioUnitRenderAction_PostRender)
        || (*flags & kAudioUnitRenderAction_PostRenderError)) return noErr;
    if (*flags & kAudioUnitRenderAction_OutputIsSilence) {
        fi_output_monitor_write(context, NULL, NULL, 1, count);
    } else if (data && data->mNumberBuffers > 0) {
        AudioBuffer left = data->mBuffers[0];
        if (!left.mData || !left.mNumberChannels) return noErr;
        const float* first = left.mData;
        uint32_t stride = left.mNumberChannels;
        if (left.mDataByteSize / sizeof(float) / stride < count) return noErr;
        const float* second = stride > 1 ? first + 1 : first;
        if (data->mNumberBuffers > 1 && stride == 1) {
            AudioBuffer right = data->mBuffers[1];
            if (!right.mData || right.mDataByteSize / sizeof(float) < count) return noErr;
            second = right.mData;
        }
        fi_output_monitor_write(context, first, second, stride, count);
    }
    return noErr;
}

OSStatus fi_output_monitor_attach(FiPlayerOutputMonitor* monitor, AudioUnit unit, FiPlayerPeakMeterState* meter) {
    if (!monitor || !meter) return kAudio_ParamError;
    monitor->meter = meter;
    OSStatus status = AudioUnitAddRenderNotify(unit, observe_output, monitor);
    if (status != noErr) monitor->meter = NULL;
    return status;
}

void fi_output_monitor_detach(FiPlayerOutputMonitor* monitor, AudioUnit unit) {
    if (!monitor) return;
    AudioUnitRemoveRenderNotify(unit, observe_output, monitor);
}
