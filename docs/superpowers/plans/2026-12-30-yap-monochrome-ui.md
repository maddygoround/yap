# yap Monochrome UI & Detached Overlay Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Refine `yap`'s macOS UI into a strictly monochrome, uniform-typography experience featuring the **C — Detached Controls** floating overlay, the **L1 — Acoustic Cut (`yap.`)** wordmark and Dock icon, and the **M1 — Sidebar Utility** 2-pane window (*Dictation · Permissions*) with Local API hidden from the GUI for now.

**Architecture:** All changes stay cleanly inside `YapMac`'s `OverlayPanel`, `YapApp`'s SwiftUI/AppKit views, and the `.app` packaging script — leaving `YapEngine`, `YapServer`, `YapCLI`, `HotkeyMonitor`, `MicCapture`, and `TextInserter` untouched. Visual styling uses pure native macOS monochrome luminance tokens (zero chromatic status colors) and a shared `YapLogoView` + deterministic CoreGraphics `AppIcon.icns` generator.

**Tech Stack:** Swift 6.1, SwiftUI, AppKit (`NSPanel`, `NSStatusItem`, `NSWindow`), CoreGraphics, `iconutil`, Swift Testing (`import Testing`).

**Spec:** [2026-12-30-yap-monochrome-ui-design.md](file:///Users/m.rathod/Documents/Projects/yap/docs/superpowers/specs/2026-12-30-yap-monochrome-ui-design.md)

## Global Constraints

- Target platform: macOS 15+ (`arm64`), Swift 6.1+, zero new SPM dependencies.
- Strictly monochrome UI: zero chromatic status colors (no `.green`, `.red`, `.orange`, `.yellow`, `.systemGreen`, `.systemRed`, `.systemOrange` anywhere in `OverlayPanel`, `SettingsView`, or `StatusBarController`).
- Uniform typography and casing: native SF Pro for UI text, SF Mono strictly for technical values (ports, keycaps, paths), lowercase `yap` across all visible brand labels.
- Local API hidden from `YapApp` UI for now: sidebar shows only **Dictation** and **Permissions**, menu bar omits Local HTTP API, and `YapApp` does not auto-bind `YapServer` while hidden (`YapServer` and `YapCLI` remain intact and tested).
- Preserve all granular commits on `feat/yap-v1` (one commit per task, no squashing).

## Review Focus

1. **Dark & Light macOS appearance on the Acoustic Cut hairline:** The horizontal slice across `yap` in `YapLogoView` must visually cut against both Dark and Light sidebar surfaces (using `.destinationOut` compositing mask, never a hardcoded dark stroke that turns black on a light sidebar).
2. **Zero frame churn during active dictation in `OverlayPanel`:** Because Detached Controls shows only the 7-bar audio pebble and `✕`/`✓` discs (no streaming text), updating `audioLevel`, `committedText`, or `partialText` during `.listening` must never trigger a layout resize or frame move.
3. **Clickability without focus theft on `OverlayPanel`:** Left `✕` and right `✓` discs must respond on first mouse click (`acceptsFirstMouse == true`, `ignoresMouseEvents == false` during `.listening`/`.finalizing`) while keeping `canBecomeKey == false`, `canBecomeMain == false`, `.nonactivatingPanel`, and `.screenSaver` + `.fullScreenAuxiliary`.
4. **No ghost background `YapServer` bind while Local API UI is hidden:** Even if `UserDefaults` previously stored `yap.httpApiEnabled = true`, `AppDelegate` must not start `YapServer` while the Local API pane is hidden.
5. **Valid bundled `AppIcon.icns` passing strict codesign:** `scripts/bundle-app.sh` must generate `dist/Yap.app/Contents/Resources/AppIcon.icns`, `Resources/Info.plist` must declare `CFBundleIconFile = AppIcon`, and `codesign --verify --deep --strict dist/Yap.app` must succeed cleanly.

---

### Task 1: Detached Controls Monochrome Floating Overlay

**Files:**
- Modify: `Sources/YapMac/OverlayPanel.swift`
- Test: `Tests/YapMacTests/OverlayPanelConfigTests.swift`

**Interfaces:**
- Consumes: `DictationState` (`Sources/YapMac/DictationController.swift`), `AppSettings.defaultLanguage` (`Sources/YapMac/AppSettings.swift`).
- Produces: `OverlayPanel` (`makePanel()`, `update(state:language:shortcutHint:)`, `onStop`, `onCancel`, `waveformBarCount: Int = 7`, `normalizedWaveformLevel(for:)`, `waveformBarHeight(for:multiplier:)`).

- [ ] **Step 1: Write failing tests in `Tests/YapMacTests/OverlayPanelConfigTests.swift`**

Add tests asserting:
- `OverlayPanel.waveformBarCount == 7`
- `OverlayPanel.update` keeps the exact same `panel.frame` when `committedText`, `partialText`, and `audioLevel` change during `.listening` (verifying Detached Controls has zero text-driven resize churn)
- `panel.ignoresMouseEvents == false` during `.listening` and `.finalizing`, and `true` during `.cancelled` and `.error`
- `onStop` and `onCancel` closures remain wired and non-activating invariants (`canBecomeKey == false`, `canBecomeMain == false`, `.nonactivatingPanel`, `.screenSaver`, `.fullScreenAuxiliary`) hold.

- [ ] **Step 2: Run tests to verify RED**

Run: `swift test --filter OverlayPanelConfigTests`
Expected: FAIL (`waveformBarCount` does not exist; `.listening` text change currently resizes panel frame).

- [ ] **Step 3: Implement Detached Controls monochrome layout in `Sources/YapMac/OverlayPanel.swift`**

- Keep `NonActivatingHostingView` (`acceptsFirstMouse = true`), `OverlayViewModel`, and all `NSPanel` fullscreen/non-activating flags intact.
- Set `public nonisolated static let waveformBarCount = 7` with symmetric 7-bar multipliers `[0.42, 0.72, 0.96, 1.0, 0.90, 0.68, 0.44]`, `3pt` wide capsules (`waveformRestingBarHeight = 4`, `waveformMaxBarHeight = 15`).
- Replace the single pill with **C — Detached Controls** (`HStack(spacing: 8)`):
  - `.listening(_, _, let audioLevel)`: Left `32×32` circular frosted dark glass disc (`xmark`, monochrome white 74% -> 100% on hover, calls `onCancel`) + center `34pt` capsule pebble (`padding(.horizontal, 14)`) containing the 7 monochrome bars + right `32×32` circular disc (`checkmark`, calls `onStop`).
  - `.finalizing`: Left `32×32` `xmark` disc (`onCancel`) + center `34pt` capsule pebble containing a smooth 3-dot monochrome pulse loader (`TimelineView(.animation)`).
  - `.cancelled(let reason)` / `.error(let message)`: Single compact monochrome frosted capsule (`xmark` or `exclamationmark` in monochrome off-white, zero red/yellow colors).
  - `.idle`: `EmptyView()` + `orderOut(nil)`.
- Simplify `OverlayLayoutSignature` so `.listening` depends only on the `.listening` case (not `committedText`, `partialText`, `language`, or `shortcutHint`), preventing any resize/re-layout during live speech.

- [ ] **Step 4: Run tests to verify GREEN**

Run: `swift test --filter OverlayPanelConfigTests`
Expected: PASS (all `OverlayPanelConfigTests` pass, 0 warnings).

- [ ] **Step 5: Commit**

```bash
git add Sources/YapMac/OverlayPanel.swift Tests/YapMacTests/OverlayPanelConfigTests.swift
git commit -m "feat(yap-mac): redesign OverlayPanel as monochrome Detached Controls"
```

---

### Task 2: Acoustic Cut Wordmark (`yap.`) & macOS Dock App Icon

**Files:**
- Create: `Sources/YapApp/YapLogoView.swift`
- Create: `scripts/generate-icon.swift`
- Modify: `Resources/Info.plist`
- Modify: `scripts/bundle-app.sh`

**Interfaces:**
- Produces: `YapLogoView` (`init(fontSize: CGFloat = 24)`) in `YapApp`, and `scripts/generate-icon.swift <output.icns>` invoked by `scripts/bundle-app.sh` to produce `dist/Yap.app/Contents/Resources/AppIcon.icns`.

- [ ] **Step 1: Create `Sources/YapApp/YapLogoView.swift`**

Implement **L1 — Acoustic Cut**: geometric bold lowercase `yap` (`Font.system(size: fontSize, weight: .bold, design: .default)`, tight tracking `-0.05 * fontSize`) sliced cleanly horizontally across its mid-height using a `.compositingGroup()` + `.blendMode(.destinationOut)` hairline bar so the slice cleanly reveals any Light or Dark background behind it, paired with a crisp monochrome period dot (`yap.`).

- [ ] **Step 2: Create `scripts/generate-icon.swift`**

Standalone Swift CLI script (`AppKit` + `CoreGraphics`) taking `<output.icns>` as argument:
- Renders a 1024×1024 macOS app icon (matte obsidian squircle `#18191D` with subtle `1px`-scaled top highlight border, crisp white geometric bold `yap` centered, horizontal Acoustic Cut slice in `#18191D`, and monochrome period dot).
- Writes all standard `.iconset` sizes (`16, 32, 128, 256, 512` at `1x` and `2x`) into a temp `.iconset` folder and invokes `/usr/bin/iconutil -c icns` to emit `<output.icns>`.

- [ ] **Step 3: Wire `AppIcon` in `Resources/Info.plist` and `scripts/bundle-app.sh`**

- Add `<key>CFBundleIconFile</key><string>AppIcon</string>` to `Resources/Info.plist`.
- In `scripts/bundle-app.sh`, run `swift "$ROOT_DIR/scripts/generate-icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"` before `codesign`.

- [ ] **Step 4: Verify icon generation and build**

Run: `swift scripts/generate-icon.swift /tmp/yap-test-icon.icns && file /tmp/yap-test-icon.icns && rm -f /tmp/yap-test-icon.icns && swift build --product YapApp`
Expected: `Mac OS X icon` output from `file` and clean `Build complete!` with 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add Sources/YapApp/YapLogoView.swift scripts/generate-icon.swift Resources/Info.plist scripts/bundle-app.sh
git commit -m "feat(yap-app): add Acoustic Cut wordmark and macOS AppIcon generator"
```

---

### Task 3: Monochrome `M1` 2-Pane Sidebar Window (*Dictation · Permissions*) & Monochrome Menu Bar

**Files:**
- Modify: `Sources/YapApp/SettingsView.swift`
- Modify: `Sources/YapApp/AppDelegate.swift`
- Modify: `Sources/YapApp/StatusBarController.swift`

**Interfaces:**
- Consumes: `YapLogoView` (Task 2), `AppDelegate` observable state (`dictationState`, `permissionStatus`, `hotkeyMonitorMode`, `hotkeyDisabledReason`, `supportedLanguages`, `modelLoadError`, `hasLoadedModels`, `needsPermissionAttention`, `requestMicrophonePermission()`, `requestAccessibilityPermission()`, `requestInputMonitoringPermission()`, `retryHotkeyMonitor()`, `relaunchApp()`), `AppSettings` (`hotkey`, `triggerMode`, `language`, `shortcutSummary`, `compactShortcutSummary`).
- Produces: Complete monochrome `YapApp` window (`580×370`, 2-pane sidebar) and monochrome `StatusBarController`.

- [ ] **Step 1: Redesign `Sources/YapApp/SettingsView.swift` as `M1` 2-Pane Sidebar Utility**

- Define `enum SidebarSection: Hashable { case dictation, permissions }`.
- Layout: `HStack(spacing: 0)` inside a `580×370` monochrome container adapting cleanly to Dark & Light macOS appearances (zero chromatic colors, SF Pro UI text, SF Mono strictly for keycaps/symbols):
  - **Left Sidebar (`164pt`):**
    - Top: `YapLogoView(fontSize: 23)` with clean padding.
    - 2 navigation buttons: **Dictation** (trailing shortcut glyph like `⌥`) and **Permissions** (trailing monochrome solid dot when ready, hollow dot when setup needed).
    - Bottom footer: monochrome solid/hollow dot + `TinyASR · Offline` (or `Setup needed`).
  - **Pane 1 — Dictation:**
    - Header: `Dictation` title + `"\(settings.shortcutSummary) anywhere · Esc cancels"` subtitle + quiet miniature **Detached Controls** visual preview (bars subtly animate while `dictationState` is `.listening`).
    - Clean hairline-separated rows:
      - **Trigger key** (`Picker` over `HotkeyPreset.allCases`)
      - **Mode** (`Hold` / `Toggle` segmented picker)
      - **Language** (`Picker` over `appDelegate.supportedLanguages`, subtitle `Bundled offline TinyASR pack`; monochrome error banner if `modelLoadError != nil`)
      - **Shortcut listener** (`Active` / `Listen-Only` muted text when active; single monochrome `Fix Access` button switching to `.permissions` or `Retry` button when paused/inactive).
  - **Pane 2 — Permissions:**
    - Header: `Permissions` title + `Required for mic audio, global trigger key, and cursor paste.`
    - Clean hairline-separated rows for **Microphone**, **Accessibility**, and **Input Monitoring**: muted `Granted` text when allowed; single monochrome `Allow` button when missing (`requestMicrophonePermission` / `requestAccessibilityPermission` / `requestInputMonitoringPermission`).
    - Footer row: muted guidance + monochrome `Restart yap` button (`appDelegate.relaunchApp()`).

- [ ] **Step 2: Update `Sources/YapApp/AppDelegate.swift` and `Sources/YapApp/StatusBarController.swift`**

- In `AppDelegate.swift`:
  - Size main window to `NSSize(width: 580, height: 370)` with `title = "yap"`.
  - Keep Local API dormant while hidden from the UI: remove startup `requestServerReconcile()` and `settings.$httpApiEnabled` / `settings.$httpPort` observers from `AppDelegate` so stale UserDefaults cannot silently bind a port without a UI switch.
  - Keep `YapServer` import/hooks cleanly unused or minimal without breaking `YapServer` / `YapCLI` targets.
- In `StatusBarController.swift`:
  - Replace colored badge dots (`.systemRed`, `.systemOrange`, `.systemGreen`) with a monochrome `NSColor.labelColor` dot (shown only when listening/finalizing or attention is needed, hidden when ready/idle).
  - Remove the `Local HTTP API` menu item while hidden.
  - Standardize menu copy to lowercase `yap` (`Open yap…`, `Quit yap`, `Start Dictation (\(compactShortcutSummary))`, `Stop & Insert Dictation`, `Cancel Dictation (Esc)`).

- [ ] **Step 3: Run full test suite**

Run: `swift test`
Expected: All 68+ tests pass with 0 warnings.

- [ ] **Step 4: Rebuild and verify `dist/Yap.app` live**

Run: `pkill -x YapApp 2>/dev/null || true; ./scripts/bundle-app.sh && open dist/Yap.app`
Verify:
- `dist/Yap.app/Contents/Resources/AppIcon.icns` exists and `codesign --verify --deep --strict dist/Yap.app` passes.
- `lsappinfo` shows `ApplicationType = Foreground`.
- Window size is `580×370` (+ titlebar) on screen.
- No loopback TCP listener is bound on port `18456` by `YapApp`.

- [ ] **Step 5: Commit**

```bash
git add Sources/YapApp/SettingsView.swift Sources/YapApp/AppDelegate.swift Sources/YapApp/StatusBarController.swift
git commit -m "feat(yap-app): implement monochrome M1 sidebar UI and hide Local API for now"
```
