// Launcher settings, validation and persistence. Shared by the iOS UI, the Mac app's settings window (dm/mac/Launcher.swift) and the native storage regression test.
import Foundation
import Combine

struct Setting: Decodable, Identifiable {
    let env, kind, label: String
    var note, def: String   // var: this phone's own starting values and notes (Launcher.swift deviceAdjusted)
    let section: String?   // heading on the settings screen; absent in older bundles
    let needs: String?     // "<VAR>=<value>": a sub-setting, drawn only while that setting has that value
    let level: String?     // "basic": shown first (the Mac window's Basic settings); any other or none: Advanced settings. The iPhone keeps one list
    let base: Base?        // render scale: the 3D views' size at 1.0, docked and handheld, for the size in pixels (the Mac window)
    struct Base: Decodable { let docked, handheld: [Int] }
    var options: [[String]]?   // choice: [value, label]; var: a choice this phone cannot make leaves (deviceAdjusted)
    let min, max, step: Double?   // range
    let on, off: String?   // toggle: the values the variable takes (1 / 0 when not given)
    let sets: [String]?    // Potato mode (DM_PRESET): the rows it sets when the game starts, locked while it is on (settings.py)
    var id: String { env }
    var sectionTitle: String { section ?? "Game" }
    var basic: Bool { level == "basic" }
    var onValue: String { on ?? "1" }
    var offValue: String { off ?? "0" }
    func isDefault(_ v: String) -> Bool {   // a range compares as numbers (a slider writes 1.00 for 1.0)
        kind == "range" ? abs((Double(v) ?? .nan) - (Double(def) ?? .nan)) < 1e-6 : v == def
    }
    var rangeSpec: (bounds: ClosedRange<Double>, step: Double)? {
        guard kind == "range",
              let lo = min, let hi = max, lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        let st = step ?? 0.05
        guard st.isFinite, st > 0 else { return nil }
        return (lo...hi, st)
    }
    func validRangeValue(_ v: String) -> Double? {
        guard let spec = rangeSpec, !v.contains(where: { $0 == "x" || $0 == "X" }),
              let n = Double(v), n.isFinite, spec.bounds.contains(n) else { return nil }
        return n
    }
    func accepts(_ v: String) -> Bool {   // a saved choice the game still offers
        switch kind {
        case "choice": return options?.contains { $0[0] == v } ?? false
        case "range": return validRangeValue(v) != nil
        case "toggle": return v == onValue || v == offValue
        default: return true
        }
    }
    enum CodingKeys: String, CodingKey { case env, kind, label, note, def = "default", section, needs, level, base, options, min, max, step, on, off, sets }
}
struct SettingsFile: Decodable { let settings: [Setting] }

// The Frame rate row offers 40 and 120 only where the screen shows 120 Hz: on an iPhone or iPad the host's reading of the game's screen (front_ios.m front_screen_max_fps:
// 60 on a screen below 120 Hz and in Low Power Mode, where the host holds 30 or 60 anyway, hle_nvn.c fps40_refused / high_cap_tick). The value in use stays listed, so a
// choice made on another screen is not dropped. The Mac app's window keeps every option: its display can change under the window
func offeredOptions(_ s: Setting, current: String?) -> [[String]] {
    let options = s.options ?? []
    #if canImport(UIKit)
    guard front_screen_max_fps() < 120 else { return options }
    if s.env == "DM_FRAME_MODE" { return options.filter { $0[0] != "4" || $0[0] == current } }   // HookLink X4: the 40 fps mode
    guard s.env == "DM_FPS_TARGET" else { return options }
    return options.filter { ($0[0] != "120" && $0[0] != "40") || $0[0] == current }
    #else
    return options
    #endif
}

