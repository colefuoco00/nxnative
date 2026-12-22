# The Legend of Zelda: Ocarina of Time (0400486024DEC000): the rewriter's patches of this game's own code. dm/tools/patch_nso.py loads every profile's patches.py;
# MATCH_FRAME_STEP as described there ("Registered patches"). Patches of Nintendo SDK module builds are in dm/tools/sdk_patches.py
import bisect
import struct
from nso_asm import ADRP, ADDI, B, BL
from nso_match import Function, MatchError, _relative, _signed

# The game's frame ratio. Once a frame the function at main+0x6e6be0 (v131072, ModuleSystem::moduleCalc_ by the name of its job) divides its base rate (60.0, or 30.0 while
# bit 0 of [x21+0x24f] is set) by the int frame rate at [x21+0x2c8] (fdiv s8,s1,s0 at +0xe4) and hands the result to the time object (main+0x3b4e300: ratio at +0x10, 1 / ratio
# at +0x14, ratio / 60 at +0x18, the step in seconds, round(60 / ratio) at +0x1c), which the game steps by; the frame's own time never enters it, so a frame that takes two
# vsyncs at rate 60 plays at half speed. The stub gives the ratio the host's step instead: step × base / 60, and counts the vsyncs stepped. Until the host has decided a step,
# and at fps_target 0, the division runs. s0 and x16 / x17 are free there (s0 is written again on every path before it is read; the function uses neither x16 nor x17); s1 keeps
# the base rate and x21 the framework.
# Why × base / 60 and not the step alone (PR #1996 read base 30 as a cutscene rate and took the step, twice the speed there): the ratio's unit is 1/60 s whatever the base
# (the time object's +0x18 is ratio × 1/60, the constant at main+0x3e4066c). Base 30 is the framework's half rate: bit 0 of its +0x24f is that mode and bit 1 flips each pass of
# its frame function (main+0x346c680); with both set the draw and the present return at once (main+0x2cb020, main+0x40cd20) while the calc tree runs (main+0x2cabd0). So it
# calcs twice a drawn frame, this function among them, and each calc takes half the frame's step: 30 / 30 = 1 twice a 30 fps frame on the console, step / 2 twice here. The
# vsyncs are counted once a drawn frame, at the calc that is drawn (bit 1 clear).
# Lichii (a GPL emulator; only the fact was taken) found the division (its notes: main+0x6E6CC4, 60 / [x21+0x2C8])
def frame_step_at(ctx, at, rs=None):   # rs: optional render-scale override (frame_step reads ctx.found when anchored)
    here, emit, fs_site, fs_put, FS_STATE_OFF, base = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state, ctx.base
    site = base + at
    fs_site(site, '2818201e')   # fdiv s8,s1,s0
    start = here()
    ORIG, COUNTED, n = 27, 13, [0]   # the original division is word 24 of the stub, the ratio starts at word 13 (both checked below); n counts the words emitted
    def put(w): emit(w); n[0] += 1
    def cbz_w17_orig(): return 0x34000000 | (((ORIG - n[0]) & 0x7FFFF) << 5) | 17   # from this word to word ORIG
    put(ADRP(16, here(), FS_STATE_OFF))
    put(0xb9400211)             # ldr w17,[x16]          target fps (0 = off)
    put(cbz_w17_orig())         # cbz w17,orig
    put(0xb9402211)             # ldr w17,[x16,#0x20]    step in vsyncs
    put(cbz_w17_orig())         # cbz w17,orig           not decided yet
    put(0x1e230220)             # ucvtf s0,w17
    # HookLink X6: the framework's register from the locator (x21 on 1.1.1; locate_hooklink checks the register the function reads +0x24f from and that nothing writes it before the
    # division). Where that is not shown, mov w16,#0: every calc counts its vsyncs, as nxnative main's stub (the half rate itself is 1.1.1's only)
    fw = (getattr(ctx, 'found', None) or {}).get('fw_reg', 21 if ctx.base == 0x6e6be0 else None)
    put(0x39493c10 | fw << 5 if fw is not None else 0x52800010)   # ldrb w16,[x21,#0x24f]  the framework's half-rate bits
    put(0x37000000 | 1 << 19 | ((COUNTED - n[0]) & 0x3FFF) << 5 | 16)   # tbnz w16,#1,ratio: the calc of a half-rate frame that is not drawn; its vsyncs are counted at the drawn one
    put(ADRP(16, here(), FS_STATE_OFF))
    for w in (0xf9401a10,   # ldr x16,[x16,#0x30]
              0x8b110210):  # add x16,x16,x17
        put(w)
    put(ADRP(17, here(), FS_STATE_OFF))
    put(0xf9001a30)             # str x16,[x17,#0x30]    vsyncs stepped
    assert n[0] == COUNTED, f'frame_step: the ratio starts at word {n[0]}, the tbnz goes to word {COUNTED}'
    # HookLink X4: the step in the page's unit (state +0x38: 120, written by the loader for this stub's FRAME_STEP_120, so 2 / 3 / 4 ticks are 60 / 40 / 30 fps; 0 divides by 60),
    # nxnative main's 40 fps (PR #2840). The page is taken again: on the tbnz path x17 holds the step, not the page
    put(0x1e210808)             # fmul s8,s0,s1          step × base rate
    put(ADRP(16, here(), FS_STATE_OFF))
    for w in (0xb9403a10,   # ldr w16,[x16,#0x38]    the step's ticks a second (0 = 60)
              0x35000050,   # cbnz w16,+2
              0x52800790,   # mov w16,#60
              0x1e230200,   # ucvtf s0,w16
              0x1e201908):  # fdiv s8,s8,s0          / the unit
        put(w)
    # Never below the measured frame time: with the hold off (DM_FPS_HOLD off) or past the longest step, a frame that ran long still moves the game by its real time
    # (state +0x1c0, seconds, the host's mean of recent present intervals; 0 at the target; +0x1c4 marks a main that reads it; +0x38 / +0x3c before HookLink X4, where main's
    # tick unit now is). From PR #1543, found by gunvalk (Lichii PR #216).
    # The host takes what this adds to the step off its debt (nvn_fstep_moved), or the step paid the same time back again: 9% fast at frames of 1.8 vsyncs with the hold off.
    # Every branch target above is computed: with these words inserted, main's fixed offsets (+13, +11) landed inside this block, and an iPhone 18 Pro Max faulted at
    # x17 + 0x3c with x17 = 0 on the first frame, before the host had decided a step. The page is taken again into x16, PR #1543's own sequence: in rewritten code x17 does
    # not survive a store
    put(ADRP(16, here(), FS_STATE_OFF))
    for w in (0x52800031,   # mov w17,#1
              0xb901c611,   # str w17,[x16,#0x1c4]   this main reads the frame time
              0xbd41c200,   # ldr s0,[x16,#0x1c0]    seconds; 0 = at the target
              0x1e210800,   # fmul s0,s0,s1          × base rate
              0x1e204908):  # fmax s8,s8,s0
        put(w)
    put(B(here(), site + 4))
    assert n[0] == ORIG, f'frame_step: the original division is word {n[0]}, the cbz branches go to word {ORIG}'
    emit(0x1e201828); emit(B(here(), site + 4))   # orig: fdiv s8,s1,s0; back
    fs_put(site, [B(site, start)], 'frame ratio: the host\'s step × base rate / its unit (state +0x38: 120 = ticks of 1/120 s, else 60; never below the measured frame time) instead of base rate / the game\'s frame rate (state page target fps; 0 = the game\'s ratio)')
    ctx.capabilities.add('FRAME_STEP_120')   # takes its step in ticks of 1/120 s: the loader writes 120 at +0x38, and 40 fps (3 ticks) is offered
    dynamic_resolution(ctx)
    (rs or render_scale)(ctx)   # HookLink X6: every build the locator finds (1.1.1, 1.1.3, 1.0.0), at the sites it found: the launcher's Render scale (state +0x10)
    if ctx.base != 0x6e6be0: return   # the rest is v131072's (1.1.1) fixed addresses: Wide view, the half rate and the full model heap are left out on 1.1.3 and 1.0.0
    wide_view(ctx)
    half_rate(ctx)
    heap_retry(ctx)
    # HookLink X3: nxnative main's screen_shape (the Picture shape row) was not called here, and main removed it (2026-12-16): HookLink's wide_view / wide_hud stay.
    # Its movie cuts (MATCH_CUTS) apply

def frame_step(ctx):
    found = getattr(ctx, 'found', None) or {}
    frame_step_at(ctx, found.get('frame_off', 0xe4))

