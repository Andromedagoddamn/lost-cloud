#include "../LostCloud/EqualizerDSP.h"
#include <assert.h>
#include <stdio.h>

static uint32_t pack(int a, int b, int c, int d, int e) {
    return (a+12) | ((b+12)<<5) | ((c+12)<<10) | ((d+12)<<15) | ((e+12)<<20);
}

int main(void) {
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
