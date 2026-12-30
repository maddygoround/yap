# yap — Monochrome UI & Detached Overlay Refinement

**Date:** 2026-12-30  
**Status:** Ready for approval  
**Scope:** Small UI & brand refinement across `OverlayPanel`, `YapApp` main window, menu bar, and `.app` Dock icon (no changes to `YapEngine`, `YapServer`, `YapCLI`, `MicCapture`, `HotkeyMonitor`, or `TextInserter` mechanics).

---

## 1. Intent & Why

Make `yap` visually distinctive, calm, and pleasing to the eye — strictly monochrome (zero colors), uniform in typography, and unmistakably its own identity rather than a Wispr clone — while still covering 100% of `yap`'s real controls without clutter or scrolling.

## 2. Goals & Non-Goals

### Goals
- **Strictly monochrome visual system:** Zero chromatic status colors (no green, red, yellow, or orange dots/buttons/badges). Use pure luminance hierarchy (obsidian/graphite surfaces, off-white/ink foregrounds, muted secondary grays, subtle hairlines, and solid vs. hollow status dots).
- **Uniform typography & brand identity:** Standardize on lowercase **`yap`** across the entire UI using native macOS **SF Pro** for interface text and **SF Mono** strictly for technical values (commands, URLs, ports, shortcut keycaps).
- **Typographic wordmark + macOS Dock icon (`L1 — Acoustic Cut`):** Tight geometric lowercase `yap` sliced cleanly by a subtle horizontal sound-wave hairline + period dot (`yap.`), rendered identically in the sidebar header and baked into `Resources/AppIcon.icns` (`CFBundleIconFile`) so the Dock and Cmd+Tab show the monochrome `yap.` mark.
- **Minimal floating overlay (`C — Detached Controls`):** Replace the current text/tag/colored-button pill with three sculpted matte-glass elements spaced 8pt apart: a centered voice pebble flanked by two circular monochrome discs (`✕` cancel on the left, `✓` finish & insert on the right).
- **Complete, non-bloated main window (`M1 — Sidebar Utility` + `A1 — Sculpted Tabbed Terminal`):** A 3-pane monochrome sidebar window (*Dictation · Local API · Permissions*) that covers every feature with zero scrolling, including a clean monochrome tabbed terminal for `curl` and WebSocket usage.

### Non-Goals (Deferred)
- **Step-by-step guided first-run onboarding wizard** (permission walkthrough + live test sandbox before sending to background): explicitly deferred to a dedicated follow-up milestone.
- **Core engine/API/hotkey changes:** `YapEngine`, `YapServer`, `YapCLI`, and `HotkeyMonitor` behavior remain untouched.

## 3. Approaches Considered

1. **Floating Overlay (`A–H` explored in Visual Companion):** Evaluated 8 monochrome directions (Precision Slate, Whisper Ribbon, Detached Controls, Acoustic Ring, Braun Dot Matrix, Horizon Dock, Silk Lens, Soft Envelope). **Selected `C — Detached Controls`** for its clean spatial separation between voice feedback and the two actions (`✕` / `✓`) while staying compact and distinct from Wispr.
2. **Main Window (`W1–W3` and `M1–M5` explored):** Dropped cramped single-card wireframes that omitted real controls and evaluated 5 full-coverage monochrome layouts (Sidebar Utility, Top-Pill Segmented, Editorial Bento, Instrument Console, Focus Drawers). **Selected `M1 — Sidebar Utility`** for zero scrolling and airy per-topic separation.
3. **Local API Representation (`E1–E3` and `A1–A4` explored):** Rejected heavy route tables/tiles in favor of well-crafted copyable `curl`/WebSocket commands. **Selected `A1 — Sculpted Tabbed Terminal`** for its single serene terminal block with monochrome syntax luminance and 4 quiet tabs (*Transcribe · Stream · Health · Models*).
4. **Wordmark & Dock Icon (`L1–L6` explored):** **Selected `L1 — Acoustic Cut`** (`yap.` with horizontal sound-wave hairline slice).

## 4. Component Design

### 4.1 Floating Overlay (`Sources/YapMac/OverlayPanel.swift`)
- **Listening state (`C — Detached Controls`):**
  - Left floating circular disc (`32×32`, frosted dark monochrome glass): crisp `✕` icon (`onCancel`).
  - Center voice pebble (`height: 34`, capsule, `padding: 0 14`): 7 responsive monochrome vertical bars (`3pt` wide, smooth RMS-driven height animation, no live text or language tag clutter).
  - Right floating circular disc (`32×32`, frosted dark monochrome glass): crisp `✓` icon (`onStop`).
