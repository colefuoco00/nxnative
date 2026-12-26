// Virtual gamepad (Nintendo button positions, or Xbox / PlayStation with DM_PAD_AB=xbox) + physical controllers and keyboards (GameController), handed to the host through dm_input_set and dm_pad_set_player (hle_hid.c, bit layout in dm_input.h).
//   Two layouts, three in handheld mode, picked in the in-game menu (GameMenu.swift); the choice is kept in NSUserDefaults (each game is its own app, so per game); the first launch uses the game profile's pad_layout (DM_GAME_PAD_LAYOUT).
//   The menu button starts at the top centre and can be dragged within the safe area (saved per game; dropping near top centre snaps back to default). DM_MENU_BUTTON selects its idle behaviour (startup-only):
//     dim (default) dims to 25% after three idle seconds and brightens when touched; fade hides to 0% after three idle seconds until any touch reveals it (without opening the menu); off hides it completely.
//   The menu button stays while a physical controller is connected, so the menu is there in every layout and with every controller.
//   Native (native, layout 3): a mobile game's layout in very transparent glass, after the mock-up the player chose: a floating left stick (a thumb on the left half holds it,
//     centred where it lands, or on the drawn ring), the camera (right stick) on any touch of the right half no key takes, and round icon keys, in the colour theme, whose button letter sits in a small
//     chip (round for A B X Y + −, square for the shoulders R and ZL): Y a sword, A an action, B back, R a shield, ZL Navi, ZR an item, X a jump (two up arrows), + a menu, − a map; the menu button (…) at the top right.
//     A small D-pad above the stick, L above ZL (HookLink X3). No L3 or R3 (the 3D layout has them). Drawn with shape and gradient layers only (no live blur), so it costs the GPU nothing over the picture.
//   Tap (touch): no control but the menu button, every other touch goes to the game's local touch viewport; offered only while the game is in handheld mode, the only one in which it reads the touch screen (Balatro, played by touch).
//   2D (simple): top corners ZL above L (one column), ZR above R likewise, teardrops with the tip toward the screen corner; − and + side by side at the top centre; the left stick in the bottom-left corner (fixed ring, tilt measured from the ring centre, small dead zone);
//     the A (right) B (bottom) X (top) Y (left) diamond in the bottom-right corner, sliding a finger between keys switches keys; DM_PAD_AB=xbox (the launcher's A/B buttons) puts A at the bottom and B on the right (Xbox / PlayStation). Each bottom corner holds a single control, so it sits close in (reaching halfway into the side safe-area inset).
//   3D (full, Pro Controller style): everything in 2D (left stick and diamond keep their place and size), plus a D-pad (inward of and below the left stick, 8-way), a right stick that is not drawn
//     (a touch landing in the right third of the screen on no control holds it: centred where it lands, the centre dragged along once the finger passes the stick radius) and L3 / R3 (small round keys in the top row, inward of ZL / ZR).
//     Breath of the Wild crouches with L3 and uses the scope with R3; 3D World and Breath of the Wild turn the camera with the right stick.
//   Touch-down ownership: the menu button where it is nearer than a locked key (a view of its own, DmMenuButton), locked keys next (shoulders, − / +, L3 / R3), then whichever of the diamond, the D-pad and the left stick has the smallest distance / grab radius (the left stick's grab circle borders the D-pad),
//     then in 3D the right stick for a touch in the right third.
//   Everything hugs the edges and corners to leave the picture room; controls sit over the picture, one CAShapeLayer each: a press only swaps the fill, a stick only moves its knob, nothing redraws the whole screen.
//   Touches no control takes (in 3D, those outside the right third) go to the game's touch screen when DmLayout assigns a local game viewport (pushGame; Super Mario Galaxy's pointer in handheld mode).
//   The virtual gamepad (all but the menu button) hides while a physical controller is connected, and after a mapped physical keyboard key press until a direct screen touch or keyboard disconnect; unclaimed touches go to the game only when a local game viewport exists. Physical controllers keep every button (D-pad and right stick included) and map by position: bottom = B, right = A, left = Y, top = X (same positions as on a Switch controller); a Nintendo pad maps by its labels (pad_apple.h).
//   Physical keyboards (GCKeyboard) use the Mac key map (front_mac.m): WASD left stick, arrow keys D-pad (with Shift held: right stick), J=A K=B U=X I=Y, F/G stick presses, Q/E/Z/C = L/R/ZL/ZR, Return=+ Tab=−, [ / ] = SL/SR on a single Joy-Con, Space=shake.
//   Each physical controller is a player of its own (local co-op), as on the Mac: the first one connected is player 1, together with the touch gamepad and physical keyboard, the next player 2, and so on up to 8; see "Physical controllers" below.
//   Shaking the phone shakes the controller (DM_BTN_SHAKE: its six-axis sensor, hle_hid.c), whichever controls are in use; see "Shaking the phone" below.
#import <UIKit/UIKit.h>
#import <GameController/GameController.h>
#import <CoreMotion/CoreMotion.h>
#import <CoreText/CoreText.h>
#include <pthread.h>
#include "dm.h"
#include "dm_input.h"
#include "stick_deadzone.h"
#include "front.h"
#include "game_profile.h"
#include "haptics_apple.h"
#include "motion_apple.h"
#include "motion_fusion.h"
#include "pad_apple.h"
#include "pad_slots.h"
#include "input_map.h"
#include "ctrl_prompt.h"
#include "pad_switch2_apple.h"
#include <stdatomic.h>
#import "DmLayout.h"
#import "DmGameMenu.h"

enum { B_A = 0, B_B, B_X, B_Y, B_LS, B_RS, B_L, B_R, B_ZL, B_ZR, B_PLUS, B_MINUS, B_LEFT, B_UP, B_RIGHT, B_DOWN, B_N };
enum { C_NONE = 0, C_STICK, C_DPAD, C_FACE, C_BTN, C_GAME, C_OUTSIDE };   // which control a touch holds; C_GAME: none, the touch goes to the game's touch screen (finger slot << 8); C_OUTSIDE: none, it landed beside the picture and goes to the game once it slides in

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_touch_btn, g_shake_btn, g_kbd_btn;
static int g_kbd_w, g_kbd_a, g_kbd_s, g_kbd_d;
static int g_kbd_rl, g_kbd_ru, g_kbd_rr, g_kbd_rd;   // arrow keys pressed with Shift held: right stick (released as right stick regardless of Shift state)
static int32_t g_touch_lx, g_touch_ly, g_touch_rx, g_touch_ry;
static int32_t axis_pick(int32_t a, int32_t b) { return abs(b) > abs(a) ? b : a; }
static void publish(void) {   // touch gamepad, physical keyboard and shake; the host ORs them with player 1's controller and takes whichever stick is deflected more (hle_hid.c)
    pthread_mutex_lock(&g_mu);
    int32_t klx = (g_kbd_d - g_kbd_a) * DM_STICK_MAX, kly = (g_kbd_w - g_kbd_s) * DM_STICK_MAX;
    int32_t krx = (g_kbd_rr - g_kbd_rl) * DM_STICK_MAX, kry = (g_kbd_ru - g_kbd_rd) * DM_STICK_MAX;
    dm_input_set(g_touch_btn | g_shake_btn | g_kbd_btn,
                 axis_pick(g_touch_lx, klx), axis_pick(g_touch_ly, kly),
                 axis_pick(g_touch_rx, krx), axis_pick(g_touch_ry, kry));
    pthread_mutex_unlock(&g_mu);
}

// ---- Physical keyboard (GCKeyboard, Mac key map from front_mac.m) ----
static uint64_t kbd_button(GCKeyCode code) {
    if (code == GCKeyCodeKeyJ) return DM_BTN_A;
    if (code == GCKeyCodeKeyK) return DM_BTN_B;
    if (code == GCKeyCodeKeyU) return DM_BTN_X;
    if (code == GCKeyCodeKeyI) return DM_BTN_Y;
    if (code == GCKeyCodeKeyF) return DM_BTN_LS;
    if (code == GCKeyCodeKeyG) return DM_BTN_RS;
    if (code == GCKeyCodeKeyQ) return DM_BTN_L;
    if (code == GCKeyCodeKeyE) return DM_BTN_R;
    if (code == GCKeyCodeKeyZ) return DM_BTN_ZL;
    if (code == GCKeyCodeKeyC) return DM_BTN_ZR;
    if (code == GCKeyCodeReturnOrEnter) return DM_BTN_PLUS;
    if (code == GCKeyCodeTab) return DM_BTN_MINUS;
    if (code == GCKeyCodeLeftArrow) return DM_BTN_LEFT;
    if (code == GCKeyCodeUpArrow) return DM_BTN_UP;
    if (code == GCKeyCodeRightArrow) return DM_BTN_RIGHT;
    if (code == GCKeyCodeDownArrow) return DM_BTN_DOWN;
    if (code == GCKeyCodeOpenBracket) return DM_BTN_RSL;
    if (code == GCKeyCodeCloseBracket) return DM_BTN_RSR;
    if (code == GCKeyCodeSpacebar) return DM_BTN_SHAKE;
    return 0;
}
static int *kbd_rstick_axis(GCKeyCode code) {
    if (code == GCKeyCodeLeftArrow) return &g_kbd_rl;
    if (code == GCKeyCodeUpArrow) return &g_kbd_ru;
    if (code == GCKeyCodeRightArrow) return &g_kbd_rr;
    if (code == GCKeyCodeDownArrow) return &g_kbd_rd;
    return NULL;
}
static BOOL kbd_key(GCKeyCode code, BOOL pressed, BOOL shift) {
    int down = pressed ? 1 : 0;
    uint64_t button = kbd_button(code);
    int *rs = kbd_rstick_axis(code);
    pthread_mutex_lock(&g_mu);
    if (code == GCKeyCodeKeyW) g_kbd_w = down;
    else if (code == GCKeyCodeKeyA) g_kbd_a = down;
    else if (code == GCKeyCodeKeyS) g_kbd_s = down;
    else if (code == GCKeyCodeKeyD) g_kbd_d = down;
    else if (rs) {
        // Shift + arrow drives the right stick; releasing an arrow clears both right stick and D-pad so modifier transitions never leave either stuck.
        if (down && shift) { *rs = 1; g_kbd_btn &= ~button; }
        else if (down) { *rs = 0; g_kbd_btn |= button; }
        else { *rs = 0; g_kbd_btn &= ~button; }
    } else if (button) {
        g_kbd_btn = down ? (g_kbd_btn | button) : (g_kbd_btn & ~button);
    } else {
        pthread_mutex_unlock(&g_mu);
        return NO;
    }
    pthread_mutex_unlock(&g_mu);
    publish();
    return YES;
}
static BOOL kbd_clear_locked(void) {
    BOOL had = g_kbd_btn || g_kbd_w || g_kbd_a || g_kbd_s || g_kbd_d || g_kbd_rl || g_kbd_ru || g_kbd_rr || g_kbd_rd;
    g_kbd_btn = 0;
    g_kbd_w = g_kbd_a = g_kbd_s = g_kbd_d = 0;
    g_kbd_rl = g_kbd_ru = g_kbd_rr = g_kbd_rd = 0;
    return had;
}
static void kbd_reset(void) {
    pthread_mutex_lock(&g_mu);
    BOOL had = kbd_clear_locked();
    pthread_mutex_unlock(&g_mu);
    if (had) publish();
}

// ---- Shaking the phone ----
// The accelerometer at 60 Hz (no gyroscope, no permission prompt): gravity is followed by a slow low-pass (about 0.8 s), and a sample whose acceleration beyond it exceeds DM_SHAKE_G
// (1.5 G by default; Documents/env.txt overrides) is a hit. The controller is shaken until 120 ms after the last hit: a flick is one shake (the host finishes it as a whole cycle)
// and shaking on keeps it going. Holding the phone and pressing the screen stays far below the threshold. Each detected shake is logged with its peak
static CMMotionManager *g_motion;
static void motion_start(void) {
    if (g_motion) return;
    g_motion = [CMMotionManager new];
    if (!g_motion.accelerometerAvailable) { LOG("front end: no accelerometer, shaking the phone does nothing"); return; }
    const char *e = getenv("DM_SHAKE_G"); double thr = e && atof(e) > 0 ? atof(e) : 1.5;
    LOG("front end: shaking the phone shakes the controller (threshold %.2f G)", thr);
    g_motion.accelerometerUpdateInterval = 1.0 / 60;
    NSOperationQueue *q = [NSOperationQueue new]; q.maxConcurrentOperationCount = 1;
    __block double gx = 0, gy = 0, gz = 0, last = -1, peak = 0; __block BOOL init = NO;
    [g_motion startAccelerometerUpdatesToQueue:q withHandler:^(CMAccelerometerData *d, NSError *err) {
        (void)err; if (!d) return;
        CMAcceleration a = d.acceleration;
        if (!init) { gx = a.x; gy = a.y; gz = a.z; init = YES; }
        double dx = a.x - gx, dy = a.y - gy, dz = a.z - gz, g = sqrt(dx * dx + dy * dy + dz * dz);
        gx += (a.x - gx) * 0.02; gy += (a.y - gy) * 0.02; gz += (a.z - gz) * 0.02;
        if (g > thr) { if (last < 0) peak = 0; last = d.timestamp; peak = fmax(peak, g); }
        BOOL on = last >= 0 && d.timestamp - last < 0.12;
        if (!on && last >= 0) { LOG("front end: phone shaken (peak %.1f G)", peak); last = -1; }
        uint64_t want = on ? DM_BTN_SHAKE : 0;
        pthread_mutex_lock(&g_mu); BOOL changed = g_shake_btn != want; g_shake_btn = want; pthread_mutex_unlock(&g_mu);
        if (changed) publish();
    }];
}

// ---- The phone's gyro ----
// A controller mounted on the phone (Backbone One, Razer Kishi, GameSir G8) has no motion sensors of its own: the phone in the middle is the console, as a Switch in handheld.
// So the phone's device motion (gyro + accelerometer, CoreMotion's fused gravity and user acceleration, 100 Hz, no permission prompt) drives player 1's six-axis sensor, turned
// into the Switch frame for the screen's orientation (motion_phone_to_switch, motion_fusion.h): x to the right of the picture, y to its top, z toward the player.
// The host keeps phone and controller orientations separately, choosing fresh controller data in auto mode and the phone alone in forced mode.
// DM_PHONE_MOTION: auto (default) while no controller supplies fresh gyro data (a DualSense held apart from the phone uses its own, motion_apple.h), 1 always, 0 never.
// DM_MOTION=0 (all live motion off; the NSP script's --no-motion builds it in) never starts device motion.
// Which frame the samples come in: on iOS 27 and later the pad view (full screen, over the picture) is the motion body (CMMotionManager.deviceMotionBody), so Core Motion delivers
// them in that view's frame for whichever display shows it and however it is turned: x to the right of the picture, y to its top, z toward the player, the Switch frame as it is.
// Before that they come in the hardware frame, turned here by the interface orientation, which holds only where the hardware frame is the screen's portrait frame: not on iPhone
// Duo's inner display, whose picture is a quarter turn from it (up / down and left / right swapped, GitHub issue #569). Open: while the scene is not full screen (Split View on the
// inner display) Core Motion falls back to the hardware frame without saying so, and the samples are then taken as the view's frame
static _Atomic int g_iface_orient = 3;      // UIInterfaceOrientation, updated on layout
static BOOL g_motion_body;                  // samples in the body's frame (iOS 27+)
static void phone_motion_start(UIView *body) {
    const char *e = getenv("DM_MOTION");
    if (e && !atoi(e)) { LOG("front end: motion is off (DM_MOTION=0), the phone's gyro is not used"); return; }
    e = getenv("DM_PHONE_MOTION"); int mode = !e || !strcmp(e, "auto") ? -1 : atoi(e);
    if (!mode) { LOG("front end: the phone's gyro is off (DM_PHONE_MOTION=0)"); return; }
    if (!g_motion.deviceMotionAvailable) { LOG("front end: no device motion, the phone's gyro is not used"); return; }
    LOG("front end: the phone's gyro drives the controller's six-axis sensor %s", mode < 0 ? "while no controller supplies fresh motion" : "always (DM_PHONE_MOTION=1)");
    g_motion.deviceMotionUpdateInterval = 1.0 / 100;
    if (@available(iOS 27.0, *)) { g_motion.deviceMotionBody = body; g_motion_body = YES; LOG("front end: the phone's motion comes in the pad view's frame (deviceMotionBody)"); }
    NSOperationQueue *q = [NSOperationQueue new]; q.maxConcurrentOperationCount = 1;
    [g_motion startDeviceMotionUpdatesToQueue:q withHandler:^(CMDeviceMotion *d, NSError *err) {
        (void)err; if (!d) return;
        float a[3] = {(float)(d.gravity.x + d.userAcceleration.x), (float)(d.gravity.y + d.userAcceleration.y), (float)(d.gravity.z + d.userAcceleration.z)};
        float w[3] = {(float)d.rotationRate.x, (float)d.rotationRate.y, (float)d.rotationRate.z}, as[3], ws[3];
        int o = g_motion_body ? 1 : atomic_load(&g_iface_orient);   // the body's frame is already the picture's: the portrait map, which leaves it as it is
        motion_phone_to_switch(o, a, as); motion_phone_to_switch(o, w, ws);
        dm_motion_set_switch(0, as, ws);
    }];
}