final class LauncherModel: ObservableObject {
    let settings: [Setting]
    let fixed: Set<String>      // set by an env file or by the launch environment: shown, not changed
    let fromLaunch: Set<String>   // of those, the ones the launch environment set (a front end's launch overrides, Xcode; DM_ENV_LAUNCH_KEYS from launcher.c or main.m)
    let ignoreSaved: Bool   // DM_SAVED_CHOICES=0: start from the defaults, and leave the saved choices as they are
    @Published var values: [String: String] = [:] { didSet { linkFrameGeneration(oldValue) } }
    private var linking = false
    // HookLink X1: frame generation and the frame rate mode are one choice (DM_FRAME_MODE 0 = 60, 1 = steady 30, 2 = 30 + frame generation, 3 = 60 + frame generation). Turning frame
    // generation on or off moves the mode between 60 and 60 + frame generation, or steady 30 and 30 + frame generation; picking a mode sets frame generation to match. Only after init,
    // which holds linking: didSet does run there for a @Published property, and loading frame generation's own row (off by default) after a mode 2 from the launch environment put the
    // mode back to 1 on the screen while the game ran mode 2 (an iPhone 17 Pro, 2026-12-26)
    private func linkFrameGeneration(_ old: [String: String]) {
        guard !linking, let fm = settings.first(where: { $0.env == "DM_FRAME_MODE" }), let fg = settings.first(where: { $0.env == "DM_FRAMEGEN" }) else { return }
        linking = true; defer { linking = false }
        let mode = values[fm.env] ?? fm.def, gen = values[fg.env] ?? fg.def
        if gen != (old[fg.env] ?? fg.def) {
            let on = gen == fg.onValue
            let want = on ? (mode == "0" ? "3" : mode == "1" || mode == "4" ? "2" : mode) : (mode == "3" ? "0" : mode == "2" ? "1" : mode)   // 40 fps + frame generation: 30 + frame generation
            if want != mode, fm.options?.contains(where: { $0[0] == want }) ?? false { values[fm.env] = want }
        } else if mode != (old[fm.env] ?? fm.def) {
            let want = mode == "2" || mode == "3" ? fg.onValue : fg.offValue
            if gen != want { values[fg.env] = want }
        }
    }
    @Published private(set) var menuPositionChanged = false
    #if os(macOS)
    let micDeviceFixed: Bool
    @Published var micDevice: String = "default"
    #endif

    private static let menuPositionKey = "DmMenuPosition"
    private let defaults: UserDefaults
    private var clearMenuPositionOnApply = false

    init(_ settings: [Setting], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = settings
        let env = ProcessInfo.processInfo.environment
        fromLaunch = Set((env["DM_ENV_LAUNCH_KEYS"] ?? "").split(separator: " ").map(String.init))
        var held = fromLaunch.union((env["DM_ENV_FILE_KEYS"] ?? "").split(separator: " ").map(String.init))
        // A mode fixed from outside decides frame generation too (dm_frame_mode_apply), so its row is locked with it and shows what the mode does
        let modeHeld = held.contains("DM_FRAME_MODE") && ["1", "2", "3", "4"].contains(env["DM_FRAME_MODE"] ?? "") && settings.contains { $0.env == "DM_FRAMEGEN" }
        if modeHeld { held.insert("DM_FRAMEGEN") }
        fixed = held
        ignoreSaved = env["DM_SAVED_CHOICES"] == "0"
        menuPositionChanged = !ignoreSaved && settings.contains { $0.env == "DM_MENU_BUTTON" } && defaults.object(forKey: Self.menuPositionKey) != nil
        #if os(macOS)
        let fixedMic = fixed.contains("DM_MIC_DEVICE") || env["DM_MIC_DEVICE"] != nil
        micDeviceFixed = fixedMic
        if fixedMic, let v = env["DM_MIC_DEVICE"] {
            micDevice = v
        } else if !ignoreSaved, let saved = defaults.object(forKey: "launcher.DM_MIC_DEVICE") as? String, !saved.isEmpty {
            micDevice = saved
        } else {
            micDevice = "default"
        }
        #endif
        if ignoreSaved { fputs("launcher: saved choices ignored (DM_SAVED_CHOICES=0)\n", stderr) }
        linking = true; defer { linking = false }
        for s in settings {
            if fixed.contains(s.env), let v = env[s.env] {
                values[s.env] = v
                if !ignoreSaved, let saved = defaults.object(forKey: "launcher." + s.env) as? String {
                    fputs("launcher: saved choice \(s.env)=\(saved) not used: \(s.env)=\(v) is set (\(fromLaunch.contains(s.env) ? "launch environment" : "env file"))\n", stderr)
                }
                continue
            }
            if !ignoreSaved, let raw = defaults.object(forKey: "launcher." + s.env) {
                if let saved = raw as? String {   // a string: not string(forKey:), which turns a number into one
                    if s.accepts(saved) {
                        values[s.env] = saved
                    } else {
                        fputs("launcher: saved choice \(s.env)=\(saved) ignored: this build does not offer it\n", stderr)
                        values[s.env] = s.def
                    }
                } else {
                    fputs("launcher: saved choice for \(s.env) ignored: not a string\n", stderr)
                    values[s.env] = s.def
                }
            } else {
                values[s.env] = s.def
            }
        }
        // Frame generation follows the frame rate mode from the start (the mode decides the game's frame generation, main.c dm_frame_mode_apply)
        if let fm = settings.first(where: { $0.env == "DM_FRAME_MODE" }), let fg = settings.first(where: { $0.env == "DM_FRAMEGEN" }), modeHeld || !fixed.contains(fg.env) {
            let mode = values[fm.env] ?? fm.def; values[fg.env] = mode == "2" || mode == "3" ? fg.onValue : fg.offValue
        }
    }

