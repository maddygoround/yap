# yap — 3-Step Monochrome Onboarding (`O1`)

**Date:** 2026-12-30  
**Status:** Approved  
**Scope:** First-run 3-step onboarding flow (`YapMac` state + persistence, `YapApp` monochrome `OnboardingView`, `SMAppService` Launch at Login, and menu replay entry).

## Intent
Give first-time `yap` users a calm, minimal, strictly monochrome setup experience that gets permissions granted without unnecessary restarts, lets them customize and test their dictation shortcut live with the Whisper Ribbon, and ends cleanly with a single **Done** action that leaves `yap` ready in the menu bar.

## Flow (`O1 — 3-Step Calm Guided Flow`)
1. **Step 1 — Access:** `yap.` (`L1 Acoustic Cut`) wordmark, progress dots (`● ○ ○`), and two monochrome permission rows (**Microphone**, **Accessibility**). Because Accessibility activates `.defaultTap` live with no restart, **Input Monitoring** (plus a `Restart yap` action) appears only as a conditional fallback if Microphone and Accessibility are granted yet `hotkeyMonitorActive` remains false. Once ready, Step 1 auto-advances to Step 2. If macOS forces a Quit & Reopen mid-onboarding, relaunching with permissions granted automatically resumes directly on Step 2.
2. **Step 2 — Shortcut & Live Test:** Progress dots (`● ● ○`), dynamic hold/tap instruction matching the active `HotkeyShortcut`, an auto-focused monochrome scratchpad for live dictation testing (showing the real `142×30pt` Whisper Ribbon), the reusable `ShortcutRecorderView`, and **Continue →**.
3. **Step 3 — Done:** Progress dots (`● ● ●`), centered `yap.` mark, `"You're all set."`, `"Closing this window keeps yap ready in your menu bar."`, a monochrome **Launch yap at login** toggle (`SMAppService.mainApp`), and a single **Done** button (no Settings button, no repeated shortcut copy). Clicking **Done** or closing the window marks `hasCompletedOnboarding = true` and closes cleanly.

## Replay & Subsequent Launches
- First launch (`hasCompletedOnboarding == false`) opens the onboarding window.
- Subsequent launches and Dock clicks open `SettingsView`.
- A **Run Setup Guide…** item in the app menu / menu bar lets users replay onboarding from Step 1 anytime.
