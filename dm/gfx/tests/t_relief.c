// The 3D picture's size while frames keep dropping (nvn_relief.h). No Metal
#include <stdio.h>
#include <math.h>
#include "../nvn/nvn_relief.h"
static int n, bad;
#define CHECK(c, what) do { n++; if (!(c)) { bad++; printf("FAIL %s (line %d)\n", what, __LINE__); } } while (0)
static uint64_t now = 1000000000ull;
// count presents at 30 fps, one in every (0: none) of them a drop; returns how often the size changed
static int run(nvn_relief *r, int count, int every) { int c = 0; for (int i = 1; i <= count; i++) { now += 33333333; c += nvn_relief_tick(r, now, every && !(i % every)); } return c; }
// presents until the size changes, at most max
static int until(nvn_relief *r, int max, int every) { for (int i = 1; i <= max; i++) { now += 33333333; if (nvn_relief_tick(r, now, every && !(i % every))) return i; } return 0; }
int main(void) {
    nvn_relief r;
    nvn_relief_init(&r, 0.75, 0.5); CHECK(r.steps == 2 && fabs(nvn_relief_scale(&r, 1) - 0.625) < 1e-9 && fabs(nvn_relief_scale(&r, 2) - 0.5) < 1e-9, "0.75 goes to 0.625, then 0.5");
    nvn_relief_init(&r, 1, 0.5); CHECK(r.steps == NVN_RLF_MAX && fabs(nvn_relief_scale(&r, 4) - 0.5) < 1e-9, "the full size has four steps");
    nvn_relief_init(&r, 0.625f, 0.5); CHECK(r.steps == 1, "a step that ends at the smallest size counts");
    nvn_relief_init(&r, 0.6, 0.5); CHECK(!r.steps, "one that would end below it does not");
    nvn_relief_init(&r, 0.5, 0.5); CHECK(!r.steps && !run(&r, 3000, 3) && !nvn_relief_busy(&r), "the smallest size stays, whatever drops");
    nvn_relief_init(&r, 0, 0.5); CHECK(!r.steps, "the game's own dynamic resolution is left alone");
    nvn_relief_init(&r, 2, 0.5); CHECK(!r.steps, "and a size over the game's");
    nvn_relief_init(&r, NAN, 0.5); CHECK(!r.steps, "and one that is no number");

    // The rates of an iPhone 17 Pro's log, drops in 300 frames: 0-3 in most places, 11, 32 and 38 in Castle Town
    nvn_relief_init(&r, 0.75, 0.5); CHECK(!run(&r, 30000, 0) && !run(&r, 30000, 100) && !r.step, "3 drops in 300 frames change nothing");
    CHECK(!run(&r, 30000, 25) && !r.step, "nor does one in 25, spread out");
    int at = until(&r, 300, 9); CHECK(at && at <= 60 && r.step == 1, "one in nine takes a step down within two seconds");
    CHECK(!until(&r, NVN_RLF_SETTLE, 2) && r.step == 1, "the presents right after a change are not judged");
    CHECK(until(&r, 300, 9) && r.step == 2, "still dropping: the next step");
    CHECK(nvn_relief_busy(&r), "the last size is being judged");

    // It helps: it stays until calm, then goes back up a step at a time
    CHECK(!run(&r, 400, 60) && r.step == 2, "a drop in 60 at the smallest size: it stays there");
    at = until(&r, 2000, 0); CHECK(at > 400 && at <= NVN_RLF_CALM + 10 && r.step == 1, "twenty calm seconds: a step up");
    at = until(&r, 2000, 0); CHECK(at > 500 && at <= NVN_RLF_CALM + NVN_RLF_SETTLE + 10 && r.step == 0 && r.ups == 2, "and twenty more: the player's size");
    // The step up did not hold: down again at once, and the next wait is twice as long
    CHECK(until(&r, 300, 9) && r.step == 1 && r.need == 2 * NVN_RLF_CALM, "dropping again soon after: the next step up waits twice as long");
    at = until(&r, 4000, 0); CHECK(at > 2 * NVN_RLF_CALM - 10 && r.step == 0, "and does");
    CHECK(!run(&r, NVN_RLF_CALM_MAX + 100, 0) && r.need == NVN_RLF_CALM, "minutes of calm start the waits over");

    // It does not help: back to the player's size, and no new try for a minute
    nvn_relief_init(&r, 0.75, 0.5); run(&r, 100, 0); at = 0; int down = 0;
    for (int i = 1; i <= 2000 && !r.gave_up; i++) { now += 33333333; nvn_relief_tick(&r, now, !(i % 6)); if (r.step > down) down = r.step; at = i; }
    CHECK(r.gave_up == 1 && !r.step && down == 2 && at < 500, "both sizes drop as many: the picture is full again within 17 seconds");
    CHECK(!nvn_relief_busy(&r), "and frame generation need not wait for it");
    CHECK(!run(&r, NVN_RLF_AWAY - 10, 6) && !r.step, "no new try for a minute");
    CHECK(until(&r, 300, 6) && r.step == 1, "then one");
    for (int i = 1; i <= 2000 && r.gave_up == 1; i++) { now += 33333333; nvn_relief_tick(&r, now, !(i % 6)); }
    CHECK(r.gave_up == 2 && !run(&r, 2 * NVN_RLF_AWAY - 10, 6), "and the next after two minutes");

    // One frame in a hundred late, at any size and at random: the picture stays full nearly all the time, and a step down by chance does not last
    { uint32_t g = 7; int small = 0; nvn_relief_init(&r, 0.75, 0.5);
      for (int i = 0; i < 180000; i++) { g = g * 1103515245u + 12345u; now += 33333333; nvn_relief_tick(&r, now, ((g >> 16) & 0x7fff) < 328); small += r.step > 0; }
      CHECK(small < 180000 / 8 && r.downs < 30, "100 minutes of one late frame in a hundred"); }

    // Loads and pauses
    nvn_relief_init(&r, 0.75, 0.5); run(&r, 1000, 0); now += 3000000000ull; nvn_relief_tick(&r, now, 1);
    CHECK(!run(&r, NVN_RLF_SETTLE - 1, 1) && !r.step, "a load's late frames change nothing");
    int c = 0; for (int i = 0; i < 40; i++) { now += 600000000ull; c += nvn_relief_tick(&r, now, 1); } CHECK(!c && !r.step, "nor do single long waits");
    CHECK(until(&r, 300, 9) && r.step == 1, "but frames that keep dropping after it do");

    // The smallest size asked for, as a trial for a collapsed CPU clock
    nvn_relief_init(&r, 0.75, 0.5); run(&r, 1000, 0);
    CHECK(nvn_relief_ask(&r, 1) && nvn_relief_shown(&r) == 2 && !r.step, "asked: the smallest size at once");
    CHECK(!nvn_relief_ask(&r, 1), "asked again: nothing changes");
    CHECK(!run(&r, 300, 3) && !r.step && !r.downs, "drops meanwhile do not count");
    CHECK(!nvn_relief_busy(&r), "and frame generation need not wait for a smaller size");
    CHECK(nvn_relief_ask(&r, 0) && nvn_relief_shown(&r) == 0, "no longer asked: the player's size again");
    CHECK(!run(&r, NVN_RLF_SETTLE - 1, 1) && !r.step, "whose first frames are not judged");
    CHECK(until(&r, 300, 9) && r.step == 1, "frames that keep dropping then make it smaller as before");
    CHECK(nvn_relief_ask(&r, 1) && nvn_relief_shown(&r) == 2 && nvn_relief_ask(&r, 0) && nvn_relief_shown(&r) == 1, "asked at a smaller size: that size comes back");
    until(&r, 600, 9); CHECK(r.step == 2 && !nvn_relief_ask(&r, 1) && !nvn_relief_ask(&r, 0), "at the smallest size there is nothing to change");
    nvn_relief_init(&r, 0.5, 0.5); CHECK(!nvn_relief_ask(&r, 1) && nvn_relief_shown(&r) == 0, "nor with no smaller size");
    printf("t_relief: %d checks, %d failed\n", n, bad);
    return bad != 0;
}
