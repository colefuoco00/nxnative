// The profiler's counts (cpu_sample.h): every place seen is counted once per look, the lines written hold all of them, most often first. No Metal
#include "../../host/cpu_sample.h"
static int n, bad;
#define CHECK(c, what) do { n++; if (!(c)) { bad++; printf("FAIL %s (line %d)\n", what, __LINE__); } } while (0)
int main(void) {
    static csamp_table t; uint64_t rng = 88172645463325252ull; static uint32_t want[3000]; uint32_t adds = 0;
    CHECK(csamp_key(0, 0, 0) != 0 && csamp_key(0, 0, 0x100) != csamp_key(1, 0, 0x100) && csamp_key(0, 1, 0x100) != csamp_key(0, 0, 0x100), "thread, library and place each make another key");
    for (int i = 0; i < 40000; i++) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; uint32_t k = (uint32_t)((rng % 3000) * (rng >> 32 & 0xffff) >> 16); want[k]++; adds++; csamp_add(&t, csamp_key(k & 1, k >> 1 & 1, 0x100000ull + 4ull * k)); }
    CHECK(!t.lost, "none lost");
    csamp_sort(&t); uint32_t used = 0; for (int i = 0; i < 3000; i++) used += want[i] != 0;
    CHECK(t.n == used, "one entry a place");
    uint32_t sum = 0, last = UINT32_MAX, lines = 0; int ok = 1, order = 1; char line[900];
    for (uint32_t i = 0; i < t.n; lines++) {
        uint32_t was = i; i = csamp_line(&t, i, line, sizeof line); if (i == was) { ok = 0; break; }
        for (char *p = strtok(line, " "); p; p = strtok(NULL, " ")) {
            unsigned long long off = strtoull(p + 1, NULL, 16); char *x = strchr(p, '*'); uint32_t c = x ? (uint32_t)atoi(x + 1) : 1, k = (uint32_t)((off - 0x100000) / 4);
            ok &= k < 3000 && want[k] == c && p[0] == "reRE"[(k & 1) + 2 * (k >> 1 & 1)]; order &= c <= last; last = c; sum += c; }
    }
    CHECK(ok && sum == adds, "the lines give back every place and count"); CHECK(order, "most often first");
    csamp_clear(&t); for (uint32_t i = 0; i < CSAMP_SLOTS; i++) csamp_add(&t, csamp_key(0, 0, 4ull * i));
    CHECK(t.lost && t.n <= CSAMP_SLOTS * 3 / 4 && t.n + t.lost == CSAMP_SLOTS, "a full table counts what it leaves out");
    printf("t_cpu_sample: %d checks, %d failed (%u lines)\n", n, bad, lines);
    return bad != 0;
}
