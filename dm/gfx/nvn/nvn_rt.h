// The computation a thread that carries a frame declares in its time-constraint (real-time) policy (hle_nvn.c rt_tick): the CPU time it needs per presented frame.
// The scheduler and the performance controller take the declaration as the thread's need: under it the thread is held up each frame (DARK SOULS: REMASTERED's render
// thread, declared at 2.5 ms where one or two frames in 120 needed 4.4, stalled 30-60 ms about once a second), and the clock is set so that it fits the period.
// So the declaration covers the window's peak as well as its 90th percentile: the larger of 1.25 x the p90 and 1.1 x the peak of the last RT_WIN frames, between 1 ms and
// 0.9 x the period; it is declared again only when it moves by more than 15%. Pure logic, no system calls (dm/gfx/tests/t_thread_rt.c).
#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// hle_nvn.c: a host thread that carries a frame's CPU work registers itself, on the thread (NULL when the table is full), then calls nvn_rt_tick before each piece of its
// work: one sample a presented frame, and the frame's deadline declared with the thread's own computation (DM_RT=0 / DM_RT_FRAME=0 leave it on its QoS)
void *nvn_rt_join(const char *name);
void nvn_rt_tick(void *h);

#define RT_WIN 120
typedef struct {
    uint64_t frame, cpu;   // the frame count and the thread's CPU nanoseconds at its last sample (frame 0: none yet)
    double win[RT_WIN]; int n;   // CPU milliseconds per frame of the current window
    double comp_ms;   // the computation declared (0: none yet)
} nvn_rt;

static inline int nvn_rt_dcmp(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return (x > y) - (x < y); }
// The computation the window asks for, in milliseconds
static inline double nvn_rt_need(const double *win, int n, double period_ms) {
    double v[RT_WIN]; memcpy(v, win, (size_t)n * sizeof *v); qsort(v, (size_t)n, sizeof *v, nvn_rt_dcmp);
    double p90 = v[(n * 9) / 10 < n ? (n * 9) / 10 : n - 1], c = p90 * 1.25 > v[n - 1] * 1.1 ? p90 * 1.25 : v[n - 1] * 1.1, cap = period_ms * 0.9;
    if (c > cap) c = cap;
    return c < 1 ? 1 : c;
}
// One sample on the thread itself: `frame` is the count of presented frames, `cpu_ns` the thread's CPU time. The CPU since the last sample counts for the frames presented since,
// as one value (their mean): a thread idle through a loading screen adds one small sample, not a window of them. Returns the computation to declare now (ms), 0 for no change
static inline double nvn_rt_sample(nvn_rt *r, uint64_t frame, uint64_t cpu_ns, double period_ms) {
    if (!r->frame || frame < r->frame) { r->frame = frame; r->cpu = cpu_ns; return 0; }
    if (frame == r->frame) return 0;
    r->win[r->n++] = (double)(cpu_ns - r->cpu) / 1e6 / (double)(frame - r->frame); r->frame = frame; r->cpu = cpu_ns;
    if (r->n < RT_WIN) return 0;
    r->n = 0;
    double c = nvn_rt_need(r->win, RT_WIN, period_ms);
    return !r->comp_ms || c > r->comp_ms * 1.15 || c < r->comp_ms * 0.85 ? c : 0;
}