- **Finalizing state:** Left `✕` disc + center pebble showing a smooth 3-dot monochrome pulse loader (right `✓` disc hidden).
- **Cancelled / Error states:** Single compact monochrome center capsule with monochrome `✕` or `!` symbol and short text (auto-dismisses cleanly); `ignoresMouseEvents = true`.
- **Idle state:** Hidden (`orderOut`).
- **Focus & fullscreen invariants preserved:** `.nonactivatingPanel`, `canBecomeKey = false`, `canBecomeMain = false`, `level = .screenSaver`, `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`, `acceptsFirstMouse = true` on hosting view.

### 4.2 Brand Wordmark & Dock App Icon (`Sources/YapApp/YapLogoView.swift`, `scripts/generate-icon.swift` / `scripts/bundle-app.sh`)
- **`YapLogoView`:** Vector-drawn SwiftUI view for **L1 — Acoustic Cut** (`yap` geometric bold lowercase with a background-matched horizontal hairline cut and period dot) used at the top of the sidebar.
- **macOS App Icon (`AppIcon.icns`):** Generated deterministically during `scripts/bundle-app.sh` (or checked-in helper script using AppKit/CoreGraphics) as a matte dark squircle icon carrying the crisp white **L1 — Acoustic Cut** `yap` mark, copied to `dist/Yap.app/Contents/Resources/AppIcon.icns` and referenced via `CFBundleIconFile` in `Resources/Info.plist`.

### 4.3 Main Window (`Sources/YapApp/SettingsView.swift`, `Sources/YapApp/AppDelegate.swift`)
- Window size: fixed/comfortable `620×410`, titled `yap`, native monochrome appearance (adapts cleanly to macOS Dark & Light mode).
- **Left Sidebar (`164pt`):**
  - Top: `YapLogoView` (`L1 — Acoustic Cut`).
  - Navigation (3 items): **Dictation** (shows trigger symbol, e.g. `⌥`), **Local API** (shows `On`/`Off`), **Permissions** (shows solid dot when ready, hollow dot when setup needed).
  - Footer: monochrome dot + `TinyASR · Offline` (or `Setup needed`).
- **Pane 1 — Dictation:**
  - Header with active shortcut summary (`Hold Right Option anywhere · Esc cancels`) and a subtle miniature **Detached Controls** visual preview (reactive to live listening state).
  - Rows: **Trigger key** picker, **Mode** (`Hold` / `Toggle`), **Language** picker (offline TinyASR pack), and **Shortcut listener** status (`Active` / `Listen-Only` / single monochrome `Fix Access` or `Retry` button only when inactive).
- **Pane 2 — Local API (`A1 — Sculpted Tabbed Terminal`):**
  - Header: `Local API` subtitle, compact inline port field (`18456`, commits on Enter/blur/Apply), and monochrome ON/OFF toggle.
  - When ON: one matte monochrome terminal card with top bar tabs (**Transcribe · Stream · Health · Models**) and a single top-right **Copy** button (`Copied ✓`), rendering formatted monochrome syntax-weighted `curl` / `yap stream` commands (`$` dimmed, command bright, flags muted, URL crisp).
  - Quiet footer: solid dot + `http://127.0.0.1:<port>` + `Non-browser loopback only`.
  - When OFF or error: calm single-line monochrome state (and inline retry only on bind failure).
- **Pane 3 — Permissions:**
  - Clean monochrome rows for **Microphone**, **Accessibility**, and **Input Monitoring** (`Granted` in muted text when allowed; a single monochrome **`Allow`** button when missing that triggers the macOS prompt and opens System Settings).
  - Footer row: subtle guidance + **`Restart yap`** button.

### 4.4 Menu Bar (`Sources/YapApp/StatusBarController.swift`)
- Replace colored status dots (`.systemRed`, `.systemOrange`, `.systemGreen`) with a clean monochrome indicator (e.g., template waveform icon with subtle monochrome badge dot only while listening/active or needing setup) and uniform lowercase `yap` labels.

## 5. Verification Plan
- Update/add Swift Testing tests for `OverlayPanel` Detached Controls state transitions & invariants (`swift test` all green, zero warnings).
- Rebuild `dist/Yap.app` with `./scripts/bundle-app.sh` and verify `AppIcon.icns` is embedded, codesign verification passes, `Yap.app` launches in the Dock with the `yap.` icon, and all 3 sidebar panes + Detached Controls overlay look and behave cleanly.
