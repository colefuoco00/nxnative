#pragma once
// The size frame generation works at (nvn_fg.inc fg_shown_size) while frames keep dropping. Plain C, tested without Metal (t_fg_size.c).
// The interpolation's GPU time follows its pixels: 5-10 ms a generated frame at 1920x1080 on an iPhone whose own frame took 28-30 ms of 33 (kid-with-sword-remake FF2, log 15). That
// project steps its pictures down and never stops the interpolation; HookLink stops it and never makes it lighter, so it went on and off about every second. Here it is made lighter
// first, and stopped (g_fg_shed) only when that is not enough or its own time is not what is long. The idea of the steps is cheemu21's (kid-with-sword-remake, MIT)
#include <math.h>
#include <stdint.h>
#define NVN_FGS_STEPS 3   // the size shown, then these pixels; no more than the interpolators kept (FG_SETS)
#define NVN_FGS_HEAVY_MS 4.0   // under this the interpolation is not what makes frames late
#define NVN_FGS_CALM 600   // presents in a row in time before a step back up (20 s at 30 fps); doubled, up to CALM_MAX, when the last step up did not hold
#define NVN_FGS_CALM_MAX 7200
// Frames keep dropping: NVN_FGS_DROPS drops within NVN_FGS_WITHIN presents, this one counted. Two within 30 was the rule: a load's few late frames, with the GPU's clock still low (26 ms an
// interpolation, 6 once in play), took the whole picture to 960x540 for over a minute on an iPhone 17 Pro that then dropped 3 of 3,900 frames
#define NVN_FGS_DROPS 6
#define NVN_FGS_WITHIN 60
typedef struct { uint64_t t[NVN_FGS_DROPS - 1]; int i; } nvn_fgs_drops;   // the drops before, by present
static inline int nvn_fgs_lasting(nvn_fgs_drops *d, uint64_t present) {
    uint64_t was = d->t[d->i]; d->t[d->i] = present; d->i = (d->i + 1) % (NVN_FGS_DROPS - 1);
    return was && present - was < NVN_FGS_WITHIN;
}
// The factor for a picture shown with px pixels at a step: 1 when it has about that many or fewer, never under half
static inline double nvn_fgs_factor(double px, int step) {
    static const double budget[NVN_FGS_STEPS] = {0, 1280.0 * 720, 960.0 * 540};
    if (step <= 0 || px <= 0) return 1;
    double b = budget[step < NVN_FGS_STEPS ? step : NVN_FGS_STEPS - 1];
    if (px <= 1.1 * b) return 1;
    double f = sqrt(b / px); return f < 0.5 ? 0.5 : f;
}
// The step to take when frames keep dropping, -1 when none helps: fixed is DM_FRAMEGEN_SCALE (0: unset), under 1 the player's own size, which stays; gpu_ms the interpolation's mean
static inline int nvn_fgs_down(double px, int step, double fixed, double gpu_ms) {
    if ((fixed > 0 && fixed < 1) || gpu_ms < NVN_FGS_HEAVY_MS) return -1;
    for (int n = step + 1; n < NVN_FGS_STEPS; n++) if (nvn_fgs_factor(px, n) < nvn_fgs_factor(px, step)) return n;
    return -1;
}
