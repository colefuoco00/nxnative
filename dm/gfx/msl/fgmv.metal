// Frame generation's motion (nvn_mtl.m fg_motion): the motion between two presented pictures, estimated here because the game gives none, as the MetalFX frame interpolator's
// motion texture. MetalFX's own flow finds motion up to about 64 px a frame at 1176x540 (and tears or gives up past 96-192 px: the picture stays on one of the two frames, a
// judder on fast camera turns); with motion vectors it places any pan exactly. Four passes at 1/8 of the picture's size:
//   fgmv_luma    each 8x8 block's mean, least and greatest luma (one per present, kept with its ring slot for the next present's search)
//   fgmv_search  each tile of 8x8 of those (64x64 px of the picture) searched against the previous present's luma within +-FGMV_R (+-192 px), with a sub-pixel fit
//   fgmv_smooth  (twice) each tile takes, of its own and its neighbours' vectors, the one that matches it about as well as any and agrees with those around it: on stairs and railings
//                a tile matches one step or post further as well as in the right place, and which one won changed from frame to frame, a flicker of the generated frames there
//   fgmv_pick    each 1/8 pixel takes, of its tile's vector, its 8 neighbours' and no motion, the one that matches best around it, so a still HUD or a character the camera
//                follows keeps no motion beside the panning background
// The motion texture is at 1/8 size, its vectors in its own pixels pointing to where a pixel was in the previous picture (MetalFX's convention, scale 1)
#include <metal_stdlib>
using namespace metal;

#define FGMV_T 8                       // tile size in 1/8 pixels
#define FGMV_R 24                      // search radius in 1/8 pixels
#define FGMV_P (FGMV_T + 2 * FGMV_R)   // the previous picture's window a tile searches
#define FGMV_N ((2 * FGMV_R + 1) * (2 * FGMV_R + 1))
#define FGMV_TG 256

kernel void fgmv_luma(texture2d<float, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= dst.get_width() || g.y >= dst.get_height()) return;
    uint2 mx = uint2(src.get_width() - 1, src.get_height() - 1), o = g * 8;
    float s = 0, lo = 1e9f, hi = -1e9f;
    for (uint y = 0; y < 8; y++) for (uint x = y & 1; x < 8; x += 2) {   // 32 of the 64, a chequerboard: a line one pixel wide is in the least and greatest
        float l = dot(src.read(min(o + uint2(x, y), mx)).rgb, float3(0.299, 0.587, 0.114));
        s += l; lo = min(lo, l); hi = max(hi, l);
    }
    dst.write(half4(half(s / 32), half(lo), half(hi), 0), g);
}

// How two blocks of n lumas differ, from the sums over them: ad = the sum of |cur - prev - m| with m their mean difference. The mean counts half: a text box fading in darkens the
// scene behind it by a tenth a frame, and with every difference counted in full the search took the place that was as dark, not the one it came from
static float fgmv_diff(float ad, float m, float n) { return ad / n + 0.5f * fabs(m); }

