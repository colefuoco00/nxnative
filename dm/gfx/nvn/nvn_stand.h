// The pool stand-ins' time limit and the list of storage read ahead for those that wait for it (nvn_mtl.m stand_make, pool_stand_scan). A stand-in is read from its texture's storage on
// the CPU, on the submit thread. With the guest's memory in files (DM_GUEST_FILE) that storage may be out of RAM, and each stand-in then waits for the disk: an iPhone 17 Pro's log of
// Ocarina of Time made 5,197 of them in 924 ms after one area change (6 us each when the pages are there), and STAND_FRAME, a limit by count, let 512 of them into each of seven frames
// of 78 to 256 ms with next to no uploads. So a frame also stops at a time, the rest wait as they do for the count, and their pages are read in the background meanwhile.
// Pure logic, no system calls (dm/gfx/tests/t_stand.c); the caller holds g_rmu
#pragma once
#include <stdint.h>

typedef struct { uint64_t frame; unsigned n; uint64_t ns; } nvn_stand_share;   // what the frame `frame` has made: stand-ins, and the time they took
// Whether frame f may make another: fewer than max_n made and, with a limit of max_ns (0: none), less than that spent. The first of a frame is always let through, so the list moves on
static inline int nvn_stand_room(nvn_stand_share *s, uint64_t f, unsigned max_n, uint64_t max_ns) {
    if (f != s->frame) { s->frame = f; s->n = 0; s->ns = 0; }
    return s->n < max_n && (!max_ns || s->ns < max_ns);
}

enum { NVN_WARM_N = 128 };
typedef struct { uintptr_t a, b; } nvn_warm_range;
typedef struct { nvn_warm_range r[NVN_WARM_N]; int n; } nvn_warm;
// Adds [a, a + len), rounded out to pages of pg bytes, to the ranges to read ahead; one that meets the last range lengthens it (textures of a load lie side by side), up to max bytes.
// 1 when the list is full and must be taken before the next call. A range of no bytes or over max is left out
static inline int nvn_warm_add(nvn_warm *w, uintptr_t a, uint64_t len, uintptr_t pg, uint64_t max) {
    if (!len || len > max || a + len < a) return w->n == NVN_WARM_N;
    uintptr_t lo = a & ~(pg - 1), hi = (uintptr_t)((a + len + pg - 1) & ~(uintptr_t)(pg - 1));
    if (w->n) {
        nvn_warm_range *l = &w->r[w->n - 1]; uintptr_t x = lo < l->a ? lo : l->a, y = hi > l->b ? hi : l->b;
        if (lo <= l->b && hi >= l->a && y - x <= max) { l->a = x; l->b = y; return w->n == NVN_WARM_N; }
    }
    if (w->n < NVN_WARM_N) w->r[w->n++] = (nvn_warm_range){lo, hi};
    return w->n == NVN_WARM_N;
}