// ---- Layout constants (in u; x measured from the outer edge, the right half mirrors) ----
static const CGFloat
    K_ZL_X = 44, K_ZL_Y = 40, K_ZL_R = 26,          // ZL / ZR: centre from the outer edge and the top, radius
    K_L_X = 44, K_L_Y = 108, K_L_R = 24,            // L / R: same column as ZL / ZR
    K_DROP_TIP = 1.45,                              // teardrop tip distance from the centre (times the radius)
    K_CORNER_IN = 0.5,                              // how far the bottom-corner controls reach into the side safe-area inset (in landscape there is only the rounded screen corner there; the Dynamic Island is mid-edge)
    K_FACE_X = 81, K_PAD_Y = 82,                    // diamond centre from the outer edge; diamond and stick centre from the bottom (B's lower edge about 5 above it)
    K_FACE_GAP = 50, K_FACE_R = 27,                 // diamond: key distance from the centre, key radius
    K_PILL_DX = 52, K_PILL_Y = 22, K_PILL_W = 50, K_PILL_H = 28,   // − / +: centre from the screen's midline (the middle goes to the layout button) and from the top, size
    K_MENU_R = 15,                                  // menu button: top centre, level with − / +; it takes a touch within 1.6 times this (at least 22 points, half of a 44-point target)
    K_STICK_X = 81, K_STICK_R = 77, K_KNOB_R = 30,  // left stick: mirrors the diamond, the ring as large as the whole diamond (key distance + key radius), the knob a little larger than a diamond key
    K_STICK_GRAB = 1.4,                             // how near the ring centre a touch-down grabs a stick (times the ring radius)
    K_FULL = 0.8,                                   // full tilt at this fraction of the ring radius (the knob still travels to the ring edge)
    K_DEAD = 0.1,                                   // stick dead zone (times the ring radius)
    // controls only the 3D layout has
    K_LOW_X = 231, K_LOW_Y = 64,                    // D-pad centre from the outer edge and the bottom (inward of and below the left stick, as on a Pro Controller)
    K_DPAD_R = 48, K_ARM_W = 17, K_ARM_IN = 11,     // D-pad: arm outer edge from the centre, half-width, tip from the centre
    K_DPAD_GRAB = 1.3,                              // D-pad grab radius (times the outer edge)
    K_RSTICK_R = 60,                                // right stick (not drawn): radius around its centre, the touch-down point
    K_RSWIPE = 1.0 / 3,                             // right stick area: this fraction of the screen width from the right edge (not in u)
    K_CLICK_X = 102, K_CLICK_R = 17;                // L3 / R3: centre from the outer edge (level with ZL / ZR), radius
static const NSTimeInterval K_MENU_SHOWN = 3;       // seconds at full opacity before dimming / auto-hiding
static const CGFloat K_MENU_IDLE_ALPHA = 0.25;      // idle opacity in Dimmed mode
typedef NS_ENUM(NSInteger, DmMenuMode) { DmMenuModeDim = 0, DmMenuModeFade = 1, DmMenuModeOff = 2 };
static const int k_btns[] = {B_ZL, B_L, B_ZR, B_R, B_MINUS, B_PLUS, B_LS, B_RS};   // keys locked at touch-down (L3 / R3 only in the 3D layout)
static NSString *const k_layout_key = @"DmPadLayout";   // NSUserDefaults: 0 = 2D, 1 = 3D, 2 = Tap, 3 = Native (DM_GAME_PAD_LAYOUT's numbers)
static NSString *const k_menu_position_key = @"DmMenuPosition";
static NSString *const k_custom_key = @"DmPadCustom";   // NSUserDefaults: 3 numbers a key (x, y, size), B_N + 1 rows, the stick last
static NSString *const k_native_key = @"DmPadNativeOffered";   // a profile that starts in Native switches to it once, over a layout saved before Native existed
// Native layout (in points of an 874 x 402 landscape screen, scaled by gu; x from the corner rectangle's edges, y from its top or bottom): centre, radius
static const int k_nat[] = {B_B, B_A, B_R, B_L, B_ZL, B_ZR, B_X, B_Y, B_PLUS, B_MINUS, B_LEFT, B_UP, B_RIGHT, B_DOWN};   // L since HookLink X3 (a player's report: no L in the mobile layout)
static const CGFloat N_RING_R = 62, N_KNOB_R = 27, N_STICK_X = 120, N_STICK_Y = 105, N_MENU_X = 80, N_TOP_Y = 32, N_TOP_R = 18;
static int g_ab_xbox;   // DM_PAD_AB=xbox: A at the bottom and B on the right (Xbox / PlayStation), not Nintendo's A right / B bottom
int dm_opmode(void);   // hle_oe.c: 0 = handheld

@interface DmGamepad : UIView
- (void)arrange:(DmLayout)layout;
- (BOOL)menuTakes:(CGPoint)p;
- (void)menuOpen:(BOOL)open;
- (BOOL)menuRevealedBy:(UIEvent *)e;
@end
// The menu button: a UIButton whose menu is the in-game menu (UIKit draws it and takes the touches while it is open). Its hit circle is larger than the drawn one, and a key nearer
// to the touch wins (− / + sit beside it), so it asks the pad
@interface DmMenuButton : UIButton
@end
@implementation DmMenuButton
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e { DmGamepad *pad = (DmGamepad *)self.superview; return ![pad menuRevealedBy:e] && [pad menuTakes:[self convertPoint:p toView:pad]]; }
// Keep the gear visible while its menu is presented (UIControl's context menu delegate methods).
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a {
    [super contextMenuInteraction:i willDisplayMenuForConfiguration:c animator:a]; [(DmGamepad *)self.superview menuOpen:YES];
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willEndForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a {
    [super contextMenuInteraction:i willEndForConfiguration:c animator:a]; [(DmGamepad *)self.superview menuOpen:NO];
}
@end
static __weak DmGamepad *g_view;
static __weak DmGamepad *g_kbd_owner;
static void pads_start(void);   // Physical controllers, below
static int cp_handle_key(GCKeyCode code, BOOL pressed);   // Controller applet prompt, below

@implementation DmGamepad {
    NSMapTable<UITouch *, NSNumber *> *_owner;     // touch → control (with the key for C_BTN or the stick for C_STICK, << 8)
    UITouch *_stick[2]; CGPoint _stickNow[2];      // the touch holding each stick and where it is now (0 left, 1 right)
    CGPoint _rCentre;                              // the right stick's centre: where its touch landed, dragged along past K_RSTICK_R
    uint64_t _faceBits, _dpadBits, _btnBits;
    NSMapTable<UITouch *, NSNumber *> *_faceOf;    // which keys each touch on the diamond currently holds
    CAShapeLayer *_key[B_N]; CATextLayer *_label[B_N];   // one layer per key
    CAShapeLayer *_ring, *_knob;                   // the left stick (the right one is not drawn)
    DmMenuButton *_menu;                           // opens the in-game menu (GameMenu.swift)
    DmMenuMode _menuMode;                          // DM_MENU_BUTTON: dim (25% idle), fade (0% until touch), off (hidden)
    BOOL _menuIsOpen, _menuDragging;               // keep the gear visible while it or its menu is in use
    NSTimeInterval _menuRevealedAt;                // timestamp of the touch event that revealed an auto-hidden gear: that touch does not open it
    CGPoint _menuPosition;                         // saved fractions [0, 1] of the safe travel area, independent of drag preview
    BOOL _menuMoved;
    UIImpactFeedbackGenerator *_touchFeedback;       // one short feedback per touch-control press edge
    unsigned _hapticSticks;
    BOOL _stickShown;                              // the left stick was held at the last refresh
    BOOL _full, _tap;                              // the 3D layout / the Tap layout is current
    CALayer *_controls;                            // holds every control layer: hidden while a physical controller is connected or after a mapped keyboard key press until a direct screen touch (the view itself stays, for game touches)
    BOOL _padOff;                                  // virtual controls are hidden (physical controller connected, or hidden by keyboard use): touches go to the game unless a direct touch restores keyboard-hidden controls
    BOOL _padConnected;                            // a physical controller is connected (GameController or Switch 2 Bluetooth)
    BOOL _kbHidden;                                // a mapped physical keyboard key hid the virtual controls until the next direct screen touch or keyboard disconnect
    GCKeyboard *_keyboard;                         // coalesced physical keyboard (GameController)
    NSHashTable<id> *_textEditing;                 // active UITextField / UITextView editors; weak so a deallocated field never sticks editing on
    DmLayout _layout;
    UITouch *_game[16];                            // touches on the game's touch screen by finger slot
    BOOL _native;                                  // the Native layout is current
    BOOL _custom, _editing;                        // Custom: the Native layout with the player's own places and sizes (k_custom_key); _editing: touches move keys instead of pressing them
    CGFloat _cOff[B_N + 1][3];                     // per key, and the stick at B_N: x and y offsets in the layout's units (gu) and a size factor
    int _editKey; UITouch *_editTouch; CGPoint _editLast; UIView *_editBar; UILabel *_editLabel;
    CALayer *_nat, *_nk[B_N]; CAShapeLayer *_nbase[B_N];   // Native: its layers, one glass disc per key and the disc's base (its fill shows the press)
    CALayer *_nring, *_nknob; CAShapeLayer *_nknobBase;    // Native: the left stick's ring and knob
    CGPoint _lCentre;                              // Native: the left stick's centre while held (where its touch landed, or the ring)
}

static UIColor *k_idle, *k_on, *k_line, *k_ringFill, *k_text, *k_textOn;
// Themes (DM_PAD_THEME, default the profile's pad_theme): each key's own idle / pressed fill, rim and label colours, and the stick's and menu button's. Classic is every key the
// shared translucent white above; Forest is an original palette after the N64 controller and the woods (blue A, green B, yellow X / Y like C buttons, red +, deep green shoulders,
// bronze D-pad, gold rims, cream labels), with no game artwork. Every colour keeps its own low opacity, as above, so the picture shows through
static UIColor *k_kidle[B_N], *k_kon[B_N], *k_kline[B_N], *k_ktext[B_N], *k_ktextOn[B_N], *k_knobIdle, *k_knobOn, *k_knobLine, *k_menuFill, *k_menuLine;
static UIColor *rgba(uint32_t rgb, CGFloat a) { return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:a]; }
static int pad_theme(void) { const char *e = getenv("DM_PAD_THEME"); return e && *e ? atoi(e) : DM_GAME_PAD_THEME; }   // 0 Classic, 1 Forest, 2 Glass
static void theme_init(void) {
    for (int b = 0; b < B_N; b++) { k_kidle[b] = k_idle; k_kon[b] = k_on; k_kline[b] = k_line; k_ktext[b] = k_text; k_ktextOn[b] = k_textOn; }
    k_knobIdle = k_idle; k_knobOn = k_on; k_knobLine = k_line; k_menuFill = k_idle; k_menuLine = k_line;
    if (pad_theme() == 2) {   // Glass: nearly clear white keys, a light-blue press, a bright thin rim (every layout)
        UIColor *rim = [UIColor colorWithWhite:1 alpha:0.55], *white = [UIColor colorWithWhite:1 alpha:0.95], *press = rgba(0x8cd9ff, 0.32);
        for (int b = 0; b < B_N; b++) { k_kidle[b] = [UIColor colorWithWhite:1 alpha:0.06]; k_kon[b] = press; k_kline[b] = rim; k_ktext[b] = white; k_ktextOn[b] = white; }
        k_ringFill = [UIColor colorWithWhite:1 alpha:0.03]; k_knobIdle = [UIColor colorWithWhite:1 alpha:0.08]; k_knobOn = press; k_knobLine = rim;
        k_menuFill = [UIColor colorWithWhite:1 alpha:0.06]; k_menuLine = rim; k_text = white;
        return;
    }
    if (pad_theme() != 1) return;
    const uint32_t gold = 0xd9b45a, cream = 0xf6ecd2, forest = 0x1f4d2b, night = 0x0c1f12;
    static const uint32_t fill[B_N] = {   // A B X Y L3 R3 L R ZL ZR + − left up right down
        0x2f62d8, 0x2f9a45, 0xf0c232, 0xf0c232, 0xb08a3a, 0xb08a3a, forest, forest, forest, forest, 0xcc3a30, 0x3c5a44, 0x8a6a3c, 0x8a6a3c, 0x8a6a3c, 0x8a6a3c };
    for (int b = 0; b < B_N; b++) {
        int bright = b == B_X || b == B_Y;   // yellow keys: dark labels read better
        k_kidle[b] = rgba(fill[b], 0.36); k_kon[b] = rgba(fill[b], 0.68); k_kline[b] = rgba(gold, 0.62);
        k_ktext[b] = bright ? rgba(night, 0.80) : rgba(cream, 0.88); k_ktextOn[b] = rgba(night, 0.85);
    }
    k_ringFill = rgba(forest, 0.16); k_knobIdle = rgba(0x2f9a45, 0.36); k_knobOn = rgba(gold, 0.62); k_knobLine = rgba(gold, 0.62);
    k_menuFill = rgba(forest, 0.32); k_menuLine = rgba(gold, 0.62); k_text = rgba(cream, 0.88);
}
static CAShapeLayer *shape(CALayer *parent) {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = k_idle.CGColor; l.strokeColor = k_line.CGColor; l.lineWidth = 1.5;
    l.shadowColor = UIColor.blackColor.CGColor; l.shadowOpacity = 0.2; l.shadowRadius = 3; l.shadowOffset = CGSizeMake(0, 1);
    [parent addSublayer:l]; return l;
}
static CATextLayer *label(CALayer *parent, NSString *s) {
    CATextLayer *t = [CATextLayer layer];
    t.string = s; t.alignmentMode = kCAAlignmentCenter; t.foregroundColor = k_text.CGColor;
    [parent addSublayer:t]; return t;
}
// ---- Native layout: glass ----
// Each control is a disc that lets the picture through: a nearly clear base (its fill turns a light blue while pressed), a soft light from the top, a rim brighter at the upper
// left, a small highlight near the top, a white icon and the button's letter in a chip. Shape and gradient layers only: no backdrop blur, which would sample the picture every frame
static UIColor *g_glassIdle, *g_glassOn;
static UIColor *nat_fill(int b, BOOL on) { return pad_theme() == 2 ? (on ? g_glassOn : g_glassIdle) : (on ? k_kon[b] : k_kidle[b]); }   // a Mobile key follows the colour theme
static UIFont *rounded(CGFloat size) {
    UIFontDescriptor *d = [[UIFont systemFontOfSize:size weight:UIFontWeightBold].fontDescriptor fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    return d ? [UIFont fontWithDescriptor:d size:size] : [UIFont systemFontOfSize:size weight:UIFontWeightBold];
}
static CATextLayer *chipText(CALayer *parent, NSString *s, CGPoint c, CGFloat size, CGFloat scale) {
    CATextLayer *t = [CATextLayer layer]; UIFont *f = rounded(size);
    t.string = s; t.font = (__bridge CFTypeRef)f; t.fontSize = size; t.alignmentMode = kCAAlignmentCenter; t.contentsScale = scale;
    t.foregroundColor = [UIColor colorWithWhite:1 alpha:0.95].CGColor;
    CGFloat h = f.lineHeight, w = size * 3; t.frame = CGRectMake(c.x - w / 2, c.y - h / 2 - f.descender * 0.15, w, h);
    t.shadowColor = UIColor.blackColor.CGColor; t.shadowOpacity = 0.45; t.shadowRadius = 1.5; t.shadowOffset = CGSizeMake(0, 1);
    [parent addSublayer:t]; return t;
}
// A glass disc of radius r in a layer of its own (bounds 2r, its centre at r, r); *base gets the layer whose fill shows the press
static CALayer *glassDisc(CGFloat r, CAShapeLayer **base) {
    CALayer *g = [CALayer layer]; g.bounds = CGRectMake(0, 0, 2 * r, 2 * r);
    CGRect b = g.bounds; CGPathRef circle = CGPathCreateWithEllipseInRect(b, NULL);
    CAShapeLayer *bl = [CAShapeLayer layer]; bl.frame = b; bl.path = circle; bl.fillColor = g_glassIdle.CGColor;
    bl.shadowColor = UIColor.blackColor.CGColor; bl.shadowOpacity = 0.10; bl.shadowRadius = 6; bl.shadowOffset = CGSizeMake(0, 2); bl.shadowPath = circle;
    [g addSublayer:bl]; if (base) *base = bl;
    if (pad_theme() != 2) {   // Classic and Forest: a flat key in the theme's colours, its rim the theme's line, no glass sheen, rim light or highlight
        bl.fillColor = k_menuFill.CGColor; bl.strokeColor = k_menuLine.CGColor; bl.lineWidth = 1.5; bl.shadowOpacity = 0;
        CGPathRelease(circle); return g;
    }
    CAGradientLayer *sheen = [CAGradientLayer layer]; sheen.frame = b;   // inner light: a little brighter at the top, a soft shade at the bottom
    sheen.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.08].CGColor, (id)[UIColor colorWithWhite:1 alpha:0].CGColor, (id)[UIColor colorWithWhite:0 alpha:0.05].CGColor];
    sheen.locations = @[@0, @0.55, @1];
    CAShapeLayer *sm = [CAShapeLayer layer]; sm.path = circle; sheen.mask = sm; [g addSublayer:sheen];
    CAGradientLayer *rim = [CAGradientLayer layer]; rim.frame = b; rim.startPoint = CGPointMake(0.1, 0); rim.endPoint = CGPointMake(0.9, 1);   // specular rim: bright upper left, dim lower right
    rim.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.62].CGColor, (id)[UIColor colorWithWhite:1 alpha:0.10].CGColor, (id)[UIColor colorWithWhite:1 alpha:0.32].CGColor];
    rim.locations = @[@0, @0.6, @1];
    CAShapeLayer *rm = [CAShapeLayer layer]; CGPathRef inset = CGPathCreateWithEllipseInRect(CGRectInset(b, 0.8, 0.8), NULL);
    rm.path = inset; rm.fillColor = nil; rm.strokeColor = UIColor.blackColor.CGColor; rm.lineWidth = 1.6; rim.mask = rm; [g addSublayer:rim]; CGPathRelease(inset);
    CAShapeLayer *hl = [CAShapeLayer layer]; hl.frame = b;   // a small highlight near the top
    CGPathRef hp = CGPathCreateWithEllipseInRect(CGRectMake(r - r * 0.62, r * 0.20, r * 1.24, r * 0.17), NULL); hl.path = hp; CGPathRelease(hp);
    hl.fillColor = [UIColor colorWithWhite:1 alpha:0.13].CGColor; [g addSublayer:hl];
    CGPathRelease(circle);
    return g;
}
// The icon: an SF Symbol in white, centred in the disc
static void glassSymbol(CALayer *g, NSString *name, CGFloat size, CGFloat scale) {
    UIImage *im = [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold]];
    if (!im) return;
    im = [im imageWithTintColor:[UIColor colorWithWhite:1 alpha:0.95] renderingMode:UIImageRenderingModeAlwaysOriginal];
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat]; fmt.scale = scale; fmt.opaque = NO;
    UIImage *flat = [[[UIGraphicsImageRenderer alloc] initWithSize:im.size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *c) { (void)c; [im drawAtPoint:CGPointZero]; }];
    CALayer *l = [CALayer layer]; l.contents = (__bridge id)flat.CGImage; l.contentsScale = scale; l.contentsGravity = kCAGravityResizeAspect;
    CGSize sz = im.size; CGFloat r = g.bounds.size.width / 2; l.frame = CGRectMake(r - sz.width / 2, r - sz.height / 2, sz.width, sz.height);
    l.shadowColor = UIColor.blackColor.CGColor; l.shadowOpacity = 0.4; l.shadowRadius = 1.5; l.shadowOffset = CGSizeMake(0, 1);
    [g addSublayer:l];
}
// B's icon: a sword, blade up and to the right
static void glassSword(CALayer *g, CGFloat s) {
    CGFloat r = g.bounds.size.width / 2; CGAffineTransform m = CGAffineTransformRotate(CGAffineTransformMakeTranslation(r, r), M_PI_4);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, &m, 0, -s); CGPathAddLineToPoint(p, &m, s * 0.13, -s * 0.8); CGPathAddLineToPoint(p, &m, s * 0.13, s * 0.35);
    CGPathAddLineToPoint(p, &m, -s * 0.13, s * 0.35); CGPathAddLineToPoint(p, &m, -s * 0.13, -s * 0.8); CGPathCloseSubpath(p);
    CGPathAddRect(p, &m, CGRectMake(-s * 0.42, s * 0.35, s * 0.84, s * 0.13));   // the guard
    CGPathAddRect(p, &m, CGRectMake(-s * 0.08, s * 0.48, s * 0.16, s * 0.36));   // the grip
    CGPathAddEllipseInRect(p, &m, CGRectMake(-s * 0.13, s * 0.82, s * 0.26, s * 0.26));   // the pommel
    CAShapeLayer *l = [CAShapeLayer layer]; l.frame = g.bounds; l.path = p; l.fillColor = [UIColor colorWithWhite:1 alpha:0.95].CGColor;
    l.shadowColor = UIColor.blackColor.CGColor; l.shadowOpacity = 0.4; l.shadowRadius = 1.5; l.shadowOffset = CGSizeMake(0, 1); l.shadowPath = p;
    CGPathRelease(p); [g addSublayer:l];
}
// The button's letter: a small round glass chip at the lower right (face keys, + and −), or a rounded rectangle for a shoulder (R, ZL), so it never reads as a face key
static void glassChip(CALayer *g, NSString *t, BOOL square, CGFloat scale) {
    CGFloat r = g.bounds.size.width / 2;
    if (square) {
        CGFloat w = t.length > 1 ? 24 : 18, h = 15, cx = r + r * 0.62, cy = r + r * 0.66;
        CAShapeLayer *c = [CAShapeLayer layer]; CGPathRef p = CGPathCreateWithRoundedRect(CGRectMake(cx - w / 2, cy - h / 2, w, h), 4, 4, NULL);
        c.path = p; CGPathRelease(p); c.fillColor = [UIColor colorWithWhite:0 alpha:0.26].CGColor; c.strokeColor = [UIColor colorWithWhite:1 alpha:0.7].CGColor; c.lineWidth = 1.2;
        [g addSublayer:c]; chipText(g, t, CGPointMake(cx, cy), 9.5, scale);
        return;
    }
    CGFloat br = MIN(11.5, MAX(8.5, r * 0.34)), cx = r + r * 0.707 - br * 0.35, cy = r + r * 0.707 - br * 0.35;
    CALayer *chip = glassDisc(br, NULL); chip.position = CGPointMake(cx, cy);
    ((CAShapeLayer *)chip.sublayers.firstObject).fillColor = [UIColor colorWithWhite:0 alpha:0.18].CGColor;
    [g addSublayer:chip]; chipText(g, t, CGPointMake(cx, cy), t.length > 1 ? br * 0.82 : br * 1.05, scale);
}