// tiles: xy the vector (1/8 pixels, pointing to the previous picture), z how far its match beats the tile's mean (0 = a flat tile, nothing to go by), w how far it beats the best match
// elsewhere (0 = another place matches as well: a repeating pattern)
kernel void fgmv_search(texture2d<half, access::read> cur [[texture(0)]], texture2d<half, access::read> prev [[texture(1)]], texture2d<half, access::write> tiles [[texture(2)]],
                        uint2 tg [[threadgroup_position_in_grid]], uint li [[thread_index_in_threadgroup]]) {
    threadgroup half c[FGMV_T * FGMV_T];
    threadgroup half p[FGMV_P * FGMV_P];
    threadgroup half sd[FGMV_N];
    threadgroup float bc[FGMV_TG], sm[FGMV_TG];
    threadgroup int bk[FGMV_TG];
    int2 mx = int2(cur.get_width() - 1, cur.get_height() - 1), t0 = int2(tg) * FGMV_T;
    for (uint i = li; i < FGMV_T * FGMV_T; i += FGMV_TG) c[i] = cur.read(uint2(clamp(t0 + int2(i % FGMV_T, i / FGMV_T), int2(0), mx))).r;
    for (uint i = li; i < FGMV_P * FGMV_P; i += FGMV_TG) p[i] = prev.read(uint2(clamp(t0 - FGMV_R + int2(i % FGMV_P, i / FGMV_P), int2(0), mx))).r;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const float n = FGMV_T * FGMV_T;
    float mc = 0; for (int i = 0; i < FGMV_T * FGMV_T; i++) mc += float(c[i]);
    mc /= n;
    float best = INFINITY, sum = 0; int bkk = FGMV_N / 2;
    for (int k = (int)li; k < FGMV_N; k += FGMV_TG) {
        int ox = k % (2 * FGMV_R + 1), oy = k / (2 * FGMV_R + 1);   // window offsets (FGMV_R, FGMV_R = no motion)
        float mp = 0, ad = 0;
        for (int y = 0; y < FGMV_T; y++) for (int x = 0; x < FGMV_T; x++) mp += float(p[(y + oy) * FGMV_P + x + ox]);
        float m = mc - mp / n;
        for (int y = 0; y < FGMV_T; y++) for (int x = 0; x < FGMV_T; x++) ad += fabs(float(c[y * FGMV_T + x]) - float(p[(y + oy) * FGMV_P + x + ox]) - m);
        float d = fgmv_diff(ad, m, n); sd[k] = half(d);
        float cost = d + 0.0004f * float(abs(ox - FGMV_R) + abs(oy - FGMV_R));   // ties (repeated patterns, flat areas) go to the smaller motion
        sum += d;
        if (cost < best) { best = cost; bkk = k; }
    }
    bc[li] = best; bk[li] = bkk; sm[li] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = FGMV_TG / 2; s > 0; s >>= 1) {
        if (li < s) {
            if (bc[li + s] < bc[li] || (bc[li + s] == bc[li] && bk[li + s] < bk[li])) { bc[li] = bc[li + s]; bk[li] = bk[li + s]; }
            sm[li] += sm[li + s];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    int ox = bk[0] % (2 * FGMV_R + 1), oy = bk[0] / (2 * FGMV_R + 1);
    float mean = sm[0] / FGMV_N;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // The best match more than two blocks from that one
    float other = INFINITY;
    for (int k = (int)li; k < FGMV_N; k += FGMV_TG) if (max(abs(k % (2 * FGMV_R + 1) - ox), abs(k / (2 * FGMV_R + 1) - oy)) > 2) other = min(other, float(sd[k]));
    bc[li] = other;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = FGMV_TG / 2; s > 0; s >>= 1) {
        if (li < s) bc[li] = min(bc[li], bc[li + s]);
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (li) return;
    float2 v = float2(ox - FGMV_R, oy - FGMV_R);
    float s0 = float(sd[oy * (2 * FGMV_R + 1) + ox]);
    // sub-pixel: a parabola through the costs beside the best one
    if (ox > 0 && ox < 2 * FGMV_R && oy > 0 && oy < 2 * FGMV_R) {
        int at = oy * (2 * FGMV_R + 1) + ox;
        float xa = float(sd[at - 1]), xb = float(sd[at + 1]), ya = float(sd[at - (2 * FGMV_R + 1)]), yb = float(sd[at + (2 * FGMV_R + 1)]);
        float qx = xa - 2 * s0 + xb, qy = ya - 2 * s0 + yb;
        if (qx > 1e-5f) v.x += clamp(0.5f * (xa - xb) / qx, -0.5f, 0.5f);
        if (qy > 1e-5f) v.y += clamp(0.5f * (ya - yb) / qy, -0.5f, 0.5f);
    }
    float conf = mean > 1e-3f ? clamp((mean - s0) / mean, 0.0f, 1.0f) : 0.0f;
    float only = clamp((bc[0] - s0) / max(0.35f * mean, 0.004f), 0.0f, 1.0f);
    tiles.write(half4(half(v.x), half(v.y), half(conf), half(only)), tg);
}

// How the w x w blocks of cur from g differ from prev's at + v (bilinear, in 1/8 pixels). *sm: their mean difference (cur - prev), *am: the mean of its absolute values
static float fgmv_cost(texture2d<half, access::read> cur, texture2d<half, access::sample> prev, int2 g, int w, float2 v, float2 inv, int2 mx, thread float *sm, thread float *am) {
    constexpr sampler ls(coord::normalized, address::clamp_to_edge, filter::linear);
    float d[FGMV_T * FGMV_T]; float n = float(w * w), m = 0, a = 0, ad = 0;
    for (int y = 0; y < w; y++) for (int x = 0; x < w; x++) {
        int2 q = clamp(g + int2(x, y), int2(0), mx);
        float e = float(cur.read(uint2(q)).r) - float(prev.sample(ls, (float2(q) + 0.5f + v) * inv).r);
        d[y * w + x] = e; m += e; a += fabs(e);
    }
    m /= n; *sm = m; *am = a / n;
    for (int i = 0; i < w * w; i++) ad += fabs(d[i] - m);
    return fgmv_diff(ad, m, n);
}
// One round: a tile's cost for each vector (its own, its eight neighbours', none), and what it differs from theirs, each neighbour counting by how sure its own match is. The tie to the
// neighbours is worth at most 0.024 of luma, so a character that moves on its own keeps its motion: there the background's vector matches far worse
kernel void fgmv_smooth(texture2d<half, access::read> cur [[texture(0)]], texture2d<half, access::sample> prev [[texture(1)]], texture2d<half, access::read> tiles [[texture(2)]],
                        texture2d<half, access::write> out [[texture(3)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= out.get_width() || g.y >= out.get_height()) return;
    int2 mx = int2(cur.get_width() - 1, cur.get_height() - 1), tm = int2(tiles.get_width() - 1, tiles.get_height() - 1);
    float2 inv = 1.0f / float2(prev.get_width(), prev.get_height());
    float4 t[9]; float w[9], ws = 0;
    for (int i = 0; i < 9; i++) {
        int2 q = int2(g) + int2(i % 3 - 1, i / 3 - 1); int in = q.x >= 0 && q.y >= 0 && q.x <= tm.x && q.y <= tm.y;
        t[i] = in ? float4(tiles.read(uint2(q))) : float4(0);
        w[i] = i == 4 || t[i].z < 0.05f ? 0.0f : t[i].z * (0.05f + t[i].w); ws += w[i];
    }
    if (t[4].z < 0.05f || ws <= 0) { out.write(half4(t[4]), g); return; }
    float best = INFINITY; int bi = 4; float sm, am;
    for (int i = 0; i < 10; i++) {   // 9: no motion
        if (i < 9 && t[i].z < 0.05f) continue;
        float2 v = i < 9 ? t[i].xy : float2(0); float away = 0;
        for (int k = 0; k < 9; k++) if (w[k] > 0) away += w[k] * min(fabs(v.x - t[k].x) + fabs(v.y - t[k].y), 4.0f);
        float cst = fgmv_cost(cur, prev, int2(g) * FGMV_T, FGMV_T, v, inv, mx, &sm, &am) + 0.006f * away / ws;
        if (cst < best) { best = cst; bi = i; }
    }
    float2 v = bi < 9 ? t[bi].xy : float2(0);
    out.write(half4(half(v.x), half(v.y), half(t[4].z), half(bi < 9 ? max(t[4].w, 0.7f * t[bi].w) : t[4].w)), g);   // sure of it from its neighbour: that reaches along a railing in the next round
}

// res: what is left between the pictures at the vector taken, x with its sign and y without (fgmv_fix)
kernel void fgmv_pick(texture2d<half, access::read> cur [[texture(0)]], texture2d<half, access::sample> prev [[texture(1)]], texture2d<half, access::read> tiles [[texture(2)]],
                      texture2d<half, access::write> mot [[texture(3)]], texture2d<half, access::write> res [[texture(4)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= mot.get_width() || g.y >= mot.get_height()) return;
    int2 mx = int2(cur.get_width() - 1, cur.get_height() - 1), tm = int2(tiles.get_width() - 1, tiles.get_height() - 1), t = int2(g) / FGMV_T, gi = int2(g) - 1;
    float2 inv = 1.0f / float2(prev.get_width(), prev.get_height());
    float bs, ba, sm, am; float2 bv = 0; float bc = fgmv_cost(cur, prev, gi, 3, bv, inv, mx, &bs, &ba);
    if (bc < 0.003f) bc -= 0.004f;   // as good as unchanged: a still HUD and flat areas stay put. More than that apart, no motion has to match better than the tile's own vector
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        half4 tv = tiles.read(uint2(clamp(t + int2(x, y), int2(0), tm)));
        if (tv.z < 0.05h) continue;   // a flat tile's vector says nothing
        float2 v = float2(tv.xy); float cst = fgmv_cost(cur, prev, gi, 3, v, inv, mx, &sm, &am) - (x == 0 && y == 0 ? 0.003f : 0);
        if (cst < bc) { bc = cst; bv = v; bs = sm; ba = am; }
    }
    mot.write(half4(half(bv.x), half(bv.y), 0, 0), g);
    res.write(half4(half(bs), half(ba), 0, 0), g);
}

// The HUD (nvn_mtl.m fg_keep): with motion anywhere in the picture MetalFX moves still pixels beside it too, so a still HUD over a panning background smears even when its
// own vectors say it stays (probe: 0.03-0.09 of mean error on the HUD, against 0.0015 with no motion at all). Pixels that did not change since the previous present and have
// detail around them (a HUD, the character the camera follows when it stands still), and still pixels near those (a HUD's flat fill), are taken from the present as it is.
// A flat still area alone is left to the interpolator: something thin that crossed it between the two presents is in the generated frame there.
//   fgmv_still  per 4x4 block of the picture: 1 still, 2 still with detail (a 6x6 window: no channel changed by more than 2/255; luma spread over 0.08)
//   fgmv_hud    per block: still, with a still detailed block within 3 blocks (12 px)
//   fgmv_keep   per pixel of the generated frame: the present's own where its block is kept
kernel void fgmv_still(texture2d<float, access::read> cur [[texture(0)]], texture2d<float, access::read> prev [[texture(1)]], texture2d<half, access::write> st [[texture(2)]],
                       uint2 g [[thread_position_in_grid]]) {
    if (g.x >= st.get_width() || g.y >= st.get_height()) return;
    int2 mx = int2(cur.get_width() - 1, cur.get_height() - 1), o = int2(g) * 4 - 1;
    float d = 0, lo = 1e9, hi = -1e9;
    for (int y = 0; y < 6; y++) for (int x = 0; x < 6; x++) {
        uint2 p = uint2(clamp(o + int2(x, y), int2(0), mx)); float3 a = cur.read(p).rgb, b = prev.read(p).rgb;
        float3 e = fabs(a - b); d = max(d, max(e.x, max(e.y, e.z)));
        float l = dot(a, float3(0.299, 0.587, 0.114)); lo = min(lo, l); hi = max(hi, l);
    }
    half v = d <= 2.5h / 255 ? (hi - lo > 0.08 ? 2.0h : 1.0h) : 0.0h;
    st.write(half4(v), g);
}
kernel void fgmv_hud(texture2d<half, access::read> st [[texture(0)]], texture2d<half, access::write> keep [[texture(1)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= keep.get_width() || g.y >= keep.get_height()) return;
    int2 mx = int2(st.get_width() - 1, st.get_height() - 1), gi = int2(g);
    half k = 0;
    if (st.read(g).r > 0.5h)
        for (int y = -3; y <= 3 && k == 0; y++) for (int x = -3; x <= 3; x++) if (st.read(uint2(clamp(gi + int2(x, y), int2(0), mx))).r > 1.5h) { k = 1; break; }
    keep.write(half4(k), g);
}
// fgmv_pstill: per pixel, 1 where it did not change across the last three presents (no channel by more than 2/255 from the present before, nor that one from the one
// before it). A HUD drawn over a moving picture, a half-transparent panel with text on it, has no still 4x4 block: its text moved with the picture behind it, with 10-20
// times the error of the rest (t_framegen stab: 0.031 at 24 px a frame, 0.096 at 96). Three presents, not two, so a moving picture matching by chance is rare; where it
// does, a smooth area, the present's own pixel is next to what the interpolation would give. prev2 is prev when there is no present before it
kernel void fgmv_pstill(texture2d<float, access::read> cur [[texture(0)]], texture2d<float, access::read> prev [[texture(1)]], texture2d<float, access::read> prev2 [[texture(2)]],
                        texture2d<half, access::write> m [[texture(3)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= m.get_width() || g.y >= m.get_height()) return;
    float3 a = cur.read(g).rgb, b = prev.read(g).rgb, c = prev2.read(g).rgb;
    float3 d = max(fabs(a - b), fabs(b - c));
    m.write(half4(max(d.x, max(d.y, d.z)) <= 2.5f / 255 ? 1.0h : 0.0h), g);
}
kernel void fgmv_keep(texture2d<float, access::read> cur [[texture(0)]], texture2d<half, access::read> keep [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                      texture2d<half, access::read> pm [[texture(3)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= out.get_width() || g.y >= out.get_height()) return;
    if (keep.read(min(g / 4, uint2(keep.get_width() - 1, keep.get_height() - 1))).r > 0.5h || pm.read(g).r > 0.5h) out.write(cur.read(g), g);
}

// What the interpolator got wrong, set right (nvn_mtl.m fg_keep, where the generated frame can be read and written; else fgmv_keep alone):
//   fgmv_fix     per 1/8 pixel: the least and greatest luma of the two presents around it and where its motion takes it (x, y), and how far it is part of a fade (z): what is left
//                between the presents at the motion found has one sign all around, a text box or the whole picture getting darker or brighter, and little moves. MetalFX takes a fade
//                for things that move, and a box fading in or out fell apart in every second frame
//   fgmv_finish  per pixel of the generated frame: the present's own where fgmv_keep takes it, if the motion does not explain it (fgmv_moves), and, by degrees, in a fade; a luma neither present has near there (a streak) is made
//                from the two presents along the motion instead
kernel void fgmv_fix(texture2d<half, access::read> cur [[texture(0)]], texture2d<half, access::read> prev [[texture(1)]], texture2d<half, access::read> mot [[texture(2)]],
                     texture2d<half, access::read> res [[texture(3)]], texture2d<half, access::write> fix [[texture(4)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= fix.get_width() || g.y >= fix.get_height()) return;
    int2 mx = int2(cur.get_width() - 1, cur.get_height() - 1), gi = int2(g);
    float2 v = float2(mot.read(g).xy); int2 h = int2(round(v * 0.5f));
    float d = 0, a = 0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) { float2 r = float2(res.read(uint2(clamp(gi + int2(x, y), int2(0), mx))).xy); d += r.x; a += r.y; }
    float fade = smoothstep(0.65f, 0.85f, fabs(d) / max(a, 1e-4f)) * smoothstep(0.008f, 0.02f, a / 25) * (1 - smoothstep(1.5f, 3.0f, length(v)));
    float lo = 1e9f, hi = -1e9f;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        int2 q = gi + int2(x, y);
        float2 c0 = float2(cur.read(uint2(clamp(q, int2(0), mx))).yz), c1 = float2(cur.read(uint2(clamp(q - h, int2(0), mx))).yz);
        float2 p0 = float2(prev.read(uint2(clamp(q, int2(0), mx))).yz), p1 = float2(prev.read(uint2(clamp(q + h, int2(0), mx))).yz);
        lo = min(lo, min(min(c0.x, c1.x), min(p0.x, p1.x))); hi = max(hi, max(max(c0.y, c1.y), max(p0.y, p1.y)));
    }
    fix.write(half4(half(lo), half(hi), half(fade), 0), g);
}
// Whether a pixel that looks still belongs to the moving picture: what the two presents show there is found again in the other one along the motion (or a pixel to either side of
// it), at the pixel and 2 px around it. Bars and steps in a pan come to stand where others stood, and the present's own pixels cut holes into them; HUD text and its edges are not
// found again
static inline bool fgmv_moves(texture2d<float, access::sample> cur, texture2d<float, access::sample> prev, sampler ls, float2 at, float2 v, float2 inv) {
    float n = length(v); if (n < 0.5f) return false;   // v: half the way, in pixels
    const float2 o[5] = {float2(0, 0), float2(2, 0), float2(-2, 0), float2(0, 2), float2(0, -2)};
    float3 c[5], p[5];
    for (int i = 0; i < 5; i++) { c[i] = cur.sample(ls, (at + o[i]) * inv).rgb; p[i] = prev.sample(ls, (at + o[i]) * inv).rgb; }
    for (int s = 0; s < 3; s++) {
        float2 w = v * (2 + (s == 1 ? 1.0f : s == 2 ? -1.0f : 0.0f) / n); float e = 0;
        for (int i = 0; i < 5; i++) {
            float2 q = at + o[i]; float3 d = max(fabs(c[i] - prev.sample(ls, (q + w) * inv).rgb), fabs(p[i] - cur.sample(ls, (q - w) * inv).rgb));
            e += max(d.x, max(d.y, d.z));
        }
        if (e < 5 * 0.05f) return true;
    }
    return false;
}
kernel void fgmv_finish(texture2d<float, access::sample> cur [[texture(0)]], texture2d<half, access::read> keep [[texture(1)]], texture2d<float, access::read_write> out [[texture(2)]],
                        texture2d<half, access::read> pm [[texture(3)]], texture2d<float, access::sample> prev [[texture(4)]], texture2d<half, access::read> mot [[texture(5)]],
                        texture2d<half, access::sample> fix [[texture(6)]], uint2 g [[thread_position_in_grid]]) {
    if (g.x >= out.get_width() || g.y >= out.get_height()) return;
    bool still = keep.read(min(g / 4, uint2(keep.get_width() - 1, keep.get_height() - 1))).r > 0.5h || pm.read(g).r > 0.5h;
    constexpr sampler ls(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 at = float2(g) + 0.5f, inv = 1.0f / float2(cur.get_width(), cur.get_height()), v = 4.0f * float2(mot.read(min(g / 8, uint2(mot.get_width() - 1, mot.get_height() - 1))).xy);   // half the way, in pixels
    float4 o = out.read(g);
    if (still) {
        float4 c = cur.read(g); float3 d = fabs(o.rgb - c.rgb);
        if (max(d.x, max(d.y, d.z)) <= 3.5f / 255 || !fgmv_moves(cur, prev, ls, at, v, inv)) { out.write(c, g); return; }   // most are a smooth area, the same either way
    }
    float4 f = float4(fix.sample(ls, at / (8.0f * float2(fix.get_width(), fix.get_height()))));
    float l = dot(o.rgb, float3(0.299, 0.587, 0.114)); bool off = l < f.x - 0.04f || l > f.y + 0.04f;
    if (!off && f.z < 0.004f) return;
    if (off) {
        o = 0.5f * (cur.sample(ls, (at - v) * inv) + prev.sample(ls, (at + v) * inv));
    }
    out.write(mix(o, cur.read(g), f.z), g);
}
