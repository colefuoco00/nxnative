// HookLink: the launcher's Frame rate mode (DM_FRAME_MODE), one choice that sets the switches a mode needs before the host reads them. Called by the front end once the
// launcher's choices are in the environment (front_ios.m startGame). 0 or unset: the app's own settings, as HookLink 1.7 ran (60 fps, frames shown as they come).
//   1  30 fps, steady: the 30 fps cap held, one calc a drawn frame (no payback steps), present snapshots (cheemu21's V17; Tyuv97G's iPhone 17 Pro runs). The measured frame time counts
//      once frames average 1.1 times the hold (nvn_fdelta_next): off, as before, any place that ran under 30 fps and every hitch played in slow motion (an iPhone 17 Pro, issue 1375's kind)
//   2  30 fps + frame generation: mode 1 with MetalFX's interpolated frame between presents, shown at 60 (cheemu21's X9)
//   3  60 fps + frame generation: 60 fps with an interpolated frame between presents on a 120 Hz screen (nvn_mtl.m link_sync); a 60 Hz screen shows plain 60
//   4  40 fps (HookLink X4): the cap held at 40, each frame three ticks of a 120 Hz screen (25 ms; nxnative main's FRAME_STEP_120); a 60 Hz screen or Low Power Mode holds 30 (hle_nvn.c). With present
//      snapshots as mode 1: without them the game's CPU work waits for the screen to let go of its texture and runs after the GPU's instead of beside it, which 25 ms has no room for
// A mode is the player's explicit choice, so it replaces what an env file set for these switches, and says so in the log.
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static inline void dm_frame_mode_apply(void) {
    // HookLink 1.8.5: HookLink's iPhone preset fixed DM_RT_COMP=12 (the game thread's real-time computation) since 0.1, a value for 60 fps. With 30 fps it overran
    // its declaration on most frames and iOS stalled the thread (every frame late in a 1.8 log); measured (auto) it held 30. An app older than 1.8.5 still packs
    // that preset, so its 12 is taken as auto here; another value, or 12 asked for with DM_RT_COMP_FIXED=1, stays
    { const char *rc = getenv("DM_RT_COMP"), *fx = getenv("DM_RT_COMP_FIXED");
      if (rc && !strcmp(rc, "12") && !(fx && atoi(fx))) { setenv("DM_RT_COMP", "auto", 1); fprintf(stderr, "frame rate mode: DM_RT_COMP=auto replaces the preset's fixed 12 ms (HookLink 1.8.5)\n"); } }
    const char *e = getenv("DM_FRAME_MODE"); int m = e ? atoi(e) : 0;
    if (m < 1 || m > 4) return;
    static const char *const names[5] = { "", "30 fps, steady", "30 fps + frame generation (shown at 60)", "60 fps + frame generation (shown at 120)", "40 fps (a 120 Hz screen)" };
    static const char *const set[5][7][2] = {
        {{0}},
        {{"DM_FPS_TARGET", "30"}, {"DM_FPS_HOLD", "on"}, {"DM_FPS_PAYBACK", "off"}, {"DM_FRAME_DELTA", "1"}, {"DM_PRESENT_SNAP", "2"}, {"DM_FRAMEGEN", "0"}, {0}},
        {{"DM_FPS_TARGET", "30"}, {"DM_FPS_HOLD", "on"}, {"DM_FPS_PAYBACK", "off"}, {"DM_FRAME_DELTA", "1"}, {"DM_PRESENT_SNAP", "3"}, {"DM_FRAMEGEN", "1"}, {0}},
        {{"DM_FPS_TARGET", "60"}, {"DM_PRESENT_SNAP", "3"}, {"DM_FRAMEGEN", "1"}, {0}},
        {{"DM_FPS_TARGET", "40"}, {"DM_FPS_HOLD", "on"}, {"DM_PRESENT_SNAP", "2"}, {"DM_FRAMEGEN", "0"}, {0}},
    };
    fprintf(stderr, "frame rate mode %d: %s (DM_FRAME_MODE)\n", m, names[m]);
    for (int i = 0; i < 7 && set[m][i][0]; i++) {
        const char *was = getenv(set[m][i][0]);
        if (was && strcmp(was, set[m][i][1])) fprintf(stderr, "frame rate mode: %s=%s replaces %s\n", set[m][i][0], set[m][i][1], was);
        setenv(set[m][i][0], set[m][i][1], 1);
    }
}