static BOOL fullOnly(int b) { return b == B_LS || b == B_RS || b >= B_LEFT; }   // keys shown only in the 3D layout
static BOOL parseMenuPosition(NSString *value, CGPoint *out) {
    if (!value.length) return NO;
    double x = 0, y = 0; char extra = 0;
    if (sscanf(value.UTF8String, "{%lf, %lf}%c", &x, &y, &extra) != 2) return NO;
    if (!isfinite(x) || !isfinite(y) || x < 0 || x > 1 || y < 0 || y > 1) return NO;
    *out = CGPointMake(x, y);
    return YES;
}

- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _layout = dm_layout(self.bounds, UIEdgeInsetsZero, NO, CGRectNull, DM_PICTURE_16_9);   // until the front end arranges it
        [self registerForTraitChanges:@[UITraitDisplayScale.class] withHandler:^(id<UITraitEnvironment> environment, UITraitCollection *previous) {
            [(UIView *)environment setNeedsLayout];
        }];
        self.multipleTouchEnabled = YES; self.opaque = NO; self.backgroundColor = UIColor.clearColor;
        const char *ab = getenv("DM_PAD_AB");
        g_ab_xbox = ab && !strcmp(ab, "xbox");
        LOG("front end: A/B buttons: %s", g_ab_xbox ? "A at the bottom, B on the right (Xbox / PlayStation)" : "A on the right, B at the bottom (Nintendo)");
        const char *feedback = getenv("DM_TOUCH_HAPTICS");
        if (!feedback || atoi(feedback)) {
            _touchFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [_touchFeedback prepare];
        }
        _owner = [NSMapTable strongToStrongObjectsMapTable]; _faceOf = [NSMapTable strongToStrongObjectsMapTable];
        _textEditing = [NSHashTable weakObjectsHashTable];
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            // each colour carries its own low opacity instead of lowering the whole view's alpha (that would add an off-screen pass for the full-screen layer)
            k_idle = [UIColor colorWithWhite:1 alpha:0.14]; k_on = [UIColor colorWithWhite:1 alpha:0.45]; k_line = [UIColor colorWithWhite:1 alpha:0.38];
            k_ringFill = [UIColor colorWithWhite:1 alpha:0.06]; k_text = [UIColor colorWithWhite:1 alpha:0.6]; k_textOn = [UIColor colorWithWhite:0 alpha:0.7];
            theme_init();
            g_glassIdle = [UIColor colorWithWhite:1 alpha:0.04]; g_glassOn = [UIColor colorWithRed:0.55 green:0.85 blue:1 alpha:0.20];
        });
        _controls = [CALayer layer]; [self.layer addSublayer:_controls];
        { const char *e = getenv("DM_PAD_OPACITY"); double o = e && *e ? atof(e) : 1.0; if (o < 0.2) o = 0.2; if (o > 1) o = 1; _controls.opacity = (float)o; }   // HookLink: the launcher's Touch controls opacity, over every layer the controls draw
        _ring = shape(_controls); _ring.fillColor = k_ringFill.CGColor;
        _knob = shape(_controls); _knob.strokeColor = k_knobLine.CGColor; _ring.strokeColor = k_knobLine.CGColor;
        CAShapeLayer *in = [CAShapeLayer layer]; in.fillColor = nil; in.strokeColor = k_knobLine.CGColor; in.lineWidth = 1.5;   // inner ring of the knob
        [_knob addSublayer:in];
        static NSString *const names[B_N] = {@"A", @"B", @"X", @"Y", @"L3", @"R3", @"L", @"R", @"ZL", @"ZR", @"+", @"−"};
        for (int b = 0; b < B_N; b++) {
            _key[b] = shape(_controls); _key[b].fillColor = k_kidle[b].CGColor; _key[b].strokeColor = k_kline[b].CGColor;
            if (names[b]) { _label[b] = label(_key[b], names[b]); _label[b].foregroundColor = k_ktext[b].CGColor; }   // the D-pad arms carry no label
        }
        _nat = [CALayer layer]; [_controls addSublayer:_nat];   // the Native layout's layers, made in layoutSubviews (their sizes follow the screen)
        _menu = [DmMenuButton buttonWithType:UIButtonTypeCustom];
        _menu.alpha = _controls.opacity;   // the menu button fades with the rest
        _menu.backgroundColor = k_menuFill; _menu.layer.borderColor = k_menuLine.CGColor; _menu.layer.borderWidth = 1.5;
        _menu.layer.shadowColor = UIColor.blackColor.CGColor; _menu.layer.shadowOpacity = 0.2; _menu.layer.shadowRadius = 3; _menu.layer.shadowOffset = CGSizeMake(0, 1);
        _menu.tintColor = k_text; _menu.accessibilityLabel = @"Menu";
        const char *ignoreSaved = getenv("DM_SAVED_CHOICES");
        CGPoint savedPos = CGPointZero;
        if ((!ignoreSaved || strcmp(ignoreSaved, "0")) && parseMenuPosition([NSUserDefaults.standardUserDefaults stringForKey:k_menu_position_key], &savedPos)) {
            _menuPosition = savedPos;
            _menuMoved = YES;
        }
        _menu.menu = CFBridgingRelease(dm_game_menu()); _menu.showsMenuAsPrimaryAction = YES;
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragMenu:)];
        pan.maximumNumberOfTouches = 1;
        [_menu addGestureRecognizer:pan];
        __weak DmGamepad *weakSelf = self;
        [_menu addAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weakSelf showMenu]; }] forControlEvents:UIControlEventTouchDown];
        [_menu addAction:[UIAction actionWithHandler:^(UIAction *a) { (void)a; [weakSelf reset]; kbd_reset(); }] forControlEvents:UIControlEventMenuActionTriggered];   // the menu opens: release every key and touch first
        [self addSubview:_menu];
        const char *menuMode = getenv("DM_MENU_BUTTON");
        if (menuMode && !strcmp(menuMode, "off")) _menuMode = DmMenuModeOff;
        else if (menuMode && !strcmp(menuMode, "fade")) _menuMode = DmMenuModeFade;
        else _menuMode = DmMenuModeDim;
        _menu.hidden = _menuMode == DmMenuModeOff;   // read once per start: the gear is the only way into the in-game menu, so that menu does not offer this switch
        [self showMenu];
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults; NSNumber *saved = [ud objectForKey:k_layout_key];
        int l = saved ? (int)saved.integerValue : DM_GAME_PAD_LAYOUT;
        if (DM_GAME_PAD_LAYOUT == 3 && ![ud boolForKey:k_native_key]) { l = 3; [ud setBool:YES forKey:k_native_key]; [ud setObject:@(3) forKey:k_layout_key]; }   // once: a layout saved before Native existed gives way to it
        if (l == 2 && dm_opmode() != 0) l = 0;   // Tap only in handheld mode (env.txt's DM_OPMODE may have changed it)
        if (l < 0 || l > 3) l = 0;
        _full = l == 1; _tap = l == 2; _native = l == 3 || l == 4; _custom = l == 4; _editKey = -1; [self customLoad];
        [self applyLayout];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserver:self selector:@selector(padsChanged:) name:GCControllerDidConnectNotification object:nil];
        [nc addObserver:self selector:@selector(padsChanged:) name:GCControllerDidDisconnectNotification object:nil];
        [nc addObserver:self selector:@selector(keyboardChanged:) name:GCKeyboardDidConnectNotification object:nil];
        [nc addObserver:self selector:@selector(keyboardChanged:) name:GCKeyboardDidDisconnectNotification object:nil];
        [nc addObserver:self selector:@selector(windowResignedKey:) name:UIWindowDidResignKeyNotification object:nil];
        for (NSNotificationName name in @[UITextFieldTextDidBeginEditingNotification, UITextFieldTextDidEndEditingNotification,
                                           UITextViewTextDidBeginEditingNotification, UITextViewTextDidEndEditingNotification])
            [nc addObserver:self selector:@selector(keyboardTextChanged:) name:name object:nil];
        g_view = self;
        pads_start();
        [self padsChanged:nil];
        [self keyboardChanged:nil];
        motion_start();
        phone_motion_start(self);
    }
    return self;
}
- (void)dealloc {
    if (g_kbd_owner == self) {
        _keyboard.keyboardInput.keyChangedHandler = nil;
        g_kbd_owner = nil;
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)applyLayout {   // show / hide the controls for the current layout
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (int b = 0; b < B_N; b++) _key[b].hidden = _tap || _native || (fullOnly(b) && !_full);
    _ring.hidden = _knob.hidden = _tap || _native;
    _nat.hidden = !_native;
    [CATransaction commit];
}
- (int)padLayout { return _native ? (_custom ? 4 : 3) : _tap ? 2 : _full ? 1 : 0; }
- (void)setPadLayout:(int)l {   // the in-game menu's pick: release every touch first (no key stays held), save, lay out again
    if (l == 2 && dm_opmode() != 0) l = 0;
    [self reset]; [self customEdit:NO];
    _full = l == 1; _tap = l == 2; _native = l == 3 || l == 4; _custom = l == 4;
    [NSUserDefaults.standardUserDefaults setObject:@(l) forKey:k_layout_key];
    [self applyLayout]; [self setNeedsLayout];
}
- (void)opmodeChanged {   // docked: the Tap layout goes (the game reads no touch screen then), unsaved, so handheld mode at the next start brings it back
    if (!_tap || dm_opmode() == 0) return;
    [self reset]; _tap = NO; _full = NO; [self applyLayout]; [self setNeedsLayout];
}
- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (!newSuperview) [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeMenu) object:nil];
}
- (void)showMenu {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeMenu) object:nil];
    if (_menu.hidden) return;
    if (_menu.alpha < 1) [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                        animations:^{ self->_menu.alpha = 1; } completion:nil];
    if (!_menuIsOpen && !_menuDragging) [self performSelector:@selector(fadeMenu) withObject:nil afterDelay:K_MENU_SHOWN];
}
- (void)fadeMenu {   // dim to 25% in Dimmed mode; fade to 0% in Auto-hide mode (UIKit hit-testing skips alpha 0)
    if (_menu.hidden || _menuIsOpen || _menuDragging) return;
    CGFloat target = _menuMode == DmMenuModeFade ? 0 : K_MENU_IDLE_ALPHA;
    [UIView animateWithDuration:0.4 delay:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self->_menu.alpha = target; } completion:nil];
}
- (BOOL)menuRevealedBy:(UIEvent *)e { return e && _menuRevealedAt > 0 && e.timestamp == _menuRevealedAt; }
- (void)menuOpen:(BOOL)open { _menuIsOpen = open; if (open) kbd_reset(); [self showMenu]; }
- (void)setTouchFeedback:(BOOL)on {
    if (!on) { _touchFeedback = nil; return; }
    if (!_touchFeedback) { _touchFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight]; [_touchFeedback prepare]; }
}

