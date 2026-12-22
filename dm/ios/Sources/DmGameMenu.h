// The in-game menu: GameMenu.swift builds it, and the gamepad's menu button opens it (DmGamepad.m). It holds the controller layout and the launcher
// settings the running game takes at once (front_ios.m dm_setting_live); the other settings stay on the settings screen before the game starts.
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
void *dm_game_menu(void);   // GameMenu.swift: a retained UIMenu, rebuilt each time it opens
void front_screenshot_take(void);   // front_ios.m: clean async screenshot of the next presented frame → Photos (fallback: DM_ALBUM_DIR / Documents/album)
void front_ios_quit(void);   // front_ios.m: clean in-game quit (delivers ExitRequest while the game holds the exit lock, flushes cloud saves, then shuts down)
int dm_pad_layout(void);   // DmGamepad.m: 0 = 2D, 1 = 3D, 2 = Tap, 3 = Native, 4 = Custom (the player's own places and sizes on Native)
bool dm_pad_layout_offered(int layout);   // Tap only in handheld mode
void dm_pad_custom_edit(void);   // DmGamepad.m: the Custom layout's edit mode (drag to move, Smaller / Bigger, Reset, Done)
void dm_pad_layout_set(int layout);   // releases every touch first, and is saved for the next start
void dm_gamepad_touch_feedback(bool on);   // DM_TOUCH_HAPTICS
bool dm_setting_live(const char *env, const char *value);   // front_ios.m: value NULL asks whether the running game takes env at once; otherwise applies it
#ifdef __cplusplus
}
#endif