# The game's dynamic resolution (game__gfx__DynamicResolutionParam: LoadThreshold, ReduceCounterMax, IncreaseCounterMax and a list of levels, each a ResolutionReduceScale and a
# Priority; on v131072 levels 0..9 at 0.75..0.333 of 2048x1152, 1536x864 to 683x384). Its update (main+0x805aa0) reads the frame's GPU load (about 0.2 ms a unit) into +0x8, subtracts
# its small model of the fixed costs and divides the rest by the square of the current scale: it takes the rest of the frame's cost to grow with the pixel count, as on the Switch 2
# its constants were tuned for. The level function (main+0x8065e0) adds that back times each level's scale squared and returns the best level under the threshold (+0x10, 83 = about
# 16.4 ms). On Apple GPUs this game's cost hardly depends on the resolution (mesh, compute and the upscaler's fixed 2048x1152 dominate): 683x384 cost 14.3 ms and 1536x864 14.7 ms on
# an M4 Pro, yet at 683x384 the extrapolation put 1536x864 at about 300 units against the 83 it allows, so the controller sat at its floor for good (game note, Dynamic resolution).
# The stub replaces the level function. With DM_DYNAMIC_RESOLUTION 0 (the default; state +0x40 0) it returns 0: full resolution. With 1 it climbs on what was measured at each
# level, with no model of how the cost grows. The threshold is the game's at 60 fps; under a host frame rate target below 60 (state +0, DM_FPS_TARGET 30) it is scaled by
# 60 / target, the GPU time a frame of that rate has (83 → 166, about 32.8 ms at 30 fps), so the resolution only drops when the frame would miss the target the player chose.
# One level down when the load (+0x8) has been over the threshold for 8 calls in a row, and that level is marked as not fitting; one level
# up when the load fits and the level above was never measured, fitted when it was last measured, or was measured more than 600 calls (about 10 s at 60 fps, 20 s at 30) ago; else the current level
# (+0x174). Nothing is decided or recorded until a level has held 8 calls: the load is read a few frames late, so before that it may be the previous level's. The 8 calls over in a
# row keep a single slow frame, or the first frames at a new size (its render targets), from marking a level that fits (on the full library at level 1: one burst to 90 against loads
# of 77-80 at levels 2 and 1). The game's counters still pace the steps (down after ReduceCounterMax frames, up after IncreaseCounterMax); its level count (+0x1a0) is the floor.
# The memory is in the state page: +0x200 calls, +0x204 the last call's level, +0x208 calls at it, +0x20c calls over in a row, +0x210 the load measured at each level (16 floats),
# +0x250 the call it was measured at (0 = never). Run against a model of the update (a level moves after the stub asked 5 times up or 2 times down; the load two frames late): a load
# of 70 at every level climbs from the floor to full size in 9 steps, as does Ocarina's measured 72-80 with a spike every 37 frames and a burst after each change; a load that grows
# with the pixel count settles at the highest level that fits and tries the one above once per 600 calls; a scene that gets lighter climbs again, a heavier one steps down.
# The function is a leaf: x2..x11, x16, x17 and s0..s2 are free, w0 its only result (the original also stores its predicted cost at +0x18, which only it and the update's own
# decision read). The update's fingerprint is required too: +0x8 and +0x174 are its fields
drs_controller = (   # drs_stub.s, assembled with clang; x0 the controller, x16 the state page (the ADRP before it)
    0xb9404211, 0x35000071, 0x2a1f03e0, 0xd65f03c0,                                                   # off (state +0x40 0): level 0
    0xbd401001, 0xbd400202, 0x1e202048, 0x540000ed, 0x52a84e0a, 0x1e270140, 0x1e202040, 0x5400006a,   # threshold, × 60 / the target fps (state +0, a float) under 60
    0x1e200821, 0x1e221821,
    0xbd400800, 0xb9417402, 0xb941a003, 0x7100005f, 0x1a9fa042, 0x528001e9, 0x6b09005f, 0x1a89d042,   # load, level (0..15), count
    0xb9420204, 0x11000484, 0xb9020204, 0xb9420605, 0xb9420a06, 0x6b0200bf, 0x1a8617e6, 0xb9020602,   # calls + 1; calls at this level
    0xb9020a06,
    0x35000046, 0xb9020e1f, 0x91084207, 0x91094208, 0x710020df, 0x540003cb,                           # a new level: none over; under 8 calls: stay
    0x1e212000, 0x540001ad, 0xb9420e0b, 0x1100056b, 0xb9020e0b, 0x7100217f, 0x540002eb,               # over: under 8 in a row, stay
    0xbc2258e0, 0xb8225904, 0x51000469, 0x1100044a, 0x6b09015f, 0x1a89d140, 0xd65f03c0,               # 8 in a row: record it, down one (to the floor)
    0xb9020e1f, 0xbc2258e0, 0xb8225904, 0x34000182, 0x51000449, 0xb869590a, 0x340000ea, 0x4b0a008a,   # fits: record it; at 0 stay; the level above's record
    0x7109615f, 0x54000088, 0xbc6958e2, 0x1e212040, 0x5400006a, 0x2a0903e0, 0xd65f03c0,               # never, stale or fitting: up one
    0x2a0203e0, 0xd65f03c0)                                                                           # or stay


# Under a host render scale below 1.0 (state +0x10, float bits in 1..0x3f7fffff), return level 0 (the game's full size, which render_scale then multiplies) so
# DM_DYNAMIC_RESOLUTION=1 does not fight DM_RENDER_SCALE. Self-contained (no jump into drs_controller), emitted only when render_scale also matches
drs_render_scale_guard = (   # x16 the state page; w17, w2 free (same leaf contract as drs_controller)
    0xb9401211,   # ldr w17, [x16, #0x10]   the host render scale's bits (1.0 = the game's own size)
    0x340000d1,   # cbz w17, +6             unset (0): fall through to drs_controller
    0x52a7f002,   # mov w2, #0x3f800000     1.0
    0x6b02023f,   # cmp w17, w2
    0x54000062,   # b.hs +3                 1.0 or more, negative, or NaN: fall through to drs_controller
    0x2a1f03e0,   # mov w0, wzr             level 0
    0xd65f03c0)   # ret


def dynamic_resolution(ctx):
    here, emit, fs_site, fs_put, FS_STATE_OFF = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state
    site = ctx.others.get('dynamic resolution')
    if site is None or ctx.others.get('dynamic resolution update') is None: return   # not both found in this build (a red line from the locator): the game's own dynamic resolution
    fs_site(site, '017c40bd')   # ldr s1,[x0,#0x7c]
    has_render_scale = ctx.others.get('render scale') is not None
    start = here(); emit(ADRP(16, here(), FS_STATE_OFF))
    if has_render_scale:
        for w in drs_render_scale_guard: emit(w)
    for w in drs_controller: emit(w)
    why = ('dynamic resolution level: 0 (full resolution) also under a render scale below 1.0, or with state +0x40 (DM_DYNAMIC_RESOLUTION) a climb on the load measured at each level'
           if has_render_scale else
           'dynamic resolution level: 0 (full resolution), or with state +0x40 (DM_DYNAMIC_RESOLUTION) a climb on the load measured at each level')
    fs_put(site, [B(site, start)], why)
    ctx.capabilities.add('DYNAMIC_RESOLUTION')


# Render scale (DM_RENDER_SCALE, state +0x10, dm/host/loader.c): the 3D views at that fraction of the game's own size, the dynamic resolution held at its top level (as Tears of the
# Kingdom's and Breath of the Wild's). The views' sizes come from the scale the engine stores at +0xd48 of its view-size update (str s0,[x20,#0xe5c]; v131072 main+0x31d3200, found by
# its fingerprint; the only float store to #0xe5c in main): the level's ResolutionReduceScale (0.75 at the top level) normalized by [x20+0xe58]/[x20+0xe50]. That store and the size
# loop after it (+0xdd8, which clears the "scale changed" bit 3 of [x20+0xe2c]) run only in a frame where the dynamic-resolution update (main+0x805aa0, which always returns the
# level's float scale in w0) answers status 0, a new scale: at a steady frame rate it answers status 2, so a stub at the store alone changes nothing until the game comes under load.
# Two stubs: at the update's answer (+0xce4, ubfx of its status byte) a host scale in (0.0, 1.0) whose last stored value (state +0x290, private area after drs_controller) does not
# match [x20+0xe5c] makes any non-1 status 0 so that frame recomputes the sizes (and re-applies if [x20+0xe5c] is ever reset); at the store (+0xd48) the freshly computed s0 is
# multiplied by the host's scale and recorded at state +0x290. The level stub above returns level 0 under such a scale, so the size is fixed; 1.0 (the loader's default) runs the
# game's own code. Registers and flags are preserved except x8 (the status read next) and s0 (stored, dead after +0xd48: reloaded at +0xd84).
# 1.1.3 (main+0x31a72a0, 0xfc4 bytes) has the same function with its argument kept on the stack instead of in w22, and x22 where x23 was: eight bytes less before
# these sites, the same words at +0xcdc and +0xd40 there (render_scale_113)
def _bcond(frm, to, cond): return 0x54000000 | (((to - frm) >> 2) & 0x7ffff) << 5 | cond
def _cbz_w(frm, to, rt): return 0x34000000 | (((to - frm) >> 2) & 0x7ffff) << 5 | rt