    var sections: [String] {
        settings.reduce(into: []) { if !$0.contains($1.sectionTitle) { $0.append($1.sectionTitle) } }
    }
    // A row with "needs" is a sub-setting of the row it names: drawn only while that setting has that value, so a
    // setting that cannot do anything is not offered (an upscaler's detail with the upscaler off, rumble strength
    // with rumble off). A row naming a setting this game does not have stays drawn, as it has nothing to hide behind
    func visible(_ s: Setting) -> Bool {
        guard let n = s.needs, let eq = n.firstIndex(of: "=") else { return true }
        let key = String(n[n.startIndex..<eq]), want = String(n[n.index(after: eq)...])
        guard let v = values[key] else { return true }
        return v == want
    }
    // A row Potato mode sets (its list in the profile, game.tsv potato): locked while Potato mode is on, as the game takes the list's value whatever the row says (loader.c dm_preset_apply)
    func presetLocked(_ s: Setting) -> Bool {
        guard let p = settings.first(where: { $0.env == "DM_PRESET" }), let sets = p.sets, (values[p.env] ?? p.def) == p.onValue else { return false }
        return sets.contains(s.env)
    }
    func rows(in section: String) -> [Setting] { settings.filter { $0.sectionTitle == section && visible($0) } }
    // The Mac window: Basic settings first, then Advanced settings, each in the list's sections and order
    func sections(basic: Bool) -> [String] {
        settings.filter { $0.basic == basic }.reduce(into: []) { if !$0.contains($1.sectionTitle) { $0.append($1.sectionTitle) } }
    }
    func rows(in section: String, basic: Bool) -> [Setting] { rows(in: section).filter { $0.basic == basic } }
    enum RangeDisplay: Equatable {
        case slider(value: Double, bounds: ClosedRange<Double>, step: Double, label: String)
        case raw(String)
    }

    var handheld: Bool { (values["DM_OPMODE"] ?? "1") == "0" }   // the chosen console mode

    private static func formattedRangeLabel(_ s: Setting, _ v: Double, handheld: Bool) -> String? {
        guard v.isFinite, let pct = Int(exactly: (v * 100).rounded()) else { return nil }
        let p = "\(pct) %"
        guard let b = s.base else { return p }
        let size = handheld ? b.handheld : b.docked
        guard size.count == 2 else { return p }
        guard let w = Int(exactly: (Double(size[0]) * v).rounded()),
              let h = Int(exactly: (Double(size[1]) * v).rounded()) else { return nil }
        return "\(w) × \(h) (\(p))"
    }

    // A range's label: its percentage, with the size in pixels for the chosen console mode when the list has the base size (the render scale)
    static func rangeLabel(_ s: Setting, _ v: Double, handheld: Bool) -> String {
        formattedRangeLabel(s, v, handheld: handheld) ?? String(v)
    }
    func rangeLabel(_ s: Setting, _ v: Double) -> String {
        Self.rangeLabel(s, v, handheld: handheld)
    }

    // Safe display state for a range row: only finite in-range values with valid bounds construct a Slider and formatted label;
    // out-of-range, nonfinite or unparseable locked overrides render verbatim without a Slider.
    static func rangeDisplay(_ s: Setting, raw: String, handheld: Bool) -> RangeDisplay {
        guard let spec = s.rangeSpec,
              let n = s.validRangeValue(raw),
              let label = formattedRangeLabel(s, n, handheld: handheld) else { return .raw(raw) }
        return .slider(value: n, bounds: spec.bounds, step: spec.step, label: label)
    }
    func rangeDisplay(_ s: Setting) -> RangeDisplay {
        Self.rangeDisplay(s, raw: values[s.env] ?? s.def, handheld: handheld)
    }
    private var micDeviceChanged: Bool {
        #if os(macOS)
        return settings.contains { $0.env == "DM_MIC" } && !micDeviceFixed && micDevice != "default"
        #else
        return false
        #endif
    }
    var changed: Bool {
        settings.contains { !fixed.contains($0.env) && !$0.isDefault(values[$0.env] ?? $0.def) } || menuPositionChanged || micDeviceChanged
    }

