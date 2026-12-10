#ifndef FiPlayerEqualizer_h
#define FiPlayerEqualizer_h

#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stdint.h>

#define FIPLAYER_EQ_MAX_SECTIONS 128
#define FIPLAYER_EQ_MAX_CHANNELS 32

typedef struct {
    double b0;
    double b1;
    double b2;
    double a1;
    double a2;
} FiPlayerBiquadCoefficients;

typedef struct FiPlayerEqualizer FiPlayerEqualizer;

FiPlayerEqualizer * _Nullable FiPlayerEqualizerCreate(void);
void FiPlayerEqualizerDestroy(FiPlayerEqualizer * _Nullable equalizer);

void FiPlayerEqualizerSetSampleRate(
    FiPlayerEqualizer * _Nullable equalizer,
    double sampleRate
);

void FiPlayerEqualizerSetConfiguration(
    FiPlayerEqualizer * _Nullable equalizer,
    const FiPlayerBiquadCoefficients * _Nullable sections,
    uint32_t sectionCount,
    bool bypassed
);

void FiPlayerEqualizerReset(FiPlayerEqualizer * _Nullable equalizer);

void FiPlayerEqualizerProcess(
    FiPlayerEqualizer * _Nullable equalizer,
    AudioBufferList * _Nullable audioBufferList,
    uint32_t frameCount
);

#endif