// ---- Layout (points; computed inside the safe area) ----
- (void)arrange:(DmLayout)layout {
    if (CGRectEqualToRect(_layout.controls, layout.controls) && CGRectEqualToRect(_layout.game, layout.game) && _layout.separated == layout.separated && _layout.topSafeOnly == layout.topSafeOnly && _layout.customPicture == layout.customPicture) return;
    [self reset];   // A finger held across a pose change must not leave a key or game touch stuck.
    _layout = layout;
    [self setNeedsLayout];
}
- (CGRect)safe { return CGRectIntersection(_layout.controls, UIEdgeInsetsInsetRect(self.bounds, dm_game_safe_insets(self.bounds, self.safeAreaInsets, _layout.topSafeOnly))); }
- (CGRect)corner { if (_layout.separated) return self.safe; UIEdgeInsets i = self.safeAreaInsets; i.left *= K_CORNER_IN; i.right *= K_CORNER_IN; return UIEdgeInsetsInsetRect(self.bounds, i); }   // the rectangle the bottom-corner controls use
- (CGFloat)u { if (_layout.separated) { CGRect s = self.safe; return MIN(MIN(s.size.height / 430.0, s.size.width / 700.0), 1.3); } return MIN(self.bounds.size.height / 430.0, 1.3); }   // 1 = 430 points tall (iPhone Pro Max landscape)
static CGPoint side(CGRect s, int right, CGFloat dx, CGFloat y) { return CGPointMake(right ? CGRectGetMaxX(s) - dx : CGRectGetMinX(s) + dx, y); }
// Native: 1 = an 874 x 402 point landscape screen (iPhone 18 Pro), the size the mock-up was drawn for
- (CGFloat)gu { CGRect s = self.corner; return MIN(MIN(s.size.width / 437.0, s.size.height / 402.0), 1.3); }
- (void)nat:(int)b centre:(CGPoint *)c radius:(CGFloat *)r {   // a Native key's centre and radius
    CGRect s = self.corner; CGFloat g = self.gu, R = CGRectGetMaxX(s), L = CGRectGetMinX(s), T = CGRectGetMinY(s), Bt = CGRectGetMaxY(s);
    CGFloat x = 0, y = 0, rr = 0;
    switch (b) {
        case B_Y: x = R - 92 * g; y = Bt - 88 * g; rr = 44; break;
        case B_A: x = R - 192 * g; y = Bt - 70 * g; rr = 30; break;
        case B_B: x = R - 30 * g; y = Bt - 30 * g; rr = 23; break;
        case B_X: x = R - 52 * g; y = Bt - 176 * g; rr = 27; break;
        case B_ZL: x = R - 136 * g; y = Bt - 190 * g; rr = 26; break;
        case B_ZR: x = R - 204 * g; y = Bt - 150 * g; rr = 26; break;
        case B_R: x = R - 52 * g; y = Bt - 244 * g; rr = 24; break;
        case B_L: x = R - 136 * g; y = Bt - 262 * g; rr = 22; break;   // above ZL, left of R
        case B_PLUS: x = L + 34 * g; y = T + N_TOP_Y * g; rr = N_TOP_R; break;
        case B_UP: x = L + N_STICK_X * g; y = Bt - 266 * g; rr = 17; break;
        case B_DOWN: x = L + N_STICK_X * g; y = Bt - 202 * g; rr = 17; break;
        case B_LEFT: x = L + (N_STICK_X - 32) * g; y = Bt - 234 * g; rr = 17; break;
        case B_RIGHT: x = L + (N_STICK_X + 32) * g; y = Bt - 234 * g; rr = 17; break;
        default: x = R - 34 * g; y = T + N_TOP_Y * g; rr = N_TOP_R; break;   // −
    }
    if (_custom) {   // the player's place and size, kept on the screen
        x += _cOff[b][0] * g; y += _cOff[b][1] * g; rr *= _cOff[b][2];
        x = MIN(MAX(x, CGRectGetMinX(self.bounds) + rr * g), CGRectGetMaxX(self.bounds) - rr * g); y = MIN(MAX(y, CGRectGetMinY(self.bounds) + rr * g), CGRectGetMaxY(self.bounds) - rr * g);
    }
    *c = CGPointMake(x, y); *r = rr * g;
}
- (CGPoint)natStickHome { CGRect s = self.corner; CGFloat g = self.gu; CGPoint h = CGPointMake(CGRectGetMinX(s) + N_STICK_X * g, CGRectGetMaxY(s) - N_STICK_Y * g);
    if (_custom) { CGFloat r = N_RING_R * g; h.x = MIN(MAX(h.x + _cOff[B_N][0] * g, r), self.bounds.size.width - r); h.y = MIN(MAX(h.y + _cOff[B_N][1] * g, r), self.bounds.size.height - r); }
    return h; }
// Custom layout: its places and sizes, and the edit mode the in-game menu starts (Edit custom layout): a drag moves the key or the stick under the finger, the bar's
// Smaller / Bigger resize the key touched last, Reset goes back to the Mobile layout's places, Done ends it. No key reaches the game while editing
- (void)customLoad {
    for (int i = 0; i <= B_N; i++) { _cOff[i][0] = _cOff[i][1] = 0; _cOff[i][2] = 1; }
    NSArray *a = [NSUserDefaults.standardUserDefaults arrayForKey:k_custom_key]; if (a.count != 3 * (B_N + 1)) return;
    for (int i = 0; i <= B_N; i++) { for (int k = 0; k < 3; k++) { id v = a[3 * i + k]; if (![v isKindOfClass:NSNumber.class]) { [self customLoad0]; return; } _cOff[i][k] = [v doubleValue]; }
        if (!(_cOff[i][2] >= 0.6 && _cOff[i][2] <= 1.8) || !isfinite(_cOff[i][0]) || !isfinite(_cOff[i][1])) { [self customLoad0]; return; } }
}
- (void)customLoad0 { for (int i = 0; i <= B_N; i++) { _cOff[i][0] = _cOff[i][1] = 0; _cOff[i][2] = 1; } }
- (void)customSave { NSMutableArray *a = [NSMutableArray array]; for (int i = 0; i <= B_N; i++) for (int k = 0; k < 3; k++) [a addObject:@(_cOff[i][k])]; [NSUserDefaults.standardUserDefaults setObject:a forKey:k_custom_key]; }
- (void)customReset { [self customLoad0]; [self customSave]; _editKey = -1; [self editNote]; [self setNeedsLayout]; }
- (void)editNote { static NSString *const nm[B_N] = { [B_A] = @"A", [B_B] = @"B", [B_X] = @"X", [B_Y] = @"Y", [B_R] = @"R", [B_ZL] = @"ZL", [B_ZR] = @"ZR", [B_PLUS] = @"+", [B_MINUS] = @"\u2212", [B_UP] = @"Up", [B_DOWN] = @"Down", [B_LEFT] = @"Left", [B_RIGHT] = @"Right" };
    _editLabel.text = _editKey < 0 ? @"Drag a button or the stick" : _editKey == B_N ? @"Stick" : [NSString stringWithFormat:@"%@  %d%%", nm[_editKey] ?: @"Key", (int)lround(_cOff[_editKey][2] * 100)]; }
- (void)editSize:(UIButton *)b { if (_editKey < 0 || _editKey >= B_N) return; _cOff[_editKey][2] = MIN(MAX(_cOff[_editKey][2] + (b.tag ? 0.1 : -0.1), 0.6), 1.8); [self customSave]; [self editNote]; [self setNeedsLayout]; }
- (void)editDone { [self customEdit:NO]; }
- (void)customEdit:(BOOL)on {
    if (on == _editing || (on && !_custom)) return;
    [self reset]; _editing = on; _editTouch = nil; _editKey = -1;
    [_editBar removeFromSuperview]; _editBar = nil; _editLabel = nil;
    if (!on) { [self customSave]; return; }
    UIStackView *bar = [UIStackView new]; bar.axis = UILayoutConstraintAxisHorizontal; bar.spacing = 8; bar.alignment = UIStackViewAlignmentCenter;
    bar.layoutMargins = UIEdgeInsetsMake(6, 12, 6, 12); bar.layoutMarginsRelativeArrangement = YES;
    UIView *bg = [UIView new]; bg.backgroundColor = [UIColor colorWithWhite:0 alpha:0.72]; bg.layer.cornerRadius = 12; bg.translatesAutoresizingMaskIntoConstraints = NO; [bar insertSubview:bg atIndex:0];
    [NSLayoutConstraint activateConstraints:@[[bg.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor], [bg.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor], [bg.topAnchor constraintEqualToAnchor:bar.topAnchor], [bg.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor]]];
    UILabel *l = [UILabel new]; l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; [bar addArrangedSubview:l]; _editLabel = l;
    NSArray *t = @[@"Smaller", @"Bigger", @"Reset", @"Done"]; SEL sel[4] = { @selector(editSize:), @selector(editSize:), @selector(customReset), @selector(editDone) };
    for (int i = 0; i < 4; i++) { UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; [b setTitle:t[i] forState:UIControlStateNormal]; b.tag = i == 1; b.tintColor = i == 3 ? UIColor.systemYellowColor : UIColor.whiteColor;
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold]; [b addTarget:self action:sel[i] forControlEvents:UIControlEventTouchUpInside]; [bar addArrangedSubview:b]; }
    bar.translatesAutoresizingMaskIntoConstraints = NO; [self addSubview:bar]; _editBar = bar;
    [NSLayoutConstraint activateConstraints:@[[bar.centerXAnchor constraintEqualToAnchor:self.centerXAnchor], [bar.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]]];
    [self editNote];
}
- (void)editBegan:(NSSet<UITouch *> *)ts { if (_editTouch) return; UITouch *t = ts.anyObject; CGPoint p = [t locationInView:self];
    int hit = [self btnAt:p]; if (hit < 0 && dist(p, self.natStickHome) <= N_RING_R * self.gu * 1.2) hit = B_N;
    if (hit < 0) return; _editKey = hit; _editTouch = t; _editLast = p; [self editNote]; }
- (void)editMoved:(NSSet<UITouch *> *)ts { if (!_editTouch || ![ts containsObject:_editTouch]) return; CGPoint p = [_editTouch locationInView:self]; CGFloat g = MAX(self.gu, 0.1);
    _cOff[_editKey][0] += (p.x - _editLast.x) / g; _cOff[_editKey][1] += (p.y - _editLast.y) / g; _editLast = p; [self setNeedsLayout]; }
- (void)editEnded:(NSSet<UITouch *> *)ts { if (_editTouch && [ts containsObject:_editTouch]) { _editTouch = nil; [self customSave]; } }
- (BOOL)portraitControls { return _layout.separated && self.bounds.size.height > self.bounds.size.width; }
- (CGPoint)portraitThumbCenter:(BOOL)right {
    CGRect s = self.safe;
    return CGPointMake(CGRectGetMinX(s) + s.size.width * (right ? 0.72 : 0.28),
                       CGRectGetMinY(s) + s.size.height * 0.58);
}
- (CGPoint)faceCenter { CGRect s = self.corner; CGFloat u = self.u;
    if (self.portraitControls) return [self portraitThumbCenter:YES];
    CGFloat edge = _layout.separated ? self.faceGap + self.faceHitR : 0;
    return side(s, 1, MAX(K_FACE_X * u, edge), CGRectGetMaxY(s) - MAX(K_PAD_Y * u, edge)); }
- (CGFloat)faceGap { return K_FACE_GAP * self.u; }
- (CGFloat)faceR { return K_FACE_R * self.u; }
- (CGFloat)faceHitR { return MAX(self.faceR * 1.25, _layout.separated ? 22 : 0); }
- (CGPoint)facePos:(int)b { CGPoint c = self.faceCenter; CGFloat g = self.faceGap;
    if (g_ab_xbox) b = b == B_A ? B_B : b == B_B ? B_A : b;   // Xbox / PlayStation: A at the bottom, B on the right
    switch (b) { case B_A: return CGPointMake(c.x + g, c.y); case B_B: return CGPointMake(c.x, c.y + g); case B_X: return CGPointMake(c.x, c.y - g); default: return CGPointMake(c.x - g, c.y); } }
- (CGPoint)stickHome {
    if (self.portraitControls) {
        CGPoint p = [self portraitThumbCenter:NO];
        if (_full) p.x -= self.dpadR + 6 * self.u;
        return p;
    }
    CGRect s = self.corner;
    return side(s, 0, K_STICK_X * self.u, CGRectGetMaxY(s) - K_PAD_Y * self.u);
}
- (CGPoint)stickCentre:(int)i { return i ? _rCentre : _native ? (_stick[0] ? _lCentre : self.natStickHome) : self.stickHome; }
- (CGFloat)stickR:(int)i { return i ? K_RSTICK_R * self.u : _native ? N_RING_R * self.gu : K_STICK_R * self.u; }
- (BOOL)inRightArea:(CGPoint)p { CGRect b = _layout.controls; return p.x >= CGRectGetMaxX(b) - b.size.width * K_RSWIPE; }
- (CGPoint)dpadCenter {
    if (self.portraitControls) {
        CGPoint p = [self portraitThumbCenter:NO];
        p.x += [self stickR:0] + 6 * self.u;
        return p;
    }
    CGRect s = self.corner; CGFloat u = self.u;
    return side(s, 0, K_LOW_X * u, CGRectGetMaxY(s) - K_LOW_Y * u);
}
- (CGFloat)dpadR { return K_DPAD_R * self.u; }
static BOOL isDrop(int b) { return b == B_ZL || b == B_L || b == B_ZR || b == B_R; }
static BOOL isClick(int b) { return b == B_LS || b == B_RS; }
- (CGPoint)dropCenter:(int)b { CGRect s = self.safe; CGFloat u = self.u; BOOL z = b == B_ZL || b == B_ZR;
    CGFloat edge = _layout.separated ? 22 : 0;
    return side(s, b == B_ZR || b == B_R, MAX((z ? K_ZL_X : K_L_X) * u, edge), CGRectGetMinY(s) + MAX((z ? K_ZL_Y : K_L_Y) * u, edge)); }
- (CGFloat)dropR:(int)b { return (b == B_ZL || b == B_ZR ? K_ZL_R : K_L_R) * self.u; }
- (CGPoint)clickCenter:(int)b { CGRect s = self.safe; CGFloat u = self.u; CGFloat edge = _layout.separated ? 22 : 0;
    return side(s, b == B_RS, MAX(K_CLICK_X * u, edge), CGRectGetMinY(s) + MAX(K_ZL_Y * u, edge)); }
- (CGRect)pillRect:(int)b { CGRect s = self.safe; CGFloat u = self.u, w = K_PILL_W * u, h = K_PILL_H * u;
    CGPoint c = CGPointMake(CGRectGetMidX(s) + (b == B_PLUS ? K_PILL_DX : -K_PILL_DX) * u, CGRectGetMinY(s) + MAX(K_PILL_Y * u, _layout.separated ? 14 : 0));   // − on the left, + on the right
    return CGRectMake(c.x - w / 2, c.y - h / 2, w, h); }
- (CGPoint)defaultMenuCenter { if (_native) { CGRect c = self.corner; return CGPointMake(CGRectGetMaxX(c) - N_MENU_X * self.gu, CGRectGetMinY(c) + N_TOP_Y * self.gu); }   // Native: the (…) at the top right
    CGRect s = self.safe; return CGPointMake(CGRectGetMidX(s), CGRectGetMinY(s) + MAX(K_PILL_Y * self.u, _layout.separated ? 14 : 0)); }
