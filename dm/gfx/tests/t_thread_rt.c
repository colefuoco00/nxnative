// The time-constraint computation a frame thread declares (nvn_rt.h): frames are fed as (frame count, the thread's CPU time) samples, as hle_nvn.c rt_tick takes them
#include "../nvn/nvn_rt.h"
#include <stdio.h>

static int fail, checks;
static void check(int ok, const char *what) { checks++; fail += !ok; printf("%-78s %s\n", what, ok ? "✓" : "✗"); }
// n frames of ms each, one sample a frame; returns the last non-zero declaration (0: none)
static double feed(nvn_rt *r, uint64_t *f, uint64_t *cpu, int n, double ms, double period) {
    double got = 0;
    for (int i = 0; i < n; i++) { *f += 1; *cpu += (uint64_t)(ms * 1e6); double c = nvn_rt_sample(r, *f, *cpu, period); if (c > 0) { got = c; r->comp_ms = c; } }
    return got;
}

static double gpu = 14;   // the GPU's ms a frame meanwhile
// n frames of mcyc M cycles at ghz, one sample each at 30 fps; returns how many of them asked for the nearer deadline
static int run(nvn_rt_rec *c, uint64_t *now, int n, double mcyc, double ghz, int ok) {
    int on = 0;
    for (int i = 0; i < n; i++) { *now += 33333333; on += nvn_rt_recover(c, *now, (uint64_t)(mcyc / ghz * 1e6), (uint64_t)(mcyc * 1e6), 1, 33.3, ok, gpu); }
    return on;
}

