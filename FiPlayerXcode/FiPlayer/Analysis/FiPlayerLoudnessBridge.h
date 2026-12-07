#ifndef FIPLAYER_LOUDNESS_BRIDGE_H
#define FIPLAYER_LOUDNESS_BRIDGE_H

#include <stddef.h>

typedef struct FiPlayerLoudnessState FiPlayerLoudnessState;

FiPlayerLoudnessState* fi_loudness_create(
    unsigned int channels,
    unsigned long sample_rate
);

int fi_loudness_add_frames(
    FiPlayerLoudnessState* state,
    const double* interleaved_samples,
    size_t frame_count
);

int fi_loudness_finish(
    FiPlayerLoudnessState* state,
    double* integrated_lufs,
    double* loudness_range_lu,
    double* relative_gate_lufs
);

int fi_loudness_true_peak(
    FiPlayerLoudnessState* state,
    unsigned int channel,
    double* linear_peak
);

void fi_loudness_destroy(FiPlayerLoudnessState* state);

#endif
