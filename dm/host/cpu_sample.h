// The counts of DM_CPU_SAMPLE (hle_thread.c): how often each place of the app's code was seen running, by thread. Plain C, tested without a phone (dm/gfx/tests/t_cpu_sample.c)
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { CSAMP_THREADS = 2, CSAMP_SLOTS = 1 << 15, CSAMP_SYS = 256 };
typedef struct { uint64_t key; uint32_t count; } csamp_slot;
typedef struct { csamp_slot s[CSAMP_SLOTS]; uint32_t n, lost; } csamp_table;   // open addressing until csamp_sort, which leaves the n used ones at the front
// thread, whether a system library called from there was running, and the place: its offset in the image, in instructions. Never 0
static inline uint64_t csamp_key(int thread, int sys, uint64_t off) { return 1ull << 63 | (uint64_t)thread << 60 | (uint64_t)(sys != 0) << 59 | (off >> 2 & 0xffffffffull); }
static inline void csamp_add(csamp_table *t, uint64_t key) {
    uint32_t i = (uint32_t)((key * 0x9E3779B97F4A7C15ull) >> 49);
    for (int k = 0; k < 64; k++, i = (i + 1) & (CSAMP_SLOTS - 1)) {
        if (!t->s[i].key) { if (t->n >= CSAMP_SLOTS * 3 / 4) break; t->s[i].key = key; t->n++; }
        if (t->s[i].key == key) { t->s[i].count++; return; }
    }
    t->lost++;
}
static inline int csamp_cmp(const void *a, const void *b) { const csamp_slot *x = a, *y = b; return x->count != y->count ? (x->count < y->count ? 1 : -1) : x->key < y->key ? -1 : x->key > y->key; }
static inline void csamp_sort(csamp_table *t) {
    uint32_t n = 0; for (uint32_t i = 0; i < CSAMP_SLOTS; i++) if (t->s[i].key) t->s[n++] = t->s[i];
    memset(t->s + n, 0, (CSAMP_SLOTS - n) * sizeof *t->s); t->n = n; qsort(t->s, n, sizeof *t->s, csamp_cmp);
}
// The entries from i on that fit a line of n bytes: "r1a2b3c*12" (r the replay, e the encoder; R, E: in a library called from there; the offset in hex), a count of 1 left out. The next i
static inline uint32_t csamp_line(const csamp_table *t, uint32_t i, char *out, size_t n) {
    size_t q = 0; out[0] = 0;
    for (; i < t->n && q + 32 < n; i++) {
        uint64_t k = t->s[i].key; int th = (int)(k >> 60 & 7), sys = (int)(k >> 59 & 1); char c = "reRE"[(th & 1) + 2 * sys];
        int w = t->s[i].count > 1 ? snprintf(out + q, n - q, "%s%c%llx*%u", q ? " " : "", c, (unsigned long long)((k & 0xffffffffull) << 2), t->s[i].count) : snprintf(out + q, n - q, "%s%c%llx", q ? " " : "", c, (unsigned long long)((k & 0xffffffffull) << 2));
        if (w > 0) q += (size_t)w;
    }
    return i;
}
static inline void csamp_clear(csamp_table *t) { memset(t, 0, sizeof *t); }
