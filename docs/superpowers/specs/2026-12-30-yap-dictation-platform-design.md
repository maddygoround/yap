# yap — Minimal Local macOS Dictation Platform & API on TinyASR

**Date:** 2026-12-30  
**Status:** Approved (ready for implementation planning)  
**Target Platform:** macOS (Apple Silicon `arm64`, macOS 15+)  
**Core Engine:** [`dkaraush/tinyasr`](https://github.com/dkaraush/tinyasr) (Apache 2.0)

---

## 1. Intent & Why

`yap` is a minimal, local-first macOS dictation platform built exclusively on top of Telegram's `tinyasr` engine.

Two motivations drive every design choice:
1. **Simple, accessible local dictation:** Deliver a lightweight, accurate, Wispr-style macOS dictation experience that anyone can run locally—without enterprise SaaS accounts, cloud dependencies, or bloated multi-engine abstractions.
2. **Methodical learning and verification:** Build the system cleanly from first principles with the entire architecture planned upfront, moving in small milestones where every layer is tested before the next layer is added—specifically reaching an early milestone where we run and test our own local dictation API before building the macOS UI shell on top of it.

**Core design rule:** Simplicity is the key. Purpose-built for `tinyasr` only.

---

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Purpose-built `tinyasr` engine (`YapEngine`):** Expose `tinyasr`'s real capabilities directly in Swift—streaming live sessions (`partial`, `commit`, `replace`, `eou`), full-context second-pass decoding, Silero VAD, punctuation/capitalization, optional `tinypar` paragraphing, native context biasing, and Apple Silicon performance-core parallelism.
- **Built-in local HTTP + WebSocket streaming API (`YapServer`):** Whenever enabled, expose clean local endpoints (`127.0.0.1`) for both one-shot audio transcription and live streaming transcription, sharing the exact same loaded `tinyasr` model in memory (~120 MiB RAM).
- **Primary UX guarantee #1 — Overlay above everything without stealing focus:** The minimal HUD overlay must stay visible above *every* macOS window—including native fullscreen apps and Spaces (Slack, browsers, IDEs, terminals)—without ever activating `YapApp`, switching Spaces, or stealing keyboard focus.
- **Primary UX guarantee #2 — Reliable cursor insertion everywhere (especially Slack/Electron):** At the end of dictation, final text must reliably land directly at the active cursor in Electron/Chromium apps (Slack, VS Code, browsers), terminals, and native macOS apps without clobbering the user's clipboard.
- **Unified macOS background app (`YapApp`):** Runs cleanly in the macOS menu bar (`LSUIElement = true`). Local hotkey-to-cursor dictation works out-of-the-box without requiring the user to start a separate daemon, and a simple toggle in Settings enables or disables the local HTTP + streaming API service on demand.
- **CLI test harness (`YapCLI`):** Lets us download models, transcribe audio, stream audio, and exercise our own HTTP/WebSocket API directly from the terminal in early milestones.
- **Test-verified milestones:** Every milestone proves real behavior against compiled `libtinyasr.a` and real audio fixtures—not just mocks.

### Non-Goals (Out of Scope for v1)
- **Multi-engine / pluggable ASR abstractions:** No Whisper, Apple Speech, Deepgram, or generic `ASRProvider` adapter interfaces.
- **Enterprise SaaS features:** No accounts, auth servers, cloud sync, telemetry, billing, or team management.
- **LLM text post-processing / rewriting:** v1 uses pure `tinyasr` output (which already includes punctuation, capitalization, and optional startup-configured paragraphing via `tinypar`).
- **Automatic spoken language detection (`tinylid`):** v1 uses an explicit language selection (defaulting to English `"en"` from the bundled `en-es-it-pt.tzf`). Adding `tinylid` auto-detection is a clean future milestone since `tinyasr` already bundles it.
- **Browser / web-app callers to the local API:** v1 serves local non-browser processes (`curl`, CLIs, scripts, native apps) only; browser CORS and bearer-token auth are out of scope for v1.
- **Live runtime model-pack swapping or live `tinypar` toggling:** `YapModels` stays immutable once loaded at startup in v1.
- **Arbitrary multi-key shortcut recording:** v1 uses a preset picker of single modifier keys rather than a custom shortcut recorder.
- **Cross-platform OS support:** macOS Apple Silicon first.
- **Rich dictation UX extras:** No transcript history database, custom voice commands/macros, or full-window editor UI.
- **Public Developer ID notarized website release (deferred to post-v1 release step):** v1 uses local source builds signed with a one-time local self-signed Keychain certificate (keeping the bundle structure Hardened-Runtime-ready so Apple Developer ID signing + `notarytool` notarization drops in cleanly for public website downloads).

### Anti-Goals (Failure Modes to Actively Prevent)
- **Speculative abstraction:** Adding plugin layers, DI frameworks, or extra dependencies "just in case."
- **Network exposure:** Binding the local server to `0.0.0.0` or exposing unauthenticated transcription to the LAN. The server must strictly bind `127.0.0.1` only.
- **Clipboard destruction:** Overwriting the user's clipboard permanently when inserting dictated text into macOS apps.
- **Silent permission failures:** Failing silently when macOS Microphone or Accessibility permission is missing.
- **Mock-only verification:** Claiming milestones pass without running real audio through the real `tinyasr` binary and verifying real macOS dictation end-to-end.

---

## 3. Verified Technical Constraints

Verified locally on the target machine and directly against `dkaraush/tinyasr` (`include/tinyasr.h`, `src/lib.rs`, `src/ffi.rs`, `Cargo.toml`):

- **Local toolchain:** Apple Silicon (`arm64`), macOS `15.8.3`, `rustc 1.90.0` (supports `tinyasr`'s Rust 2024 edition), `Swift 6.1.2` via `/Library/Developer/CommandLineTools` with `AppKit`, `AVFoundation`, `ApplicationServices`, `Carbon`, `CoreAudio`, and `Network` frameworks available without requiring full Xcode.app.
- **Zero-dependency native build:** `cargo build --release --features c-api` inside `dkaraush/tinyasr` produces `target/release/libtinyasr.a` and `include/tinyasr.h` with zero third-party Rust crates.
- **Audio input contract:** Mono 32-bit float PCM at `16_000 Hz`, normalized to `[-1.0, 1.0]`.
- **Single-language contract (`tinyasr` v10):** `tinyasr_session_new` and `tinyasr_file_new` require exactly one language code supported by the loaded `.tzf` model (e.g., `"en"`). Passing empty or comma-separated languages returns an error.
- **Model files on disk:** `tinyasr_load_file(asr_path, vad_path, ...)` reads **uncompressed** `.tzf` and `silero_vad.onnx` directly from disk, streaming tensors so raw file bytes are not duplicated in RAM. Distributed upstream as gzipped files (`*.tzf.gz`, `silero_vad.onnx.gz`, optional `tinypar.tpar.gz`) under Apache 2.0 / MIT.
- **Concurrency & lifetime rules (`tinyasr.h`):**
  - `tinyasr_models` (~120 MiB RAM loaded) safely serves multiple concurrent `tinyasr_session` and `tinyasr_file` instances across threads once initialized.
  - `tinyasr_set_parallel_for` and `tinyasr_set_para_file` must only be called after load while no session or file transcription is running.
  - On Apple Silicon, `tinyasr.h` explicitly recommends running inference on high-QoS threads and wiring `dispatch_apply_f` (`DISPATCH_APPLY_AUTO`) with thread count `P = sysctlbyname("hw.perflevel0.physicalcpu")` (performance cores only).
  - Individual `tinyasr_session` and `tinyasr_file` objects are **not thread-safe** per instance, and their returned UTF-8 JSON strings are owned by the object and invalidated on the next call to that object.
  - `tinyasr_models` must outlive every session/file created from it.
- **Word assembly rule (`src/ffi.rs`):** Word objects have `{ "text": String, "start": Float, "end": Float, "join": Bool? }`. When `join == true` (e.g., paragraph breaks `"\n"` / `"\n\n"` from `tinypar`, or CJK/Khmer tokens), concatenate without a preceding space; otherwise join with a single space.

---

## 4. Approaches Considered

We evaluated two viable approaches (having ruled out Electron/Python runtimes as too heavy and awkward for native macOS Accessibility/hotkey APIs, and a custom Rust-to-Swift FFI wrapper as unnecessary complexity when `tinyasr.h` already exists):

### Approach 1 — Single Native Swift Package & App Linking `libtinyasr.a` *(Selected)*
- Compile `dkaraush/tinyasr` once into `libtinyasr.a` + `include/tinyasr.h`.
- Build all of `yap` in one layered Swift Package (`CTinyASR` → `YapEngine` → `YapServer` / `YapMac` → `YapCLI` & `YapApp`).
- Built-in macOS dictation calls `YapEngine` directly in-process. Toggling the local HTTP + WebSocket API service in Settings starts or stops `YapServer` on `127.0.0.1:<port>` inside the same process, sharing the single loaded `tinyasr_models` instance.
- **Tradeoffs:** Interacts with `tinyasr` via its C header + JSON events (~15 functions) rather than Rust structs, and the engine/server code is Swift/macOS-first rather than cross-platform.
- **Why chosen:** Maximum simplicity—one language, one process, one build/test toolchain (`swift test`), zero daemon/orphan-process lifecycle bugs, native Apple Silicon GCD P-core threading, and native macOS audio/hotkey/Accessibility integration.

### Approach 2 — Rust Engine & Local Daemon (`yapd`) + Thin Swift macOS App *(Not Selected)*
- Write the engine, model manager, CLI, and `axum` HTTP/WebSocket server in Rust directly against the `tinyasr` crate, with a thin Swift menu bar app supervising `yapd` over a local Unix socket and toggling TCP `127.0.0.1:<port>`.
- **Tradeoffs:** Avoids C FFI and is portable beyond macOS, but introduces two languages (`Rust` + `Swift`), two build/test systems, IPC serialization, and parent-child daemon lifecycle management—working against v1's simplicity goal.

---

## 5. System Architecture

### Module Dependency Graph

Dependencies strictly point downward with no cycles:

```text
  vendor/tinyasr (pinned git commit -> scripts/build-tinyasr.sh -> libtinyasr.a + tinyasr.h)
          │
          ▼
      CTinyASR                 (C library target wrapping tinyasr.h + libtinyasr.a)
          │
          ▼
      YapEngine                (Core Swift library: models, audio conversion, streaming & file ASR)
        ├── ModelManager       (Resolves bundled/cached models; downloads/decompresses .tzf + silero_vad.onnx for CLI/build)
        ├── AudioConverter     (Converts WAV/PCM buffers to 16 kHz mono Float32 [-1, 1])
        ├── YapModels          (Immutable after load; owns tinyasr_models*, configures GCD P-core parallel_for)
        ├── YapSession         (Isolated live streaming session wrapping tinyasr_session*)
        ├── YapFileTranscriber (Isolated batch/chunked transcription wrapping tinyasr_file*)
        └── TranscriptBuilder  (Deterministic word/partial/commit/replace assembly respecting join=true)
          │
          ├──────────────────────────────────┐
          ▼                                  ▼
      YapServer (Swift library)          YapMac (Swift library)
        ├── Loopback HTTP/WS server       ├── MicCapture (AVAudioEngine -> 16 kHz mono Float32 chunks)
        ├── Loopback Host + no-Origin     ├── HotkeyMonitor (global single-modifier hold/toggle + chord cancel)
        ├── GET  /v1/health               ├── TextInserter (clipboard-preserving Cmd+V into active macOS app)
        ├── GET  /v1/models               ├── PermissionService (Microphone & Accessibility checks + stale TCC alert)
        ├── POST /v1/transcribe           ├── DictationController (state machine coordinating capture -> ASR -> insert)
        └── WS   /v1/stream               └── AppSettings (persisted settings: hotkey, lang, HTTP API toggle & port)
          │                               │
          ├──────────────┐                   │
          ▼              ▼                   ▼
       YapCLI         YapApp (macOS menu bar executable / Yap.app bundle)
     (Terminal        ├── Background agent (LSUIElement = true) with menu bar icon
      runner &        ├── Bundles en-es-it-pt.tzf + silero_vad.onnx in Contents/Resources/models/
      API client)     ├── Loads immutable YapModels once at startup (100% offline first launch)
                      ├── Local hotkey dictation runs directly against YapEngine in-process
                      ├── Settings toggle starts/stops YapServer on 127.0.0.1:<port>
                      └── Minimal non-focus-stealing HUD pill while listening/finalizing
```

---

## 6. Key Component Designs & Proposed Defaults

Items explicitly marked **(Proposed call)** were not fixed during discovery and can be adjusted before planning.

### 6.1 `YapEngine` (TinyASR Core)
- **Safety & immutability invariant:** `YapModels` is strictly **immutable after initialization** (`tinyasr_load_file` → `tinyasr_set_parallel_for` → optional `tinyasr_set_para_file` all complete before any session or file transcriber can be created). `YapSession` and `YapFileTranscriber` each retain a strong reference to `YapModels` (preventing premature `tinyasr_free`), serialize all calls to their underlying C pointer on a dedicated high-QoS queue/actor, and immediately copy + decode returned C JSON strings before releasing the lock.
- **`tinypar` lifecycle (Our call):** Because `tinyasr_set_para_file` mutates `tinyasr_models` globally and cannot be called while any session is active, `tinypar` is startup/CLI-configured only in v1 (not live-toggled at runtime in `YapApp` Settings). This eliminates mid-flight session draining/quiescing and UB risk while keeping `YapModels` completely immutable.
- **Apple Silicon threading:** Right after `tinyasr_load_file`, `YapModels` queries `sysctlbyname("hw.perflevel0.physicalcpu")` (falling back to `1`) and registers `dispatch_apply_f` via `tinyasr_set_parallel_for`.
- **Model bundling & lookup order:**
  - **Bundled with `Yap.app` (User decision):** Because `en-es-it-pt.tzf` (~32 MiB) + `silero_vad.onnx` (~2 MiB) are tiny, `scripts/bundle-app.sh` packages the uncompressed model files directly into `Yap.app/Contents/Resources/models/` so `YapApp` starts 100% offline with zero first-launch download flow and zero unloaded-model UI states.
  - **Default pack (Proposed call):** `en-es-it-pt.tzf` + `silero_vad.onnx`, defaulting to language `"en"` while allowing instant live switching among `"en"`, `"es"`, `"it"`, and `"pt"` without reloading models.
  - **Deterministic resolution order in `ModelManager`:**
    1. `YAP_MODELS_DIR` environment variable (used by hermetic tests and custom setups)
    2. App bundle `Contents/Resources/models/` (when running inside `Yap.app`)
    3. Local cache `~/Library/Application Support/yap/models/` (populated via `yap model download` for CLI/dev/bundling)
  - `yap model download` writes to a temporary file, decompresses `.gz`, validates with `tinyasr_load_file`, and atomically renames into place so corrupted partial downloads never leave broken files on disk.
- **Context biasing:** Expose `tinyasr`'s native `(title, description, caption, score)` context biasing directly on `YapSession` and `YapFileTranscriber` so both the API and future macOS context awareness can boost domain terms/names without an LLM.

### 6.2 `YapServer` (Local HTTP + WebSocket Dictation API)
- **Network binding, security & lifecycle:**
  - Strictly binds to `127.0.0.1` only. Default port `18456` **(Proposed call)**, configurable in Settings and CLI (`--port`).
  - **Non-browser local clients only (User decision):** Every HTTP request and WebSocket upgrade validates that the `Host` header matches loopback (`127.0.0.1[:port]` or `localhost[:port]`) and rejects any request carrying an `Origin` header with `403 Forbidden`. This prevents arbitrary websites from hitting `127.0.0.1:18456` via WebSockets, simple POSTs, or DNS rebinding while keeping `curl`, CLIs, scripts, and native local apps completely frictionless (no auth tokens or CORS headers needed).
  - Supports clean runtime `start()` and `stop()` so toggling the Settings switch immediately binds/unbinds the socket without restarting `YapApp` or reloading `YapModels`.
- **Default Settings state (Proposed call):** `httpApiEnabled = false` on a fresh install—local dictation works immediately, and flipping the Settings switch ON starts the endpoint (persisted across launches so it automatically starts next time `Yap.app` launches).
- **Concurrency & backpressure (Proposed call):** Multiple concurrent requests share the single immutable `YapModels`. Cap concurrent active sessions (e.g., max 4) and max upload body size (e.g., 50 MiB for `POST /v1/transcribe`) to protect local RAM and return `429` / `413` cleanly instead of OOMing.
- **HTTP & WebSocket Endpoints (Proposed call):**
  - `GET /v1/health` → `200 OK` JSON:
    ```json
    { "status": "ok", "model_loaded": true, "languages": ["en", "es", "it", "pt"], "tinyasr_version": 10 }
    ```
  - `GET /v1/models` → Lists loaded model pack, supported language codes, chunk duration (`tinyasr_chunk_ms`), and whether `tinypar` is loaded.
  - `POST /v1/transcribe?lang=en&beam=4` →
    - Accepts `audio/wav` (standard PCM16 or Float32 WAV, auto-converted to 16 kHz mono Float32) or `application/octet-stream` (raw 16 kHz mono Float32 little-endian PCM, or PCM16le with `&format=pcm_s16le`).
    - Optional query/header context biasing fields (`context_title`, `context_description`).
    - Returns `200 OK` JSON:
      ```json
      {
        "text": "Hello, world.",
        "language": "en",
        "duration_sec": 1.42,
        "words": [{ "text": "Hello,", "start": 0.12, "end": 0.48 }, { "text": "world.", "start": 0.50, "end": 0.94 }]
      }
      ```
    - Clear `400` errors for missing/unsupported language, malformed audio, or invalid parameters; `403` for disallowed `Origin`/non-loopback `Host`.
  - `WS /v1/stream?lang=en&format=pcm_f32le&beam=4` →
    - Client sends binary frames containing mono 16 kHz PCM samples (`pcm_f32le` default, or `pcm_s16le`).
    - Client may send JSON text control frames:
      - `{"type": "context", "title": "...", "description": "...", "caption": "...", "score": 1.5}`
      - `{"type": "finish"}` (signals end of speech; flushes `tinyasr_session_finish()`).
    - Server sends JSON text frames mirroring `tinyasr`'s native events:
      - `{"type": "partial", "open": [...], "tail": [...], "text": "..."}`
      - `{"type": "commit", "words": [...], "text": "..."}`
      - `{"type": "replace", "words": [...], "text": "..."}` (when `tinypar` is loaded at startup and reformats on finish)
      - `{"type": "eou", "at": 3.1, "p": 0.93}`
      - `{"type": "done", "text": "...", "words": [...]}` (terminal assembled transcript after `finish`, followed by clean WebSocket close).
      - `{"type": "error", "message": "..."}` on invalid input/session errors.

### 6.3 `YapCLI` (Early Testing & Developer Tool)
Minimal CLI executable built on `YapEngine` and `YapServer` so we can verify every capability from the terminal before the GUI exists:
- `yap model download` — downloads & verifies the default `tinyasr` model + Silero VAD.
- `yap transcribe <audio.wav> [--lang en]` — runs `YapFileTranscriber` directly in-process and prints JSON or plain text.
- `yap serve [--port 18456]` — loads the model and runs `YapServer` in the foreground for direct `curl`/WebSocket testing.
- `yap stream <audio.wav> [--url ws://127.0.0.1:18456/v1/stream?lang=en]` — chunks a WAV file in real-time (or fast-forward) over WebSocket to test live streaming end-to-end.

### 6.4 `YapMac` & `YapApp` (Wispr-Style macOS Experience)
- **Dictation interaction & hotkey (Our call):**
  - **Hotkey selector:** Preset picker of reliable single modifier keys—defaulting to **Right Option (`⌥`)**, plus Left Option, Right Command, and Control—with mode switch (**Hold-to-talk** default, or **Tap-to-toggle**). Right Option avoids conflicts with macOS 15's system Globe/`Fn` interception while matching effortless single-key Wispr ergonomics.
  - **Chord-cancellation & Escape:** In hold-to-talk mode, if another key is pressed while the modifier is held (e.g., `Right-⌥ + Arrow`), dictation immediately cancels cleanly without pasting. Pressing `Esc` while active also cancels and is swallowed only while a dictation session is active.
  - **Live streaming during hold:** While active, `MicCapture` streams 16 kHz mono Float32 chunks straight into an in-process `YapSession` so encoding happens incrementally in real time. On release/stop, `YapSession.finish()` produces the final high-accuracy punctuated transcript with minimal latency.
  - **State machine (`DictationController`):** `idle` → `listening` → `finalizing` → `inserting` → `idle` (with explicit cancellation and clear error recovery if mic/permissions fail). Empty/silence-only recordings produce no paste.
- **Text insertion — Primary Requirement (Slack / Electron / Browser / Terminal / Native):**
  - Uses **clipboard-preserving `Cmd+V`** engineered specifically for real-world macOS apps like Slack (Electron/Chromium), VS Code, browsers, terminals, and native Cocoa fields:
    1. Snapshots all current `NSPasteboard` items and representations (`pasteboard.pasteboardItems`) before modifying the clipboard.
    2. Writes the final transcript as UTF-8 `.string` and records `pasteboard.changeCount`.
    3. Posts synthetic `Cmd+V` (`kVK_ANSI_V`) keyDown + keyUp via `CGEvent` with `flags = .maskCommand` **explicitly set** (stripping any lingering `.maskAlternate` / `.maskControl` / `.maskShift` flags from the just-released trigger modifier so Slack never receives `⌥⌘V`).
    4. Waits for the target app's IPC/event loop to consume the paste before restoring the previous pasteboard snapshot, and only restores if `pasteboard.changeCount` has not been changed by another user copy in the meantime.
- **Overlay Always-On-Top & Minimal UI — Primary Requirement:**
  - Background agent (`LSUIElement = true`, no Dock icon—required by macOS so the overlay can float over native fullscreen Spaces without forcing a Space switch) with a crisp menu bar icon showing state (idle / listening / finalizing / error) and dropdown menu (`Dictate`, `HTTP API: Off / On (127.0.0.1:18456)`, `Settings…`, `Quit`).
  - **Overlay HUD (`NSPanel`) floating above everything:**
    - Non-activating `NSPanel` subclass (`styleMask: [.borderless, .nonactivatingPanel]`, `canBecomeKey = false`, `canBecomeMain = false`, `isFloatingPanel = true`, `hidesOnDeactivate = false`, `ignoresMouseEvents = true`).
    - Window level set to `.screenSaver` (above normal windows, floating panels, Dock, menu bar, and fullscreen app windows) with `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`.
    - Positioned bottom-center of the screen currently containing the focused cursor/active display (`NSScreen.main` / screen at mouse/focused element) via `orderFrontRegardless()`—never calling `NSApp.activate` so keyboard focus stays locked in Slack or whichever app the user is typing in.
  - Simple Settings window:
    - Permissions status (Microphone + Accessibility, with one-click buttons to open System Settings and clear guidance if TCC state looks stale after an ad-hoc rebuild).
    - Hotkey preset picker + mode (Hold-to-talk / Toggle).
    - Language selector (languages available in the bundled pack: `"en"`, `"es"`, `"it"`, `"pt"`).
    - **Local HTTP API Service** toggle (On / Off), port field, live status badge, and a copyable `curl` health/transcribe example so users can verify it immediately.
- **Packaging, Signing & Path to Website Distribution (User decision + macOS Gatekeeper note):**
  - `scripts/bundle-app.sh` packages the Swift-built `YapApp` binary, `Info.plist` (`LSUIElement`, `NSMicrophoneUsageDescription`), Hardened Runtime entitlements (`com.apple.security.device.audio-input`), and the uncompressed default model files (`en-es-it-pt.tzf`, `silero_vad.onnx`) into `dist/Yap.app` without requiring Xcode.app.
  - **v1 local builds:** Signed via `CODESIGN_IDENTITY` using a documented one-time local self-signed Keychain certificate (with ad-hoc `codesign -s -` fallback) so macOS 15 TCC Microphone and Accessibility permissions persist smoothly across rebuilds on your Mac.
  - **Public website delivery (post-v1 release step):** Note that a self-signed certificate only keeps permissions stable on the local machine—macOS Gatekeeper still flags self-signed downloads from the internet as an unidentified developer. Because `dist/Yap.app` already includes Hardened Runtime entitlements and clean `Info.plist` metadata from day one, shipping smooth website downloads later is a clean release-step add-on: pass an Apple **Developer ID Application** identity to `CODESIGN_IDENTITY` and submit the bundle/DMG to Apple notarization (`xcrun notarytool submit --wait` + `stapler staple`).

---

## 7. Milestone Roadmap & Verification Gates

We build strictly one milestone at a time. Each milestone must pass its automated and hands-on verification gate before starting the next:

| Milestone | Scope | Verification Gate (Must Pass Before Moving On) |
|---|---|---|
| **M0: TinyASR Bridge** | Pin `dkaraush/tinyasr`, build `libtinyasr.a` via `scripts/build-tinyasr.sh`, create Swift Package with `CTinyASR`. | `swift test` passes calling `tinyasr_version() == 10` through `CTinyASR`. |
| **M1: `YapEngine` + `YapCLI`** | `ModelManager`, `AudioConverter`, `YapModels` (with GCD P-cores), `YapSession`, `YapFileTranscriber`, `TranscriptBuilder`, `yap model download`, `yap transcribe`. | Unit tests pass (word join, WAV/PCM conversion, error paths); real integration test transcribes real English speech WAV through `libtinyasr.a` and asserts expected text/timestamps; `yap transcribe` verified in terminal. |
| **M2: `YapServer` (Our Dictation API)** | `GET /v1/health`, `GET /v1/models`, `POST /v1/transcribe`, `WS /v1/stream`, loopback `Host` + no-`Origin` guard, concurrency/size caps, `yap serve`, `yap stream`. | Automated HTTP + WebSocket test suite passes (real audio WAV upload, live chunked WS streaming with partial/commit/done events, concurrent sessions sharing one model, `403` on `Origin`/non-loopback `Host`, error status codes, clean start/stop). Verified manually with `curl` and `yap stream`. |
| **M3: `YapMac` Core Mechanics** | `MicCapture` (`AVAudioEngine`), `HotkeyMonitor` (single-modifier presets + chord cancel + `Esc`), `TextInserter`, `PermissionService`, `DictationController`, `AppSettings`. | State-machine unit tests pass (start/finish/cancel/chord-cancel/empty-speech/error transitions using boundary fakes); live smoke test records real mic audio via `AVAudioEngine` and transcribes through `YapEngine`; clipboard-preserving paste verified without losing prior clipboard content. |
| **M4: `YapApp` Menu Bar + Settings + Bundle** | Menu bar UI, always-on-top non-focus-stealing HUD `NSPanel` (over fullscreen Spaces & all apps), Settings window with HTTP API toggle, `scripts/bundle-app.sh` bundling `en-es-it-pt.tzf` + `silero_vad.onnx` and Hardened Runtime entitlements into `dist/Yap.app` (signed with local self-signed cert via `CODESIGN_IDENTITY`). | Launch `Yap.app` offline (no network, empty cache), verify bundled models load; verify the overlay appears above normal AND native macOS fullscreen windows without stealing focus; verify global hotkey dictation drops accurate text directly at the cursor in **Slack** (or Electron/browser composer), Notes/TextEdit, and Terminal without clobbering the clipboard; flip HTTP API ON in Settings, verify `curl /v1/health`, `POST /v1/transcribe`, and `yap stream` succeed while dictation continues working; flip OFF and verify port closes cleanly; rebuild with local self-signed cert and verify Accessibility permission persists. |

---

## 8. Left to the Builder / Implementation Plan

The following implementation details are intentionally left to the implementation plan rather than over-specified here:
- Choice of minimal Swift HTTP/WebSocket library (`Hummingbird` + `HummingbirdWebSocket` vs. SwiftNIO vs. `Network.framework`—favoring minimal dependency count and rock-solid RFC 6455 WebSocket + HTTP/1.1 compliance).
- Exact Swift concurrency primitives (actor vs. dedicated high-QoS `DispatchQueue` + lock) for `YapSession` / `YapFileTranscriber`.
- Exact directory layout inside `Sources/` and `Tests/`, and pinned `dkaraush/tinyasr` commit SHA.
- Exact HUD pill styling, dimensions, and animation timings.
- Exact clipboard restore delay/mechanism tuning during synthetic `Cmd+V` insertion.
- Generating deterministic test speech audio fixtures (e.g., via macOS built-in `say` command converted to 16 kHz WAV during test setup or checked-in tiny WAV fixture).
