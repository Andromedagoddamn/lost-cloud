#include "../LostCloud/EqualizerDSP.h"
#include <assert.h>
#include <stdio.h>

static uint32_t pack(int a, int b, int c, int d, int e) {
    return (a+12) | ((b+12)<<5) | ((c+12)<<10) | ((d+12)<<15) | ((e+12)<<20);
}

// Repeatable, independent stereo inputs with enough headroom to exercise the filters.
static float nextSample(uint32_t *seed) {
    *seed = *seed * 1664525u + 1013904223u;
    return (float)(*seed >> 16) / 65536.f - 0.5f;
}

enum { MaxBlock = 1024 };

static void testStereoParity(double rate, int frames) {
    LCFilter scalar = {.rate = rate, .setting = UINT32_MAX};
    LCFilter planar = scalar, interleaved = scalar;
    float left[MaxBlock], right[MaxBlock], stereo[2 * MaxBlock], reference[2 * MaxBlock];
    uint32_t seed = 42;
    const int rampFrames = (int)(0.020 * rate);
    // The 12 kHz filter is disabled at 22050 Hz.
    const int full = rate == 22050 ? 4 : 5;
    const struct { uint32_t setting; int active; } presets[] = {
        {pack(0,0,0,0,0), 0},
        {pack(0,0,-12,0,0), 1},
        {pack(12,-12,12,-12,12), full},
        {pack(-12,12,-12,12,-12), full},
        {pack(12,12,12,12,12), full},
        {pack(-12,-12,-12,-12,-12), full},
        {pack(0,0,0,12,0), 1},
        {pack(0,0,0,0,0), 0},
    };

    for (size_t p = 0; p < sizeof presets / sizeof *presets; ++p) {
        LCConfigure(&scalar, presets[p].setting);
        LCConfigure(&planar, presets[p].setting);
        LCConfigure(&interleaved, presets[p].setting);
        assert(scalar.ramp == (p == 0 ? 0 : rampFrames));

        // Run through the ramp and at least two complete steady-state blocks.
        int blocks = (scalar.ramp + frames - 1) / frames + 2;
        for (int block = 0; block < blocks; ++block) {
            const float tolerance = LCIsBypassed(&scalar) ? 0.f : 1e-6f;
            for (int i = 0; i < frames; ++i) {
                left[i] = stereo[2*i] = nextSample(&seed);
                right[i] = stereo[2*i+1] = nextSample(&seed);
                LCStep(&scalar);
                reference[2*i] = LCSample(&scalar, 0, left[i]);
                reference[2*i+1] = LCSample(&scalar, 1, right[i]);
            }
            LCProcessStereoPlanarFloat(&planar, left, right, frames);
            LCProcessStereoInterleavedFloat(&interleaved, stereo, frames);
            assert(planar.ramp == scalar.ramp && interleaved.ramp == scalar.ramp);
            for (int i = 0; i < frames; ++i) {
                assert(fabsf(left[i] - reference[2*i]) <= tolerance);
                assert(fabsf(right[i] - reference[2*i+1]) <= tolerance);
                assert(fabsf(stereo[2*i] - reference[2*i]) <= tolerance);
                assert(fabsf(stereo[2*i+1] - reference[2*i+1]) <= tolerance);
            }
        }
        assert(scalar.ramp == 0 && scalar.activeCount == presets[p].active);
        assert(planar.activeCount == scalar.activeCount && interleaved.activeCount == scalar.activeCount);
    }
}

int main(void) {
    const double stereoRates[] = {22050, 44100, 48000, 96000, 192000};
    const int blocks[] = {1, 7, 64, 255, 256, MaxBlock};
    for (size_t r = 0; r < sizeof stereoRates / sizeof *stereoRates; ++r) {
        for (size_t b = 0; b < sizeof blocks / sizeof *blocks; ++b) {
            testStereoParity(stereoRates[r], blocks[b]);
        }
    }

    const double rates[] = {8000, 22050, 44100, 48000, 96000};
    for (unsigned r = 0; r < sizeof rates / sizeof *rates; ++r) {
        LCFilter f = {.rate = rates[r], .setting = UINT32_MAX};
        LCConfigure(&f, pack(0,0,0,0,0));
        assert(LCSample(&f, 0, 0.125f) == 0.125f);
        LCConfigure(&f, pack(12,-12,12,-12,12));
        for (int i=0; i<200000; ++i) {
            if (i%137 == 0) LCConfigure(&f, i%2 ? pack(12,-12,12,-12,12) : pack(-12,12,-12,12,-12));
            LCStep(&f);
            float out = LCSample(&f, 0, i == 0 ? 1 : 0);
            assert(isfinite(out) && fabs(out) <= 1);
            assert(LCSample(&f, 1, 0) == 0);
            if (i>100000) assert(fabs(out)<0.0001);
        }
        LCConfigure(&f, pack(0,0,0,0,0));
        while (f.ramp) LCStep(&f);
        assert(LCSample(&f, 0, -0.5f) == -0.5f);
        // Check the transfer function at 1 kHz without generating audio.
        LCConfigure(&f, pack(0,0,-12,0,0));
        while (f.ramp) LCStep(&f);
        LCCoefficients c = f.current[2];
        double w = 6.283185307179586 * 1000 / rates[r];
        double numerator = hypot(c.b0+c.b1*cos(w)+c.b2*cos(2*w), c.b1*sin(w)+c.b2*sin(2*w));
        double denominator = hypot(1+c.a1*cos(w)+c.a2*cos(2*w), c.a1*sin(w)+c.a2*sin(2*w));
        assert(fabs(20*log10(numerator/denominator)+12)<0.001);
    }
    puts("EQ tests passed");
}