- (CGFloat)menuHitRadius { return MAX(_native ? N_TOP_R * self.gu * 1.25 : K_MENU_R * self.u * 1.6, 22); }
- (CGRect)menuTravelArea {   // inset by the drawn button radius so the gear stays inside safe and top-centre remains reachable
    CGRect safe = self.safe;
    if (CGRectIsNull(safe) || CGRectIsEmpty(safe)) return CGRectZero;
    CGFloat margin = MIN(K_MENU_R * self.u, MIN(safe.size.width, safe.size.height) / 2);
    return CGRectInset(safe, margin, margin);
}

static CGFloat dist(CGPoint a, CGPoint b) { return hypot(a.x - b.x, a.y - b.y); }
static CGFloat rectDist(CGPoint p, CGRect r) {
    CGFloat dx = MAX(MAX(CGRectGetMinX(r) - p.x, 0), p.x - CGRectGetMaxX(r));
    CGFloat dy = MAX(MAX(CGRectGetMinY(r) - p.y, 0), p.y - CGRectGetMaxY(r));
    return hypot(dx, dy);
}
- (BOOL)menuPositionLeavesControlsFree:(CGPoint)p {   // keep the gear's hit area off every visible control's footprint
    if (_tap || _padOff) return YES;
    if (_native) {   // HookLink: Native's keys, each with the gear's hit circle around it
        CGFloat hr = self.menuHitRadius;
        for (int i = 0; i < (int)(sizeof k_nat / sizeof *k_nat); i++) { CGPoint c; CGFloat r; [self nat:k_nat[i] centre:&c radius:&r]; if (dist(p, c) <= r + hr) return NO; }
        return YES;
    }
    CGFloat u = self.u, mr = K_MENU_R * u, hr = self.menuHitRadius;
    if (dist(p, self.stickHome) <= [self stickR:0] + hr) return NO;
    if (_full && dist(p, self.dpadCenter) <= self.dpadR + hr) return NO;
    if (dist(p, self.faceCenter) <= self.faceGap + mr) return NO;
    for (int b = B_A; b <= B_Y; b++) if (dist(p, [self facePos:b]) <= self.faceR + hr) return NO;
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) {
        int b = k_btns[i];
        if (fullOnly(b) && !_full) continue;
        if (isDrop(b)) { if (dist(p, [self dropCenter:b]) <= [self dropR:b] + hr) return NO; }
        else if (isClick(b)) { if (dist(p, [self clickCenter:b]) <= K_CLICK_R * u + hr) return NO; }
        else { if (rectDist(p, [self pillRect:b]) <= mr + 4 * u) return NO; }
    }
    return YES;
}
- (CGPoint)menuCenter {
    CGRect area = self.menuTravelArea;
    if (_menuMoved && !CGRectIsEmpty(area)) {
        CGPoint p = CGPointMake(area.origin.x + _menuPosition.x * area.size.width,
                                area.origin.y + _menuPosition.y * area.size.height);
        if ([self menuPositionLeavesControlsFree:p]) return p;
    }
    return self.defaultMenuCenter;
}
- (void)dragMenu:(UIPanGestureRecognizer *)pan {
    UIGestureRecognizerState state = pan.state;
    _menuDragging = state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged;
    [self showMenu];
    CGRect area = self.menuTravelArea;
    if (state == UIGestureRecognizerStateCancelled || state == UIGestureRecognizerStateFailed || CGRectIsEmpty(area)) {
        _menu.center = self.menuCenter;
        return;
    }
    CGPoint delta = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    CGPoint center = _menu.center;
    CGPoint target = CGPointMake(MIN(CGRectGetMaxX(area), MAX(CGRectGetMinX(area), center.x + delta.x)),
                                 MIN(CGRectGetMaxY(area), MAX(CGRectGetMinY(area), center.y + delta.y)));
    if (_menuDragging) {
        _menu.center = target;
        return;
    }
    if (state == UIGestureRecognizerStateEnded) {
        if (dist(target, self.defaultMenuCenter) <= K_MENU_R * self.u) {
            _menuMoved = NO;
            [NSUserDefaults.standardUserDefaults removeObjectForKey:k_menu_position_key];
        } else if ([self menuPositionLeavesControlsFree:target]) {
            _menuPosition = CGPointMake((target.x - area.origin.x) / area.size.width,
                                        (target.y - area.origin.y) / area.size.height);
            _menuMoved = YES;
            [NSUserDefaults.standardUserDefaults setObject:NSStringFromCGPoint(_menuPosition) forKey:k_menu_position_key];
        }
    }
    _menu.center = self.menuCenter;
}
- (CGFloat)buttonDistance:(int)b point:(CGPoint)p {
    CGFloat u = self.u;
    if (_native) { CGPoint c; CGFloat r; [self nat:b centre:&c radius:&r]; return dist(p, c) / MAX(r * 1.25, 22); }
    if (isDrop(b)) return dist(p, [self dropCenter:b]) / MAX([self dropR:b] * 1.35, _layout.separated ? 22 : 0);
    if (isClick(b)) return dist(p, [self clickCenter:b]) / MAX(K_CLICK_R * u * 1.35, _layout.separated ? 22 : 0);
    CGRect r = CGRectInset([self pillRect:b], -8 * u, -8 * u);
    if (!_layout.separated && !CGRectContainsPoint(r, p)) return CGFLOAT_MAX;
    CGFloat w = MAX(r.size.width, _layout.separated ? 28 : 0), h = MAX(r.size.height, _layout.separated ? 28 : 0);
    return MAX(fabs(p.x - CGRectGetMidX(r)) / (w / 2), fabs(p.y - CGRectGetMidY(r)) / (h / 2));
}
- (int)btnAt:(CGPoint)p {   // Locked at touch-down; nearest normalized target wins overlapping separated-layout hits.
    int best = -1; CGFloat distance = 1;
    if (_native) {   // Native: every key is locked at touch-down, the nearest within 1.25 times its radius (at least 22 points)
        for (int i = 0; i < (int)(sizeof k_nat / sizeof *k_nat); i++) { CGFloat d = [self buttonDistance:k_nat[i] point:p]; if (d <= 1 && (best < 0 || d < distance)) { best = k_nat[i]; distance = d; } }
        return best;
    }
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) { int b = k_btns[i];
        if (fullOnly(b) && !_full) continue;
        CGFloat d = [self buttonDistance:b point:p];
        if (d <= 1 && (best < 0 || d < distance)) {
            best = b; distance = d;
            if (!_layout.separated) return b;
        }
    }
    return best;
}
- (BOOL)menuTakes:(CGPoint)p {   // the menu button takes a touch in its hit circle unless a locked key's target is nearer (the drawn keys are hidden in Tap and with a controller)
    if (_menu.hidden || _menuDragging) return NO;
    CGFloat distance = dist(p, _menu.center), radius = self.menuHitRadius;
    if (distance > radius) return NO;
    if (_tap || _padOff || (_layout.separated && !CGRectContainsPoint(_layout.controls, p))) return YES;
    int hit = [self btnAt:p];
    return hit < 0 || distance / radius < [self buttonDistance:hit point:p];
}
- (uint64_t)faceAt:(CGPoint)p {   // keys under the finger in the diamond (between two keys both count)
    uint64_t m = 0; CGFloat r = self.faceHitR;
    for (int b = B_A; b <= B_Y; b++) if (dist(p, [self facePos:b]) <= r) m |= 1ull << b;
    return m;
}
- (uint64_t)dpadAt:(CGPoint)p {   // 8 directions: 45° each, diagonals press two keys; a small centre circle counts as none
    CGPoint c = self.dpadCenter; CGFloat dx = p.x - c.x, dy = p.y - c.y;
    if (hypot(dx, dy) < self.dpadR * 0.25) return 0;
    double a = atan2(-dy, dx) * 180 / M_PI; uint64_t m = 0;
    if (a > -67.5 && a < 67.5) m |= 1ull << B_RIGHT;
    if (a > 22.5 && a < 157.5) m |= 1ull << B_UP;
    if (a > 112.5 || a < -112.5) m |= 1ull << B_LEFT;
    if (a < -22.5 && a > -157.5) m |= 1ull << B_DOWN;
    return m;
}
- (CGPoint)knobOffset:(int)i {   // knob offset from the stick centre (clamped to the stick radius)
    if (!_stick[i]) return CGPointZero;
    CGPoint h = [self stickCentre:i]; CGFloat dx = _stickNow[i].x - h.x, dy = _stickNow[i].y - h.y, d = hypot(dx, dy), R = [self stickR:i];
    if (d > R) { dx *= R / d; dy *= R / d; }
    return CGPointMake(dx, dy);
}

