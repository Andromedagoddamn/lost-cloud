#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>

// Five peaking filters. Each channel owns its delay line, all share the
// coefficients. Changes ramp for 20 ms, including when bypassing the EQ.
enum { LCBands = 5, LCChannels = 8 };
typedef struct { double b0, b1, b2, a1, a2; } LCCoefficients;
typedef struct { double x1, x2, y1, y2; } LCDelay;
typedef struct {
    LCCoefficients current[LCBands], target[LCBands];
    LCDelay delay[LCChannels][LCBands];
    double rate, level, targetLevel;
    uint32_t setting;
    int ramp;
} LCFilter;

static inline void LCConfigure(LCFilter *f, uint32_t setting) {
    if (setting == f->setting) return;
    const double frequencies[] = {60, 250, 1000, 4000, 12000};
    int peak = 0;
    for (int i = 0; i < LCBands; i++) {
        int db = (int)((setting >> (5*i)) & 31) - 12;
        if (frequencies[i] >= f->rate * 0.49) db = 0;
        if (db > peak) peak = db;
        double w = 6.283185307179586 * frequencies[i] / f->rate;
        double A = pow(10, db / 40.0), alpha = sin(w) / 2.0;
        double norm = 1 / (1 + alpha / A);
        double b1 = -2 * cos(w) * norm;
        f->target[i] = db == 0 ? (LCCoefficients){1,0,0,0,0} :
            (LCCoefficients){(1 + alpha*A)*norm, b1, (1-alpha*A)*norm, b1, (1-alpha/A)*norm};
    }
    f->targetLevel = pow(10, -peak / 20.0);
    if (f->setting == UINT32_MAX) {
        memcpy(f->current, f->target, sizeof(f->current));
        f->level = f->targetLevel;
        f->ramp = 0;
    } else {
        f->ramp = (int)(0.020 * f->rate);
    }
    f->setting = setting;
}

static inline void LCStep(LCFilter *f) {
    if (!f->ramp) return;
    double k = 1.0 / f->ramp--;
    f->level += (f->targetLevel - f->level)*k;
    for (int i = 0; i < LCBands; i++) {
        LCCoefficients *c = &f->current[i], t = f->target[i];
        c->b0 += (t.b0-c->b0)*k;
        c->b1 += (t.b1-c->b1)*k;
        c->b2 += (t.b2-c->b2)*k;
        c->a1 += (t.a1-c->a1)*k;
        c->a2 += (t.a2-c->a2)*k;
    }
}

static inline float LCSample(LCFilter *f, unsigned channel, float sample) {
    double x = sample;
    for (int i = 0; i < LCBands; i++) {
        LCDelay *s = &f->delay[channel][i];
        LCCoefficients c = f->current[i];
        double y = c.b0*x + c.b1*s->x1 + c.b2*s->x2 - c.a1*s->y1 - c.a2*s->y2;
        s->x2 = s->x1; s->x1 = x;
        s->y2 = s->y1; s->y1 = fabs(y) < 1e-28 ? 0 : y;
        x = y;
    }
    return (float)fmax(-1, fmin(1, x*f->level));
}
