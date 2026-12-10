#include "FiPlayerEqualizer.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    double z1;
    double z2;
} FiPlayerBiquadState;

typedef struct {
    atomic_uint_fast64_t b0;
    atomic_uint_fast64_t b1;
    atomic_uint_fast64_t b2;
    atomic_uint_fast64_t a1;
    atomic_uint_fast64_t a2;
} FiPlayerAtomicBiquad;

struct FiPlayerEqualizer {
    FiPlayerAtomicBiquad pending[FIPLAYER_EQ_MAX_SECTIONS];
    atomic_uint pendingCount;
    atomic_bool pendingBypassed;
    atomic_uint_fast64_t pendingRevision;
    atomic_uint_fast64_t sampleRateBits;

    FiPlayerBiquadCoefficients current[FIPLAYER_EQ_MAX_SECTIONS];
    FiPlayerBiquadCoefficients target[FIPLAYER_EQ_MAX_SECTIONS];
    FiPlayerBiquadCoefficients increment[FIPLAYER_EQ_MAX_SECTIONS];
    uint32_t remainingFrames[FIPLAYER_EQ_MAX_SECTIONS];
    FiPlayerBiquadState state[FIPLAYER_EQ_MAX_CHANNELS][FIPLAYER_EQ_MAX_SECTIONS];
    uint32_t processingCount;
    uint32_t targetCount;
    uint64_t appliedRevision;

    double wet;
    double wetTarget;
    double wetIncrement;
    uint32_t wetRemainingFrames;
};