// ---- Touch ----
- (void)recompute {
    uint64_t face = 0; for (UITouch *t in _faceOf) face |= [_faceOf objectForKey:t].unsignedLongLongValue;
    uint64_t btn = 0, dpad = 0;
    for (UITouch *t in _owner) { uint64_t v = [_owner objectForKey:t].unsignedLongLongValue; int c = (int)(v & 0xff);
        if (c == C_BTN) btn |= 1ull << (v >> 8);
        else if (c == C_DPAD) dpad |= [self dpadAt:[t locationInView:self]]; }
    int32_t ax[4] = {0};
    for (int i = 0; i < 2; i++) {
        CGPoint o = [self knobOffset:i]; CGFloat R = [self stickR:i], d = hypot(o.x, o.y), dz = R * K_DEAD;
        if (d <= dz) continue;
        CGFloat m = fmin((d - dz) / (R * K_FULL - dz), 1) / d;   // outside the dead zone: 0 rising to full at the full-tilt radius
        ax[i * 2] = (int32_t)lrint(o.x * m * 32767); ax[i * 2 + 1] = (int32_t)lrint(-o.y * m * 32767);   // host: up is positive; rounded so full tilt is exactly 32767
    }
    BOOL changed = face != _faceBits || dpad != _dpadBits || btn != _btnBits;
    uint64_t pressed = (face | dpad | btn) & ~(_faceBits | _dpadBits | _btnBits);
    unsigned gripping = (_stick[0] ? 1u : 0) | (_stick[1] ? 2u : 0);
    if (pressed || (gripping & ~_hapticSticks)) {
        [_touchFeedback impactOccurredWithIntensity:0.6]; [_touchFeedback prepare];
    }
    _hapticSticks = gripping;
    _faceBits = face; _dpadBits = dpad; _btnBits = btn;
    pthread_mutex_lock(&g_mu);
    g_touch_btn = face | dpad | btn; g_touch_lx = ax[0]; g_touch_ly = ax[1]; g_touch_rx = ax[2]; g_touch_ry = ax[3];
    pthread_mutex_unlock(&g_mu);
    publish();
    BOOL stick = _stick[0] != nil;   // only the left stick is drawn: the right one needs no refresh
    if (changed || stick || _stickShown) [self refresh];   // also refresh on the stick release so the knob returns to the centre
    _stickShown = stick;
}
// Touches no control takes go to the game's touch screen, normalized on front_ios.m's actual 16:9 viewport (including portrait and tabletop splits): Super Mario Galaxy's pointer in handheld mode (profile op_mode). The host reports them only in handheld mode, as on the Switch (hle_hid.c touch_read)
- (void)pushGame {
    CGRect b = _layout.game;
    if (b.size.width <= 0 || b.size.height <= 0) { dm_touch_set(NULL, 0); return; }
    dm_touch t[16]; int n = 0;
    for (int i = 0; i < 16; i++) if (_game[i]) {
        CGPoint p = dm_game_touch_point(b, [_game[i] locationInView:self]);
        t[n++] = (dm_touch){(uint32_t)i, (float)p.x, (float)p.y};
    }
    dm_touch_set(t, n);
}
- (BOOL)gameBegin:(UITouch *)t {
    if (!dm_game_touch_begins(_layout, [t locationInView:self])) { [_owner setObject:@(C_OUTSIDE) forKey:t]; return NO; }
    for (int i = 0; i < 16; i++) if (!_game[i]) { _game[i] = t; [_owner setObject:@(C_GAME | (uint64_t)i << 8) forKey:t]; return YES; }
    return NO;
}
// While an offline HTML page is shown over the picture (web_apple.m front_web_touch), a touch no control would take goes to the page instead of the game's touch screen:
// the gamepad lets it through. The same tests as touchesBegan
int front_web_touch(void);
- (BOOL)controlAt:(CGPoint)p {
    if (_padOff || (_layout.separated && !CGRectContainsPoint(_layout.controls, p))) return NO;
    if (_tap) return NO;
    if (_native) return YES;   // keys, and the two sticks take the rest
    if ([self btnAt:p] >= 0) return YES;
    if (dist(p, self.faceCenter) / (self.faceGap + MAX(self.faceR * 1.6, self.faceHitR)) <= 1) return YES;
    if (_full && dist(p, self.dpadCenter) / MAX(self.dpadR * K_DPAD_GRAB, _layout.separated ? 22 : 0) < 1) return YES;
    if (!_stick[0] && dist(p, self.stickHome) / MAX([self stickR:0] * K_STICK_GRAB, _layout.separated ? 22 : 0) < 1) return YES;
    return _full && !_stick[1] && [self inRightArea:p];
}
- (UIView *)hitTest:(CGPoint)p withEvent:(UIEvent *)e {
    UIView *v = [super hitTest:p withEvent:e];   // before showMenu: an auto-hidden button (alpha 0) is skipped, so the touch that brings it back does not open it
    if (_menuMode == DmMenuModeFade && e && e.type == UIEventTypeTouches) {   // every touch, also one a web view below takes (nil)
        if (_menu.alpha == 0) _menuRevealedAt = e.timestamp;
        [self showMenu];
    }
    return v == self && front_web_touch() && ![self controlAt:p] ? nil : v;
}
static BOOL isDirectScreenTouch(UITouch *t) {
    if (![t respondsToSelector:@selector(type)]) return YES;
    return t.type != UITouchTypeIndirect && t.type != UITouchTypeIndirectPointer;
}
- (void)touchesBegan:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    if (_editing) { [self editBegan:ts]; return; }
    BOOL game = NO;
    if (_menuMode == DmMenuModeFade) [self showMenu];
    if (_kbHidden && !_padConnected) {
        for (UITouch *t in ts) {
            if (isDirectScreenTouch(t)) {
                _kbHidden = NO;
                [self updateControlsVisibility];
                break;
            }
        }
    }
    for (UITouch *t in ts) {
        if (_padOff) { game |= [self gameBegin:t]; continue; }
        CGPoint p = [t locationInView:self];
        if (_layout.separated && !CGRectContainsPoint(_layout.controls, p)) { game |= [self gameBegin:t]; continue; }
        int hit = _tap ? -1 : [self btnAt:p];   // the menu button took its own touches (menuTakes)
        if (hit >= 0) { [_owner setObject:@(C_BTN | (uint64_t)hit << 8) forKey:t]; continue; }
        if (_native) {   // Native: the left half holds the left stick (centred on its ring when the touch lands on it, else where it lands), the right half the camera
            int idx = p.x < CGRectGetMidX(_layout.controls) ? 0 : 1;
            if (_stick[idx]) { game |= [self gameBegin:t]; continue; }
            if (idx == 0) { CGPoint h = self.natStickHome; _lCentre = dist(p, h) <= N_RING_R * self.gu ? h : p; } else _rCentre = p;
            [_owner setObject:@(C_STICK | (uint64_t)idx << 8) forKey:t]; _stick[idx] = t; _stickNow[idx] = p;
            continue;
        }
        if (_tap) { game |= [self gameBegin:t]; continue; }
        // diamond, D-pad, left stick: take the one with the smallest distance / grab radius, if it is <= 1
        CGFloat best = 1; int kind = C_NONE, idx = 0;
        CGFloat f = dist(p, self.faceCenter) / (self.faceGap + MAX(self.faceR * 1.6, self.faceHitR)); if (f <= best) { best = f; kind = C_FACE; }
        if (_full) { CGFloat d = dist(p, self.dpadCenter) / MAX(self.dpadR * K_DPAD_GRAB, _layout.separated ? 22 : 0); if (d < best) { best = d; kind = C_DPAD; } }
        if (!_stick[0]) { CGFloat s = dist(p, self.stickHome) / MAX([self stickR:0] * K_STICK_GRAB, _layout.separated ? 22 : 0); if (s < best) { best = s; kind = C_STICK; } }
        if (kind == C_NONE && _full && !_stick[1] && [self inRightArea:p]) { kind = C_STICK; idx = 1; _rCentre = p; }   // the right stick: centred where the touch lands
        if (kind == C_FACE) { [_owner setObject:@(C_FACE) forKey:t]; [_faceOf setObject:@([self faceAt:p]) forKey:t]; }
        else if (kind == C_DPAD) [_owner setObject:@(C_DPAD) forKey:t];
        else if (kind == C_STICK) { [_owner setObject:@(C_STICK | (uint64_t)idx << 8) forKey:t]; _stick[idx] = t; _stickNow[idx] = p; }
        else game |= [self gameBegin:t];
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)touchesMoved:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    if (_editing) { [self editMoved:ts]; return; }
    BOOL game = NO;
    for (UITouch *t in ts) {
        uint64_t v = [_owner objectForKey:t].unsignedLongLongValue; int c = (int)(v & 0xff); CGPoint p = [t locationInView:self];
        if (c == C_FACE) [_faceOf setObject:@([self faceAt:p]) forKey:t];
        else if (c == C_STICK) { _stickNow[v >> 8] = p;
            if ((v >> 8) == 1) { CGFloat d = dist(p, _rCentre), R = [self stickR:1];   // the right stick's centre follows a finger past its radius, so turning back responds at once
                if (d > R) _rCentre = CGPointMake(p.x - (p.x - _rCentre.x) * R / d, p.y - (p.y - _rCentre.y) * R / d); } }
        else if (c == C_GAME) game = YES;
        else if (c == C_OUTSIDE && dm_game_touch_enters(_layout, p)) game |= [self gameBegin:t];   // from beside the picture onto it: a press at the edge, as a finger sliding from a console's bezel onto its screen
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)endTouches:(NSSet<UITouch *> *)ts tapped:(BOOL)ended {
    BOOL game = NO;
    if (ended) for (UITouch *t in ts) if (([_owner objectForKey:t].unsignedLongLongValue & 0xff) == C_GAME) { [self pushGame]; break; }   // where the finger left the glass can be past its last move: the game reads the lift there
    for (UITouch *t in ts) {
        uint64_t v = [_owner objectForKey:t].unsignedLongLongValue;
        if ((v & 0xff) == C_GAME && (v >> 8) < 16) { _game[v >> 8] = nil; game = YES; }
        [_owner removeObjectForKey:t]; [_faceOf removeObjectForKey:t]; for (int i = 0; i < 2; i++) if (t == _stick[i]) _stick[i] = nil;
    }
    if (game) [self pushGame];
    [self recompute];
}
- (void)touchesEnded:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { if (_editing) { [self editEnded:ts]; return; } [self endTouches:ts tapped:YES]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e { if (_editing) { [self editEnded:ts]; return; } [self endTouches:ts tapped:NO]; }
- (void)reset { [_owner removeAllObjects]; [_faceOf removeAllObjects]; _stick[0] = _stick[1] = nil; for (int i = 0; i < 16; i++) _game[i] = nil; [self pushGame]; [self recompute]; }

// ---- Shapes ----
static CGPathRef circlePath(CGPoint c, CGFloat r) { return CGPathCreateWithEllipseInRect(CGRectMake(c.x - r, c.y - r, 2 * r, 2 * r), NULL); }
static CGPathRef dropPath(CGPoint c, CGFloat r, CGFloat tipAngle, CGFloat round) {   // teardrop: circle + two tangents meeting at the tip, tip slightly rounded
    CGFloat d = r * K_DROP_TIP, th = acos(r / d);
    CGPoint tip = CGPointMake(c.x + d * cos(tipAngle), c.y + d * sin(tipAngle));
    CGPoint p1 = CGPointMake(c.x + r * cos(tipAngle + th), c.y + r * sin(tipAngle + th)), p2 = CGPointMake(c.x + r * cos(tipAngle - th), c.y + r * sin(tipAngle - th));
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, p2.x, p2.y);
    CGPathAddArcToPoint(p, NULL, tip.x, tip.y, p1.x, p1.y, round);
    CGPathAddArc(p, NULL, c.x, c.y, r, tipAngle + th, tipAngle - th + 2 * M_PI, false);
    CGPathCloseSubpath(p); return p;
}
static CGPathRef armPath(CGPoint c, CGFloat R, CGFloat w, CGFloat in, CGFloat angle, CGFloat round) {   // one D-pad arm: an upward pentagon (tip toward the centre) rotated by angle around the centre
    CGPoint v[5] = {{-w, -R}, {w, -R}, {w, -(in + w)}, {0, -in}, {-w, -(in + w)}};
    CGFloat cs = cos(angle), sn = sin(angle);
    for (int i = 0; i < 5; i++) v[i] = CGPointMake(c.x + v[i].x * cs - v[i].y * sn, c.y + v[i].x * sn + v[i].y * cs);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, (v[4].x + v[0].x) / 2, (v[4].y + v[0].y) / 2);
    for (int i = 0; i < 5; i++) CGPathAddArcToPoint(p, NULL, v[i].x, v[i].y, v[(i + 1) % 5].x, v[(i + 1) % 5].y, round);
    CGPathCloseSubpath(p); return p;
}
static void setPath(CAShapeLayer *l, CGPathRef p) { l.path = p; l.shadowPath = p; CGPathRelease(p); }
static void placeLabel(CATextLayer *t, CGPoint c, CGFloat fs) {
    CTFontRef f = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, fs, NULL);
    t.font = f; t.fontSize = fs;
    CGFloat h = CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f), w = fs * 3;
    t.frame = CGRectMake(c.x - w / 2, c.y - h / 2, w, h);
    CFRelease(f);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIWindowScene *ws = self.window.windowScene; if (ws) atomic_store(&g_iface_orient, (int)ws.effectiveGeometry.interfaceOrientation);
    CGFloat u = self.u;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    CGFloat scale = MAX(self.traitCollection.displayScale, 1);
    for (int b = 0; b < B_N; b++) if (_label[b] && _label[b].contentsScale != scale) {
        _label[b].contentsScale = scale; [_label[b] setNeedsDisplay];
    }
    _controls.frame = self.layer.bounds;
    for (int b = B_A; b <= B_Y; b++) { CGPoint c = [self facePos:b]; setPath(_key[b], circlePath(c, self.faceR)); placeLabel(_label[b], c, 20 * u); }
    for (int i = 0; i < (int)(sizeof k_btns / sizeof *k_btns); i++) { int b = k_btns[i];
        if (isDrop(b)) {
            BOOL right = b == B_ZR || b == B_R; CGPoint c = [self dropCenter:b];
            setPath(_key[b], dropPath(c, [self dropR:b], right ? -M_PI_4 : -3 * M_PI_4, 4 * u)); placeLabel(_label[b], c, 16 * u);   // tip toward the near top corner
        } else if (isClick(b)) {
            CGPoint c = [self clickCenter:b]; setPath(_key[b], circlePath(c, K_CLICK_R * u)); placeLabel(_label[b], c, 13 * u);
        } else {
            CGRect rc = [self pillRect:b];
            setPath(_key[b], CGPathCreateWithRoundedRect(rc, rc.size.height / 2, rc.size.height / 2, NULL)); placeLabel(_label[b], CGPointMake(CGRectGetMidX(rc), CGRectGetMidY(rc)), 18 * u);
        }
    }
    static const struct { int b; CGFloat angle; } arms[] = {{B_UP, 0}, {B_RIGHT, M_PI_2}, {B_DOWN, M_PI}, {B_LEFT, -M_PI_2}};   // the same arm in 90° steps
    for (int i = 0; i < 4; i++) setPath(_key[arms[i].b], armPath(self.dpadCenter, self.dpadR, K_ARM_W * u, K_ARM_IN * u, arms[i].angle, 6 * u));
    CGFloat mr = _native ? N_TOP_R * self.gu : K_MENU_R * u; CGPoint mc = self.menuCenter;
    if (_menuDragging) {
        CGRect area = self.menuTravelArea;
        if (!CGRectIsEmpty(area))
            mc = CGPointMake(MIN(CGRectGetMaxX(area), MAX(CGRectGetMinX(area), _menu.center.x)),
                             MIN(CGRectGetMaxY(area), MAX(CGRectGetMinY(area), _menu.center.y)));
    }
    _menu.frame = CGRectMake(mc.x - mr, mc.y - mr, 2 * mr, 2 * mr); _menu.layer.cornerRadius = mr;
    _menu.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_menu.bounds].CGPath;
    if (_native && pad_theme() != 2) { _menu.backgroundColor = k_menuFill; _menu.layer.borderColor = k_menuLine.CGColor; _menu.layer.borderWidth = 1.5; _menu.tintColor = k_text; }
    else if (_native) { _menu.backgroundColor = g_glassIdle; _menu.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.45].CGColor; _menu.layer.borderWidth = 1.2; _menu.tintColor = [UIColor colorWithWhite:1 alpha:0.95];
                   _menu.layer.shadowOpacity = 0.10; _menu.layer.shadowRadius = 6; _menu.layer.shadowOffset = CGSizeMake(0, 2); }
    else { _menu.backgroundColor = k_menuFill; _menu.layer.borderColor = k_menuLine.CGColor; _menu.layer.borderWidth = 1.5; _menu.tintColor = k_text;
           _menu.layer.shadowOpacity = 0.2; _menu.layer.shadowRadius = 3; _menu.layer.shadowOffset = CGSizeMake(0, 1); }
    [_menu setImage:[UIImage systemImageNamed:_native ? @"ellipsis" : @"gearshape.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:(_native ? 11 * self.gu : 13 * u) weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    [self layoutNative:scale];
    setPath(_ring, circlePath(self.stickHome, [self stickR:0]));
    CGFloat k = K_KNOB_R * u; _knob.bounds = CGRectMake(0, 0, 2 * k, 2 * k);
    setPath(_knob, circlePath(CGPointMake(k, k), k));
    CAShapeLayer *in = (CAShapeLayer *)_knob.sublayers.firstObject; CGPathRef ip = circlePath(CGPointMake(k, k), k * 0.62);
    in.frame = _knob.bounds; in.path = ip; CGPathRelease(ip);
    [CATransaction commit];
    [self refresh];
}
// Native: the glass keys and the stick, made again at each layout (sizes and places follow the screen); refresh only moves the stick and swaps the pressed fills
- (void)layoutNative:(CGFloat)scale {
    _nat.frame = self.layer.bounds;
    for (CALayer *l in [_nat.sublayers copy]) [l removeFromSuperlayer];
    for (int b = 0; b < B_N; b++) { _nk[b] = nil; _nbase[b] = nil; }
    if (!_native) { _nring = _nknob = nil; _nknobBase = nil; return; }
    CGFloat g = self.gu;
    _nring = glassDisc(N_RING_R * g, NULL); _nring.position = self.natStickHome; [_nat addSublayer:_nring];
    if (pad_theme() != 2) ((CAShapeLayer *)_nring.sublayers.firstObject).fillColor = k_ringFill.CGColor;   // the stick's ring in the theme's own fill
    CAShapeLayer *kb = nil; _nknob = glassDisc(N_KNOB_R * g, &kb); _nknobBase = kb; _nknob.position = self.natStickHome; [_nat addSublayer:_nknob];
    static NSString *const sym[B_N] = { [B_A] = @"arrow.2.circlepath", [B_B] = @"arrow.uturn.backward", [B_X] = @"chevron.up.2", [B_R] = @"shield.lefthalf.filled", [B_L] = @"l.button.roundedbottom.horizontal", [B_ZL] = @"sparkles", [B_ZR] = @"scope", [B_PLUS] = @"line.3.horizontal", [B_MINUS] = @"map", [B_LEFT] = @"arrowtriangle.left.fill", [B_UP] = @"arrowtriangle.up.fill", [B_RIGHT] = @"arrowtriangle.right.fill", [B_DOWN] = @"arrowtriangle.down.fill" };
    static NSString *const chip[B_N] = { [B_A] = @"A", [B_B] = @"B", [B_X] = @"X", [B_Y] = @"Y", [B_R] = @"R", [B_L] = @"L", [B_ZL] = @"ZL", [B_ZR] = @"ZR", [B_PLUS] = @"+", [B_MINUS] = @"\u2212" };
    for (int i = 0; i < (int)(sizeof k_nat / sizeof *k_nat); i++) { int b = k_nat[i]; CGPoint c; CGFloat r; [self nat:b centre:&c radius:&r];
        CAShapeLayer *base = nil; CALayer *d = glassDisc(r, &base); d.position = c; base.fillColor = nat_fill(b, NO).CGColor; if (pad_theme() != 2) base.strokeColor = k_kline[b].CGColor;
        if (b == B_Y) glassSword(d, 24 * g); else glassSymbol(d, sym[b], (b == B_A ? 17 : b == B_PLUS || b == B_MINUS ? 11 : b >= B_LEFT ? 10 : b == B_X ? 14 : b == B_Y ? 12 : 15) * g, scale);
        if (b < B_LEFT) glassChip(d, chip[b], b == B_R || b == B_L || b == B_ZL || b == B_ZR, scale);
        [_nat addSublayer:d]; _nk[b] = d; _nbase[b] = base;
    }
}
- (void)safeAreaInsetsDidChange { [super safeAreaInsetsDidChange]; [self setNeedsLayout]; }
- (void)refresh {   // pressed state → fill, sticks → knob position
    uint64_t all = _faceBits | _dpadBits | _btnBits;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    for (int b = 0; b < B_N; b++) { BOOL on = (all >> b) & 1;
        _key[b].fillColor = (on ? k_kon[b] : k_kidle[b]).CGColor; _label[b].foregroundColor = (on ? k_ktextOn[b] : k_ktext[b]).CGColor; }
    CGPoint h = self.stickHome, o = [self knobOffset:0];
    _knob.position = CGPointMake(h.x + o.x, h.y + o.y); _knob.fillColor = (_stick[0] ? k_knobOn : k_knobIdle).CGColor;
    if (_native) {   // pressed: the base turns light blue and the disc grows a little; the stick's ring sits where it is held, its knob follows the thumb
        for (int i = 0; i < (int)(sizeof k_nat / sizeof *k_nat); i++) { int b = k_nat[i]; BOOL on = (all >> b) & 1;
            _nbase[b].fillColor = nat_fill(b, on).CGColor; _nk[b].transform = on ? CATransform3DMakeScale(1.06, 1.06, 1) : CATransform3DIdentity; }
        CGPoint c = [self stickCentre:0]; _nring.position = c; _nknob.position = CGPointMake(c.x + o.x, c.y + o.y);
        _nknobBase.fillColor = (pad_theme() == 2 ? (_stick[0] ? g_glassOn : g_glassIdle) : (_stick[0] ? k_knobOn : k_knobIdle)).CGColor;
    }
    [CATransaction commit];
}

- (void)updateControlsVisibility {
    BOOL hidden = _padConnected || _kbHidden;
    if (_padOff == hidden) return;
    _padOff = hidden;
    _controls.hidden = hidden;
    if (hidden && !_tap) [self reset];
    [self setNeedsLayout];   // recheck the movable gear against visible/hidden controls
}
- (BOOL)keyboardAllowed {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    UIWindow *window = self.window;
    if (!window || !window.isKeyWindow) return NO;
    UIWindowScene *scene = window.windowScene;
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return NO;
    if (window.rootViewController.presentedViewController) return NO;
    if (_menuIsOpen || _textEditing.anyObject != nil) return NO;
    return YES;
}
- (void)handleKeyboard:(GCKeyboardInput *)keyboard keyCode:(GCKeyCode)keyCode pressed:(BOOL)pressed {
    if (![self keyboardAllowed]) { kbd_reset(); return; }
    if (cp_handle_key(keyCode, pressed)) return;
    BOOL cmd = [keyboard buttonForKeyCode:GCKeyCodeLeftGUI].isPressed || [keyboard buttonForKeyCode:GCKeyCodeRightGUI].isPressed;
    if (pressed && (cmd || keyCode == GCKeyCodeLeftGUI || keyCode == GCKeyCodeRightGUI)) return;
    BOOL shift = [keyboard buttonForKeyCode:GCKeyCodeLeftShift].isPressed || [keyboard buttonForKeyCode:GCKeyCodeRightShift].isPressed;
    if (kbd_key(keyCode, pressed, shift) && pressed && !_padConnected && !_kbHidden) {
        _kbHidden = YES;
        [self updateControlsVisibility];
    }
}
- (void)keyboardChanged:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self keyboardChanged:note]; });
        return;
    }
    if (g_view != self) return;
    GCKeyboard *gone = [note.name isEqualToString:GCKeyboardDidDisconnectNotification] ? note.object : nil;
    GCKeyboard *now = GCKeyboard.coalescedKeyboard;
    if (gone && now == gone) now = nil;
    GCKeyboard *was = _keyboard;
    if (gone && was && gone != was && now == was) return;   // stale disconnect for an earlier keyboard
    if (was && was != now && g_kbd_owner == self) was.keyboardInput.keyChangedHandler = nil;
    _keyboard = now;
    if (now != was) _kbHidden = NO;
    kbd_reset();
    if (now != was) {
        if (now) LOG("front end: physical keyboard connected (%s)", now.vendorName.UTF8String ?: "keyboard");
        else LOG("front end: physical keyboard disconnected");
    }
    if (now) {
        now.handlerQueue = dispatch_get_main_queue();
        g_kbd_owner = self;
        __weak DmGamepad *weakSelf = self;
        now.keyboardInput.keyChangedHandler = ^(GCKeyboardInput *keyboard, GCDeviceButtonInput *key, GCKeyCode keyCode, BOOL pressed) {
            (void)key;
            DmGamepad *view = weakSelf;
            if (!view || g_view != view || keyboard != view->_keyboard.keyboardInput) return;
            [view handleKeyboard:keyboard keyCode:keyCode pressed:pressed];
        };
    } else if (g_kbd_owner == self) {
        g_kbd_owner = nil;
    }
    [self updateControlsVisibility];
}
- (void)keyboardTextChanged:(NSNotification *)note {
    if (g_view != self) return;
    id obj = note.object ?: self;
    BOOL began = [note.name isEqualToString:UITextFieldTextDidBeginEditingNotification] ||
                 [note.name isEqualToString:UITextViewTextDidBeginEditingNotification];
    if (began) [_textEditing addObject:obj];
    else [_textEditing removeObject:obj];
    kbd_reset();
}
- (void)windowResignedKey:(NSNotification *)note {
    if (g_view != self) return;
    if (!note.object || note.object == self.window) kbd_reset();
}