// Recovery from a clock collapse (DM_RT_RECOVER, off by default; not measured on a device yet). The declaration above is CPU time at the clock the thread happens to get, so when the
// performance controller drops the clock the same work takes longer, more is declared, and the slow clock fits the period again: on an iPhone 17 Pro at a 30 fps cap the replay
// thread's work stayed at 17-20 M cycles a frame while its CPU time went from 5.1 to 9.0 ms (4.04 to 1.91 GHz, thermal state 0), and later to 15 ms at 1.64 GHz with frames late.
// While a thread's clock is collapsed and its work is a real part of the period, it declares half the period, with the computation its cycles take near its best clock. This does
// not raise the clock by itself: that the controller answers a nearer deadline is the assumption a device has to confirm. So a trial that brings no more clock within RT_REC_TRY_NS
// ends, and the next waits RT_REC_RETRY_NS; one that works is held, longer each time the clock falls again soon after. Clock-collapse detection as in nxnative PR #4396
// The GPU is watched too. Another way to ask for the fast cores (DM_FRAME_WG) made an iPhone 17 Pro's GPU take 2 to 3 times as long, CPU and GPU sharing the phone's power, so a trial
// begins only while the GPU has room (under RT_REC_GPU_ROOM of the period) and ends when the GPU comes near the period (RT_REC_GPU_FULL) and takes clearly longer than before it; the
// next then waits longer each time. In Castle Town's slow stretches the GPU took 13-16 ms of 33, and in the stretches on the fast cores 23-26
// That is two states and nothing between: over 135 windows of play the slow ones had the CPU at 0.23-0.31 W and the GPU's frame at a median of 13 ms, the others 0.69-2.5 W and 24 ms, also at
// thermal state 0. Either the controller takes the CPU's work for not urgent, or the GPU, run fast for frames that reach it late, has the power. So there are two things to try: the
// nearer deadline (RT_REC_NEAR), and a smaller 3D picture for the while (RT_REC_PICTURE, nvn_mtl.m relief_tick), which leaves the CPU power. With both allowed the one not tried yet
// comes first, soon after the other failed; then the one that failed fewer times in a row, and at even the one that brought the clock back more often
#define RT_REC_READ_NS  50000000ull      // CPU time a clock reading covers
#define RT_REC_NEAR     1   // kinds of trial, a mask of those allowed
#define RT_REC_PICTURE  2
#define RT_REC_TRY_NS   1000000000ull    // a trial without more clock ends after this
#define RT_REC_TRY_PIC_NS 2000000000ull  // of the smaller picture: the game takes the new size at its next frame, and the GPU's clock follows after that
#define RT_REC_OTHER_NS 3000000000ull    // from a trial that failed to one of the other kind, while that has been tried less often
#define RT_REC_RETRY_NS 60000000000ull
#define RT_REC_HOLD_NS  10000000000ull   // the first hold after a trial that worked (doubled up to 8 times this)
#define RT_REC_WORK     0.4      // of the period: the CPU time a frame a collapsed thread must need. At 1.5-2.2 GHz and 9-11 ms a frame the phone still came in time (0-2 of 300 dropped)
#define RT_REC_GPU_ROOM 0.6
#define RT_REC_GPU_FULL 0.85
typedef struct {
    uint64_t cpu, cyc, frames;   // of the current reading
    double peak, ghz, ms, mcyc;   // the best clock read (GHz), the last reading's clock, CPU ms a frame and M cycles a frame
    double ghz0; int low, on, worked;   // the clock a trial began at; readings in a row with a collapsed clock; a trial or hold is running, and it brought more clock
    uint64_t t_on, t_off, retry, hold; unsigned trials, failed;
    double gpu, gpu0; unsigned gpu_slow;   // the GPU's ms a frame, smoothed over about 8 frames (0: not known), and as the trial began; trials the GPU ended
    int kind; unsigned tried[3], won[3], row[3];   // the running trial's kind; by kind: trials, of them those that brought more clock, and failures in a row
} nvn_rt_rec;
// The kind the next trial takes, of those allowed
static inline int nvn_rt_rec_pick(const nvn_rt_rec *c, int kinds) {
    if ((kinds & 3) != 3) return kinds & 3;
    const unsigned tn = c->tried[RT_REC_NEAR], tp = c->tried[RT_REC_PICTURE];
    if (!tn || !tp) return tn ? RT_REC_PICTURE : RT_REC_NEAR;
    if (c->row[RT_REC_NEAR] != c->row[RT_REC_PICTURE]) return c->row[RT_REC_NEAR] < c->row[RT_REC_PICTURE] ? RT_REC_NEAR : RT_REC_PICTURE;
    const uint64_t n = (uint64_t)c->won[RT_REC_NEAR] * tp, p = (uint64_t)c->won[RT_REC_PICTURE] * tn;   // won / tried, compared without dividing
    return n != p ? (n > p ? RT_REC_NEAR : RT_REC_PICTURE) : tp < tn ? RT_REC_PICTURE : RT_REC_NEAR;
}
// A trial that failed: when the next may begin
static inline uint64_t nvn_rt_rec_wait(nvn_rt_rec *c, int kinds, uint64_t wait_ns) {
    c->row[c->kind]++;
    const int other = 3 - c->kind; return (kinds & other) && c->tried[other] < c->tried[c->kind] ? RT_REC_OTHER_NS : wait_ns;
}
// One sample (the thread's CPU time, cycles and frames since the last); period_ms: the frame period; kinds: the kinds of trial allowed, 0 when hot or in Low Power Mode; gpu_ms: the
// GPU time of a frame lately completed (under 0: none known). Returns the kind to do now, 0 for none
static inline int nvn_rt_recover(nvn_rt_rec *c, uint64_t now, uint64_t d_cpu, uint64_t d_cyc, uint64_t d_frames, double period_ms, int kinds, double gpu_ms) {
    if (gpu_ms >= 0) c->gpu = c->gpu > 0 ? c->gpu + (gpu_ms - c->gpu) / 8 : gpu_ms;
    if (!kinds) { if (c->on) c->t_off = now; c->on = c->low = 0; c->cpu = c->cyc = c->frames = 0; return 0; }
    c->cpu += d_cpu; c->cyc += d_cyc; c->frames += d_frames;
    if (c->cpu >= RT_REC_READ_NS && c->frames) {
        double g = (double)c->cyc / (double)c->cpu; c->ms = (double)c->cpu / 1e6 / (double)c->frames; c->mcyc = (double)c->cyc / 1e6 / (double)c->frames;
        c->cpu = c->cyc = c->frames = 0;
        if (g > 0.2 && g < 10) { c->ghz = g; if (g > c->peak) c->peak = g; }
        // little work at a low clock is what the controller is for; collapsed is under 65 % of the best clock with RT_REC_WORK of the period spent
        c->low = c->peak >= 2.5 && c->ghz < 0.65 * c->peak && c->ms >= RT_REC_WORK * period_ms ? c->low + 1 : 0;
        if (c->on && !c->worked && c->ghz >= 1.25 * c->ghz0) { c->worked = 1; c->won[c->kind]++; c->row[c->kind] = 0; }
    }
    if (!c->on) {
        if (c->low < 3 || now < c->retry || !(c->gpu > 0 && c->gpu < RT_REC_GPU_ROOM * period_ms)) return 0;
        c->hold = c->t_off && now - c->t_off < RT_REC_HOLD_NS ? (c->hold * 2 < 8 * RT_REC_HOLD_NS ? c->hold * 2 : 8 * RT_REC_HOLD_NS) : RT_REC_HOLD_NS;
        c->on = 1; c->worked = 0; c->ghz0 = c->ghz; c->gpu0 = c->gpu; c->t_on = now; c->trials++;
        c->kind = nvn_rt_rec_pick(c, kinds); c->tried[c->kind]++; return c->kind;
    }
    if (c->gpu > RT_REC_GPU_FULL * period_ms && c->gpu > 1.3 * c->gpu0) {   // the CPU's clock came at the GPU's cost
        c->on = c->low = 0; c->failed++; c->t_off = 0; c->retry = now + nvn_rt_rec_wait(c, kinds, RT_REC_RETRY_NS << (c->gpu_slow < 4 ? c->gpu_slow : 4)); c->gpu_slow++;
        if (c->worked) c->won[c->kind]--;
        return 0;
    }
    if (!c->worked && now - c->t_on >= (c->kind == RT_REC_PICTURE ? RT_REC_TRY_PIC_NS : RT_REC_TRY_NS)) { c->on = c->low = 0; c->failed++; c->retry = now + nvn_rt_rec_wait(c, kinds, RT_REC_RETRY_NS); c->t_off = 0; }
    else if (c->worked && now - c->t_on >= c->hold) { c->on = c->low = 0; c->t_off = now; }
    return c->on ? c->kind : 0;
}
// The computation to declare then (ms): 1.25 x the thread's cycles a frame at 80 % of its best clock
static inline double nvn_rt_recover_ms(const nvn_rt_rec *c) { double ms = c->peak > 0 ? 1.25 * c->mcyc / (0.8 * c->peak) : 0; return ms < 1 ? 1 : ms; }
