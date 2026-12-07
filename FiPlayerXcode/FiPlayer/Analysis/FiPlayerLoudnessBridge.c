#include "FiPlayerLoudnessBridge.h"

#include <ebur128.h>
#include <stdlib.h>

struct FiPlayerLoudnessState {
    ebur128_state* loudness;
    ebur128_state* true_peak;
    unsigned int channels;
    int finalized;
};

FiPlayerLoudnessState* fi_loudness_create(
    unsigned int channels,
    unsigned long sample_rate
) {
    FiPlayerLoudnessState* state = calloc(1, sizeof(*state));
    if (!state) {
        return NULL;
    }

    state->loudness = ebur128_init(
        channels,
        sample_rate,
        EBUR128_MODE_I | EBUR128_MODE_LRA
    );
    /* Keep end-of-file interpolator flushing out of loudness gating. */
    state->true_peak = ebur128_init(channels, sample_rate, EBUR128_MODE_TRUE_PEAK);
    state->channels = channels;

    if (!state->loudness || !state->true_peak) {
        fi_loudness_destroy(state);
        return NULL;
    }
    return state;
}

int fi_loudness_add_frames(
    FiPlayerLoudnessState* state,
    const double* interleaved_samples,
    size_t frame_count
) {
    if (!state || !interleaved_samples || state->finalized) {
        return EBUR128_ERROR_INVALID_MODE;
    }

    int result = ebur128_add_frames_double(
        state->loudness,
        interleaved_samples,
        frame_count
    );
    if (result != EBUR128_SUCCESS) {
        return result;
    }
    return ebur128_add_frames_double(
        state->true_peak,
        interleaved_samples,
        frame_count
    );
}

int fi_loudness_finish(
    FiPlayerLoudnessState* state,
    double* integrated_lufs,
    double* loudness_range_lu,
    double* relative_gate_lufs
) {
    if (!state || !integrated_lufs || !loudness_range_lu || !relative_gate_lufs) {
        return EBUR128_ERROR_INVALID_MODE;
    }

    if (!state->finalized) {
        const size_t flush_frames = 64;
        double* silence = calloc(flush_frames * state->channels, sizeof(double));
        if (!silence) {
            return EBUR128_ERROR_NOMEM;
        }
        int result = ebur128_add_frames_double(
            state->true_peak,
            silence,
            flush_frames
        );
        free(silence);
        if (result != EBUR128_SUCCESS) {
            return result;
        }
        state->finalized = 1;
    }

    int result = ebur128_loudness_global(state->loudness, integrated_lufs);
    if (result != EBUR128_SUCCESS) {
        return result;
    }
    result = ebur128_loudness_range(state->loudness, loudness_range_lu);
    if (result != EBUR128_SUCCESS) {
        return result;
    }
    return ebur128_relative_threshold(state->loudness, relative_gate_lufs);
}

int fi_loudness_true_peak(
    FiPlayerLoudnessState* state,
    unsigned int channel,
    double* linear_peak
) {
    if (!state || !linear_peak || channel >= state->channels || !state->finalized) {
        return EBUR128_ERROR_INVALID_CHANNEL_INDEX;
    }
    return ebur128_true_peak(state->true_peak, channel, linear_peak);
}

void fi_loudness_destroy(FiPlayerLoudnessState* state) {
    if (!state) {
        return;
    }
    if (state->loudness) {
        ebur128_destroy(&state->loudness);
    }
    if (state->true_peak) {
        ebur128_destroy(&state->true_peak);
    }
    free(state);
}
