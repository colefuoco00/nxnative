#pragma once
// Which prewarmed pipelines stay in memory from the start on (DM_PSO_KEEP, nvn_mtl.m warm_keep and pso_cache_tick). Plain C, tested without Metal (t_keep.c)
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
// The rows of the prewarm lists loaded before the first frame: DM_PSO_KEEP=<rows>, else 14,000 on iOS (kid-with-sword-remake L10.5 loaded 12,624 on an iPhone 17 Pro in 6.3 s) and none on the Mac
static inline long nvn_keep_rows(const char *env, int ios) {
    if (env && *env) {
        char *end = NULL; errno = 0; long v = strtol(env, &end, 10);
        if (!errno && end != env && !*end && v >= 0) return v;
    }
    return ios ? 14000 : 0;
}
// The bytes of a prewarm list up to the end of its first <rows> rows (lines that are not empty and not a # comment); all of them when it has no more
static inline size_t nvn_keep_cut(const char *p, size_t n, long rows) {
    size_t i = 0;
    for (long k = 0; i < n; ) {
        size_t e = i; while (e < n && p[e] != '\n') e++;
        if (e > i && p[i] != '#' && p[i] != '\r' && k++ == rows) return i;
        i = e < n ? e + 1 : n;
    }
    return n;
}
// The rows of a prewarm list. This device's own (pso_user.tsv) are loaded on top of DM_PSO_KEEP, so a long session's rows do not push the profile's first ones out
static inline long nvn_keep_count(const char *p, size_t n) {
    long k = 0;
    for (size_t i = 0; i < n; ) {
        size_t e = i; while (e < n && p[e] != '\n') e++;
        k += e > i && p[i] != '#' && p[i] != '\r';
        i = e < n ? e + 1 : n;
    }
    return k;
}
// Whether a start prepares a whole list longer than the rows kept: when the disk has room for the archive of all of it, 36 GB counting what the archive holds already. Ocarina of Time's
// took 10.6 GB with 44,346 pipelines on an iPhone 17 Pro and all its rows add some 6; the game's memory files take 8 more, and a disk that fills stops the game (DM_GUEST_FILE_MIN_FREE).
// A choice of the whole list stays (was): the archive takes that room itself, and a shorter list would have the sweep remove what was built
static inline int nvn_keep_whole(uint64_t disk_free, uint64_t archive, int was) { return was || (disk_free && disk_free + archive >= 36ull << 30); }
// The memory headroom the load stops at, 0 when there is no room to load any: it spends 1.5 GB at most and leaves the game 5 GB
static inline uint64_t nvn_keep_floor(uint64_t avail) {
    const uint64_t leave = 5ull << 30, spend = 3ull << 29;
    if (avail <= leave) return 0;
    return avail - leave > spend ? avail - spend : leave;
}
// Whether the pipelines loaded stay though more are held than the rotation's watermark (pso_cache_tick): while the process has 2 GB of headroom
static inline int nvn_keep_hold(long rows, int cap_set, uint64_t avail) { return rows > 0 && !cap_set && avail >= 2ull << 30; }