    // Reset every launcher choice to the game's defaults on the screen; values fixed by an env file or at launch stay. The saved choices are forgotten when Play applies
    // the defaults (apply() keeps no default), so Quit after Reset keeps them, and a choice a launch override hides is kept
    func reset() {
        for s in settings where !fixed.contains(s.env) { values[s.env] = s.def }
        #if os(macOS)
        if settings.contains(where: { $0.env == "DM_MIC" }) && !micDeviceFixed { micDevice = "default" }
        #endif
        if menuPositionChanged { menuPositionChanged = false; clearMenuPositionOnApply = true }
        fputs("launcher: settings reset to the game's defaults\n", stderr)
    }

    // Before the game starts: every setting not fixed by the launch environment or an env file goes into the environment (DM_LANG replaces the packed language main.m set as a default).
    // With persist=true (Play), only a choice that differs from the game's default is stored so a setting the player left at its default follows a later build's tested defaults.
    // With persist=false (no window: DM_LAUNCHER=0, --no-launcher, or "Show this window at launch" off), the same resolved values (saved choices, else launcher.json defaults) go into the
    // environment without writing UserDefaults.
    func apply(persist: Bool = true) {
        if persist && !ignoreSaved && clearMenuPositionOnApply {
            defaults.removeObject(forKey: Self.menuPositionKey)
            clearMenuPositionOnApply = false
        }
        for s in settings {
            let v = values[s.env] ?? s.def
            if fixed.contains(s.env) { fputs("launcher: \(s.env) kept at \(v) (\(fromLaunch.contains(s.env) ? "launch environment" : "env file"))\n", stderr); continue }
            if persist { store(s, v) }
            setenv(s.env, v, 1)
            let tag = s.isDefault(v) ? "" : (persist ? " (changed)" : " (saved choice)")
            fputs("launcher: \(s.env)=\(v)\(tag)\n", stderr)
        }
        #if os(macOS)
        if settings.contains(where: { $0.env == "DM_MIC" }) {
            if micDeviceFixed {
                if let v = ProcessInfo.processInfo.environment["DM_MIC_DEVICE"] {
                    fputs("launcher: DM_MIC_DEVICE kept at \(v) (\(fromLaunch.contains("DM_MIC_DEVICE") ? "launch environment" : "env file"))\n", stderr)
                }
            } else {
                if persist && !ignoreSaved {
                    if micDevice == "default" { defaults.removeObject(forKey: "launcher.DM_MIC_DEVICE") }
                    else { defaults.set(micDevice, forKey: "launcher.DM_MIC_DEVICE") }
                }
                if values["DM_MIC"] == "1" {
                    setenv("DM_MIC_DEVICE", micDevice, 1)
                    let tag = micDevice == "default" ? "" : (persist ? " (changed)" : " (saved choice)")
                    fputs("launcher: DM_MIC_DEVICE=\(micDevice)\(tag)\n", stderr)
                }
            }
        }
        #endif
    }
    private func store(_ s: Setting, _ v: String) {
        if !ignoreSaved { if s.isDefault(v) { defaults.removeObject(forKey: "launcher." + s.env) } else { defaults.set(v, forKey: "launcher." + s.env) } }
    }

    // A choice made while the game runs (the iOS in-game menu, GameMenu.swift): saved as Play saves it, so the settings screen shows it at the next start, and put in the environment.
    // A value an env file or the launch fixed stays
    func choose(_ s: Setting, _ v: String) {
        guard !fixed.contains(s.env), s.accepts(v) else { return }
        let before = values
        values[s.env] = v; store(s, v); setenv(s.env, v, 1)
        fputs("launcher: \(s.env)=\(v) (in-game menu)\n", stderr)
        for o in settings where o.env != s.env && !fixed.contains(o.env) {   // what the choice moved with it (frame generation and the frame rate mode: linkFrameGeneration)
            guard let nv = values[o.env], nv != before[o.env] else { continue }
            store(o, nv); setenv(o.env, nv, 1); fputs("launcher: \(o.env)=\(nv) (follows \(s.env))\n", stderr)
        }
    }

    // DM_LAUNCHER=0: no screen, but the saved choices still apply (only DM_SAVED_CHOICES=0 ignores them); nothing is written
    func applySaved() {
        if ignoreSaved { return }   // DM_SAVED_CHOICES=0: nothing of the launcher's goes into the environment, the per-device defaults included (the host's own defaults run)
        for s in settings where !fixed.contains(s.env) {
            let v = values[s.env] ?? s.def
            setenv(s.env, v, 1)   // defaults too: a row's default can differ from the host's own (HookLink's per-device and preset defaults)
            if !s.isDefault(v) { fputs("launcher: \(s.env)=\(v) (saved choice)\n", stderr) }
        }
    }
}