// ---- Physical controllers ----
// Each supported controller is a player of its own, as on the Mac (front_mac.m): it holds a slot (pad_slots.h: player 1 first, a reconnected controller
// gets its player back) and goes to dm_pad_set_player, and hle_hid.c reports player n on its own npad while the slot is held (dm_pad_players). Player 1's controller is ORed
// with the touch gamepad; a one-player game that supports only No1 / Handheld still sees every controller as player 1 (hle_hid.c). Each player has its controller's rumble and
// gyro; the phone's gyro is player 1's. With DM_PAD_MERGE=1 every controller is player 1, as before (the last one moved wins). With DM_PAD_PRESS_TO_JOIN=1 a controller is
// no player until one of its buttons is pressed, then it is the lowest player free (pad_slot_take_lowest), as on the Mac: the players choose their order
static pad_slots g_slots;
static pad_map g_padmap;   // DM_PAD_MAP (input_map.h): standard button remaps and Switch 2 GL / GR back buttons
static GCController *g_held[DM_PLAYERS];   // the controller of each slot, kept alive while it holds it (the slot table keys on its pointer)
static int g_merge, g_press_to_join;
static const char *pad_name(GCController *c);
static void pad_lights(GCController *c, int p);
static void npad_name(int p, char *out, size_t cap);
static int cp_poll(void);
static int s2pad_player(s2_pad *d);
static void s2pad_read(s2_pad *d);
static int g_merge_s2_rumble;   // DM_PAD_MERGE: player 1's rumble goes to the Switch 2 pads (merge_rumble_to_s2)
static void merge_rumble_to_s2(int on);
static void pad_report(GCController *c, uint64_t m, float lx, float ly, float rx, float ry) {
    m = pad_map_apply(&g_padmap, m);
    int p = g_merge ? 0 : pad_slot_of(&g_slots, (__bridge const void *)c); if (p < 0 && !g_press_to_join) return;
    if (p < 0) {   // DM_PAD_PRESS_TO_JOIN=1: it joins at its first button, a press the game also gets
        char nb[16];
        if (!m) return;
        if ((p = pad_slot_take_lowest(&g_slots, (__bridge const void *)c, pad_name(c))) < 0) { LOG("controller '%s': a button pressed, but all %d players are taken", pad_name(c), DM_PLAYERS); return; }
        g_held[p] = c; pad_lights(c, p); dm_motion_attach(c, p); dm_pad_players(pad_slot_mask(&g_slots));
        npad_name(p, nb, sizeof nb); LOG("controller '%s': a button pressed: player %d (npad %s)", pad_name(c), p + 1, nb);
    }
    if (cp_poll()) return;   // the controller applet's prompt has the controllers (front_ctrl_support)
    if (g_merge_s2_rumble && m) merge_rumble_to_s2(0);   // DM_PAD_MERGE: a button on this controller takes player 1's rumble back from a Switch 2 pad
    dm_haptics_apple_controller(p, c);
    int left_side = !c.extendedGamepad && [c.productCategory isEqualToString:@"Nintendo Switch Joy-Con (R)"] ? 1 : 0;
    int32_t st[4];
    stick_deadzone_stick_f(lx, ly, stick_deadzone_for(left_side, STICK_DEADZONE_GC_DEFAULT), &st[0], &st[1]);
    stick_deadzone_stick_f(rx, ry, stick_deadzone_for(1, STICK_DEADZONE_GC_DEFAULT), &st[2], &st[3]);
    dm_pad_set_player(p, m, st[0], st[1], st[2], st[3]);
}
// iOS presents a lone Joy-Con sideways through live input, with no extended gamepad (#2971).
// Its direction pad is the stick and the face buttons go by position, as in SDL's Apple mapping.
static GCControllerLiveInput *pad_live_input(GCController *c) {
    NSString *category = c.productCategory;
    if ([category isEqualToString:@"Nintendo Switch Joy-Con (L)"] || [category isEqualToString:@"Nintendo Switch Joy-Con (R)"]) return c.input;
    return nil;
}
static id<GCDirectionPadElement> pad_live_stick(GCControllerLiveInput *input) {
    return input.dpads[GCInputLeftThumbstick] ?: input.dpads[GCInputDirectionPad];
}
static BOOL pad_usable(GCController *c) {
    if (c.extendedGamepad) return YES;
    GCControllerLiveInput *input = pad_live_input(c);
    return pad_live_stick(input) || input.buttons[GCInputButtonA] || input.buttons[GCInputButtonX];
}
static uint64_t pad_live_buttons(GCControllerLiveInput *input) {
    uint64_t m = 0;
    #define K(name, bit) if (input.buttons[name].pressedInput.pressed) m |= 1ull << bit
    K(GCInputButtonX, B_A); K(GCInputButtonA, B_B); K(GCInputButtonY, B_X); K(GCInputButtonB, B_Y);
    K(GCInputLeftShoulder, B_L); K(GCInputRightShoulder, B_R); K(GCInputLeftTrigger, B_ZL); K(GCInputRightTrigger, B_ZR);
    K(GCInputButtonMenu, B_PLUS); K(GCInputButtonOptions, B_MINUS); K(GCInputLeftThumbstickButton, B_LS);
    #undef K
    return m;
}
static void read_pad(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (!g) {
        GCControllerLiveInput *input = pad_live_input(c);
        if (!input) return;
        id<GCDirectionPadElement> stick = pad_live_stick(input);
        pad_report(c, pad_live_buttons(input), stick.xAxis.value, stick.yAxis.value, 0, 0);
        return;
    }
    _Static_assert(DM_BTN_A == 1u << B_A && DM_BTN_B == 1u << B_B && DM_BTN_X == 1u << B_X && DM_BTN_Y == 1u << B_Y, "face button bits");
    uint64_t m = dm_pad_face_ab(g, g_ab_xbox);   // by position, a Nintendo pad by its labels (DM_PAD_AB=xbox swaps A and B)
    #define K(btn, bit) if (btn.isPressed) m |= 1ull << bit
    K(g.leftShoulder, B_L); K(g.rightShoulder, B_R); K(g.leftTrigger, B_ZL); K(g.rightTrigger, B_ZR);
    K(g.buttonMenu, B_PLUS); if (g.buttonOptions) K(g.buttonOptions, B_MINUS);
    if (g.leftThumbstickButton) K(g.leftThumbstickButton, B_LS); if (g.rightThumbstickButton) K(g.rightThumbstickButton, B_RS);
    K(g.dpad.left, B_LEFT); K(g.dpad.up, B_UP); K(g.dpad.right, B_RIGHT); K(g.dpad.down, B_DOWN);
    #undef K
    pad_report(c, m, g.leftThumbstick.xAxis.value, g.leftThumbstick.yAxis.value, g.rightThumbstick.xAxis.value, g.rightThumbstick.yAxis.value);
}
// Returns YES on first registration, so a controller waiting to join is logged once.
static int s2pad_blocked(void);
static BOOL pad_listen(GCController *c) {
    GCExtendedGamepad *g = c.extendedGamepad;
    if (g) {
        for (NSString *b in @[GCInputButtonHome, GCInputButtonShare]) c.physicalInputProfile.buttons[b].preferredSystemGestureState = GCSystemGestureStateDisabled;
        // Capture / Share takes a clean in-game screenshot (front_ios.m front_screenshot_take) in place of the system gesture
        GCControllerButtonInput *share = c.physicalInputProfile.buttons[GCInputButtonShare];
        if (share && !share.pressedChangedHandler) share.pressedChangedHandler = ^(GCControllerButtonInput *b, float v, BOOL down) {
            (void)b; (void)v;
            if (down) dispatch_async(dispatch_get_main_queue(), ^{ if (!s2pad_blocked()) front_screenshot_take(); });
        };
        if (g.valueChangedHandler) return NO;
        g.valueChangedHandler = ^(GCExtendedGamepad *profile, GCControllerElement *el) {
            (void)el;
            if (profile.valueChangedHandler) read_pad(profile.controller);
        };
    } else {
        // The system keeps Home and Capture for a lone Joy-Con, as before it had a game input route.
        GCControllerLiveInput *input = c.input;
        if (input.elementValueDidChangeHandler) return NO;
        __weak GCController *weak = c;
        input.elementValueDidChangeHandler = ^(id<GCDevicePhysicalInput> state, id<GCPhysicalInputElement> el) {
            (void)el;
            GCController *controller = weak;
            if (controller && state.elementValueDidChangeHandler) read_pad(controller);
        };
    }
    return YES;
}
static void pad_unlisten(GCController *c) {
    if (c.extendedGamepad) {
        c.extendedGamepad.valueChangedHandler = nil;
        c.physicalInputProfile.buttons[GCInputButtonShare].pressedChangedHandler = nil;
    } else pad_live_input(c).elementValueDidChangeHandler = nil;
}
static const char *pad_name(GCController *c) { return c.vendorName.UTF8String ?: "?"; }
// Player lights of player p (pad_apple.h), and a log line when it has a player
static void pad_lights(GCController *c, int p) {
    if (dm_pad_lights(c, p)) LOG("controller '%s': player lights %d", pad_name(c), p + 1);
    else if (p >= 0) LOG("controller '%s': player lights off (only players 1-4 have them)", pad_name(c));
}
static void npad_name(int p, char *out, size_t cap) { uint32_t id = dm_player_npad(p); if (id == 0x20) snprintf(out, cap, "handheld"); else snprintf(out, cap, "%u", id); }
// Switch 2 controllers over Bluetooth LE (pad_switch2_apple.h, shared with the Mac front end): a pad is a player's controller as a GameController one is, in the same slots.
// iOS cannot give the transport this device's Bluetooth address, so a controller is used without bonding: hold Sync on it after each start of the game
static const dm_switch2_front g_s2front;
static int g_s2_off;   // the app is in the background or resigning: no Switch 2 input reaches the game
static void pads_start(void) {
    pad_map_default(&g_padmap);
    const char *pm = getenv("DM_PAD_MAP");
    if (pm && *pm) { int bad = pad_map_parse(&g_padmap, pm); LOG("front end: controller buttons from DM_PAD_MAP (%s)%s", pm, bad ? ", malformed entries left out" : ""); }
    const char *e = getenv("DM_PAD_MERGE"); g_merge = e && atoi(e);
    e = getenv("DM_PAD_PRESS_TO_JOIN"); g_press_to_join = !g_merge && e && atoi(e);
    LOG("front end: %s", g_merge ? "every controller is player 1 (DM_PAD_MERGE)" : "each controller is a player of its own, the touch gamepad plays with player 1");
    if (g_press_to_join) LOG("front end: a controller becomes a player at its first button press, the lowest player free (DM_PAD_PRESS_TO_JOIN)");
    if (dm_pad_letters()) LOG("front end: non-Nintendo face buttons mapped by Xbox letters (DM_PAD_LETTERS)");
    { int dzl = stick_deadzone_env(0), dzr = stick_deadzone_env(1);
      if (dzl >= 0 || dzr >= 0) LOG("front end: controller stick deadzone override: L=%d%% R=%d%% (-1 keeps backend default)", dzl, dzr); }
    if (dm_switch2_start(&g_s2front)) LOG("front end: Switch 2 controllers: hold Sync on one to use it (no bonding on iOS: again after each start)");
}
static BOOL merge_pads_left(GCController *gone) {
    if (dm_switch2_pads()) return YES;
    for (GCController *c in GCController.controllers) if (c != gone && pad_usable(c)) return YES;
    return NO;
}
// Called at start and on every connect / disconnect (gone: the controller that was just removed, nil otherwise); returns whether a controller is in use
static BOOL pads_merged(GCController *gone) {
    if (gone) { pad_lights(gone, -1); dm_motion_detach(gone, 0); }
    BOOL any_gc = NO; int motion = 0;
    for (GCController *c in GCController.controllers) if (c != gone && pad_usable(c)) {
        if (c.motion.hasRotationRate) motion = 1;
        any_gc = YES; if (pad_listen(c)) pad_lights(c, 0);
        dm_motion_attach(c, 0);   // every controller is player 1: the last one moved drives its six-axis sensor
        read_pad(c);
    }
    if (!any_gc || !motion) dm_motion_clear(0);   // the phone's gyro (if on) takes over from its next sample
    if (!any_gc) dm_haptics_apple_controller(0, nil);
    BOOL any = any_gc || dm_switch2_pads() != NULL;
    if (!any) dm_pad_set(0, 0, 0, 0, 0);
    return any;
}
static BOOL pads_slotted(GCController *gone) {
    NSArray<GCController *> *now = GCController.controllers; char nb[16]; BOOL waiting = NO;
    for (int p = 0; p < DM_PLAYERS; p++) if (g_held[p] && (g_held[p] == gone || ![now containsObject:g_held[p]])) {
        npad_name(p, nb, sizeof nb); LOG("controller '%s' disconnected: player %d (npad %s) is free", pad_name(g_held[p]), p + 1, nb);
        pad_unlisten(g_held[p]); pad_lights(g_held[p], -1);
        dm_motion_detach(g_held[p], p);   // player 1's: the phone's gyro (if on) takes over from its next sample
        dm_haptics_apple_controller(p, nil);
        pad_slot_free(&g_slots, (__bridge const void *)g_held[p]); g_held[p] = nil;
        dm_pad_set_player(p, 0, 0, 0, 0, 0);   // nothing stays pressed
    }
    for (GCController *c in now) if (c != gone && pad_usable(c) && pad_slot_of(&g_slots, (__bridge const void *)c) < 0) {
        if (g_press_to_join) {   // a player at its first button (read_pad)
            waiting = YES;
            if (pad_listen(c)) {
                if (c.playerIndex != GCControllerPlayerIndexUnset) pad_lights(c, -1);
                LOG("controller '%s' connected: press a button to play (DM_PAD_PRESS_TO_JOIN)", pad_name(c));
            }
            continue;
        }
        int p = pad_slot_take(&g_slots, (__bridge const void *)c, pad_name(c));
        if (p < 0) {
            if (c.playerIndex != GCControllerPlayerIndexUnset) pad_lights(c, -1);
            LOG("controller '%s' connected: all %d players are taken, not used", pad_name(c), DM_PLAYERS);
            continue;
        }
        g_held[p] = c; pad_listen(c); pad_lights(c, p);
        dm_motion_attach(c, p);
        npad_name(p, nb, sizeof nb); LOG("controller '%s' connected: player %d (npad %s)%s", pad_name(c), p + 1, nb, c.motion.hasRotationRate ? ", with motion (gyro)" : "");
        read_pad(c);
    }
    for (s2_pad *d = dm_switch2_pads(); d; d = d->next) if (pad_slot_of(&g_slots, d) < 0) waiting = YES;
    dm_pad_players(pad_slot_mask(&g_slots));
    dispatch_async(dispatch_get_main_queue(), ^{ cp_poll(); });   // a controller came or went while the controller applet's prompt is up
    return waiting || pad_slot_mask(&g_slots) != 0;   // a controller waiting for its first press hides the touch gamepad too
}
// Nothing the controllers pressed stays pressed (resign active, user picker, controller prompt open); main queue
static void pads_release(void) {
    if (g_merge) { if (merge_pads_left(nil)) dm_pad_set(0, 0, 0, 0, 0); return; }
    for (int p = 0; p < DM_PLAYERS; p++) if (g_held[p]) dm_pad_set_player(p, 0, 0, 0, 0, 0);
    for (s2_pad *d = dm_switch2_pads(); d; d = d->next) { int p = s2pad_player(d); if (p >= 0) { dm_pad_set_player(p, 0, 0, 0, 0, 0); dm_joy_set(p, 0, 0, 0, 0); dm_joy_set(p, 1, 0, 0, 0); } }
}
// Each controller read as it is now (controller prompt closed); main queue
static void pads_reread(void) {
    if (g_merge) { for (GCController *c in GCController.controllers) if (pad_usable(c)) read_pad(c); }
    else for (int p = 0; p < DM_PLAYERS; p++) if (g_held[p]) read_pad(g_held[p]);
    for (s2_pad *d = dm_switch2_pads(); d; d = d->next) s2pad_read(d);
}
static _Atomic int g_remote_pad;   // a test build's controller on the computer (hle_romfs_stream.c pad_receiver)
- (void)padsChanged:(NSNotification *)note {
    GCController *c = note.object, *gone = [note.name isEqual:GCControllerDidDisconnectNotification] ? c : nil;
    if (gone) pad_unlisten(gone);   // even a controller still waiting for its first press can have a handler
    if (c) {
        BOOL usable = pad_usable(c);
        if (!usable || g_merge) LOG("controller %s: %s%s", gone ? "disconnected" : "connected", pad_name(c), usable ? "" : " (no supported gamepad profile: not used)");
    }
    BOOL any = (g_merge ? pads_merged(gone) : pads_slotted(gone)) || atomic_load(&g_remote_pad);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_padConnected && !any) self->_kbHidden = NO;
        self->_padConnected = any;
        [self updateControlsVisibility];
    });   // the touch gamepad hides while any controller is connected or after a mapped keyboard key press; recheck the gear when controls return
}
@end
void dm_remote_pad(int on) {   // any thread
    atomic_store(&g_remote_pad, on);
    dispatch_async(dispatch_get_main_queue(), ^{ [g_view padsChanged:nil]; });
}

