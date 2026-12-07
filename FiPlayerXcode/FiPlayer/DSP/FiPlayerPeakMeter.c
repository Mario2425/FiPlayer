#include "FiPlayerPeakMeter.h"

#include <math.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct FiPlayerPeakMeterState {
    _Atomic uint64_t input_left_peak_bits;
    _Atomic uint64_t input_right_peak_bits;
    _Atomic uint64_t output_left_peak_bits;
    _Atomic uint64_t output_right_peak_bits;
};

static uint64_t fi_peak_bits(double value) {
    uint64_t bits = 0;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static double fi_peak_value(uint64_t bits) {
    double value = 0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static void fi_peak_meter_record(_Atomic uint64_t* target, double peak) {
    if (!isfinite(peak) || peak < 0) {
        return;
    }

    uint64_t current = atomic_load_explicit(target, memory_order_relaxed);
    while (peak > fi_peak_value(current)) {
        if (atomic_compare_exchange_weak_explicit(
                target,
                &current,
                fi_peak_bits(peak),
                memory_order_relaxed,
                memory_order_relaxed
            )) {
            return;
        }
    }
}

FiPlayerPeakMeterState* fi_peak_meter_create(void) {
    FiPlayerPeakMeterState* state = malloc(sizeof(FiPlayerPeakMeterState));
    if (!state) {
        return NULL;
    }
    atomic_init(&state->input_left_peak_bits, fi_peak_bits(-1));
    atomic_init(&state->input_right_peak_bits, fi_peak_bits(-1));
    atomic_init(&state->output_left_peak_bits, fi_peak_bits(-1));
    atomic_init(&state->output_right_peak_bits, fi_peak_bits(-1));
    return state;
}

void fi_peak_meter_record_input(
    FiPlayerPeakMeterState* state,
    double left_peak,
    double right_peak
) {
    if (state) {
        fi_peak_meter_record(&state->input_left_peak_bits, left_peak);
        fi_peak_meter_record(&state->input_right_peak_bits, right_peak);
    }
}

void fi_peak_meter_record_output(
    FiPlayerPeakMeterState* state,
    double left_peak,
    double right_peak
) {
    if (state) {
        fi_peak_meter_record(&state->output_left_peak_bits, left_peak);
        fi_peak_meter_record(&state->output_right_peak_bits, right_peak);
    }
}

void fi_peak_meter_read_and_reset(
    FiPlayerPeakMeterState* state,
    double* input_left_peak,
    double* input_right_peak,
    double* output_left_peak,
    double* output_right_peak
) {
    if (!input_left_peak || !input_right_peak || !output_left_peak || !output_right_peak) {
        return;
    }
    if (!state) {
        *input_left_peak = -1;
        *input_right_peak = -1;
        *output_left_peak = -1;
        *output_right_peak = -1;
        return;
    }
    *input_left_peak = fi_peak_value(atomic_exchange_explicit(
        &state->input_left_peak_bits,
        fi_peak_bits(-1),
        memory_order_relaxed
    ));
    *input_right_peak = fi_peak_value(atomic_exchange_explicit(
        &state->input_right_peak_bits,
        fi_peak_bits(-1),
        memory_order_relaxed
    ));
    *output_left_peak = fi_peak_value(atomic_exchange_explicit(
        &state->output_left_peak_bits,
        fi_peak_bits(-1),
        memory_order_relaxed
    ));
    *output_right_peak = fi_peak_value(atomic_exchange_explicit(
        &state->output_right_peak_bits,
        fi_peak_bits(-1),
        memory_order_relaxed
    ));
}

void fi_peak_meter_reset(FiPlayerPeakMeterState* state) {
    if (!state) {
        return;
    }
    atomic_store_explicit(&state->input_left_peak_bits, fi_peak_bits(-1), memory_order_relaxed);
    atomic_store_explicit(&state->input_right_peak_bits, fi_peak_bits(-1), memory_order_relaxed);
    atomic_store_explicit(&state->output_left_peak_bits, fi_peak_bits(-1), memory_order_relaxed);
    atomic_store_explicit(&state->output_right_peak_bits, fi_peak_bits(-1), memory_order_relaxed);
}

void fi_peak_meter_destroy(FiPlayerPeakMeterState* state) {
    free(state);
}
