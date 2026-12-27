#pragma once
// The 3D picture's size while frames keep dropping (nvn_mtl.m relief_tick, DM_RENDER_RELIEF). Plain C, tested without Metal (t_relief.c).
// In Ocarina of Time's Castle Town an iPhone 17 Pro ran the game's threads at 1.3-1.7 GHz for stretches (thermal state 1, 30 % on performance cores), so a frame took 14-20 ms to
// submit instead of 5-8 and came late, with the GPU at 12-22 ms of 33. Those stretches went with pipeline builds and loads, not with the picture's size (frame-rate.md): a smaller
// picture is not shown to bring the clock back. What it is for is the rest of Castle Town: with submit at 8-9 ms and the GPU at 24-27, 14-24 % of the frames of most windows were on
// screen one refresh late or more, as the two together fill the 33 ms. Not measured on a phone yet.
// The size goes down one step when frames keep dropping, and back up after a calm stretch. A step that does not hold makes the next wait longer. When the smallest size drops as
// many frames as the full one did, the size is not the cause, and the picture goes back to full: the game's own dynamic resolution sat at its floor for nothing in such scenes
#include <stdint.h>
#define NVN_RLF_MAX 4        // sizes below the player's
#define NVN_RLF_STEP 0.125   // of the game's full size a step: 0.75, 0.625, 0.5
#define NVN_RLF_DROPS 5      // this many drops within NVN_RLF_WITHIN presents (2 s at 30 fps) are frames that keep dropping. With 4, one late frame in a hundred, by chance, did it in minutes
#define NVN_RLF_WITHIN 60
#define NVN_RLF_SETTLE 30    // presents after a change that are not judged: the new size makes its textures
#define NVN_RLF_JUDGE 150    // presents after that over which a size's drops are counted
#define NVN_RLF_CALM 600     // calm presents before a step up (20 s at 30 fps), doubled up to CALM_MAX when the last one did not hold
#define NVN_RLF_CALM_MAX 4800
#define NVN_RLF_DROP_COST 50   // a drop takes this many calm presents back: a step up needs fewer than one drop in fifty
#define NVN_RLF_AWAY 1800    // presents at the full size after the smallest one did not help (a minute), doubled up to AWAY_MAX
#define NVN_RLF_AWAY_MAX 14400
#define NVN_RLF_GAP_NS 400000000ull   // no present for this long is a load or a pause; what follows settles first
typedef struct {
    double base; int steps;   // the player's scale, and how many smaller sizes there are (0: none, nothing to do)
    int step;   // the size now: 0 the player's
    uint64_t n, quiet, away;   // presents seen; not judged before this one; at the full size until this one
    uint64_t t[NVN_RLF_DROPS - 1]; int i;   // the drops before, by present
    uint64_t calm, need, up_at, away_len, last_ns;
    uint64_t j0; int jd; double rate0, rate;   // the drops counted since j0; drops a present before the first step down, and at this size
    unsigned downs, ups, gave_up;
    int asked;   // the smallest size is shown because the CPU's clock collapsed (nvn_relief_ask)
} nvn_relief;
static inline int nvn_relief_shown(const nvn_relief *r) { return r->asked ? r->steps : r->step; }   // the size on the screen: r->step, or the smallest while asked
static inline double nvn_relief_scale(const nvn_relief *r, int step) { return r->base - NVN_RLF_STEP * step; }
// base: the player's render scale; floor: the smallest allowed. A scale that is not a fixed one below or at the game's size (0: the game's own dynamic resolution) is left alone
static inline void nvn_relief_init(nvn_relief *r, double base, double floor) {
    *r = (nvn_relief){0}; r->base = base; r->need = NVN_RLF_CALM; r->away_len = NVN_RLF_AWAY;
    if (!(base > 0 && base <= 1) || !(floor > 0)) return;
    while (r->steps < NVN_RLF_MAX && base - NVN_RLF_STEP * (r->steps + 1) >= floor - 1e-6) r->steps++;
}
static inline void nvn_relief_moved(nvn_relief *r) { for (int k = 0; k < NVN_RLF_DROPS - 1; k++) r->t[k] = 0; r->calm = 0; r->quiet = r->n + NVN_RLF_SETTLE; r->j0 = r->quiet; r->jd = 0; }
// The smallest size for a while, whatever the drops say: a trial of whether a lighter GPU brings the CPU's clock back (nvn_rt.h RT_REC_PICTURE). Drops are not judged meanwhile, and the
// size they led to is shown again after it. Returns 1 when the size shown changed
static inline int nvn_relief_ask(nvn_relief *r, int on) {
    if (!r->steps || !!on == r->asked) return 0;
    const int was = nvn_relief_shown(r); r->asked = !!on; nvn_relief_moved(r); return nvn_relief_shown(r) != was;
}
// One present: drop = it came late, or older ones were dropped for it. Returns 1 when the size changed (r->step), else 0
static inline int nvn_relief_tick(nvn_relief *r, uint64_t now_ns, int drop) {
    if (!r->steps) return 0;
    r->n++;
    int gap = r->last_ns && now_ns > r->last_ns && now_ns - r->last_ns >= NVN_RLF_GAP_NS; r->last_ns = now_ns;
    if (gap) { for (int k = 0; k < NVN_RLF_DROPS - 1; k++) r->t[k] = 0; if (r->quiet < r->n + NVN_RLF_SETTLE) r->quiet = r->n + NVN_RLF_SETTLE; r->j0 = r->quiet; r->jd = 0; return 0; }
    if (r->n <= r->quiet || r->asked) return 0;
    int lasting = 0;
    if (drop) {
        uint64_t was = r->t[r->i]; r->t[r->i] = r->n; r->i = (r->i + 1) % (NVN_RLF_DROPS - 1);
        lasting = was && r->n - was < NVN_RLF_WITHIN; r->jd++; r->calm = r->calm > NVN_RLF_DROP_COST ? r->calm - NVN_RLF_DROP_COST : 0;
    } else r->calm++;
    uint64_t seen = r->n - r->j0;
    if (lasting && r->step < r->steps && r->n >= r->away) {   // a step down
        if (!r->step) { r->rate0 = (double)NVN_RLF_DROPS / NVN_RLF_WITHIN; double m = seen ? (double)r->jd / (double)(seen < NVN_RLF_JUDGE ? NVN_RLF_JUDGE : seen) : 0; if (m > r->rate0) r->rate0 = m; }
        if (r->up_at && r->n - r->up_at <= NVN_RLF_CALM) r->need = r->need * 2 < NVN_RLF_CALM_MAX ? r->need * 2 : NVN_RLF_CALM_MAX;   // the step up did not hold
        r->up_at = 0; r->step++; r->downs++; nvn_relief_moved(r); return 1;
    }
    if (r->step && seen >= NVN_RLF_JUDGE) {
        r->rate = (double)r->jd / (double)seen; r->j0 = r->n; r->jd = 0;
        if (r->step == r->steps && r->rate >= r->rate0) {   // the smallest size drops as many: the size is not the cause
            r->step = 0; r->gave_up++; r->away = r->n + r->away_len; r->away_len = r->away_len * 2 < NVN_RLF_AWAY_MAX ? r->away_len * 2 : NVN_RLF_AWAY_MAX; r->up_at = 0; nvn_relief_moved(r); return 1; }
    }
    if (r->step && r->calm >= r->need) { r->step--; r->ups++; r->up_at = r->n; nvn_relief_moved(r); return 1; }
    if (!r->step && r->calm >= NVN_RLF_CALM_MAX) { r->need = NVN_RLF_CALM; r->away_len = NVN_RLF_AWAY; }   // calm for long at the full size: the waits start over
    return 0;
}
// Whether another size is still to be tried or judged, so frame generation, which would stop next, waits for it
static inline int nvn_relief_busy(const nvn_relief *r) { return r->steps && !r->asked && r->n >= r->away && (r->step < r->steps || r->n < r->quiet + NVN_RLF_JUDGE); }