static uint64_t FiPlayerDoubleBits(double value) {
    uint64_t bits = 0;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

static double FiPlayerBitsDouble(uint64_t bits) {
    double value = 0;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static FiPlayerBiquadCoefficients FiPlayerIdentityBiquad(void) {
    return (FiPlayerBiquadCoefficients) { 1, 0, 0, 0, 0 };
}

static bool FiPlayerBiquadsEqual(
    FiPlayerBiquadCoefficients lhs,
    FiPlayerBiquadCoefficients rhs
) {
    return lhs.b0 == rhs.b0 && lhs.b1 == rhs.b1 && lhs.b2 == rhs.b2 &&
        lhs.a1 == rhs.a1 && lhs.a2 == rhs.a2;
}

static FiPlayerBiquadCoefficients FiPlayerBiquadSubtract(
    FiPlayerBiquadCoefficients lhs,
    FiPlayerBiquadCoefficients rhs
) {
    return (FiPlayerBiquadCoefficients) {
        lhs.b0 - rhs.b0,
        lhs.b1 - rhs.b1,
        lhs.b2 - rhs.b2,
        lhs.a1 - rhs.a1,
        lhs.a2 - rhs.a2
    };
}

static FiPlayerBiquadCoefficients FiPlayerBiquadScale(
    FiPlayerBiquadCoefficients value,
    double scalar
) {
    return (FiPlayerBiquadCoefficients) {
        value.b0 * scalar,
        value.b1 * scalar,
        value.b2 * scalar,
        value.a1 * scalar,
        value.a2 * scalar
    };
}

static void FiPlayerAdvanceCoefficients(
    FiPlayerBiquadCoefficients *value,
    FiPlayerBiquadCoefficients increment
) {
    value->b0 += increment.b0;
    value->b1 += increment.b1;
    value->b2 += increment.b2;
    value->a1 += increment.a1;
    value->a2 += increment.a2;
}

FiPlayerEqualizer *FiPlayerEqualizerCreate(void) {
    FiPlayerEqualizer *equalizer = calloc(1, sizeof(FiPlayerEqualizer));
    if (equalizer == NULL) {
        return NULL;
    }

    FiPlayerBiquadCoefficients identity = FiPlayerIdentityBiquad();
    for (uint32_t index = 0; index < FIPLAYER_EQ_MAX_SECTIONS; index++) {
        atomic_init(&equalizer->pending[index].b0, FiPlayerDoubleBits(identity.b0));
        atomic_init(&equalizer->pending[index].b1, FiPlayerDoubleBits(identity.b1));
        atomic_init(&equalizer->pending[index].b2, FiPlayerDoubleBits(identity.b2));
        atomic_init(&equalizer->pending[index].a1, FiPlayerDoubleBits(identity.a1));
        atomic_init(&equalizer->pending[index].a2, FiPlayerDoubleBits(identity.a2));
        equalizer->current[index] = identity;
        equalizer->target[index] = identity;
    }
    atomic_init(&equalizer->pendingCount, 0);
    atomic_init(&equalizer->pendingBypassed, true);
    atomic_init(&equalizer->pendingRevision, 0);
    atomic_init(&equalizer->sampleRateBits, FiPlayerDoubleBits(48000));
    equalizer->wet = 0;
    equalizer->wetTarget = 0;
    return equalizer;
}

void FiPlayerEqualizerDestroy(FiPlayerEqualizer *equalizer) {
    free(equalizer);
}

void FiPlayerEqualizerSetSampleRate(FiPlayerEqualizer *equalizer, double sampleRate) {
    if (equalizer == NULL || !isfinite(sampleRate) || sampleRate <= 0) {
        return;
    }
    atomic_store_explicit(&equalizer->sampleRateBits, FiPlayerDoubleBits(sampleRate), memory_order_release);
}

void FiPlayerEqualizerSetConfiguration(
    FiPlayerEqualizer *equalizer,
    const FiPlayerBiquadCoefficients *sections,
    uint32_t sectionCount,
    bool bypassed
) {
    if (equalizer == NULL) {
        return;
    }

    uint32_t count = sectionCount > FIPLAYER_EQ_MAX_SECTIONS
        ? FIPLAYER_EQ_MAX_SECTIONS
        : sectionCount;
    atomic_fetch_add_explicit(&equalizer->pendingRevision, 1, memory_order_acq_rel);
    for (uint32_t index = 0; index < count; index++) {
        FiPlayerBiquadCoefficients value = sections[index];
        atomic_store_explicit(&equalizer->pending[index].b0, FiPlayerDoubleBits(value.b0), memory_order_relaxed);
        atomic_store_explicit(&equalizer->pending[index].b1, FiPlayerDoubleBits(value.b1), memory_order_relaxed);
        atomic_store_explicit(&equalizer->pending[index].b2, FiPlayerDoubleBits(value.b2), memory_order_relaxed);
        atomic_store_explicit(&equalizer->pending[index].a1, FiPlayerDoubleBits(value.a1), memory_order_relaxed);
        atomic_store_explicit(&equalizer->pending[index].a2, FiPlayerDoubleBits(value.a2), memory_order_relaxed);
    }
    atomic_store_explicit(&equalizer->pendingCount, count, memory_order_relaxed);
    atomic_store_explicit(&equalizer->pendingBypassed, bypassed, memory_order_relaxed);
    atomic_fetch_add_explicit(&equalizer->pendingRevision, 1, memory_order_release);
}

void FiPlayerEqualizerReset(FiPlayerEqualizer *equalizer) {
    if (equalizer == NULL) {
        return;
    }
    memset(equalizer->state, 0, sizeof(equalizer->state));
}

static void FiPlayerLoadPendingConfiguration(FiPlayerEqualizer *equalizer) {
    uint64_t revisionBefore = atomic_load_explicit(&equalizer->pendingRevision, memory_order_acquire);
    if ((revisionBefore & 1) != 0 || revisionBefore == equalizer->appliedRevision) {
        return;
    }

    uint32_t count = atomic_load_explicit(&equalizer->pendingCount, memory_order_relaxed);
    if (count > FIPLAYER_EQ_MAX_SECTIONS) {
        count = FIPLAYER_EQ_MAX_SECTIONS;
    }
    bool bypassed = atomic_load_explicit(&equalizer->pendingBypassed, memory_order_relaxed);
    FiPlayerBiquadCoefficients loaded[FIPLAYER_EQ_MAX_SECTIONS];
    for (uint32_t index = 0; index < count; index++) {
        loaded[index] = (FiPlayerBiquadCoefficients) {
            FiPlayerBitsDouble(atomic_load_explicit(&equalizer->pending[index].b0, memory_order_relaxed)),
            FiPlayerBitsDouble(atomic_load_explicit(&equalizer->pending[index].b1, memory_order_relaxed)),
            FiPlayerBitsDouble(atomic_load_explicit(&equalizer->pending[index].b2, memory_order_relaxed)),
            FiPlayerBitsDouble(atomic_load_explicit(&equalizer->pending[index].a1, memory_order_relaxed)),
            FiPlayerBitsDouble(atomic_load_explicit(&equalizer->pending[index].a2, memory_order_relaxed))
        };
    }

    uint64_t revisionAfter = atomic_load_explicit(&equalizer->pendingRevision, memory_order_acquire);
    if (revisionBefore != revisionAfter || (revisionAfter & 1) != 0) {
        return;
    }

    double sampleRate = FiPlayerBitsDouble(
        atomic_load_explicit(&equalizer->sampleRateBits, memory_order_acquire)
    );
    uint32_t rampFrames = (uint32_t)fmax(sampleRate * 0.010, 1);
    uint32_t transitionCount = count > equalizer->processingCount ? count : equalizer->processingCount;
    FiPlayerBiquadCoefficients identity = FiPlayerIdentityBiquad();
    for (uint32_t index = 0; index < transitionCount; index++) {
        FiPlayerBiquadCoefficients target = index < count ? loaded[index] : identity;
        if (!FiPlayerBiquadsEqual(target, equalizer->target[index])) {
            equalizer->target[index] = target;
            equalizer->increment[index] = FiPlayerBiquadScale(
                FiPlayerBiquadSubtract(target, equalizer->current[index]),
                1.0 / rampFrames
            );
            equalizer->remainingFrames[index] = rampFrames;
        }
        if (index >= equalizer->processingCount && index < count) {
            for (uint32_t channel = 0; channel < FIPLAYER_EQ_MAX_CHANNELS; channel++) {
                equalizer->state[channel][index] = (FiPlayerBiquadState) { 0, 0 };
            }
        }
    }
    equalizer->processingCount = transitionCount;
    equalizer->targetCount = count;

    double nextWetTarget = bypassed ? 0 : 1;
    if (nextWetTarget != equalizer->wetTarget) {
        equalizer->wetTarget = nextWetTarget;
        equalizer->wetIncrement = (nextWetTarget - equalizer->wet) / rampFrames;
        equalizer->wetRemainingFrames = rampFrames;
    }
    equalizer->appliedRevision = revisionAfter;
}

static void FiPlayerAdvanceSmoothing(FiPlayerEqualizer *equalizer) {
    bool hasSectionTransition = false;
    for (uint32_t index = 0; index < equalizer->processingCount; index++) {
        if (equalizer->remainingFrames[index] > 0) {
            FiPlayerAdvanceCoefficients(&equalizer->current[index], equalizer->increment[index]);
            equalizer->remainingFrames[index]--;
            if (equalizer->remainingFrames[index] == 0) {
                equalizer->current[index] = equalizer->target[index];
            } else {
                hasSectionTransition = true;
            }
        }
    }
    if (!hasSectionTransition && equalizer->processingCount > equalizer->targetCount) {
        equalizer->processingCount = equalizer->targetCount;
    }

    if (equalizer->wetRemainingFrames > 0) {
        equalizer->wet += equalizer->wetIncrement;
        equalizer->wetRemainingFrames--;
        if (equalizer->wetRemainingFrames == 0) {
            equalizer->wet = equalizer->wetTarget;
        }
    }
}

void FiPlayerEqualizerProcess(
    FiPlayerEqualizer *equalizer,
    AudioBufferList *audioBufferList,
    uint32_t frameCount
) {
    if (equalizer == NULL || audioBufferList == NULL || frameCount == 0) {
        return;
    }
    FiPlayerLoadPendingConfiguration(equalizer);

    uint32_t channelCount = audioBufferList->mNumberBuffers;
    if (channelCount > FIPLAYER_EQ_MAX_CHANNELS) {
        channelCount = FIPLAYER_EQ_MAX_CHANNELS;
    }
    for (uint32_t frame = 0; frame < frameCount; frame++) {
        FiPlayerAdvanceSmoothing(equalizer);
        for (uint32_t channel = 0; channel < channelCount; channel++) {
            AudioBuffer *buffer = &audioBufferList->mBuffers[channel];
            if (buffer->mData == NULL || buffer->mNumberChannels != 1) {
                continue;
            }
            float *samples = (float *)buffer->mData;
            double dry = samples[frame];
            double filtered = dry;
            for (uint32_t section = 0; section < equalizer->processingCount; section++) {
                FiPlayerBiquadCoefficients coefficients = equalizer->current[section];
                FiPlayerBiquadState *state = &equalizer->state[channel][section];
                double output = coefficients.b0 * filtered + state->z1;
                state->z1 = coefficients.b1 * filtered - coefficients.a1 * output + state->z2;
                state->z2 = coefficients.b2 * filtered - coefficients.a2 * output;
                if (fabs(state->z1) < 1e-30) state->z1 = 0;
                if (fabs(state->z2) < 1e-30) state->z2 = 0;
                filtered = output;
            }
            samples[frame] = (float)(dry + equalizer->wet * (filtered - dry));
        }
    }
}