def render_scale_status_body(state_adrp, reg=20, field=0xe5c):   # 19 words; state_adrp is word 4 (ADRP x16, state) or MOV x16, x1 in unit tests
    at = lambda k: 4 * k
    return (
        0xd3609c08,                       # ubfx x8,x0,#32,#8      the original
        0xa9be47f0,                       # stp x16,x17,[sp,#-32]!
        0xd53b4210,                       # mrs x16,nzcv
        0xf9000bf0,                       # str x16,[sp,#16]
        state_adrp,                       # x16 = state page
        0xb9401211,                       # ldr w17,[x16,#0x10]    the host scale's bits
        _cbz_w(at(6), at(16), 17),        # cbz w17,done           unset
        0x53177e31,                       # lsr w17,w17,#23        sign + exponent (< 0x7f iff positive finite < 1.0)
        0x7101fe3f,                       # cmp w17,#0x7f
        _bcond(at(9), at(16), 0x2),       # b.hs done              1.0 or more, negative or NaN: the game's own
        0xb9429210,                       # ldr w16,[x16,#0x290]   last scaled value stored to [x<reg>,#<field>]
        0xb9400011 | ((field // 4) << 10) | (reg << 5),   # ldr w17,[x<reg>,#<field>]  current view scale
        0x6b11021f,                       # cmp w16,w17
        _bcond(at(13), at(16), 0x0),      # b.eq done              already applied and intact
        0x7100051f,                       # cmp w8,#1
        0x1a9f0108,                       # csel w8,w8,wzr,eq      keep status 1; any other status -> 0 (recompute sizes)
        0xf9400bf0,                       # done: ldr x16,[sp,#16]
        0xd51b4210,                       # msr nzcv,x16
        0xa8c247f0)                       # ldp x16,x17,[sp],#32


def render_scale_store_body(state_adrp, reg=20, field=0xe5c):   # 16 words; state_adrp is word 2 (ADRP x16, state) or MOV x16, x1 in unit tests
    at = lambda k: 4 * k
    return (
        0xadbf7ffe,                       # stp q30,q31,[sp,#-32]!
        0xa9bf47f0,                       # stp x16,x17,[sp,#-16]!
        state_adrp,                       # x16 = state page
        0xd53b4211,                       # mrs x17,nzcv
        0xbd40121e,                       # ldr s30,[x16,#0x10]    the host scale
        0x1e2023c8,                       # fcmp s30,#0.0
        _bcond(at(6), at(12), 0xd),       # b.le original          unset, negative or NaN
        0x1e2e101f,                       # fmov s31,#1.0
        0x1e3f23c0,                       # fcmp s30,s31
        _bcond(at(9), at(12), 0xa),       # b.ge original          1.0 or more
        0x1e3e0800,                       # fmul s0,s0,s30         the game's scale x the host's
        0xbd029200,                       # str s0,[x16,#0x290]    applied value (checked by the status stub)
        0xbd000000 | ((field // 4) << 10) | (reg << 5),   # original: str s0,[x<reg>,#<field>]
        0xd51b4211,                       # msr nzcv,x17
        0xa8c147f0,                       # ldp x16,x17,[sp],#16
        0xacc17ffe)                       # ldp q30,q31,[sp],#32


# Render scale (DM_RENDER_SCALE, state +0x10, dm/host/loader.c; from kid-with-sword-remake's FF line, HookLink VX1: the launcher's Render scale and Resolution dial, Cool mode and Potato mode). The 3D views' sizes come from the scale the engine stores at main+0x31d3f48 (str s0,[x20,#0xe5c], found by
# upstream PR #1497), but that store and the size loop after it (main+0x31d3fd8, which clears the "scale changed" bit 3 of [x20+0xe2c] at main+0x31d40b4) run only in a frame
# where the dynamic-resolution controller (bl main+0x805aa0) answers status 0, a new scale: at a steady 60 fps it never does, so a stub at the store alone changed nothing until
# the game came under load. Two stubs: at the controller's answer (main+0x31d3ee4, ubfx of its status byte) a host scale below 1.0 that is not the stored one makes the status 0, so
# that frame recomputes the sizes; at the store the host scale replaces the game's (seedds' fixed form of #1497's ceiling). The scale is then fixed and the dynamic resolution off;
# 0, unset or over 1.0 run the game's own code; 1.0 itself is fixed at the full base (this game's slider, game.tsv render_scale). Registers and flags are kept but x8 (the status, as the game reads it next) and s0 (dead after the store: main+0x31d3f84 reloads it).
# The scale is a fraction of the output (the size loop's cap at main+0x31d3fe8 is skipped on this path, bit 0x13 of +0xe20): docked, 0.75 is the game's usual 1920x1080 and 0.5
# draws 1280x720, 0.9 2328x1310. The game picks its NDSR network by the ratio, and nvn_mtl.m's DM_NDSR replacement takes whichever follows the chain's third dispatch
def render_scale(ctx):
    here, emit = ctx.here, ctx.emit
    # HookLink X6: the sites from nxnative main's structural locator (1.1.1 +0xce4 / +0xd48 [x20,#0xe5c]; 1.1.3 +0xcdc / +0xd40; 1.0.0 +0xcd4 / +0xd38 [x20,#0xe54]), with
    # HookLink's fixed scale (the launcher's value replaces the game's, up to 1.0) where main multiplies the game's own
    fn = ctx.others.get('render scale')
    if fn is None: return   # not found in this build: the game's own sizes
    found = getattr(ctx, 'found', None) or {}
    status_off, store_off, reg, field = found.get('render_scale', (0xce4, 0xd48, 20, 0xe5c))
    _scale_status, _scale_store = fn + status_off, fn + store_off
    load_word = 0xb9400010 | ((field // 4) << 10) | (reg << 5)    # ldr w16,[x<reg>,#<field>]
    store_word = 0xbd000000 | ((field // 4) << 10) | (reg << 5)   # str s0,[x<reg>,#<field>]
    ctx.site(_scale_status, '089c60d3')   # ubfx x8,x0,#32,#8: the controller's status byte
    s = here(); at = lambda k: s + 4 * k   # the stub's k-th word; done is word 16
    for k, w in enumerate((
            0xd3609c08,                       # ubfx x8,x0,#32,#8     the original
            0xa9be47f0,                       # stp x16,x17,[sp,#-32]!
            0xd53b4210,                       # mrs x16,nzcv
            0xf9000bf0,                       # str x16,[sp,#16]
            ADRP(16, at(4), ctx.state),
            0xb9401211,                       # ldr w17,[x16,#0x10]  the host scale's bits
            _cbz_w(at(6), at(16), 17),        # cbz w17,done         unset
            0x52a7f010,                       # mov w16,#0x3f800000
            0x6b10023f,                       # cmp w17,w16
            _bcond(at(9), at(16), 0x8),       # b.hi done            over 1.0, negative or NaN: the game's own
            0x7100051f,                       # cmp w8,#1
            _bcond(at(11), at(16), 0x0),      # b.eq done            status 1, the game's other request (main+0x31d3f4c), is left alone
            load_word,                        # ldr w16,[x20,#0xe5c] the stored scale (1.1.1's register and field)
            0x6b11021f,                       # cmp w16,w17
            _bcond(at(14), at(16), 0x0),      # b.eq done            already the host's
            0x52800008,                       # mov w8,#0            status 0: a new scale, so the sizes are recomputed
            0xf9400bf0,                       # done: ldr x16,[sp,#16]
            0xd51b4210,                       # msr nzcv,x16
            0xa8c247f0)):                     # ldp x16,x17,[sp],#32
        assert here() == at(k); emit(w)
    emit(B(here(), _scale_status + 4))
    ctx.put(_scale_status, [B(_scale_status, s)], 'dynamic-resolution status: a host render scale not yet stored asks for new 3D sizes (state +0x10)')

    ctx.site(_scale_store, struct.pack('<I', store_word).hex())    # str s0,[x20,#0xe5c] on 1.1.1
    s = here()   # original is word 11
    for k, w in enumerate((
            0xadbf7ffe,                       # stp q30,q31,[sp,#-32]!
            0xa9bf47f0,                       # stp x16,x17,[sp,#-16]!
            ADRP(16, at(2), ctx.state),
            0xd53b4211,                       # mrs x17,nzcv
            0xbd40121e,                       # ldr s30,[x16,#0x10]  the host scale
            0x1e2023c8,                       # fcmp s30,#0.0
            _bcond(at(6), at(11), 0xd),       # b.le original        unset, negative or NaN
            0x1e2e101f,                       # fmov s31,#1.0
            0x1e3f23c0,                       # fcmp s30,s31
            _bcond(at(9), at(11), 0xc),       # b.gt original        over 1.0
            0x1e2043c0,                       # fmov s0,s30          the host's fixed scale
            store_word,                       # original: str s0,[x20,#0xe5c] on 1.1.1
            0xd51b4211,                       # msr nzcv,x17
            0xa8c147f0,                       # ldp x16,x17,[sp],#16
            0xacc17ffe)):                     # ldp q30,q31,[sp],#32
        assert here() == at(k); emit(w)
    emit(B(here(), _scale_store + 4))
    ctx.put(_scale_store, [B(_scale_store, s)], 'final 3D view scale: the host render scale fixes it, up to 1.0 (over 1.0 = the game\'s own)')

    ctx.render_scale = 1   # the loader takes DM_RENDER_SCALE up to 1.0 and the launcher offers the row (patch_nso.py RENDER_SCALE)

# Wide view (DM_WIDE_VIEW, a launcher setting): the game sizes its output from fixed constants, so a screen wider than 16:9 shows bars. These stubs take the widths from the state page,
# written at each start from the screen's shape (loader.c), so the view widens and nothing stretches, and 0 there (16:9, or the setting off) runs the game's own constant. Sites from
# nxnative PR 1460 by vladbondarenko97, which cut them at build time; v131072 only, by the frame-ratio function's address. Each stub writes only the register the constant loads
wide_sites = [(0x1202ee0, 0xD2814008, 0x100, 8, 'graphics setup output width'), (0x31f39f4, 0xD2814008, 0x100, 8, 'docked render width'),
              (0x31f3a00, 0xD280F008, 0x104, 8, 'handheld render width'), (0xecbc80, 0x52A8A409, 0x108, 9, 'output width as a float'),
              # The view size the game lays its screen out by: main+0xe8303c stores a fixed 1920.0 x 1080.0 unless its screen object's +0x1a9 / +0x1aa flags are set (docked takes the
              # render size there, and nxnative PR 1460 was only played docked). Handheld took the fixed size, so the HUD and menus were laid out for 16:9 and spread over the wider
              # picture. The width comes from the state page (+0x118, a float: the handheld render width; DM_WIDE_VIEW_SIZE=0 leaves 0 there and the game's own 1920)
              (0xe8303c, 0x52A89E08, 0x118, 8, 'view size width as a float')]
def wide_view(ctx):
    if ctx.base != 0x6e6be0: return
    here, emit, fs_site, fs_put, FS_STATE_OFF = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state
    for site, orig, off, rd, what in wide_sites:
        fs_site(site, orig.to_bytes(4, 'little').hex())
        start = here(); emit(ADRP(rd, here(), FS_STATE_OFF))
        emit(0xB9400000 | (off // 4) << 10 | rd << 5 | rd)      # ldr w<rd>,[x<rd>,#off]
        emit(0x35000040 | rd)                                   # cbnz w<rd>,the branch back
        emit(orig); emit(B(here(), site + 4))
        fs_put(site, [B(site, start)], f'wide view: {what} from the state page (0: the game\'s own)')
    # The output resolution table (main+0x3f58540, read here by the display mode, a leaf ending in ret: x9..x11 are free): each entry's width from its height and the screen's ratio
    site = 0x112c604
    fs_site(site, '287968f8')   # ldr x8,[x9,x8,lsl #3]: width in the low word, height in the high one
    start = here(); emit(0xF8687928); emit(ADRP(9, here(), FS_STATE_OFF))
    for w in (0xB9410D2A, 0x340000EA, 0xD360FD0B, 0x9B0B7D4A, 0x9142014A, 0xD354FD4A, 0xD37CED4A, 0xB3407D48): emit(w)   # ratio (16.16); if 0 skip; height * ratio, to a multiple of 16; width
    emit(B(here(), site + 4))
    fs_put(site, [B(site, start)], 'wide view: output resolution table width from its height')
    # The 3D view: the render targets follow the wider size, but the game's cameras keep a 16:9 aspect, so the picture was stretched. sead::PerspectiveProjection::doUpdateMatrix (main+0x3485cc0, a
    # leaf: vtable main+0x4bf8c70 slot 11; near +0x98, far +0x9c, tan of the half angle +0xac, aspect +0xb0) gives a 16:9 projection (within 0.01) the picture's ratio (state +0x110, float; 0 = off)
    # and stores it, so what reads the aspect back agrees with the matrix: the vertical angle stays and the sides show more. Every 16:9 projection takes it: sead's default near 1 / far 10000
    # (main+0xea5480) is the shape the game's own cameras keep, and leaving it at 16:9 left the picture stretched on the phone. Views of another ratio (cube maps, shadow maps) stay as they are.
    # The state page counts the matrices built (+0x120) and widened (+0x124) and keeps the last other ratio seen (+0x128), for the log (hle_nvn.c). x9, x16, s2..s4 and the flags are free at the entry
    site = 0x3485cc0
    fs_site(site, '0084552d')   # ldp s0,s1,[x0,#0xac]
    start = here(); emit(0x2D558400); emit(ADRP(16, here(), FS_STATE_OFF))
    for w in (0xB9412209, 0x11000529, 0xB9012209,                                                   # +0x120 += 1
              0xBD411202, 0x1E202048, 0x54000240,                                                   # ldr s2,[x16,#0x110]; fcmp s2,#0; b.eq back
              0x5291C729, 0x72A7FC69, 0x1E270123, 0x1E233823, 0x1E20C063, 0x529AE149, 0x72A78469, 0x1E270124, 0x1E242060, 0x540000EA,   # |aspect - 16/9| >= 0.01: b.ge other
              0x1E204041, 0xBD00B001,                                                               # fmov s1,s2; str s1,[x0,#0xb0]
              0xB9412609, 0x11000529, 0xB9012609, 0x14000002,                                       # +0x124 += 1; b back
              0xBD012A01):                                                                          # other: str s1,[x16,#0x128]
        emit(w)
    emit(B(here(), site + 4))
    fs_put(site, [B(site, start)], 'wide view: a 16:9 camera takes the picture\'s ratio (the sides show more, nothing stretched)')
    # The game's code holds copies of that matrix code (getProjectionMatrix main+0x23b910 checks the vtable slot and builds it in place), so the stub above was never reached: the phone's log
    # counted 0 projections in 1,200 frames. The ratio is changed where the game sets it instead: each store of a perspective projection's aspect (+0xb0, with its changed flag +8) whose value is
    # 16:9 (within 2 ulps of 1920/1080) stores the picture's ratio when wide view is on. Viewport ratios of the camera list (main+0x3b50988, +0x3b50b50, +0x28e72a4), sead's set (main+0xea4b20, the
    # aspect in s8) and constructor (main+0x3485c64, s3), and the game's cameras' own parameter (+0x140: main+0x4c533c, +0x2e1bb6c, +0x2e1c7d0). x16 and x17 are dead at each site (a call or a
    # write follows) and the test is cbnz, as two sites carry live flags. Each site counts its passes at state +0x130 + 4 * index and the widened ones at +0x124, for the log (hle_nvn.c)
    for k, (site, orig, n) in enumerate(((0x3485c64, 0xBD00B003, 3), (0xEA4B20, 0x2D15A260, 8), (0x4C533C, 0xBD00B280, 0), (0x653BD4, 0xBD00B100, 0), (0x6545F4, 0xBD00B340, 0),
                                         (0x28E72A4, 0xBD00B100, 0), (0x2DD7164, 0xBD00B2C0, 0), (0x2E1BB6C, 0xBD00B2E0, 0), (0x2E1C7D0, 0xBD00B2A0, 0), (0x3B50988, 0xBD00B000, 0),
                                         (0x3B50B50, 0xBD00B300, 0))):
        fs_site(site, orig.to_bytes(4, 'little').hex())
        c = (0x130 + 4 * k) // 4
        start = here(); emit(ADRP(16, here(), FS_STATE_OFF))
        if site in (0x4C533C, 0x2E1BB6C, 0x2E1C7D0):
            # The game's cameras' own aspect parameter (+0x140, copied from +0xc8): main+0x4c533c stores it every frame, 1.7778 on the phone (15,302 stores in one run). It is not
            # 1920/1080 to the bit (the exact test above left it alone), so a value within about 0.01 of 16:9 takes the picture's ratio, tested on its bits as these sites carry live
            # flags. A value already wide is left as it is: with the view size above the game may set the wide ratio itself, and it must not be widened twice. The value the game
            # came with is kept at +0x128 for the log
            for w in (0xB9400211 | c << 10, 0x11000631, 0xB9000211 | c << 10, 0xBD012A00,      # this site's passes += 1; +0x128 = the aspect as the game set it
                      0x1E260011, 0x52800010 | 0x4E39 << 5, 0x72A00010 | 0x3FE2 << 5,            # w17 = its bits; w16 = the bits of 16/9 - 0.0098
                      0x4B100231, 0x53127E31, 0x35000011 | 8 << 5):                              # (w17 - w16) >> 18 != 0: not 16:9, store as is
                emit(w)
            emit(ADRP(16, here(), FS_STATE_OFF))
            for w in (0xB9411211, 0x34000011 | 5 << 5, 0x1E270220,                              # the picture's ratio (+0x110), 0: store as is; s0 = ratio
                      0xB9412611, 0x11000631, 0xB9012611, orig):                                 # widened += 1; the game's store
                emit(w)
            emit(B(here(), site + 4))
            fs_put(site, [B(site, start)], f'wide view: the game camera\'s 16:9 aspect parameter takes the picture\'s ratio (site {k})')
            continue
        for w in (0xB9400211 | c << 10, 0x11000631, 0xB9000211 | c << 10,                    # this site's passes += 1
                  0x1E260011 | n << 5, 0x52800010 | 0x8E37 << 5, 0x72A00010 | 0x3FE3 << 5,      # w17 = the aspect's bits; w16 = 16:9's bits - 2
                  0x4B100231, 0x53027E31, 0x35000011 | 8 << 5):                                  # (w17 - w16) >> 2 != 0: not 16:9, store as is
            emit(w)
        emit(ADRP(16, here(), FS_STATE_OFF))
        for w in (0xB9411211, 0x34000011 | 5 << 5, 0x1E270220 | n,                              # ratio (+0x110), 0: store as is; s<n> = ratio
                  0xB9412611, 0x11000631, 0xB9012611, orig):                                     # widened += 1; the game's store
            emit(w)
        emit(B(here(), site + 4))
        fs_put(site, [B(site, start)], f'wide view: a 16:9 camera aspect set here takes the picture\'s ratio (site {k})')
    wide_hud(ctx)

# Wide view's HUD, menus and movies in the middle 16:9 (DM_WIDE_HUD, on with Wide view). On a squarer picture (the iPhone Duo's 1.42:1) the second row is squeezed
# instead (state +0x180, the picture's ratio over 16:9; +0x160 is 1 there): the 2D layer is a 16:9 band across the middle, as Tears of the Kingdom's screen shape draws it
# (words 38-39, ldr s17,[x16,#0x180]; fmul v4.4s,v4.4s,v17.s[0], assembled with clang; the skip branches moved past them). The sites are Ivan0xFF's (MIT, "The matrix-update, UI and movie sites: Copyright (c)
# 2026 Ivan0xFF"), from NX2navi's recomp/patches-v111.txt, for this same build (e0f3ccfa); written here as stubs of our own, which change no flags.
# - The 2D canvas setup (main+0x774330) loads a layout's projection rows at main+0x774368 (ldp q1, q4, [x2]; the canvas is x0, its screen 0x1b8 before it). When the projection is
#   the full-screen orthographic one of the 3840x2160 layout grid (m00 = 2/3840, m11 = 2/2160, compared by their bits), its first row is multiplied by the squeeze (state +0x160:
#   16:9 over the picture's ratio, 0 = off), so the UI keeps its shape in the middle of the wider picture and the markers that follow the 3D world stay on their targets. Four
#   screens keep the whole picture, by their vtable: the item-wheel background (main+0x4bed098) and the pause and system menu backgrounds (main+0x4be4fb0) redraw a capture of the
#   whole picture, and the event and loading fades (main+0x4be61c8, main+0x4be7b30) must cover it all. Count at state +0x168. x16, x17 and v16 are free there (a leaf; v16..v19 are
#   written next).
# - The movie layer's draw (main+0x3b5c71c) builds a viewport over the whole picture at x29 - 40 (min x +8, max x +16); after ldp x9, x8, [x19, #0x18] (main+0x3b5c758) it moves in
#   by the margin on each side (state +0x164: (1 - squeeze) / 2 of the width), the middle 16:9. On a squarer picture min y +12 and max y +20 move in by +0x184
#   ((1 - its squeeze) / 2 of the height) the same way, so a movie is 16:9 in the middle band (words 16-30, assembled with clang). Count at state +0x16c. x16, x17 and s16..s19 are free there.
# The stubs' words were assembled with clang from the source in this comment's commit; nop placeholders are the patch-relative instructions written below
hud_words = (0xAD401041, 0xD503201F, 0xBD416210, 0x1E260211, 0x34000491, 0x1E260031, 0x52911130, 0x72A74110, 0x4A110210, 0x350003F0, 0x0E0C3C91, 0x52973AD0, 0x72A74E50,
             0x4A110210, 0x35000350, 0xD106E011, 0xF9400231, 0xD503201F, 0xD503201F, 0xCA110210, 0xB4000290, 0xD503201F, 0xD503201F, 0xCA110210, 0xB4000210, 0xD503201F,
             0xD503201F, 0xCA110210, 0xB4000190, 0xD503201F, 0xD503201F, 0xCA110210, 0xB4000110, 0x4F909021, 0xD503201F, 0xB9416A11, 0x11000631, 0xB9016A11, 0xBD418211,
             0x4F919084, 0xD503201F)
hud_keep = (0x4bed098, 0x4be4fb0, 0x4be61c8, 0x4be7b30)   # item wheel background, pause / system menu backgrounds, event fade, loading fade
movie_words = (0xD503201F, 0xBD416633, 0x1E260270, 0x340001B0, 0xD100A3B0, 0xBD400A10, 0xBD401211, 0x1E303A32, 0x1E330A52, 0x1E322A10, 0x1E323A31, 0xBD000A10,
               0xBD001211, 0xB9416E30, 0x11000610, 0xB9016E30, 0xBD418633, 0x1E260270, 0x340001B0, 0xD100A3B0, 0xBD400E10, 0xBD401611, 0x1E303A32, 0x1E330A52,
               0x1E322A10, 0x1E323A31, 0xBD000E10, 0xBD001611, 0xB9416E30, 0x11000610, 0xB9016E30, 0xA941A269, 0xD503201F)
def wide_hud(ctx):
    here, emit, fs_site, fs_put, FS_STATE_OFF = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state
    site = 0x774368
    fs_site(site, (0xAD401041).to_bytes(4, 'little').hex())   # ldp q1, q4, [x2]
    start = here(); keep = iter(hud_keep); pending = None
    for i, w in enumerate(hud_words):
        if i in (1, 34): w = ADRP(16, here(), FS_STATE_OFF)                       # the state page
        elif i in (17, 21, 25, 29): pending = next(keep); w = ADRP(16, here(), pending)   # a vtable that keeps the whole picture: its page
        elif i in (18, 22, 26, 30): w = ADDI(16, 16, pending & 0xFFF)               # ... and its offset in the page
        elif i == 40: w = B(here(), site + 4)                                         # back
        emit(w)
    fs_put(site, [B(site, start)], 'wide view: the HUD and menus keep 16:9 in the middle of the picture (Ivan0xFF\'s site, via NX2navi)')
    site = 0x3b5c758
    fs_site(site, (0xA941A269).to_bytes(4, 'little').hex())   # ldp x9, x8, [x19, #0x18]
    start = here()
    for i, w in enumerate(movie_words):
        if i == 0: w = ADRP(17, here(), FS_STATE_OFF)
        elif i == 32: w = B(here(), site + 4)
        emit(w)
    fs_put(site, [B(site, start)], 'wide view: movies in the middle 16:9 (Ivan0xFF\'s site, via NX2navi)')

# A full model heap (DM_HEAP_RETRY, on by default). The game's OptimizeChangeBank thread rebuilds a model's material block (main+0x4366e0) with memory from small
# heaps of the model's own ("Model/....bfres", tens of KB), children of a large one, and checks none of these allocations: two CPU buffers made with the heap's
# tryAlloc (vtable +0x30; lr main+0x436910 and main+0x436da4, sized in x21 and x22) and two blocks of GPU memory (main+0x502050 with a descriptor at sp+0x40 whose
# heap is at +8; lr main+0x436f1c and main+0x437098). When the heap is full the game goes on with a null block: on the iPhone (test28-2) "BufferInitialize: pool
# has no storage" and a crash in h_nvnMemoryPoolGetFlags 11 minutes in, backtrace main+0x436fb4. Hookshot found the same (NotRexed/Hookshot issue 1697, PR 2451):
# its layout of these sead heaps (+0x28 memory, +0x30 size, +0x38 parent) and this function's sites are the ones used here; the stubs are our own. Each failure
# is tried again in the heap's parents (at most 16), the first with room; the GPU memory last in the game's default heap (no heap named). The block goes back to
# the heap whose range holds it when freed (the game frees by address). Each stub runs after the game's call has returned, so x0-x18 are free; the CPU stub saves
# x19 / x20 for its walk. State +0x170 counts CPU blocks made in a parent, +0x174 GPU blocks made elsewhere; +0x17c != 0 (DM_HEAP_RETRY=0) leaves the game as shipped.
# The words were assembled with clang; brk #n marks the patch-relative words written here (1 the state page, 2 back, 3 the game's failure path, 4 the call, 9 the
# game's own instruction)
heap_cpu_words = (0xb5000300, 0xd4200020, 0xb9417e11, 0x350002b1, 0xa9bf53f3, 0xf94027f3, 0xf9400673, 0x52800214, 0xf9401e73, 0xb40001d3, 0x71000694, 0x54000180,
                  0xaa1303e0, 0xaa1503e1, 0x52800102, 0xf9400268, 0xf9401908, 0xd63f0100, 0xb4fffec0, 0xd4200020, 0xb9417211, 0x11000631, 0xb9017211, 0xa8c153f3,
                  0xd4200120, 0xd4200040)
heap_gpu_words = (0x370002a0, 0xb40002b3, 0xd4200020, 0xb9417e11, 0x35000231, 0xaa1303e9, 0xf9401d29, 0xf90027e9, 0x91038360, 0x910103e1, 0x52800022, 0xd4200080,
                  0x37000080, 0xf94027e9, 0xb5ffff09, 0x14000005, 0xd4200020, 0xb9417611, 0x11000631, 0xb9017611, 0xf90027f3, 0xd4200040, 0xd4200060)
def heap_retry(ctx):
    if ctx.base != 0x6e6be0: return   # this build (v131072) only
    here, emit, fs_site, fs_put, FS_STATE_OFF = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state
    def stub(words, site, orig, subst, back, fail=None):
        fs_site(site, orig.to_bytes(4, 'little').hex())
        start = here()
        for i, w in enumerate(words):
            w = subst.get(i, w)
            if w == 0xd4200020: w = ADRP(16, here(), FS_STATE_OFF)
            elif w == 0xd4200040: w = B(here(), back)
            elif w == 0xd4200060: w = B(here(), fail)
            elif w == 0xd4200080: w = BL(here(), 0x502050)
            elif w == 0xd4200120: w = orig
            emit(w)
        return start
    for site, orig, size_mov in ((0x436910, 0xa90d577f, 0xaa1503e1), (0x436da4, 0x52800f13, 0xaa1603e1)):   # mov x1, x21 / x22: the size
        start = stub(heap_cpu_words, site, orig, {13: size_mov}, site + 4)
        fs_put(site, [B(site, start)], 'full model heap: a CPU buffer the heap had no room for is made in its parents (Hookshot issue 1697)')
    for site, obj, fail in ((0x436f1c, 0x91038360, 0x437be4), (0x437098, 0xaa1503e0, 0x437c04)):            # add x0, x27, #0xe0 / mov x0, x21: the object
        start = stub(heap_gpu_words, site, 0x37000040, {8: obj}, site + 8, fail)
        fs_put(site, [B(site, start)], 'full model heap: GPU memory the heap had no room for is made in its parents or the default heap (Hookshot issue 1697)')

# The framework's half rate, asked for by the host. Some of this game counts calcs, not time: the timeline that fires its subtitles (PlaySubtitleWithVoice trigger events) and
# its movie player, which takes one picture a calc (the limit at the player's +0x20 is 1 for the creation argument the game passes, main+0x3b5c55c). The frame ratio above
# moves what reads the time object by real time, so below 60 fps the two fall apart: on an iPhone at 33 fps with the player let take two pictures a calc, the opening's
# picture kept time and "However, there was one particular boy..." came up 98 s into it, over the nightmare's castle gate; at 53 fps the narration was over by 61 s, over
# Link asleep. The game's own answer to a frame of two vsyncs is its half rate: two calcs a drawn frame (bit 0 of the framework's +0x24f; frame_step's note), 60 calcs a second
# at 30 fps. It asks for it once a calc from bit 0 of [ModuleSystem+0xa30]: 2 (enter) or 1 (leave) into the framework's +0x24e (main+0x650ea4..0x650eb4, v131072; the frame
# function main+0x346c680 acts on it at the end of a pass, and while the mode is on the request is written only at the calc that is drawn). The stub ORs the host's ask into that
# bit: state +0x44, 1 while the host holds 2 vsyncs or more under DM_FPS_HALF_RATE=1 (hle_nvn.c fstep_tick). x16 and x17 are free there (the function uses x16 only as a
# local temporary far from the site, x17 nowhere).
def half_rate(ctx):
    here, emit, fs_site, fs_put, FS_STATE_OFF = ctx.here, ctx.emit, ctx.site, ctx.put, ctx.state
    f = (getattr(ctx, 'found', None) or {}).get('half_rate')   # locate_hooklink: by its fingerprint (v131072 main+0x650d00)
    if f is None: return   # not found in this build: the game's own choice
    site = f + 0x1a4
    fs_site(site, '68324ab9')   # ldr w8,[x19,#0xa30]
    start = here()
    emit(0xb94a3268)                        # ldr w8,[x19,#0xa30]   the game's own flags
    emit(ADRP(16, here(), FS_STATE_OFF))
    emit(0xb9404610)                        # ldr w16,[x16,#0x44]   the host's ask, 0 or 1
    emit(0x2a100108)                        # orr w8,w8,w16
    emit(B(here(), site + 4))
    fs_put(site, [B(site, start)], 'half rate request: the game\'s own flag or the host\'s ask (state +0x44, DM_FPS_HALF_RATE)')
    ctx.capabilities.add('HALF_RATE')


# ---------- Structural locators (survive updates that move code, spill registers or change callees) ----------
_s0_regs = {'s0', 'd0', 'q0', 'v0', 'b0', 'h0'}


def _find_word(img, te, word):
    pat = struct.pack('<I', word)
    out, pos = [], 0
    while True:
        i = img.find(pat, pos, te)
        if i < 0: return out
        if i % 4 == 0: out.append(i)
        pos = i + 4


def _enclosing_fn(starts, functions, addr):
    i = bisect.bisect_right(starts, addr) - 1
    if i < 0: return None
    s = starts[i]
    return s if addr < functions[s] else None


def _reg_dead_after(fn, start_off, regs, *, kill_on_bl=True):
    """True when no intra-function path from start_off reads any register in regs before overwriting it, calling bl (if caller-saved), or returning."""
    ops = fn._decoded()
    n = len(ops)
    seen, stack = set(), [start_off // 4]
    while stack:
        i = stack.pop()
        if i in seen or not 0 <= i < n: continue
        seen.add(i)
        op = ops[i]
        try: rd, wr = op.regs_access()
        except Exception as e: raise MatchError(f'cannot read registers at {op.address:#x}: {e}') from e
        if {op.reg_name(r) for r in rd} & regs: return False
        if {op.reg_name(r) for r in wr} & regs: continue
        mn = op.mnemonic
        if mn in ('ret', 'retaa', 'retab') or (kill_on_bl and mn == 'bl'): continue
        if mn in ('br', 'blr'): return False
        br = _relative(fn.words[i])
        if br:
            tgt = (op.address + br[1] - fn.start) // 4
            if mn == 'b':
                if not 0 <= tgt < n: return False
                stack.append(tgt)
            else:
                if 0 <= tgt < n: stack.append(tgt)
                stack.append(i + 1)
        else:
            stack.append(i + 1)
    return True


def _s0_dead_after(fn, start_off):
    """True when no intra-function path from start_off reads s0/d0/q0/v0 before overwriting it, calling bl, or returning."""
    return _reg_dead_after(fn, start_off, _s0_regs)


def _callers_of(module, target):
    """{fn_start: [bl_offset_in_fn, ...]} for every verified unwind function that directly calls target."""
    words = module.text
    out = {}
    for start, end in module.functions.items():
        for i in range(start // 4, end // 4):
            w = words[i]
            if w & 0xfc000000 != 0x94000000: continue
            if 4 * i + _signed(w & 0x3ffffff, 26) * 4 == target:
                out.setdefault(start, []).append(4 * i - start)
    return out


def _locate_frame_ratio(module, starts):
    """Locate the game's frame-ratio division (fcsel s1,s1,s2,eq; fdiv s8,s1,s0) and check constants and free registers."""
    hits = []
    for addr in _find_word(module.image, module.text_end, 0x1e201828):   # fdiv s8, s1, s0
        start = _enclosing_fn(starts, module.functions, addr)
        if start is None: continue
        fn = Function(module, start, [])
        idx = (addr - start) // 4
        if idx < 8: continue
        words = fn.words
        if 0x1e220c21 not in words[max(0, idx - 4):idx]: continue   # fcsel s1, s1, s2, eq
        win = words[max(0, idx - 24):idx]
        if 0x1e27d002 not in win or 0x5e21d800 not in win: continue   # fmov s2, #30.0; scvtf s0, s0
        # 60.0f loaded into s1 via mov wR, #0x42700000; fmov s1, wR
        has_60 = any(
            (w & 0xffffffe0) == 0x52a84e00
            and any(u == (0x1e270001 | ((w & 31) << 5)) for u in win[k + 1:k + 5])
            for k, w in enumerate(win)
        )
        if not has_60: continue
        # ldr s0, [xB, #0x2c8] and ldrb wF, [xB, #0x24f]; tst wF, #1 on the same base register xB
        bases = {(w >> 5) & 31 for w in win if (w & 0xfffffc1f) == 0xbd42c800}
        has_flag = any(
            (w & 0xfffffc00) == 0x39493c00 and ((w >> 5) & 31) in bases
            and any(u == (0x7200001f | ((w & 31) << 5)) for u in win[k + 1:])
            for k, w in enumerate(win)
        )
        if not has_flag: continue
        if fn.uses({'x16', 'x17'}):
            raise MatchError(f'frame ratio at {start:#x} uses x16/x17')
        if not _s0_dead_after(fn, (idx + 1) * 4):
            raise MatchError(f'frame ratio at {start:#x}+{idx * 4:#x} reads s0 after fdiv')
        hits.append((start, idx * 4))
    if len(hits) != 1:
        raise MatchError(f'{len(hits)} frame-ratio functions match (need exactly one)')
    return hits[0]


def _locate_drs(module):
    """Locate the dynamic-resolution leaf level function and its unique twice-calling update function."""
    hits = []
    for start, end in module.functions.items():
        if end - start < 0x100 or end - start > 0x600: continue
        if struct.unpack_from('<I', module.image, start)[0] != 0xbd407c01: continue   # ldr s1, [x0, #0x7c]
        fn = Function(module, start, [])
        ws = fn.words
        if any((w & 0xfc000000) == 0x94000000 for w in ws) or 0xd65f03c0 not in ws: continue   # must be a leaf returning via ret
        if not (any((w & 0xffffffe0) == 0xbd401000 for w in ws)      # ldr s?, [x0, #0x10] (threshold)
                and any((w & 0xffffffe0) == 0xb941a000 for w in ws)  # ldr w?, [x0, #0x1a0] (level count)
                and any((w & 0xffffffe0) == 0xbd40a800 for w in ws)):
            continue
        callers = _callers_of(module, start)
        if len(callers) != 1: continue
        (du_start, call_offs), = callers.items()
        if len(call_offs) != 2: continue
        du = Function(module, du_start, [])
        du_ws = du.words
        # Controller this saved from x0 into a callee-saved register xR (mov xR, x0)
        this_regs = [w & 31 for w in du_ws[:24] if (w & 0xffffffe0) == 0xaa0003e0 and 19 <= (w & 31) <= 28]
        ok = any(
            any((w & 0xffffffe0) == (0xbd000800 | (r << 5)) for w in du_ws)       # str s?, [xR, #0x8] (load)
            and any((w & 0xffffffe0) == (0xbd001000 | (r << 5)) for w in du_ws)   # str s?, [xR, #0x10] (threshold)
            and any((w & 0xffffffe0) == (0xb9417400 | (r << 5)) for w in du_ws)   # ldr w?, [xR, #0x174] (level)
            and any((w & 0xffffffe0) == (0xb9017400 | (r << 5)) for w in du_ws)   # str w?, [xR, #0x174]
            for r in this_regs
        )
        if ok: hits.append((start, du_start))
    if len(hits) != 1:
        raise MatchError(f'{len(hits)} dynamic-resolution pairs match (need exactly one)')
    return hits[0]


def _locate_render_scale(module, du_start):
    """Locate the view-size update calling drs_update, its status ubfx and its final scale store [xR, #field]."""
    callers = _callers_of(module, du_start)
    if len(callers) != 1:
        raise MatchError(f'{len(callers)} callers of dynamic-resolution update {du_start:#x} (need exactly one)')
    (rs_start, call_offs), = callers.items()
    if len(call_offs) != 1:
        raise MatchError(f'render-scale function {rs_start:#x} calls dynamic-resolution update {len(call_offs)} times (need 1)')
    fn = Function(module, rs_start, [])
    ws = fn.words
    status_idx = call_offs[0] // 4 + 1
    if status_idx >= len(ws) or ws[status_idx] != 0xd3609c08:   # ubfx x8, x0, #32, #8
        raise MatchError(f'render-scale function {rs_start:#x} lacks ubfx x8,x0,#32,#8 after update call')
    hi = min(len(ws), status_idx + 0x28)
    win = ws[status_idx + 1:hi]
    if 0x1e2c1000 not in win or 0x1e2d1001 not in win or 0x1e270000 not in win:   # 0.5f, 0.75f, fmov s0, w0
        raise MatchError(f'render-scale function {rs_start:#x} lacks expected scale constants after status')
    stores = []
    for i in range(status_idx + 5, hi):
        w0, w1, w2, w3, w4 = ws[i - 4], ws[i - 3], ws[i - 2], ws[i - 1], ws[i]
        if w1 != 0x1e200820 or w3 != 0x1e211800: continue               # fmul s0, s1, s0; fdiv s0, s0, s1
        if (w0 & 0xffc0001f) != 0xbd400001 or (w2 & 0xffc0001f) != 0xbd400001: continue   # ldr s1, [xR, #a/#b]
        reg = (w0 >> 5) & 31
        if not 19 <= reg <= 28 or ((w2 >> 5) & 31) != reg: continue
        if (w4 & 0xffc003ff) != (0xbd000000 | (reg << 5)): continue     # str s0, [xR, #field]
        field = ((w4 >> 10) & 0xfff) * 4
        if field < 0x4000: stores.append((i * 4, reg, field))
    if len(stores) != 1:
        raise MatchError(f'render-scale function {rs_start:#x} has {len(stores)} scale stores (need 1)')
    store_off, reg, field = stores[0]
    status_off, store_idx = status_idx * 4, store_off // 4
    for i, w in enumerate(ws):
        if status_idx <= i < store_idx:
            continue
        br = _relative(w)
        if br and status_off < i * 4 + br[1] <= store_off:
            raise MatchError(f'render-scale function {rs_start:#x} enters status..store window at +{i * 4 + br[1]:#x}')
    base_regs = {f'x{reg}', f'w{reg}'}
    for op in fn._decoded()[status_idx + 1:store_idx]:
        try:
            _, wr = op.regs_access()
        except Exception as e:
            raise MatchError(f'cannot read registers at {op.address:#x}: {e}') from e
        if {op.reg_name(r) for r in wr} & base_regs:
            raise MatchError(f'render-scale function {rs_start:#x}+{op.address - rs_start:#x} overwrites x{reg}')
    if not _s0_dead_after(fn, store_off + 4):
        raise MatchError(f'render-scale function {rs_start:#x}+{store_off:#x} reads s0 after scale store')
    return rs_start, (status_off, store_off, reg, field)


def locate_ocarina(module):
    starts = sorted(module.functions)
    fr_start, fr_off = _locate_frame_ratio(module, starts)
    dl_start, du_start = _locate_drs(module)
    rs_start, rs_info = _locate_render_scale(module, du_start)
    found = {'frame_off': fr_off, 'render_scale': rs_info}
    others = {'dynamic resolution': dl_start, 'dynamic resolution update': du_start, 'render scale': rs_start}
    return fr_start, found, others


# HookLink: the half rate's function (v131072 main+0x650d00), found by its fingerprint as before main's locators; None leaves the half rate out (1.1.3, 1.0.0)
_half_rate_fn = {'size': 0x938, 'fingerprints': ['cf27987b41456695ce0447d7b711f9a4f2d6424d4f3c04744252ca2cfb47dc2c']}
# The register the frame-ratio function holds the framework in at the division (frame_step_at's half-rate test): the base of its ldrb w,[xB,#0x24f] in the 24 words before the
# division, when no word after that load and before the division has xB as its destination register (bits 0-4; stores and compares there make this answer None, never a wrong one)
def _framework_reg(module, start, at):
    words = Function(module, start, []).words; idx = at // 4
    for k in range(max(0, idx - 24), idx):
        w = words[k]
        if (w & 0xfffffc00) != 0x39493c00: continue   # ldrb wF,[xB,#0x24f]
        b = (w >> 5) & 31
        if any((u & 31) == b for u in words[k + 1:idx]): return None
        return b
    return None
def locate_hooklink(module):
    fr_start, found, others = locate_ocarina(module)
    found['fw_reg'] = _framework_reg(module, fr_start, found['frame_off'])
    try: found['half_rate'] = module.locate(_half_rate_fn['size'], _half_rate_fn['fingerprints'])
    except MatchError: found['half_rate'] = None
    return fr_start, found, others


MATCH_FRAME_STEP = {'main': [
    {'name': 'frame ratio from the host\'s step',
     'anchor': 'frame-ratio division and DRS / render-scale call chain',
     'locate': locate_hooklink,
     'others': ('dynamic resolution', 'dynamic resolution update', 'render scale'),
     'stub': frame_step,
     'reviewed': [
         {'frame_off': 0xe4,  'render_scale': (0xce4, 0xd48, 20, 0xe5c), 'half_rate': 0x650d00, 'fw_reg': 21},   # 1.1.1 (v131072)
         {'frame_off': 0x108, 'render_scale': (0xcdc, 0xd40, 20, 0xe5c), 'half_rate': None},   # 1.1.3 (v0)
         {'frame_off': 0x108, 'render_scale': (0xcd4, 0xd38, 20, 0xe54), 'half_rate': None},   # 1.0.0 base
     ]},
]}

# The movie player's pictures per frame. Once a frame the player's update (main+0x3b5ca60 on v131072) adds the frame's time (the time object's +0x18, the frame ratio / 60 s, times
# 60) to a count at +0x8, takes its whole pictures (the movie's rate at the player's +0x324; the title's and the opening's are 60 fps) and advances that many (main+0x3b61ea0 pops them from its
# queue and shows the last), but never more than the player's +0x20 (csel at main+0x3b5cb2c), and the count keeps what was left. The constructor (main+0x3b5cec0) sets +0x20 to
# 1, or to 2 when its last argument is 2 or more (cmp w27, #2; cinc w8, w28, ge at +0x1c4, w28 = 1), and the queue's size at +0x50 to twice that; the game's one caller passes 1
# (main+0x3b5c55c). So a frame of two vsyncs shows one picture where the movie had two, the picture falls behind for good (the count only grows), and the movie's sound, a stream of
# the sound engine on real time, runs ahead and ends before the picture: at a 30 fps frame step a movie played at exactly 0.500 of its speed (58.00 s of movie in 115.95 s) with
# the count at 1,350 pictures after 45 s. The console holds one vsync a frame in its movies, so the limit never shows there; here the frame step hands the game steps of 2 and 3.
# The cut gives the constructor's own value for 2 (+0x20 = 2, +0x50 = 4), so a frame of two vsyncs shows every second picture and a movie that fell behind catches up at two
# pictures a frame: at the 30 fps frame step 1.000 (95.00 s in 94.97 s).
movie_pictures = 'movie pictures a frame: up to 2, the constructor\'s value for an argument of 2 or more, whatever its caller passes (1)'
# The update's cap, 3. The constructor's limit also sizes the decoder's pipeline: the picture pool is twice it (video-frame-count, registered from a four-slot array at the player's
# +0x168, which the teardown frees slot by slot) and the inputs in flight are as many as it (their buffers two slots at +0x188 and +0x190: main+0x3b5ff30 takes slot 0 for an id of
# 2 or more). So 3 cannot be the limit: with the game's pool of 6 the registration wrote over the two input buffers (the game stopped at the movie's start with a copy to a null
# pointer in sdk), and with the pool kept at 4 the third input reused slot 0 while in flight (a VideoToolbox decode error after 150 pictures of the title movie). The frame step's
# largest hold is 3 vsyncs, and with a cap of 2 each such frame left the picture one behind for as long as the step stayed at 2. The update reads the limit only for its cap
# (ldr w9, [x0, #0x20] at +0xc0, before the csel); the cut puts 3 there and leaves the limit, the pool and the inputs at the constructor's 2. The advance pops up to that many from
# its own queue and stops when the queue is empty, so a frame takes a third picture only when the decoder has one.
movie_cap = 'movie update cap: 3 pictures a frame, the frame step\'s largest hold, in place of the limit (2), which also sizes the decoder pipeline'
# The movie's frame, which its event follows. The event that plays a movie (its update main+0x3b3e9a0 on v131072) reads the movie's frame (its vtable's +0x78, main+0x3b3ec10: the
# movie object's int at +0x2f8) and moves its timeline up to it when the timeline is behind (main+0x122d520), then measures the movie's sound stream against it (main+0x3b3ea50).
# The opening's timeline carries its subtitles, the narrator's voice lines (EventFlowMsg/Dm_Kokiri_0000, played with them), its rumble and the title logo
# (EventOpenOpeningTitle). The movie's draw (main+0x3b5c710, and main+0x3b5c870 for its first draw) adds 1 to that frame each frame a picture is on screen (ldr, add #1,
# str at +0xb4 and +0x98), so the frame counts frames drawn, not pictures shown: the same while the player takes one picture a frame, half of them when it takes two. With the
# cut above, a frame of two vsyncs showed the picture in real time but the subtitles and voice at half speed, and the logo, due after the movie's end, never showed. The cut
# sets the frame to the pictures the player has taken (the player's +0xc: its update adds what it advances each frame; reset when a movie starts, as +0x2f8 is), so the
# timeline follows the picture whatever the frame takes. The player is the object at +0x10, already read by both draws (main+0x3b5ce80 on it) just before.
movie_frame = 'movie frame: the pictures the player has taken (its +0xc), not 1 more for each frame drawn'


_flag_writers = frozenset((
    'cmp', 'cmn', 'tst', 'fcmp', 'fcmpe', 'ccmp', 'ccmn', 'msr',
    'adds', 'subs', 'ands', 'bics', 'adcs', 'sbcs', 'bl', 'blr',
))


def _find_unique_cstr(img, te, text):
    needle = text + b'\0'
    hits, pos = [], te
    while True:
        i = img.find(needle, pos)
        if i < 0: break
        if i == te or img[i - 1] == 0: hits.append(i)
        pos = i + 1
    if len(hits) != 1:
        raise MatchError(f'expected 1 {text.decode("ascii")!r} string, found {len(hits)}')
    return hits[0]


def _str_ref_fns(module, starts, target_va):
    ws = module.text
    page, lo = target_va & ~0xfff, target_va & 0xfff
    fns = set()
    for i, w in enumerate(ws):
        pc = i * 4
        if (w & 0x9f000000) == 0x10000000:   # adr xD, target_va
            imm = _signed(((w >> 5) & 0x7ffff) << 2 | ((w >> 29) & 3), 21)
            if pc + imm == target_va and (fn := _enclosing_fn(starts, module.functions, pc)) is not None:
                fns.add(fn)
        elif (w & 0x9f000000) == 0x90000000:   # adrp xD, page; ... add x*, xD, #lo
            imm = _signed(((w >> 5) & 0x7ffff) << 2 | ((w >> 29) & 3), 21)
            if (pc & ~0xfff) + (imm << 12) == page:
                rd = w & 31
                for j in range(i + 1, min(i + 9, len(ws))):
                    u = ws[j]
                    if (u & 0xfffffc00) == (0x91000000 | (lo << 10)) and ((u >> 5) & 31) == rd:
                        if (fn := _enclosing_fn(starts, module.functions, pc)) is not None:
                            fns.add(fn)
                        break
                    if _relative(u) or u in (0xd65f03c0, 0xd65f0bff, 0xd65f0fff):
                        break
    return fns


def _locate_movie_pictures(module):
    """Locate the movie player constructor's 1-vs-2 picture-limit cinc structurally."""
    starts = sorted(module.functions)
    mm = _find_unique_cstr(module.image, module.text_end, b'MultimediaHeap')
    mt = _find_unique_cstr(module.image, module.text_end, b'MovieOperateThread')
    cands = sorted(_str_ref_fns(module, starts, mm) & _str_ref_fns(module, starts, mt))
    if len(cands) != 1:
        raise MatchError(f'expected 1 movie player constructor referencing MultimediaHeap/MovieOperateThread, found {len(cands)}')
    s = cands[0]
    fn = Function(module, s, [])
    ws, ops, targets = fn.words, fn._decoded(), fn.branch_targets()
    hits = []
    for i, w in enumerate(ws):
        if (w & 0xffe0fc00) != 0x1a80b400: continue   # cinc wD, wOne, ge
        r_d, r_n, r_m = w & 31, (w >> 5) & 31, (w >> 16) & 31
        if r_n != r_m or r_d == 31 or r_n == 31: continue
        # Preceding straight-line cmp wArg, #2 with no intervening branch, target, flag write, or wOne clobber.
        cmp_i = None
        for j in range(i - 1, max(-1, i - 14), -1):
            if s + (j + 1) * 4 in targets: break
            u = ws[j]
            if (u & 0xfffffc1f) == 0x7100081f:   # cmp wArg, #2
                cmp_i = j; break
            op = ops[j]
            if _relative(u) or op.mnemonic in _flag_writers or op.mnemonic in ('br', 'ret', 'retaa', 'retab'):
                break
            _, wr = op.regs_access()
            if {f'w{r_n}', f'x{r_n}', 'nzcv'} & {op.reg_name(r) for r in wr}:
                break
        if cmp_i is None: continue
        if not any(ws[k] in (0x52800020 | r_n, 0x320003e0 | r_n) for k in range(cmp_i)):
            continue
        # Follow straight-line: str wD, [xSelf, #0x20]; lsl wD2, wD, #1; stp wD2, w16, [xSelf, #0x50] (with w16 == #0x10).
        str_i = lsl_i = stp_i = None
        r_self = r_d2 = r_16 = None
        bad = False
        for j in range(i + 1, min(len(ws), i + 12)):
            if s + j * 4 in targets: break
            u = ws[j]
            if str_i is None and (u & 0xfffffc1f) == (0xb9002000 | r_d):
                rs = (u >> 5) & 31
                if 19 <= rs <= 28 and rs != r_d:
                    str_i, r_self = j, rs
                    continue
            elif str_i is not None and lsl_i is None and (u & 0xffffffe0) == (0x531f7800 | (r_d << 5)):
                cand_d2 = u & 31
                if cand_d2 != r_self:
                    lsl_i, r_d2 = j, cand_d2
                    continue
            elif lsl_i is not None and (u & 0xffff83ff) == (0x290a0000 | (r_self << 5) | r_d2):
                cand_16 = (u >> 10) & 31
                if cand_16 != r_self:
                    stp_i, r_16 = j, cand_16
                    break
            op = ops[j]
            if _relative(u) or op.mnemonic in ('bl', 'br', 'blr', 'ret', 'retaa', 'retab'):
                bad = True; break
            _, wr = op.regs_access()
            wset = {op.reg_name(r) for r in wr}
            if str_i is None and ({f'w{r_d}', f'x{r_d}'} & wset):
                bad = True; break
            if str_i is not None and ({f'w{r_self}', f'x{r_self}'} & wset):
                bad = True; break
            if str_i is not None and lsl_i is None and ({f'w{r_d}', f'x{r_d}'} & wset):
                bad = True; break
            if lsl_i is not None and ({f'w{r_d2}', f'x{r_d2}'} & wset):
                bad = True; break
        if bad or stp_i is None: continue
        mov16 = [k for k in range(max(0, cmp_i - 8), stp_i) if ws[k] in (0x52800200 | r_16, 0x321c03e0 | r_16)]
        if not mov16: continue
        if any({f'w{r_16}', f'x{r_16}'} & {ops[k].reg_name(r) for r in ops[k].regs_access()[1]} for k in range(mov16[-1] + 1, stp_i)):
            continue
        hits.append((i * 4, w, r_d))
    if len(hits) != 1:
        raise MatchError(f'expected 1 movie player limit cinc in {s:#x}, found {len(hits)}')
    off, old_w, r_d = hits[0]
    old_hex = struct.pack('<I', old_w).hex()
    new_hex = struct.pack('<I', 0x52800040 | r_d).hex()   # mov w<r_d>, #2
    why = f'{movie_pictures} (cinc w{r_d}, w{(old_w >> 5) & 31}, ge → mov w{r_d}, #2)'
    return s, [(off, old_hex, new_hex, why)]


def _locate_movie_cap(module):
    """Locate the movie player update's +0x20 cap load before its min(pictures, cap) clamp structurally."""
    starts = sorted(module.functions)
    ws = module.text
    hits = []
    for k, w in enumerate(ws):
        if (w & 0xfffffc00) != 0xb9402000: continue   # ldr wCap, [xPlayer, #0x20]
        r_cap, r_pl = w & 31, (w >> 5) & 31
        if r_cap == 31 or r_pl == 31 or r_cap == r_pl: continue
        if k < 4 or k + 12 >= len(ws): continue
        w_csinc, w_cmp, w_csel = ws[k + 1], ws[k + 2], ws[k + 3]
        if (w_csinc & 0xfffffc00) != 0x1a9f1400: continue   # csinc wPics, wPics, wzr, ne
        r_pics = w_csinc & 31
        if ((w_csinc >> 5) & 31) != r_pics or r_pics == r_cap: continue
        if w_cmp != (0x6b00001f | (r_cap << 16) | (r_pics << 5)): continue   # cmp wPics, wCap
        if (w_csel & 0xffffffe0) != (0x1a80b000 | (r_cap << 16) | (r_pics << 5)): continue   # csel wAdv, wPics, wCap, lt
        r_adv = w_csel & 31
        w_m3, w_m2, w_m1 = ws[k - 3], ws[k - 2], ws[k - 1]
        if (w_m3 & 0xfffffc00) != 0xb9400c00: continue   # ldr wTmp, [xSelf, #0xc]
        r_tmp, r_self = w_m3 & 31, (w_m3 >> 5) & 31
        if not (19 <= r_self <= 28): continue
        if (w_m2 & 0xffe0fc00) != 0x2a000000: continue   # orr wOrr, wPics, wTmp
        r_orr = w_m2 & 31
        if {(w_m2 >> 5) & 31, (w_m2 >> 16) & 31} != {r_pics, r_tmp}: continue
        if w_m1 != (0x7100001f | (r_orr << 5)): continue   # cmp wOrr, #0
        s = _enclosing_fn(starts, module.functions, k * 4)
        if s is None or (k + 4) * 4 > module.functions[s]: continue
        fn = Function(module, s, [])
        fws, targets = fn.words, fn.branch_targets()
        rel_k = k - s // 4
        if any(s + (rel_k + d) * 4 in targets for d in (0, 1, 2, 3)):
            continue
        # Verify movie fps load ([xPlayer, #0x324]), 60.0f constant, accumulator store ([xSelf, #8]),
        # post-clamp bl + taken counter increment ([xSelf, #0xc] += wAdv), and wCap dead after csel.
        has_fps = any((u & 0xffffffe0) == (0xbd432400 | (r_pl << 5)) for u in fws)
        has_60 = any((u & 0xffffffe0) == 0x52a84e00 for u in fws)
        has_acc = any((u & 0xffffffe0) == (0xbd000800 | (r_self << 5)) for u in fws)
        has_inc = any(
            (fws[j] & 0xffffffe0) == (0xb9400c00 | (r_self << 5))
            and j + 2 < len(fws)
            and fws[j + 1] == (0x0b000000 | (r_adv << 16) | ((fws[j] & 31) << 5) | (fws[j] & 31))
            and fws[j + 2] == (0xb9000c00 | (r_self << 5) | (fws[j] & 31))
            and any((fws[b] & 0xfc000000) == 0x94000000 for b in range(rel_k + 4, j))
            for j in range(rel_k + 5, min(len(fws) - 2, rel_k + 20))
        )
        if not (has_fps and has_60 and has_acc and has_inc): continue
        if not _reg_dead_after(fn, (rel_k + 4) * 4, {f'w{r_cap}', f'x{r_cap}'}, kill_on_bl=r_cap < 19):
            continue
        hits.append((s, rel_k * 4, w, r_cap, r_pl))
    if len(hits) != 1:
        raise MatchError(f'expected 1 movie player update cap site, found {len(hits)}')
    s, off, old_w, r_cap, r_pl = hits[0]
    old_hex = struct.pack('<I', old_w).hex()
    new_hex = struct.pack('<I', 0x52800060 | r_cap).hex()   # mov w<r_cap>, #3
    why = f'{movie_cap} (ldr w{r_cap}, [x{r_pl}, #0x20] → mov w{r_cap}, #3)'
    return s, [(off, old_hex, new_hex, why)]


def _locate_movie_frame(module):
    """Locate both movie draw functions' +0x2f8 frame increments (immune to callee-hash drift across updates)."""
    starts = sorted(module.functions)
    ws = module.text
    hits = []
    for add_addr in _find_word(module.image, module.text_end, 0x11000508):   # add w8, w8, #1
        k = add_addr // 4
        if k < 6 or k + 1 >= len(ws): continue
        ldr_w, str_w = ws[k - 1], ws[k + 1]
        if (ldr_w & 0xfffffc1f) != 0xb942f808: continue   # ldr w8, [xR, #0x2f8]
        reg = (ldr_w >> 5) & 31
        if not 19 <= reg <= 28 or str_w != (0xb902f808 | (reg << 5)): continue   # str w8, [xR, #0x2f8]
        # Directly preceded by: ldr x0, [xR, #0x10]; bl <helper>; tbz w0, #0, ...; mov w8, #1; strb w8, [xR, #0x29]
        if (ws[k - 6] != (0xf9400800 | (reg << 5))
                or (ws[k - 5] & 0xfc000000) != 0x94000000
                or (ws[k - 4] & 0xfff8001f) != 0x36000000
                or ws[k - 3] != 0x52800028
                or ws[k - 2] != (0x3900a408 | (reg << 5))):
            continue
        start = _enclosing_fn(starts, module.functions, add_addr)
        if start is None or add_addr - start < 24 or add_addr + 8 > module.functions[start]: continue
        idx = (add_addr - start) // 4
        helper = add_addr - 20 + _signed(ws[k - 5] & 0x3ffffff, 26) * 4
        old_hex = struct.pack('<II', ldr_w, 0x11000508).hex()
        new_hex = struct.pack('<II', 0xf9400808 | (reg << 5), 0xb9400d08).hex()   # ldr x8, [xR, #0x10]; ldr w8, [x8, #0xc]
        why = f'{movie_frame} (ldr w8, [x{reg}, #0x2f8]; add w8, w8, #1 → ldr x8, [x{reg}, #0x10]; ldr w8, [x8, #0xc])'
        hits.append((start, helper, ((idx - 1) * 4, old_hex, new_hex, why)))
    if len(hits) != 2 or hits[0][1] != hits[1][1] or hits[0][0] == hits[1][0]:
        raise MatchError(f'{len(hits)} movie draw frame-increment sites match (need 2 distinct draws sharing their player query)')
    return [(s, [cut]) for s, _, cut in sorted(hits)]


MATCH_CUTS = {'main': [
    {'name': movie_pictures, 'locate': _locate_movie_pictures},
    {'name': movie_cap, 'locate': _locate_movie_cap},
    {'name': movie_frame, 'locate': _locate_movie_frame},
]}

# HookLink X3: nxnative main's movie cuts above (MATCH_CUTS: up to 2-3 pictures a frame, the frame counted in pictures) now apply beside the half rate. Before them:
# Movie pictures: no cut. The movies are AV1 at 60 pictures a second (Event/Movie/*.webm, no sound track: the opening's Dm_Kokiri_0000 is 9,254 pictures, 154.2 s), and the
# player takes one picture a calc (main+0x3b5ca60 clamps to its limit at +0x20, 1 + (the creation argument >= 2) at main+0x3b5d084; the game passes 1). A cut that made the
# limit 2 (cinc w8,w28,ge → add w8,w28,#1) kept the picture's time at 33 fps on an iPhone (9,254 pictures in about 156 s, against 262 s) and left the subtitles behind it, which
# count calcs as the player did: worse to watch than a movie that is slow as a whole. The half rate above keeps both in step
BINDING = [
    {'what': 'wide view: output and render widths from the state page', 'now': 'build', 'goal': 'game', 'purpose': 'rendering',
     'why': "the game's own size constants, at fixed addresses of v131072; a function-matched rule could carry them over the game's updates",
     'via': "MATCH_FRAME_STEP's frame-ratio stub, only where that function is v131072's main+0x6e6be0 (HookLink: no build-keyed table)"},
    {'what': 'half rate request: the game\'s own flag or the host\'s ask', 'now': 'game', 'goal': 'game', 'purpose': 'frame rate',
     'why': "the game's own half-rate request, found by its function's fingerprint on any build that keeps the function; switchable (DM_FPS_HALF_RATE)",
     'checked': 'v131072 main: one function with this fingerprint, the site, the request byte and the frame function that acts on it read by disassembly (2026-11-09)'},
    {'what': 'movie pictures a frame: up to 2', 'now': 'game', 'goal': 'game', 'purpose': 'frame rate',
     'why': "the game's own movie player constructor, located structurally via its MultimediaHeap/MovieOperateThread string references and +0x20/+0x50 limit-and-queue setup so updates that reorder code, reallocate registers, or change callees still match; Breath of the Wild's and Tears of the Kingdom's movies go through subsdk0's movie::Decoder, not a player in main",
     'checked': 'v131072 (1.1.1) main: structural locator matches main+0x3b5cec0 +0x1c4 byte-identically to the former fingerprint and matches 0/40 other Switch 1/2 mains on the drive (2026-12-16); 1.0.0 (main+0x3aff870) and 1.1.3 (main+0x3b3e800) had the same constructor body and limit cut; the opening movie timed at a 30 fps frame step without and with the cut (2026-11-12, 1.1.3 2026-12-12)'},
    {'what': 'movie update cap: 3 pictures a frame', 'now': 'game', 'goal': 'game', 'purpose': 'frame rate',
     'why': "the game's own movie player update, located structurally via its +0x324 fps division, +0x20 cap load, min(pictures, cap) clamp, and +0xc advance increment with post-csel register-liveness verification so updates still match; it goes with the player's two-picture cut and has no wider binding",
     'checked': 'v131072 (1.1.1) main: structural locator matches main+0x3b5ca60 +0xc0 byte-identically to the former fingerprint and matches 0/40 other Switch 1/2 mains on the drive (2026-12-16); 1.0.0 (main+0x3aff410) and 1.1.3 (main+0x3b3e3a0) had the same update body and cap cut; the opening with frames forced to three vsyncs at cap 2, limit 3 with pool 4 (decode error) and cap 3 (2026-11-16, 1.1.3 2026-12-12)'},
    {'what': 'movie frame: the pictures the player has taken', 'now': 'game', 'goal': 'game', 'purpose': 'frame rate',
     'why': "the game's own movie draw functions, located structurally by their shared player-query call and +0x2f8 increment so updates that change callees or layout still match; it is the counter the same game's player keeps, so it goes with the player's two-picture cut and has no wider binding",
     'checked': '1.0.0 and v131072 mains: structural locator matches both draws uniquely (1.0.0 main+0x3aff0c0/+0x3aff220, 1.1.1 main+0x3b5c710/+0x3b5c870, byte-identical on 1.1.1); 1.1.3 draws verified in PR #4018 (main+0x3b3e050/+0x3b3e1b0, same normalized body and cuts); structural match on 1.1.3 pending retest'},
    {'what': 'frame ratio from the host\'s step', 'now': 'game', 'goal': 'game', 'purpose': 'frame rate',
     'why': "the game's own frame-ratio division, located structurally by its 30/60 fcsel+fdiv pattern with x16/x17 and forward s0-liveness checks so updates that reorder code or globals still match",
     'checked': '1.0.0 and v131072 mains: structural locator matches uniquely (1.0.0 main+0x6b5900 +0x108, 1.1.1 main+0x6e6be0 +0xe4, byte-identical on 1.1.1); 1.1.3 main+0x6a3f30 +0x108 verified in PR #4018 (2026-12-12), structural match on 1.1.3 pending retest; stub in ticks of 1/120 s run natively in test_frame_ratio_stub.py'},
    {'what': 'dynamic resolution: full size, or a climb on the load measured at each level', 'now': 'game', 'goal': 'game', 'purpose': 'rendering',
     'why': "the game's own dynamic-resolution leaf level function and its unique twice-calling update, located structurally with controller-field (+0x8, +0x10, +0x174, +0x1a0) checks so updates still match; switchable (DM_DYNAMIC_RESOLUTION)",
     'checked': '1.0.0 and v131072 mains: structural locator matches uniquely (1.0.0 main+0x7e8920/0x7e7de0, 1.1.1 main+0x8065e0/0x805aa0, byte-identical on 1.1.1); 1.1.3 main+0x7e27c0/0x7e1c80 verified in PR #4018, structural match on 1.1.3 pending retest; 30 fps threshold scaling checked in test_ocarina_drs.py and in play on M2 Air (PR #1954)'},
    {'what': 'render scale: the 3D views at a fraction of the game\'s own size (DM_RENDER_SCALE)', 'now': 'game', 'goal': 'game', 'purpose': 'rendering',
     'why': "the game's own view-size update (unique caller of the dynamic-resolution update), located structurally with its status ubfx, final scale store register/offset and forward s0-liveness verified so site shifts and field-offset changes survive updates",
     'checked': '1.0.0 and v131072 mains: structural locator matches uniquely (1.0.0 main+0x317be20 +0xcd4/+0xd38 [x20,#0xe54], 1.1.1 main+0x31d3200 +0xce4/+0xd48 [x20,#0xe5c], byte-identical on 1.1.1); 1.1.3 main+0x31a72a0 +0xcdc/+0xd40 [x20,#0xe5c] verified in PR #4018, structural match on 1.1.3 pending retest; stubs executed on ARM64 in test_ocarina_drs.py'},
]
