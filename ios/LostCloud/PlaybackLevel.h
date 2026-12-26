#pragma once
#include <stddef.h>
#include <math.h>
#include <stdint.h>
#include <stdatomic.h>

// One mailbox per deck. The display requests one observation. Without a
// reader (e.g. background playback) the tap skips all signal measurement.
typedef _Atomic(uint32_t) LCLevelSample;
// Only the display thread owns this state. A 120 Hz screen may refresh
// several times between decoded blocks. Missing blocks are not silence.
typedef struct {
    double updated;
    float level;
} LCLevelHold;

static inline float LCTakeLevel(LCLevelSample *sample, LCLevelHold *hold, double now) {
    uint32_t value = atomic_exchange_explicit(sample, UINT32_MAX, memory_order_relaxed);
    if (value != UINT32_MAX) {
        hold->updated = now;
        hold->level = value / 65535.f;
    }
    return now - hold->updated < 0.06 ? hold->level : 0;
}

static inline int LCNeedsLevel(LCLevelSample *sample) {
    return atomic_load_explicit(sample, memory_order_relaxed) == UINT32_MAX;
}

// Sample up to 256 frames per channel. Measure energy before mixing channels
// so opposite polarities don't cancel. Never write into the audio buffers.
static inline float LCMeanPower(const void *data, size_t frames, unsigned channels, unsigned bytes) {
    if (!data || !frames || !channels || (bytes != 2 && bytes != 4)) return 0;
    size_t stride = 1 + (frames - 1) / 256;
    float sum = 0;
    size_t count = 0;
    for (size_t i = 0; i < frames; i += stride) {
        for (unsigned c = 0; c < channels; c++) {
            size_t index = i * channels + c;
            float x = bytes == 4 ? ((const float *)data)[index] : ((const int16_t *)data)[index] / 32768.f;
            sum += x * x;
            count++;
        }
    }
    return isfinite(sum) ? sum / count : 0;
}

static inline void LCPublishPower(LCLevelSample *sample, float power) {
    float rms = sqrtf(fminf(1, fmaxf(0, power)));
    atomic_store_explicit(sample, (uint32_t)(rms * 65535), memory_order_relaxed);
}
