#pragma once
#include <math.h>
#include <stdint.h>
#include <string.h>

// Five peaking filters. Each channel owns its Transposed Direct Form II state,
// all share the coefficients. Changes ramp for 20 ms, including when bypassing.
// Steady-state flat EQ bypasses sample processing in O(1); active steady-state
// skips unity bands and vectorizes stereo channels with 2-wide double SIMD.
enum { LCBands = 5, LCChannels = 8 };
typedef struct { double b0, b1, b2, a1, a2; } LCCoefficients;
typedef struct { double s1, s2; } LCDelay;
typedef double lc_v2d __attribute__((vector_size(16)));

typedef struct {
    LCCoefficients current[LCBands], target[LCBands];
    LCDelay delay[LCChannels][LCBands];
    LCCoefficients active[LCBands];
    int activeIdx[LCBands];
    int activeCount;
    double rate, level, targetLevel;
    uint32_t setting;
    int ramp;
} LCFilter;

static inline void LCRefreshActive(LCFilter *f) {
    int n = 0;
    for (int i = 0; i < LCBands; i++) {
        LCCoefficients c = f->current[i];
        if (c.b0 != 1.0 || c.b1 != 0.0 || c.b2 != 0.0 || c.a1 != 0.0 || c.a2 != 0.0) {
            f->active[n] = c;
            f->activeIdx[n] = i;
            n++;
        }
    }
    f->activeCount = n;
}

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
        LCRefreshActive(f);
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
    if (f->ramp == 0) {
        memcpy(f->current, f->target, sizeof(f->current));
        f->level = f->targetLevel;
        LCRefreshActive(f);
    }
}

static inline float LCSample(LCFilter *f, unsigned channel, float sample) {
    if (f->ramp == 0 && f->activeCount == 0 && f->level == 1.0) {
        return sample;
    }
    double x = sample;
    if (f->ramp == 0) {
        const int n = f->activeCount;
        for (int k = 0; k < n; k++) {
            int bi = f->activeIdx[k];
            LCDelay *s = &f->delay[channel][bi];
            LCCoefficients c = f->active[k];
            double y = c.b0 * x + s->s1;
            double ns1 = c.b1 * x - c.a1 * y + s->s2;
            double ns2 = c.b2 * x - c.a2 * y;
            s->s1 = fabs(ns1) < 1e-28 ? 0.0 : ns1;
            s->s2 = fabs(ns2) < 1e-28 ? 0.0 : ns2;
            x = y;
        }
    } else {
        for (int i = 0; i < LCBands; i++) {
            LCDelay *s = &f->delay[channel][i];
            LCCoefficients c = f->current[i];
            double y = c.b0 * x + s->s1;
            double ns1 = c.b1 * x - c.a1 * y + s->s2;
            double ns2 = c.b2 * x - c.a2 * y;
            s->s1 = fabs(ns1) < 1e-28 ? 0.0 : ns1;
            s->s2 = fabs(ns2) < 1e-28 ? 0.0 : ns2;
            x = y;
        }
    }
    double out = x * f->level;
    return (float)(out > 1.0 ? 1.0 : (out < -1.0 ? -1.0 : out));
}

static inline int LCIsBypassed(const LCFilter *f) {
    return f->ramp == 0 && f->activeCount == 0 && f->level == 1.0;
}

