// The size frame generation works at while frames keep dropping (nvn_fg_size.h). No Metal
#include <stdio.h>
#include "../nvn/nvn_fg_size.h"
static int n, bad;
#define CHECK(c, what) do { n++; if (!(c)) { bad++; printf("FAIL %s (line %d)\n", what, __LINE__); } } while (0)
int main(void) {
    const double hd = 1920.0 * 1080, small = 256.0 * 128;
    CHECK(nvn_fgs_factor(hd, 0) == 1, "the first step is the size shown");
    CHECK(fabs(nvn_fgs_factor(hd, 1) - 2 / 3.0) < 1e-9 && fabs(nvn_fgs_factor(hd, 2) - 0.5) < 1e-9, "1920x1080 goes to 1280x720, then 960x540");
    CHECK(nvn_fgs_factor(hd, 9) == nvn_fgs_factor(hd, 2), "past the last step it stays there");
    CHECK(nvn_fgs_factor(4 * hd, 2) == 0.5, "never under half");
    CHECK(nvn_fgs_factor(small, 2) == 1 && nvn_fgs_factor(0, 2) == 1, "a small or unknown picture keeps its size");
    CHECK(nvn_fgs_down(hd, 0, 0, 8) == 1 && nvn_fgs_down(hd, 1, 0, 8) == 2 && nvn_fgs_down(hd, 2, 0, 8) == -1, "one step at a time, then none");
    CHECK(nvn_fgs_down(hd, 0, 1, 8) == 1, "the launcher's Full steps down too");
    CHECK(nvn_fgs_down(hd, 0, 0.75, 8) == -1, "a size the player chose stays");
    CHECK(nvn_fgs_down(hd, 0, 0, 3.9) == -1 && nvn_fgs_down(hd, 0, 0, 0) == -1, "a light or unmeasured interpolation is not the cause");
    CHECK(nvn_fgs_down(small, 0, 0, 8) == -1, "no step makes a small picture smaller");
    CHECK(nvn_fgs_down(4 * hd, 1, 0, 8) == -1, "a step that changes nothing is not taken");
    nvn_fgs_drops d = {0}; int hit = 0;
    for (int i = 0; i < NVN_FGS_DROPS - 1; i++) hit |= nvn_fgs_lasting(&d, 1000 + (uint64_t)i * 2);
    CHECK(!hit, "a load's few late frames are not frames that keep dropping");
    CHECK(nvn_fgs_lasting(&d, 1000 + NVN_FGS_WITHIN - 1) == 1, "one more within two seconds is");
    d = (nvn_fgs_drops){0}; hit = 0; for (int i = 0; i < 50; i++) hit |= nvn_fgs_lasting(&d, 1000 + (uint64_t)i * 15);
    CHECK(!hit, "a drop every half second never is");
    d = (nvn_fgs_drops){0}; hit = 0; for (int i = 0; i < 50; i++) hit |= nvn_fgs_lasting(&d, 1000 + (uint64_t)i * 5);
    CHECK(hit, "one frame in five is");
    printf("t_fg_size: %d checks, %d failed\n", n, bad);
    return bad != 0;
}
