#ifndef FIPLAYER_OUTPUT_MONITOR_H
#define FIPLAYER_OUTPUT_MONITOR_H

#include <AudioToolbox/AudioToolbox.h>
#include <stdint.h>
#include "FiPlayerPeakMeter.h"

#define FI_SCOPE_CAPACITY 16384

typedef struct FiPlayerOutputMonitor FiPlayerOutputMonitor;
typedef struct { float left, right; } FiPlayerScopeFrame;

FiPlayerOutputMonitor* fi_output_monitor_create(void);
void fi_output_monitor_destroy(FiPlayerOutputMonitor* monitor);
OSStatus fi_output_monitor_attach(FiPlayerOutputMonitor* monitor, AudioUnit unit, FiPlayerPeakMeterState* meter);
void fi_output_monitor_detach(FiPlayerOutputMonitor* monitor, AudioUnit unit);
void fi_output_monitor_write(FiPlayerOutputMonitor* monitor, const float* left, const float* right,
                             uint32_t stride, uint32_t count);
uint64_t fi_output_monitor_cursor(FiPlayerOutputMonitor* monitor);
uint32_t fi_output_monitor_read(FiPlayerOutputMonitor* monitor, FiPlayerScopeFrame* target,
                                uint32_t limit, uint32_t minimum, uint64_t floor, uint64_t* cursor);

#endif
