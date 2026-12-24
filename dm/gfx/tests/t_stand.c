// The pool stand-ins' time limit and read-ahead list (nvn_stand.h): a frame stops at its count or its time, always makes one, and starts afresh with the next; the ranges cover every
// byte asked for, in whole pages, joined when they meet and never longer than the limit. Then the area change of an iPhone 17 Pro's log, with and without the limit
#include "../nvn/nvn_stand.h"
#include <stdio.h>
#include <string.h>
static int checks, failed;
#define CHECK(c, s) do { checks++; if (!(c)) { failed++; printf("FAIL: %s\n", s); } } while (0)
static uint64_t rng = 88172645463325252ull;
static uint64_t rnd(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }

// total stand-ins of cold_ns each until the read-ahead, warm_after frames behind, reaches them and warm_ns from then on: the longest frame's share and the frames taken
static void play(int total, uint64_t cold_ns, uint64_t warm_ns, uint64_t max_ns, unsigned warm_after, uint64_t *worst, unsigned *frames) {
    nvn_stand_share s = {.frame = ~0ull}; *worst = 0; *frames = 0;
    for (uint64_t f = 0; total > 0; f++, ++*frames) {
        while (total > 0 && nvn_stand_room(&s, f, 512, max_ns)) { s.n++; s.ns += max_ns && f >= warm_after ? warm_ns : cold_ns; total--; }
        if (s.ns > *worst) *worst = s.ns;
    }
}

int main(void) {
    nvn_stand_share s = {.frame = ~0ull};
    CHECK(nvn_stand_room(&s, 5, 3, 0) && s.frame == 5, "a new frame has room");
    s.n = 3; CHECK(!nvn_stand_room(&s, 5, 3, 0), "the count stops it");
    CHECK(nvn_stand_room(&s, 6, 3, 0) && !s.n, "the next frame starts at none");
    s.n = 1; s.ns = 900; CHECK(nvn_stand_room(&s, 6, 3, 0), "no time limit: the time does not count");
    CHECK(!nvn_stand_room(&s, 6, 3, 900), "the time stops it"); CHECK(nvn_stand_room(&s, 6, 3, 901), "just under the time goes on");
    CHECK(nvn_stand_room(&s, 7, 3, 1) && !s.ns, "the first of a frame is let through whatever the time");

    const uintptr_t pg = 16384; nvn_warm w = {0};
    nvn_warm_add(&w, 5 * pg + 100, 10, pg, 1u << 20); CHECK(w.n == 1 && w.r[0].a == 5 * pg && w.r[0].b == 6 * pg, "rounded out to its page");
    nvn_warm_add(&w, 6 * pg + 1, pg, pg, 1u << 20); CHECK(w.n == 1 && w.r[0].b == 8 * pg, "a range that meets the last lengthens it");
    nvn_warm_add(&w, 4 * pg, 1, pg, 1u << 20); CHECK(w.n == 1 && w.r[0].a == 4 * pg, "from below too");
    nvn_warm_add(&w, 100 * pg, 1, pg, 1u << 20); CHECK(w.n == 2, "one apart is its own");
    nvn_warm_add(&w, 101 * pg, 63 * pg, pg, 1u << 20); CHECK(w.n == 2, "joined up to the limit");
    nvn_warm_add(&w, 164 * pg, 1, pg, 1u << 20); CHECK(w.n == 3, "not past it");
    nvn_warm_add(&w, 9, 0, pg, 1u << 20); nvn_warm_add(&w, 9, (1u << 20) + 1, pg, 1u << 20); nvn_warm_add(&w, UINTPTR_MAX - 4, 100, pg, 1u << 20);
    CHECK(w.n == 3, "nothing, too much and a wrap are left out");

    int ok = 1, over = 0;
    for (int round = 0; round < 2000; round++) {
        w.n = 0; uintptr_t a[200]; uint64_t n[200]; int k = 0;
        for (; k < 200; k++) { a[k] = (uintptr_t)(rnd() % (4000 * pg)) + pg; n[k] = 1 + rnd() % (3 * pg); if (nvn_warm_add(&w, a[k], n[k], pg, 1u << 20)) { k++; break; } }
        over |= w.n > NVN_WARM_N;
        for (int i = 0; i < k; i++) { int in = 0; for (int j = 0; j < w.n; j++) in |= a[i] >= w.r[j].a && a[i] + n[i] <= w.r[j].b; ok &= in; }
        for (int j = 0; j < w.n; j++) ok &= !((w.r[j].a | w.r[j].b) & (pg - 1)) && w.r[j].b - w.r[j].a <= (1u << 20) && w.r[j].b > w.r[j].a;
    }
    CHECK(ok, "every range asked for is covered, in whole pages, within the limit"); CHECK(!over, "never more than the list holds");

    uint64_t before, after; unsigned fb, fa;
    play(5197, 178000, 20000, 0, 3, &before, &fb); play(5197, 178000, 20000, 4000000, 3, &after, &fa);
    printf("5,197 stand-ins at 0.178 ms cold, 0.020 ms warm (assumed): longest frame's share %.1f ms over %u frames without the limit, %.1f ms over %u with 4 ms\n", before / 1e6, fb, after / 1e6, fa);
    CHECK(before > 90000000 && after < 4200000, "the limit bounds a frame's share");
    printf("t_stand: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}