int main(void) {
    {   // the replay thread's 300-frame means in an iPhone 17 Pro's log at a 30 fps cap (thermal state 0 throughout)
        nvn_rt_rec c = {0}; uint64_t now = 1000000000;
        static const double ok[][2] = {{20.56, 3.81}, {16.57, 3.99}, {20.39, 4.04}, {18.87, 3.29}, {19.98, 3.54}, {19.56, 3.35}, {17.17, 2.88}};
        int on = 0; for (int i = 0; i < 7; i++) on += run(&c, &now, 300, ok[i][0], ok[i][1], 1);
        check(!on, "clocks of 2.88-4.04 GHz under real work are left alone");
        check(!run(&c, &now, 300, 1.44, 2.37, 1), "a low clock with little to do is left alone");
        nvn_rt_rec d = c; uint64_t dn = now; check(!run(&d, &dn, 300, 17.15, 1.91, 1), "17 M cycles a frame at 1.91 GHz, 9 ms, still comes in time and is left alone");
        d = c; dn = now; check(run(&d, &dn, 300, 23.0, 1.41, 1) > 0, "23 M cycles at 1.41 GHz, 16 ms (Castle Town), is a collapse");
        d = c; dn = now; on = run(&d, &dn, 300, 24.54, 1.64, 1);
        check(on > 25 && on < 35 && d.failed == 1 && !d.on, "a trial that brings no more clock ends after a second");
        check(!run(&d, &dn, 1200, 24.54, 1.64, 1), "and is not repeated for 40 s");
        check(run(&d, &dn, 900, 24.54, 1.64, 1) > 0 && d.trials == 2, "but is within the next 30 s");
        d = c; dn = now; run(&d, &dn, 30, 24.54, 1.64, 1); double ms = nvn_rt_recover_ms(&d);
        check(d.on && ms > 9.4 && ms < 9.6, "24.5 M cycles are declared as 9.5 ms, near the best clock, not the 15 ms they take now");
        check(run(&d, &dn, 240, 24.54, 3.6, 1) == 240, "a trial that worked is held");
        check(run(&d, &dn, 300, 24.54, 3.6, 1) < 100 && !d.on && !d.failed, "and ends after 10 s");
        run(&d, &dn, 30, 24.54, 1.64, 1); check(d.on && d.hold == 2 * RT_REC_HOLD_NS, "a clock that falls again soon after is held twice as long");
        check(!run(&d, &dn, 1, 24.54, 1.64, 0) && !d.on, "a hot phone or Low Power Mode ends it at once");
        // the GPU
        d = c; dn = now; gpu = 26; run(&d, &dn, 60, 17, 4.0, 1); check(!run(&d, &dn, 600, 24.54, 1.64, 1) && !d.trials, "no trial while the GPU itself needs 26 ms of 33");
        gpu = 14; check(run(&d, &dn, 60, 24.54, 1.64, 1) > 0, "one begins once the GPU has room");
        d = c; dn = now; gpu = 14; run(&d, &dn, 30, 24.54, 1.64, 1); check(d.on && d.gpu0 > 13 && d.gpu0 < 15, "a trial begins with the GPU at 14 ms");
        gpu = 24; check(run(&d, &dn, 240, 24.54, 3.6, 1) == 240, "a GPU at 24 ms, as on the fast cores in play, does not end it");
        d = c; dn = now; gpu = 14; run(&d, &dn, 30, 24.54, 1.64, 1); gpu = 35; on = run(&d, &dn, 300, 24.54, 3.6, 1);
        check(on > 2 && on < 20 && d.gpu_slow == 1 && !d.on, "a GPU that takes 2.5 times as long ends it within 20 frames, though the clock came back");
        gpu = 14; check(!run(&d, &dn, 1500, 24.54, 1.64, 1), "and the next is not before 50 s have passed");
        for (on = 0; on < 600 && !d.on; on++) run(&d, &dn, 1, 24.54, 1.64, 1);
        check(d.on, "but within 70");
        gpu = 35; run(&d, &dn, 60, 24.54, 3.6, 1); gpu = 14; check(d.gpu_slow == 2 && !d.on && !run(&d, &dn, 3300, 24.54, 1.64, 1), "after a second one the wait is twice as long");
        d = (nvn_rt_rec){0}; gpu = -1; dn = now; run(&d, &dn, 60, 17, 4.0, 1); check(!run(&d, &dn, 600, 24.54, 1.64, 1), "without a GPU time there is no trial"); gpu = 14;
        // two kinds of trial
        d = c; dn = now; on = run(&d, &dn, 30, 24.54, 1.64, 3); check(d.on && d.kind == RT_REC_NEAR, "with both kinds allowed the nearer deadline is tried first");
        while (d.on) run(&d, &dn, 1, 24.54, 1.64, 3);
        for (on = 0; on < 600 && !d.on; on++) run(&d, &dn, 1, 24.54, 1.64, 3);
        check(d.kind == RT_REC_PICTURE && on > 85 && on < 105, "the smaller picture 3 s after that failed, not a minute");
        nvn_rt_rec e = d; uint64_t en = dn; on = 0; while (e.on) { run(&e, &en, 1, 24.54, 1.64, 3); on++; }
        check(on > 55 && on < 65 && e.failed == 2, "it gets 2 s"); check(!run(&e, &en, 1700, 24.54, 1.64, 3) && run(&e, &en, 200, 24.54, 1.64, 3) > 0 && e.kind == RT_REC_NEAR, "after both failed the next waits a minute");
        gpu = 24; check(nvn_rt_recover(&d, dn += 33333333, 15000000, 24540000, 1, 33.3, 3, gpu) == RT_REC_PICTURE, "the call says which kind is running");
        run(&d, &dn, 400, 24.54, 3.6, 3); gpu = 14; check(!d.on && d.won[RT_REC_PICTURE] == 1 && d.failed == 1, "a picture trial that worked is held and ends");
        int near = 0, pic = 0; for (int k = 0; k < 4; k++) { while (!d.on) run(&d, &dn, 1, 24.54, 1.64, 3); near += d.kind == RT_REC_NEAR; pic += d.kind == RT_REC_PICTURE; while (d.on) run(&d, &dn, 1, 24.54, 3.6, 3); run(&d, &dn, 600, 17, 4.0, 3); }
        check(!near && pic == 4, "from then on the kind that worked is the one used");
        char seq[7] = ""; for (int k = 0; k < 6; k++) { while (!d.on) run(&d, &dn, 1, 24.54, 1.64, 3); seq[k] = d.kind == RT_REC_NEAR ? 'n' : 'p'; while (d.on) run(&d, &dn, 1, 24.54, 1.64, 3); }
        check(!strcmp(seq, "ppnpnp"), "until it has failed twice in a row, which gives the other a turn again");
        d = c; dn = now; run(&d, &dn, 30, 24.54, 1.64, 2); check(d.on && d.kind == RT_REC_PICTURE && nvn_rt_recover(&d, dn += 33333333, 15000000, 24540000, 1, 33.3, 0, 14) == 0 && !d.on, "one kind alone, and a hot phone ends that too");
        d = c; dn = now; gpu = 14; run(&d, &dn, 20, 24.54, 1.64, 1); run(&d, &dn, 10, 24.54, 3.6, 1); unsigned w1 = d.won[1]; gpu = 35; run(&d, &dn, 60, 24.54, 3.6, 1); gpu = 14;
        check(w1 == 1 && d.won[1] == 0 && d.tried[1] == 1, "a clock that came at the GPU's cost does not count as one that worked");
    }
    {   nvn_rt r = {0}; uint64_t f = 10, cpu = 0; nvn_rt_sample(&r, f, cpu, 33.3);
        check(feed(&r, &f, &cpu, RT_WIN - 1, 10, 33.3) == 0, "nothing is declared before a whole window of frames");
        double c = feed(&r, &f, &cpu, 1, 14, 33.3);
        check(c > 15.3 && c < 15.5, "a window of 10 ms frames with one of 14 ms declares 1.1 x the peak, 15.4 ms");
        check(feed(&r, &f, &cpu, RT_WIN, 11, 33.3) == 0, "the next window, 1.25 x 11 = 13.75 ms, is within 15% of it: no new declaration");
        c = feed(&r, &f, &cpu, RT_WIN, 6, 33.3);
        check(c > 7.4 && c < 7.6, "a window of 6 ms frames declares 1.25 x the p90, 7.5 ms");
    }
    {   nvn_rt r = {0}; uint64_t f = 1, cpu = 0; nvn_rt_sample(&r, f, cpu, 33.3);
        double c = feed(&r, &f, &cpu, RT_WIN, 40, 33.3);
        check(c > 29.9 && c < 30.0, "frames longer than the period declare at most 0.9 x the period");
        c = feed(&r, &f, &cpu, RT_WIN, 0.1, 33.3);
        check(c == 1, "an idle thread declares at least 1 ms");
    }
    {   nvn_rt r = {0}; uint64_t cpu = 0; nvn_rt_sample(&r, 100, cpu, 33.3);
        cpu += 50000000; nvn_rt_sample(&r, 200, cpu, 33.3);
        check(r.n == 1 && r.win[0] > 0.49 && r.win[0] < 0.51, "100 frames presented while the thread did 50 ms add one sample of 0.5 ms");
        nvn_rt_sample(&r, 200, cpu + 1000000, 33.3);
        check(r.n == 1, "a second sample in the same frame adds nothing");
    }
    printf("%d/%d checks passed\n", checks - fail, checks);
    return fail != 0;
}