// Steady-state 2-wide SIMD stereo processor (interleaved float32).
static inline void LCProcessStereoInterleavedFloat(LCFilter *f, float *buf, size_t frames) {
    if (LCIsBypassed(f) || frames == 0) return;
    size_t i = 0;
    while (i < frames && f->ramp > 0) {
        LCStep(f);
        buf[2*i]   = LCSample(f, 0, buf[2*i]);
        buf[2*i+1] = LCSample(f, 1, buf[2*i+1]);
        i++;
    }
    if (i >= frames || LCIsBypassed(f)) return;
    const int n = f->activeCount;
    lc_v2d s1[LCBands], s2[LCBands];
    double b0[LCBands], b1[LCBands], b2[LCBands], a1[LCBands], a2[LCBands];
    for (int k = 0; k < n; k++) {
        int bi = f->activeIdx[k];
        s1[k] = (lc_v2d){f->delay[0][bi].s1, f->delay[1][bi].s1};
        s2[k] = (lc_v2d){f->delay[0][bi].s2, f->delay[1][bi].s2};
        b0[k] = f->active[k].b0; b1[k] = f->active[k].b1; b2[k] = f->active[k].b2;
        a1[k] = f->active[k].a1; a2[k] = f->active[k].a2;
    }
    const lc_v2d lvl = {f->level, f->level};
    for (; i < frames; i++) {
        lc_v2d x = {(double)buf[2*i], (double)buf[2*i+1]};
        for (int k = 0; k < n; k++) {
            lc_v2d y = b0[k] * x + s1[k];
            s1[k] = b1[k] * x - a1[k] * y + s2[k];
            s2[k] = b2[k] * x - a2[k] * y;
            x = y;
        }
        x = x * lvl;
        double l = x[0], r = x[1];
        buf[2*i]   = (float)(l > 1.0 ? 1.0 : (l < -1.0 ? -1.0 : l));
        buf[2*i+1] = (float)(r > 1.0 ? 1.0 : (r < -1.0 ? -1.0 : r));
    }
    for (int k = 0; k < n; k++) {
        int bi = f->activeIdx[k];
        double l1 = s1[k][0], r1 = s1[k][1], l2 = s2[k][0], r2 = s2[k][1];
        f->delay[0][bi].s1 = fabs(l1) < 1e-28 ? 0.0 : l1;
        f->delay[1][bi].s1 = fabs(r1) < 1e-28 ? 0.0 : r1;
        f->delay[0][bi].s2 = fabs(l2) < 1e-28 ? 0.0 : l2;
        f->delay[1][bi].s2 = fabs(r2) < 1e-28 ? 0.0 : r2;
    }
}

// Steady-state 2-wide SIMD stereo processor (non-interleaved / planar float32 — default on iOS AVFoundation!).
static inline void LCProcessStereoPlanarFloat(LCFilter *f, float *left, float *right, size_t frames) {
    if (LCIsBypassed(f) || frames == 0) return;
    size_t i = 0;
    while (i < frames && f->ramp > 0) {
        LCStep(f);
        left[i]  = LCSample(f, 0, left[i]);
        right[i] = LCSample(f, 1, right[i]);
        i++;
    }
    if (i >= frames || LCIsBypassed(f)) return;
    const int n = f->activeCount;
    lc_v2d s1[LCBands], s2[LCBands];
    double b0[LCBands], b1[LCBands], b2[LCBands], a1[LCBands], a2[LCBands];
    for (int k = 0; k < n; k++) {
        int bi = f->activeIdx[k];
        s1[k] = (lc_v2d){f->delay[0][bi].s1, f->delay[1][bi].s1};
        s2[k] = (lc_v2d){f->delay[0][bi].s2, f->delay[1][bi].s2};
        b0[k] = f->active[k].b0; b1[k] = f->active[k].b1; b2[k] = f->active[k].b2;
        a1[k] = f->active[k].a1; a2[k] = f->active[k].a2;
    }
    const lc_v2d lvl = {f->level, f->level};
    for (; i < frames; i++) {
        lc_v2d x = {(double)left[i], (double)right[i]};
        for (int k = 0; k < n; k++) {
            lc_v2d y = b0[k] * x + s1[k];
            s1[k] = b1[k] * x - a1[k] * y + s2[k];
            s2[k] = b2[k] * x - a2[k] * y;
            x = y;
        }
        x = x * lvl;
        double l = x[0], r = x[1];
        left[i]  = (float)(l > 1.0 ? 1.0 : (l < -1.0 ? -1.0 : l));
        right[i] = (float)(r > 1.0 ? 1.0 : (r < -1.0 ? -1.0 : r));
    }
    for (int k = 0; k < n; k++) {
        int bi = f->activeIdx[k];
        double l1 = s1[k][0], r1 = s1[k][1], l2 = s2[k][0], r2 = s2[k][1];
        f->delay[0][bi].s1 = fabs(l1) < 1e-28 ? 0.0 : l1;
        f->delay[1][bi].s1 = fabs(r1) < 1e-28 ? 0.0 : r1;
        f->delay[0][bi].s2 = fabs(l2) < 1e-28 ? 0.0 : l2;
        f->delay[1][bi].s2 = fabs(r2) < 1e-28 ? 0.0 : r2;
    }
}
