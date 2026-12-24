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
// The memory headroom the load stops at, 0 when there is no room to load any: it spends 1.5 GB at most and leaves the game 5 GB
static inline uint64_t nvn_keep_floor(uint64_t avail) {
    const uint64_t leave = 5ull << 30, spend = 3ull << 29;
    if (avail <= leave) return 0;
    return avail - leave > spend ? avail - spend : leave;
}
// Whether the pipelines loaded stay though more are held than the rotation's watermark (pso_cache_tick): while the process has 2 GB of headroom
static inline int nvn_keep_hold(long rows, int cap_set, uint64_t avail) { return rows > 0 && !cap_set && avail >= 2ull << 30; }