// The controller applet's prompt (front.h front_ctrl_support, ctrl_prompt.h; GitHub issue #1640), as the Mac's (front_mac.m): the game asked for more players than it sees, and
// the game's thread waits while a card is up over the game. A controller that joins meanwhile is a player at once (its first button with DM_PAD_PRESS_TO_JOIN, its connection
// without) and the count follows. A and B are GameController's buttonA and buttonB on an extended pad, or the mapped A and B of a lone Joy-Con (the joining press does not count); the card's
// Done and Cancel buttons take touches, and its scrim keeps every other touch from the game and the touch gamepad. The game gets no controller input while it is up, nor
// until the A or B that closed it is let go. A front end passes the texts in the player's language as DM_CTRL_PROMPT_TEXT (cp_text). Main thread
static ctrl_prompt g_cp; static int g_cp_confirm, g_cp_cancel, g_cp_ok;
static UIView *g_cp_view; static UILabel *g_cp_count; static UIButton *g_cp_done_btn; static dispatch_semaphore_t g_cp_done;
@interface DmCtrlPrompt : NSObject @end
@implementation DmCtrlPrompt
- (void)done { g_cp_confirm = 1; cp_poll(); }
- (void)cancel { g_cp_cancel = 1; cp_poll(); }
@end
static DmCtrlPrompt *g_cp_target;
static void cp_buttons(int *a, int *b) {
    *a = *b = 0;
    for (GCController *c in GCController.controllers) {
        GCExtendedGamepad *g = c.extendedGamepad;
        if (g) { *a |= g.buttonA.isPressed; *b |= g.buttonB.isPressed; }
        else if (pad_usable(c)) {
            uint64_t m = pad_live_buttons(c.input);
            *a |= (m & DM_BTN_A) != 0; *b |= (m & DM_BTN_B) != 0;
        }
    }
    for (s2_pad *d = dm_switch2_pads(); d; d = d->next) s2_pad_ab(&d->st, a, b);   // Switch 2 controllers (pad_switch2_apple.h)
}
static int cp_waiting(void) {   // connected controllers that are no player yet
    int n = 0;
    if (!g_merge) for (GCController *c in GCController.controllers) if (pad_usable(c) && pad_slot_of(&g_slots, (__bridge const void *)c) < 0) n++;
    if (!g_merge) for (s2_pad *d = dm_switch2_pads(); d; d = d->next) if (pad_slot_of(&g_slots, d) < 0) n++;
    return n;
}
static UILabel *cp_label(const char *text, CGFloat size, UIFontWeight w, CGFloat alpha) {
    UILabel *l = [UILabel new]; l.text = @(text); l.font = [UIFont systemFontOfSize:size weight:w]; l.textColor = [UIColor colorWithWhite:1 alpha:alpha];
    l.numberOfLines = 0; l.textAlignment = NSTextAlignmentCenter; return l;
}
static UIButton *cp_button(const char *title, SEL action, int primary) {
    UIButtonConfiguration *cfg = primary ? UIButtonConfiguration.filledButtonConfiguration : UIButtonConfiguration.grayButtonConfiguration;
    cfg.title = @(title); cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule; cfg.buttonSize = UIButtonConfigurationSizeLarge;
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    [b addTarget:g_cp_target action:action forControlEvents:UIControlEventTouchUpInside]; return b;
}
static void cp_show(void) {   // the card once per prompt; its count and its Done button follow each step
    const char *env = getenv("DM_CTRL_PROMPT_TEXT"); char t[CP_TEXTS][256];
    for (int i = 0; i < CP_TEXTS; i++) cp_text(env, i, &g_cp, t[i], sizeof t[i]);
    if (!g_cp_view) {
        UIWindow *w = g_view.window;
        if (!w) for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) if ([sc isKindOfClass:UIWindowScene.class]) for (UIWindow *x in ((UIWindowScene *)sc).windows) if (x.isKeyWindow) w = x;
        if (!w) return;
        if (!g_cp_target) g_cp_target = [DmCtrlPrompt new];
        UIView *scrim = [[UIView alloc] initWithFrame:w.bounds]; scrim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        scrim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
        g_cp_count = cp_label(t[CP_TEXT_COUNT], 20, UIFontWeightSemibold, 0.9);
        g_cp_done_btn = cp_button(t[CP_TEXT_DONE], @selector(done), 1);
        UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[g_cp_done_btn, cp_button(t[CP_TEXT_CANCEL], @selector(cancel), 0)]];
        actions.spacing = 16; actions.distribution = UIStackViewDistributionFillEqually;
        UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[cp_label(t[CP_TEXT_TITLE], 26, UIFontWeightBold, 1), cp_label(t[CP_TEXT_HINT], 17, UIFontWeightRegular, 0.6), g_cp_count, actions]];
        card.axis = UILayoutConstraintAxisVertical; card.spacing = 14; [card setCustomSpacing:28 afterView:g_cp_count];
        card.layoutMargins = UIEdgeInsetsMake(32, 36, 28, 36); card.layoutMarginsRelativeArrangement = YES;
        card.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.11 alpha:1]; card.layer.cornerRadius = 28;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [scrim addSubview:card];
        NSLayoutConstraint *wide = [card.widthAnchor constraintEqualToConstant:520]; wide.priority = UILayoutPriorityDefaultHigh;   // narrower on a narrow screen
        [NSLayoutConstraint activateConstraints:@[[card.centerXAnchor constraintEqualToAnchor:scrim.centerXAnchor], [card.centerYAnchor constraintEqualToAnchor:scrim.centerYAnchor],
            [card.widthAnchor constraintLessThanOrEqualToAnchor:scrim.widthAnchor constant:-32], wide]];
        [w addSubview:scrim]; g_cp_view = scrim;
    }
    g_cp_count.text = @(t[CP_TEXT_COUNT]);
    g_cp_done_btn.enabled = cp_can_confirm(&g_cp);
}
// One step of the prompt (a button, a touch on the card, a controller joining, coming or going); returns whether it keeps the game's input
static int cp_poll(void) {
    if (g_cp.phase == CP_IDLE) return 0;
    int a, b, joined = dm_players_reported(); cp_buttons(&a, &b);
    int confirm = g_cp_confirm, cancel = g_cp_cancel; g_cp_confirm = g_cp_cancel = 0;
    cp_phase was = g_cp.phase, ph = cp_step(&g_cp, joined, cp_waiting(), a, b, confirm, cancel);
    if (was == CP_OPEN && ph == CP_OPEN) cp_show();
    if (was == CP_OPEN && ph != CP_OPEN) {
        [g_cp_view removeFromSuperview]; g_cp_view = nil; g_cp_count = nil; g_cp_done_btn = nil;
        LOG("front end: controller prompt closed: %d players (%s)", joined, g_cp.ok ? "done" : "canceled");
        g_cp_ok = g_cp.ok; dispatch_semaphore_signal(g_cp_done);
        ph = cp_step(&g_cp, joined, 0, a, b, 0, 0);   // nothing held: the game has its input at once
    }
    if (ph == CP_IDLE) { pads_reread(); return 0; }   // each controller read as it is now
    return 1;
}
static int cp_handle_key(GCKeyCode code, BOOL pressed) {
    if (!cp_blocks_input(g_cp.phase)) return 0;
    kbd_reset();
    if (pressed && g_cp.phase == CP_OPEN) {
        if (code == GCKeyCodeEscape || code == GCKeyCodeKeyK) { g_cp_cancel = 1; cp_poll(); }
        else if (code == GCKeyCodeReturnOrEnter || code == GCKeyCodeKeyJ) { g_cp_confirm = 1; cp_poll(); }
    }
    return 1;
}
int front_ctrl_support(int min, int max) {
    if (!front_metal_layer()) return -1;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_view reset]; kbd_reset(); dm_touch_set(NULL, 0);   // nothing the game held stays pressed while the prompt has the input
        pads_release();
        int a, b; cp_buttons(&a, &b);
        g_cp_done = done; cp_open(&g_cp, min, max, dm_players_reported(), a, b);
        LOG("front end: controller prompt open: %d to %d players wanted, %d in, %d controllers waiting to join", min, max, g_cp.joined, cp_waiting());
        cp_show(); cp_poll();
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return g_cp_ok;
}
static int s2pad_player(s2_pad *d) { return g_merge ? 0 : pad_slot_of(&g_slots, d); }
// DM_PAD_MERGE: player 1's rumble follows the controller last used, as pad_report hands it to a GameController one (as front_mac.m)
static void merge_rumble_to_s2(int on) {
    if (!g_merge || g_merge_s2_rumble == on) return;
    g_merge_s2_rumble = on; dm_haptics_apple_set_sink(0, on ? dm_switch2_rumble : NULL);
}
static int g_s2_cap_held;
static int s2_capture_down(void) {
    for (s2_pad *x = dm_switch2_pads(); x; x = x->next) if (s2_pad_capture(&x->st)) return 1;
    return 0;
}
static int s2pad_blocked(void) { return g_s2_off || cp_blocks_input(g_cp.phase); }   // no input to the game (in the background, or the controller prompt up)
static void s2pad_read(s2_pad *d) {
    if (g_s2_off) return;
    int cap = s2_capture_down();
    if (cap && !g_s2_cap_held && !cp_blocks_input(g_cp.phase)) front_screenshot_take();
    g_s2_cap_held = cap;
    int p = s2pad_player(d);
    uint64_t m; int32_t st[4]; if (!s2_pad_input(&d->st, &m, st)) return;
    m = pad_map_apply(&g_padmap, m);
    if (p < 0) {   // DM_PAD_PRESS_TO_JOIN=1: it joins at its first button, as a GameController one does (pad_report)
        char nb[16];
        if (!g_press_to_join || !m) return;
        if ((p = pad_slot_take_lowest(&g_slots, d, d->name)) < 0) { LOG("controller '%s' (Bluetooth): a button pressed, but all %d players are taken", d->name, DM_PLAYERS); return; }
        dm_pad_players(pad_slot_mask(&g_slots)); dm_haptics_apple_set_sink(p, dm_switch2_rumble);   // its rumble goes over Bluetooth, not to a Core Haptics engine
        npad_name(p, nb, sizeof nb); LOG("controller '%s' (Bluetooth): a button pressed: player %d (npad %s)", d->name, p + 1, nb);
        [g_view padsChanged:nil];   // the touch gamepad hides
    }
    if (cp_poll()) return;   // the controller applet's prompt has the controllers (front_ctrl_support)
    if (m) merge_rumble_to_s2(1);
    if (g_merge) dm_pad_set(m, st[0], st[1], st[2], st[3]); else dm_pad_set_player(p, m, st[0], st[1], st[2], st[3]);
}
static int s2pad_attach(s2_pad *d) {   // 1: kept (a player, or waiting for its first button press); 0: no free player (pad_switch2_apple.h)
    if (g_press_to_join && !g_merge) { LOG("controller '%s' (Bluetooth) connected: press a button to play (DM_PAD_PRESS_TO_JOIN)", d->name); [g_view padsChanged:nil]; cp_poll(); return 1; }
    int p = g_merge ? 0 : pad_slot_take(&g_slots, d, d->name); char nb[16];
    if (p < 0) { LOG("controller '%s' (Bluetooth) connected: all %d players are taken, not used", d->name, DM_PLAYERS); return 0; }
    npad_name(p, nb, sizeof nb); LOG("controller '%s' (Bluetooth) connected: player %d (npad %s)", d->name, p + 1, nb);
    if (!g_merge) { dm_pad_players(pad_slot_mask(&g_slots)); dm_haptics_apple_set_sink(p, dm_switch2_rumble); }   // its rumble goes over Bluetooth, not to a Core Haptics engine
    [g_view padsChanged:nil];   // the touch gamepad hides
    cp_poll();   // one controller fewer to wait for
    return 1;
}
static void s2pad_detach(s2_pad *d) {   // d is already off the transport's list
    g_s2_cap_held = s2_capture_down();
    if (g_merge) {
        LOG("controller '%s' (Bluetooth) disconnected", d->name);
        if (!dm_switch2_pads()) merge_rumble_to_s2(0);
        if (!merge_pads_left(nil)) dm_pad_set(0, 0, 0, 0, 0);
        [g_view padsChanged:nil];
        return;
    }
    int p = pad_slot_free(&g_slots, d); char nb[16]; if (p < 0) { [g_view padsChanged:nil]; cp_poll(); return; }   // one that had not joined: one fewer waiting
    dm_haptics_apple_set_sink(p, NULL);
    npad_name(p, nb, sizeof nb); LOG("controller '%s' (Bluetooth) disconnected: player %d (npad %s) is free", d->name, p + 1, nb);
    dm_pad_set_player(p, 0, 0, 0, 0, 0);
    dm_pad_players(pad_slot_mask(&g_slots));
    [g_view padsChanged:nil];
    cp_poll();   // one player fewer
}
static const dm_switch2_front g_s2front = {s2pad_attach, s2pad_detach, s2pad_read, s2pad_player, s2pad_blocked, &g_padmap};

UIView *dm_gamepad_view(CGRect frame) { DmGamepad *v = [[DmGamepad alloc] initWithFrame:frame]; g_view = v; return v; }
void dm_gamepad_arrange(UIView *view, DmLayout layout) { [(DmGamepad *)view arrange:layout]; }
void dm_gamepad_opmode_changed(void) { [g_view opmodeChanged]; }
void dm_gamepad_touch_feedback(bool on) { [g_view setTouchFeedback:on]; }
int dm_pad_layout(void) { return g_view ? [g_view padLayout] : 0; }
bool dm_pad_layout_offered(int layout) { return layout == 0 || layout == 1 || layout == 3 || layout == 4 || (layout == 2 && dm_opmode() == 0); }
void dm_pad_custom_edit(void) { [g_view customEdit:YES]; }   // the in-game menu's Edit custom layout
void dm_pad_layout_set(int layout) { [g_view setPadLayout:layout]; }
void dm_gamepad_active(void) {   // On become active: motion_apple.h, Switch 2 transport
    dispatch_async(dispatch_get_main_queue(), ^{
        for (GCController *c in GCController.controllers) dm_motion_rearm(c);
        g_s2_off = 0; dm_switch2_active(1);
        for (s2_pad *d = dm_switch2_pads(); d; d = d->next) s2pad_read(d);
    });
}
void dm_gamepad_inactive(void) {   // On resign active: pause Switch 2 input until become active, and release everything held
    dispatch_async(dispatch_get_main_queue(), ^{ g_s2_off = 1; g_s2_cap_held = 0; dm_switch2_active(0); [g_view reset]; pads_release(); });
    pthread_mutex_lock(&g_mu); kbd_clear_locked(); g_shake_btn = 0; pthread_mutex_unlock(&g_mu); publish();
}
void dm_gamepad_reset(void) {   // Release everything held (e.g. an in-app alert such as front_user_select, which does not resign active)
    dispatch_async(dispatch_get_main_queue(), ^{ [g_view reset]; pads_release(); });
    pthread_mutex_lock(&g_mu); kbd_clear_locked(); g_shake_btn = 0; pthread_mutex_unlock(&g_mu); publish();
}
