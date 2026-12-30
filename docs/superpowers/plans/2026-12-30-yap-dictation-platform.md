# yap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `yap`, a minimal, offline-first macOS dictation app and toggleable local HTTP/WebSocket dictation API built exclusively on Telegram's `tinyasr`, verified at every milestone from C bridge to Slack/fullscreen macOS dictation.

**Architecture:** Single native Swift Package (`swift-tools-version: 6.1`) linking a compiled static `libtinyasr.a` (`CTinyASR` → `YapEngine` → `YapServer` & `YapMac` → `YapCLI` & `YapApp`). `YapApp` bundles `en-es-it-pt.tzf` + `silero_vad.onnx`, loads one immutable `YapModels` instance at startup, runs built-in hotkey dictation in-process, and starts/stops an in-process `swift-nio` loopback HTTP/WebSocket server when toggled in Settings.

**Tech Stack:** Swift 6.1.2 (Command Line Tools, Swift Package Manager, XCTest), Rust 1.90.0 (used only to compile pinned `dkaraush/tinyasr` into `libtinyasr.a`), `apple/swift-nio` (`2.106.1`: `NIOCore`, `NIOPosix`, `NIOHTTP1`, `NIOWebSocket`, `NIOFoundationCompat`), macOS frameworks (`AppKit`, `SwiftUI`, `AVFoundation`, `ApplicationServices`, `Carbon`, `CoreGraphics`, `Compression`).

**Spec:** [docs/superpowers/specs/2026-12-30-yap-dictation-platform-design.md](../specs/2026-12-30-yap-dictation-platform-design.md)

## Global Constraints

- Platform: Apple Silicon macOS (`arm64`, macOS 15+); builds and tests with Command Line Tools (`swift build` / `swift test`) without requiring Xcode.app.
- Engine: `dkaraush/tinyasr` ONLY, pinned at commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` (`tinyasr_version() == 10`). No multi-engine ASR provider abstractions or LLM post-processing.
- Audio contract: mono 32-bit float PCM at `16_000 Hz`, normalized to `[-1.0, 1.0]`.
- Single-language contract: every `tinyasr_session` and `tinyasr_file` requires exactly one language code from the loaded model (`"en"`, `"es"`, `"it"`, `"pt"` for `en-es-it-pt.tzf`).
- Immutability & lifetimes: `YapModels` is strictly immutable after initialization (`tinyasr_load_file` → `tinyasr_set_parallel_for` with Apple Silicon P-core count → optional startup `tinyasr_set_para_file`); `YapSession` and `YapFileTranscriber` retain a strong reference to `YapModels` and serialize all C calls per instance.
- Word spacing: concatenate `Word` with no leading space when `word.join == true`, otherwise join with a single space.
- Local API security: strictly bind `127.0.0.1` only (default port `18456`, default Settings toggle `OFF`); validate loopback `Host` (`127.0.0.1[:port]` or `localhost[:port]`) and reject any request carrying an `Origin` header with `403 Forbidden`; cap concurrent sessions at `4` (`429`) and HTTP upload body at `50 MiB` (`413`).
- Primary macOS UX #1 (Overlay): `LSUIElement = true` agent app; non-activating `NSPanel` (`styleMask: [.borderless, .nonactivatingPanel]`, `canBecomeKey = false`, `canBecomeMain = false`, `ignoresMouseEvents = true`, `level = .screenSaver`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`, shown via `orderFrontRegardless()`).
- Primary macOS UX #2 (Insertion): clipboard-preserving `Cmd+V` (`kVK_ANSI_V`) with `CGEvent` flags explicitly set to `.maskCommand` (stripping lingering modifier flags) and conditional clipboard restore only when `NSPasteboard.changeCount` has not advanced.
- Packaging: bundle uncompressed `en-es-it-pt.tzf` + `silero_vad.onnx` in `dist/Yap.app/Contents/Resources/models/` with Hardened Runtime entitlements (`com.apple.security.device.audio-input`) and `CODESIGN_IDENTITY` signing support.

## Review Focus

1. **Odd-byte / truncated binary PCM frames on `WS /v1/stream`** (e.g., 3-byte frame for `pcm_f32le` or 1-byte frame for `pcm_s16le`) — server must emit a structured `{"type":"error",...}` frame and close cleanly instead of crashing on unaligned reads. *(Tested in Task 6)*
2. **Non-16 kHz stereo WAV and corrupt WAV uploads to `POST /v1/transcribe`** (e.g., 44.1 kHz stereo PCM16 WAV from QuickTime/Voice Memos, or truncated header) — valid stereo/44.1 kHz WAV must downmix/resample and transcribe cleanly; corrupt WAV must return `400 Bad Request`. *(Tested in Tasks 2 & 5)*
3. **User copies new clipboard content while paste restoration is pending** — if `NSPasteboard.changeCount` changes after `TextInserter` writes the dictated text, `TextInserter` must skip restoring the old snapshot so the user's newer copy is never overwritten. *(Tested in Task 9)*
4. **Modifier chord and multi-modifier release races in `HotkeyMonitor`** — holding `Right ⌥` then pressing another key (e.g., Arrow or `3`) must abort hold-to-talk cleanly without pasting or sticking in `.listening`; releasing an unrelated modifier must not prematurely stop an active session. *(Tested in Task 8)*
5. **Client hitting the 4-session concurrency cap or dropping a WebSocket abruptly without `{"type":"finish"}`** — abrupt disconnect must immediately release its session slot and free `tinyasr_session*`, while a 5th concurrent request receives `429 Too Many Requests` / rejection. *(Tested in Task 6)*

---

## File Structure Map

```text
yap/
├── .gitignore
├── Package.swift
├── README.md
├── Resources/
│   ├── Info.plist
│   └── Yap.entitlements
├── scripts/
│   ├── build-tinyasr.sh            # Clones/updates pinned tinyasr, builds Vendor/TinyASR/lib/libtinyasr.a + header
│   ├── setup-local-cert.sh         # One-time local self-signed Keychain cert helper for stable TCC across rebuilds
│   └── bundle-app.sh               # Builds release YapApp, bundles models + Info.plist + entitlements, signs dist/Yap.app
├── Sources/
│   ├── CTinyASR/
│   │   ├── include/
│   │   │   ├── module.modulemap
│   │   │   └── tinyasr.h           # Copied from pinned tinyasr build
│   │   └── shim.c
│   ├── YapEngine/
│   │   ├── Types.swift             # Word, StreamEvent, TranscriptionResult, ContextBias, AudioFormat, YapEngineError
│   │   ├── TranscriptBuilder.swift # Deterministic word/partial/commit/replace assembly (join=true rule)
│   │   ├── AudioConverter.swift    # WAV & raw PCM16/F32 decoding + AVAudioConverter to 16 kHz mono Float32
│   │   ├── ModelManager.swift      # Env/Bundle/Cache resolution + atomic .gz download/decompression
│   │   ├── YapModels.swift         # Immutable tinyasr_models* owner + Apple Silicon GCD P-core parallel_for
│   │   ├── YapFileTranscriber.swift# Serialized tinyasr_file* full-context runner
│   │   └── YapSession.swift        # Serialized tinyasr_session* live streaming runner
│   ├── YapServer/
│   │   ├── SessionLimiter.swift    # Actor/lock semaphore enforcing max 4 concurrent sessions
│   │   ├── SecurityGuard.swift     # Loopback Host validation + Origin rejection (403)
│   │   ├── HTTPHandler.swift       # GET /v1/health, GET /v1/models, POST /v1/transcribe + 50 MiB cap
│   │   ├── WebSocketHandler.swift  # WS /v1/stream binary PCM + JSON control/event frames
│   │   └── YapServer.swift         # NIOPosix ServerBootstrap start()/stop() on 127.0.0.1:<port>
│   ├── YapCLI/
│   │   ├── Commands.swift          # model download, transcribe, serve, stream subcommands
│   │   ├── StreamClient.swift      # URLSessionWebSocketTask test client for WS /v1/stream
│   │   └── main.swift
│   ├── YapMac/
│   │   ├── AppSettings.swift       # Persisted UserDefaults config (hotkey, mode, lang, httpApiEnabled, httpPort)
│   │   ├── PermissionService.swift # Microphone & Accessibility checks + System Settings deep links
│   │   ├── HotkeyStateMachine.swift# Pure state machine for single-modifier hold/toggle + chord cancel + Esc
│   │   ├── HotkeyMonitor.swift     # CGEventTap wrapper feeding HotkeyStateMachine
│   │   ├── MicCapture.swift        # AVAudioEngine live mic capture -> 16 kHz mono Float32 stream
│   │   ├── TextInserter.swift      # Clipboard-preserving CGEvent Cmd+V (.maskCommand only) + changeCount guard
│   │   ├── DictationController.swift # State machine: idle -> listening -> finalizing -> inserting -> idle
│   │   └── OverlayPanel.swift      # Non-activating .screenSaver + .fullScreenAuxiliary HUD NSPanel
│   └── YapApp/
│       ├── StatusBarController.swift # Menu bar icon + dropdown menu
│       ├── SettingsView.swift      # Minimal SwiftUI Settings window (4 groups + live HTTP API toggle)
│       ├── AppDelegate.swift       # Wires YapModels, DictationController, YapServer toggle, Overlay, StatusBar
│       └── main.swift
└── Tests/
    ├── CTinyASRTests/CTinyASRTests.swift
    ├── YapEngineTests/
    │   ├── TranscriptBuilderTests.swift
    │   ├── AudioConverterTests.swift
    │   ├── ModelManagerTests.swift
    │   └── TinyASRIntegrationTests.swift
    ├── YapServerTests/
    │   ├── HTTPServerTests.swift
    │   └── WebSocketStreamTests.swift
    ├── YapCLITests/
    │   ├── CLISmokeTests.swift
    │   └── ServeAndStreamTests.swift
    └── YapMacTests/
        ├── AppSettingsTests.swift
        ├── HotkeyStateMachineTests.swift
        ├── TextInserterTests.swift
        ├── DictationControllerTests.swift
        └── OverlayPanelConfigTests.swift
```

---

## Milestone 0: TinyASR Bridge & Repo Foundation

### Task 1: Initialize Git Repo, Build `libtinyasr.a`, and Wire `CTinyASR`

**Files:**
- Create: `.gitignore`
- Create: `scripts/build-tinyasr.sh`
- Create: `Package.swift`
- Create: `Sources/CTinyASR/include/module.modulemap`
- Create: `Sources/CTinyASR/shim.c`
- Create (generated by script, gitignored): `Vendor/TinyASR/lib/libtinyasr.a`, `Sources/CTinyASR/include/tinyasr.h`
- Test: `Tests/CTinyASRTests/CTinyASRTests.swift`

**Interfaces:**
- Consumes: `dkaraush/tinyasr` at commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84`
- Produces:
  - `CTinyASR` Swift C module exposing all declarations in `include/tinyasr.h` (`tinyasr_version`, `tinyasr_load_file`, `tinyasr_set_parallel_for`, `tinyasr_set_para_file`, `tinyasr_session_*`, `tinyasr_file_*`, `tinyasr_free`)
  - `scripts/build-tinyasr.sh` idempotently producing `Vendor/TinyASR/lib/libtinyasr.a` and `Sources/CTinyASR/include/tinyasr.h`

- [ ] **Step 1: Initialize git repo and commit existing design docs**

Create `.gitignore` ignoring `.build/`, `.swiftpm/`, `dist/`, `Vendor/`, `Sources/CTinyASR/include/tinyasr.h`, `.DS_Store`, `.superpowers/`.
Run:
```bash
git init && git add .gitignore docs/superpowers/ && git commit -m "docs: add yap design spec, UI workflow mockup, and implementation plan"
```
Expected: Clean initial commit on `main`.

- [ ] **Step 2: Create `scripts/build-tinyasr.sh` and build `libtinyasr.a`**

Script pins `TINYASR_COMMIT="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"`, shallow-clones/fetches `https://github.com/dkaraush/tinyasr.git` into `Vendor/tinyasr-src`, checks out the exact SHA, runs `cargo build --release --features c-api`, copies `target/release/libtinyasr.a` to `Vendor/TinyASR/lib/libtinyasr.a` and `include/tinyasr.h` to `Sources/CTinyASR/include/tinyasr.h`.

Run: `chmod +x scripts/build-tinyasr.sh && ./scripts/build-tinyasr.sh`
Expected: Exit 0; `Vendor/TinyASR/lib/libtinyasr.a` and `Sources/CTinyASR/include/tinyasr.h` exist.

- [ ] **Step 3: Create `Package.swift`, `CTinyASR` target files, and failing smoke test**

Create `Package.swift` (`// swift-tools-version: 6.1`, `platforms: [.macOS(.v15)]`) declaring `CTinyASR` (with `linkerSettings: [.unsafeFlags(["-L\(vendorLibPath)", "-ltinyasr"])]` computed from `#filePath`) and `CTinyASRTests`.
Create `Sources/CTinyASR/include/module.modulemap` (`module CTinyASR { header "tinyasr.h" export * }`) and empty `Sources/CTinyASR/shim.c`.
Create `Tests/CTinyASRTests/CTinyASRTests.swift`:
```swift
import XCTest
import CTinyASR

final class CTinyASRTests: XCTestCase {
    func testVersionMatchesExpectedV10() {
        XCTAssertEqual(tinyasr_version(), 10)
    }

    func testNullSafetyMatchesHeaderContract() {
        XCTAssertEqual(tinyasr_chunk_ms(nil), 0)
        XCTAssertEqual(tinyasr_lang_count(nil), 0)
        XCTAssertNil(tinyasr_lang(nil, 0))
    }
}
```

- [ ] **Step 4: Run `swift test` to verify M0 gate passes**

Run: `swift test --filter CTinyASRTests`
Expected: PASS (2 tests passed, `tinyasr_version() == 10`).

- [ ] **Step 5: Commit Milestone 0**

```bash
git add .gitignore Package.swift scripts/build-tinyasr.sh Sources/CTinyASR/include/module.modulemap Sources/CTinyASR/shim.c Tests/CTinyASRTests/CTinyASRTests.swift
git commit -m "feat(m0): wire CTinyASR C bridge and tinyasr static build script"
```

---

## Milestone 1: `YapEngine` + `YapCLI` (Core Dictation Engine)

### Task 2: `Types`, `TranscriptBuilder`, `AudioConverter`, and `ModelManager`

**Files:**
- Modify: `Package.swift` (add `YapEngine` library target + `YapEngineTests` test target)
- Create: `Sources/YapEngine/Types.swift`
- Create: `Sources/YapEngine/TranscriptBuilder.swift`
- Create: `Sources/YapEngine/AudioConverter.swift`
- Create: `Sources/YapEngine/ModelManager.swift`
- Test: `Tests/YapEngineTests/TranscriptBuilderTests.swift`
- Test: `Tests/YapEngineTests/AudioConverterTests.swift`
- Test: `Tests/YapEngineTests/ModelManagerTests.swift`

**Interfaces:**
- Consumes: `Foundation`, `AVFoundation`, `Compression`
- Produces:
  - `public struct Word: Codable, Equatable, Sendable { public let text: String; public let start: Float; public let end: Float; public let join: Bool? }`
  - `public enum StreamEvent: Equatable, Sendable { case partial(open: [Word], tail: [Word]); case commit(words: [Word]); case replace(words: [Word]); case eou(at: Float, probability: Float) }`
  - `public struct ContextBias: Equatable, Sendable { public let title: String?; public let description: String?; public let caption: String?; public let score: Float }`
  - `public struct TranscriptionResult: Codable, Equatable, Sendable { public let text: String; public let language: String; public let durationSec: Double; public let words: [Word] }`
  - `public enum AudioSampleFormat: String, Sendable { case pcmF32LE = "pcm_f32le"; case pcmS16LE = "pcm_s16le" }`
  - `public enum YapEngineError: Error, LocalizedError, Equatable`
  - `public struct TranscriptBuilder: Sendable`: `mutating func apply(_ event: StreamEvent)`, `var committedWords: [Word]`, `var openWords: [Word]`, `var tailWords: [Word]`, `var committedText: String`, `var liveText: String`, `static func joinWords(_ words: [Word]) -> String`
  - `public enum AudioConverter`: `static func decodeRawPCM(_ data: Data, format: AudioSampleFormat) throws -> [Float]`, `static func decodeWAVTo16kMonoFloat(_ data: Data) throws -> [Float]`
  - `public struct ModelPaths: Equatable, Sendable { public let asrURL: URL; public let vadURL: URL; public let paraURL: URL? }`
  - `public struct ModelManager: Sendable`: `public static let defaultPackFile = "en-es-it-pt.tzf"`, `public static let vadFile = "silero_vad.onnx"`, `func resolveModels(environment: [String: String], bundleResourceURL: URL?, cacheDirectory: URL) throws -> ModelPaths`, `func downloadDefaultModels(to directory: URL, session: URLSession, validator: ((ModelPaths) throws -> Void)?) async throws -> ModelPaths`

- [ ] **Step 1: Write failing unit tests for `TranscriptBuilder`, `AudioConverter`, and `ModelManager`**

In `Tests/YapEngineTests/TranscriptBuilderTests.swift`:
- `testJoinWordsRespectsJoinFlag`: asserts `[Word(text: "Hello,", ...), Word(text: "world.", ...), Word(text: "\n\n", ..., join: true), Word(text: "Next.", ...)]` formats to `"Hello, world.\n\nNext."` (no stray space before `\n\n` or after `\n\n`).
- `testApplyPartialCommitAndReplaceEvents`: asserts `commit` appends to `committedWords`, `partial` replaces `open`/`tail`, and `replace` replaces all `committedWords` and clears `open`/`tail`.

In `Tests/YapEngineTests/AudioConverterTests.swift` *(pins Review Focus #2)*:
- `testDecodeRawPCMFloat32AndInt16`: asserts valid byte buffers convert to normalized `[-1.0, 1.0]` floats and odd-byte buffers throw `YapEngineError.invalidAudioFormat`.
- `testDecode44100StereoWAVResamplesTo16kMono`: generates a 0.5 s 44.1 kHz stereo PCM16 WAV in memory, calls `AudioConverter.decodeWAVTo16kMonoFloat`, asserts sample count is within `8000 ± 64` and peak amplitude stays within `[-1.0, 1.0]`.
- `testDecodeTruncatedWAVThrowsInvalidAudio`: passes 20 random bytes / truncated `"RIFF"` header and asserts `YapEngineError.invalidAudioFormat` is thrown.

In `Tests/YapEngineTests/ModelManagerTests.swift`:
- `testResolveModelsPrecedenceEnvOverBundleOverCache`: creates temp dirs with dummy `en-es-it-pt.tzf` + `silero_vad.onnx`, verifies precedence order `YAP_MODELS_DIR` > `bundleResourceURL/models` > `cacheDirectory`, and missing files throw `YapEngineError.modelsNotFound`.
- `testAtomicDecompressWritesOnlyOnValidationSuccess`: verifies gzip decompression to temp file + validator failure leaves destination untouched, and validator success atomically moves files into place.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter YapEngineTests`
Expected: FAIL (target/symbols not defined).

- [ ] **Step 3: Implement `Types.swift`, `TranscriptBuilder.swift`, `AudioConverter.swift`, and `ModelManager.swift`**

- `TranscriptBuilder.joinWords`: skip inserting a space when `word.join == true` OR when the previous appended character is `"\n"` or output is empty.
- `AudioConverter.decodeWAVTo16kMonoFloat`: write validated WAV bytes to a temporary file or open via `AVAudioFile`, reject non-WAV / zero-frame files, convert via `AVAudioConverter` to `AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)`, clamp/return `[Float]`, clean up temp file in `defer`.
- `ModelManager`: download `https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/en-es-it-pt.tzf.gz` and `silero_vad.onnx.gz`, decompress `.gz` using `/usr/bin/gunzip` (or zlib stream) into `.tmp` files, invoke optional `validator(tmpPaths)` (which runs `tinyasr_load_file` in production), then `FileManager.default.replaceItemAt` atomically.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --filter YapEngineTests`
Expected: PASS (all unit tests in `TranscriptBuilderTests`, `AudioConverterTests`, `ModelManagerTests`).

- [ ] **Step 5: Commit Task 2**

```bash
git add Package.swift Sources/YapEngine/ Tests/YapEngineTests/
git commit -m "feat(m1): add YapEngine types, TranscriptBuilder, AudioConverter, and ModelManager"
```

---

### Task 3: `YapModels`, `YapFileTranscriber`, and `YapSession` (Real `tinyasr` Wrapper)

**Files:**
- Create: `Sources/YapEngine/YapModels.swift`
- Create: `Sources/YapEngine/YapFileTranscriber.swift`
- Create: `Sources/YapEngine/YapSession.swift`
- Test: `Tests/YapEngineTests/TinyASRIntegrationTests.swift`

**Interfaces:**
- Consumes: `CTinyASR`, `YapEngine` (`ModelPaths`, `Word`, `StreamEvent`, `ContextBias`, `TranscriptionResult`, `TranscriptBuilder`, `AudioConverter`, `YapEngineError`)
- Produces:
  - `public final class YapModels: @unchecked Sendable`:
    - `public init(paths: ModelPaths) throws` (loads via `tinyasr_load_file`, configures Apple Silicon P-core `dispatch_apply_f` via `tinyasr_set_parallel_for`, optionally loads `paths.paraURL` via `tinyasr_set_para_file`; immutable thereafter; frees in `deinit`)
    - `public let supportedLanguages: [String]`
    - `public let chunkMilliseconds: UInt32`
    - `public let hasParagraphModel: Bool`
    - `public let tinyasrVersion: UInt32`
    - `public func validateLanguage(_ code: String) throws -> String`
  - `public final class YapFileTranscriber: @unchecked Sendable`:
    - `public init(models: YapModels, language: String, beam: UInt32 = 4, context: ContextBias? = nil) throws`
    - `public func transcribe(pcm16kMono: [Float]) throws -> TranscriptionResult`
  - `public final class YapSession: @unchecked Sendable`:
    - `public init(models: YapModels, language: String, beam: UInt32 = 4, lowCPU: Bool = false) throws`
    - `public func setContext(_ context: ContextBias?)`
    - `public func push(pcm16kMono: [Float]) -> [StreamEvent]`
    - `public func finish() -> [StreamEvent]`

- [ ] **Step 1: Write failing integration tests against real `libtinyasr.a` and real speech audio**

Create `Tests/YapEngineTests/TinyASRIntegrationTests.swift`:
- Helper generates a deterministic 16 kHz mono WAV fixture once in temp dir using `/usr/bin/say -o <aiff> "Hello world, testing tiny dictation engine on macOS."` + `/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 <aiff> <wav>`, and resolves models via `ModelManager` (downloading to cache on first run if absent).
- `testModelsLoadExposesLanguagesAndRejectsInvalidLanguage`: asserts `models.supportedLanguages` contains `"en"`, `models.chunkMilliseconds > 0`, `models.tinyasrVersion == 10`, and `YapSession(models: models, language: "en,es")` / `YapSession(models: models, language: "")` throw `YapEngineError.unsupportedLanguage`.
- `testFileTranscriberRecognizesSpokenEnglish`: transcribes the generated WAV via `YapFileTranscriber.transcribe(pcm16kMono:)` and asserts lowercased `result.text` contains `"hello"` and `"world"`, `result.words` is non-empty with monotonic `start <= end`, and `result.language == "en"`.
- `testLiveSessionStreamsPartialsAndCommitsToFinalText`: feeds the same 16 kHz PCM in 1600-sample (100 ms) chunks to `YapSession.push` followed by `YapSession.finish()`, feeds all events into `TranscriptBuilder`, and asserts at least one event was emitted and final lowercased `committedText` contains `"hello"` and `"world"`.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter TinyASRIntegrationTests`
Expected: FAIL (`YapModels`, `YapFileTranscriber`, `YapSession` undefined).

- [ ] **Step 3: Implement `YapModels.swift`, `YapFileTranscriber.swift`, and `YapSession.swift`**

- `YapModels`: query `sysctlbyname("hw.perflevel0.physicalcpu", ...)` (clamped `>= 1`), register C-convention callback `{ _, n, task, ctx in if let task { dispatch_apply_f(n, DISPATCH_APPLY_AUTO, ctx, task) } }` via `tinyasr_set_parallel_for(rawPtr, cb, nil, pCores)`. Read `tinyasr_lang_count` / `tinyasr_lang` into immutable `[String]`.
- `YapFileTranscriber` & `YapSession`: retain `private let models: YapModels`, guard all C calls behind a private serial `DispatchQueue(label: ..., qos: .userInitiated)` (or `NSLock`), immediately copy `String(cString:)` from returned C pointers before leaving the critical section, decode JSON using `JSONDecoder`, and call `tinyasr_file_free` / `tinyasr_session_free` in `deinit`.

- [ ] **Step 4: Run full `YapEngineTests` suite to verify real `tinyasr` transcription passes**

Run: `swift test --filter YapEngineTests`
Expected: PASS (all unit + real-audio `tinyasr` file and streaming integration tests pass).

- [ ] **Step 5: Commit Task 3**

```bash
git add Sources/YapEngine/YapModels.swift Sources/YapEngine/YapFileTranscriber.swift Sources/YapEngine/YapSession.swift Tests/YapEngineTests/TinyASRIntegrationTests.swift
git commit -m "feat(m1): implement YapModels, YapFileTranscriber, and YapSession over libtinyasr"
```

---

### Task 4: `YapCLI` (`model download` and `transcribe`) — Milestone 1 Gate

**Files:**
- Modify: `Package.swift` (add `YapCLI` executable target + `YapCLITests` test target)
- Create: `Sources/YapCLI/Commands.swift`
- Create: `Sources/YapCLI/main.swift`
- Test: `Tests/YapCLITests/CLISmokeTests.swift`

**Interfaces:**
- Consumes: `YapEngine` (`ModelManager`, `AudioConverter`, `YapModels`, `YapFileTranscriber`)
- Produces:
  - Executable `yap` supporting:
    - `yap model download [--dir <path>]`
    - `yap transcribe <file.wav> [--lang en] [--beam 4] [--json]`

- [ ] **Step 1: Write failing CLI smoke test**

In `Tests/YapCLITests/CLISmokeTests.swift`:
- `testTranscribeCommandOutputsJSONWithTextAndWords`: generates a `say` + `afconvert` WAV, runs the built `yap` binary with `["transcribe", wavPath, "--lang", "en", "--json"]`, asserts exit code `0`, parses stdout as `TranscriptionResult`, and asserts `text.lowercased().contains("hello")`.
- `testTranscribeInvalidLanguageExitsNonZero`: runs `yap transcribe <wav> --lang invalid_lang`, asserts exit code != 0 and stderr mentions unsupported language.

- [ ] **Step 2: Run test to verify failure**

Run: `swift test --filter CLISmokeTests`
Expected: FAIL (`YapCLI` not yet implemented).

- [ ] **Step 3: Implement `Sources/YapCLI/Commands.swift` and `Sources/YapCLI/main.swift`**

Simple zero-dependency argument parser (no third-party CLI framework needed for 4 tiny subcommands) calling `ModelManager` and `YapFileTranscriber`, writing clean plain text or pretty JSON to stdout and errors to stderr with non-zero exit code.

- [ ] **Step 4: Run tests and hands-on Milestone 1 terminal verification**

Run:
```bash
swift test --filter "CTinyASRTests|YapEngineTests|CLISmokeTests"
swift run YapCLI model download
```
Expected: All tests PASS; `yap model download` confirms cached valid models.

- [ ] **Step 5: Commit Milestone 1**

```bash
git add Package.swift Sources/YapCLI/ Tests/YapCLITests/CLISmokeTests.swift
git commit -m "feat(m1): add YapCLI model download and transcribe commands"
```

---

## Milestone 2: `YapServer` (Testing Our Own Dictation API)

### Task 5: `YapServer` Foundation, Security Guard, and HTTP Endpoints

**Files:**
- Modify: `Package.swift` (add `apple/swift-nio` `from: "2.106.1"`, `YapServer` library target, `YapServerTests` test target)
- Create: `Sources/YapServer/SessionLimiter.swift`
- Create: `Sources/YapServer/SecurityGuard.swift`
- Create: `Sources/YapServer/HTTPHandler.swift`
- Create: `Sources/YapServer/YapServer.swift`
- Test: `Tests/YapServerTests/HTTPServerTests.swift`

**Interfaces:**
- Consumes: `YapEngine` (`YapModels`, `YapFileTranscriber`, `AudioConverter`, `AudioSampleFormat`, `ContextBias`), `NIOCore`, `NIOPosix`, `NIOHTTP1`, `NIOFoundationCompat`
- Produces:
  - `public final class SessionLimiter: @unchecked Sendable`: `init(maxConcurrent: Int = 4)`, `func tryAcquire() -> Bool`, `func release()`, `var activeCount: Int`
  - `public enum SecurityGuard`: `static func validateLoopbackRequest(headers: HTTPHeaders, boundPort: Int) -> Bool` (requires `Host` matching `127.0.0.1[:port]` or `localhost[:port]` AND rejects any `Origin` header)
  - `public final class YapServer: @unchecked Sendable`:
    - `public init(models: YapModels, port: Int = 18456, maxConcurrentSessions: Int = 4, maxUploadBytes: Int = 50 * 1024 * 1024)`
    - `public func start() async throws -> Int` (binds strictly to `127.0.0.1`, returns actual bound port—supports `port: 0` for tests)
    - `public func stop() async`
    - `public var isRunning: Bool`
    - `public var boundPort: Int?`

- [ ] **Step 1: Write failing HTTP server tests**

In `Tests/YapServerTests/HTTPServerTests.swift` *(pins Review Focus #2 + Security + Lifecycle)*:
- `testHealthAndModelsEndpoints`: starts `YapServer(models: models, port: 0)`, calls `GET /v1/health` and `GET /v1/models`, asserts `200`, `status == "ok"`, `model_loaded == true`, `tinyasr_version == 10`, `languages` contains `"en"`.
- `testRejectsBrowserOriginAndNonLoopbackHost`: sends `GET /v1/health` with `Origin: https://evil.example` → asserts `403`; sends request with `Host: attacker.com` → asserts `403`.
- `testTranscribeWAVAnd44100StereoWAVAndInvalidWAV`: posts 16 kHz WAV and 44.1 kHz stereo WAV to `POST /v1/transcribe?lang=en` → asserts `200` and transcribed text contains `"hello"`; posts corrupt bytes → asserts `400`; posts `?lang=xx` → asserts `400`; posts body exceeding `maxUploadBytes` (configured to 1024 bytes in a dedicated test instance) → asserts `413`.
- `testCleanStartStopUnbindsPort`: calls `server.stop()`, asserts subsequent connection to that port fails, then restarts cleanly.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter HTTPServerTests`
Expected: FAIL (`YapServer` undefined).

- [ ] **Step 3: Implement `SessionLimiter.swift`, `SecurityGuard.swift`, `HTTPHandler.swift`, and `YapServer.swift`**

- `HTTPHandler` enforces `SecurityGuard` immediately on `.head`, tracks streamed `.body` bytes against `maxUploadBytes` (short-circuiting with `413` before buffering), accepts `audio/wav` or `application/octet-stream` (with `?format=pcm_f32le` default or `pcm_s16le`), forwards optional `?context_title=` / `?context_description=` query params into `ContextBias`, acquires/releases `SessionLimiter` (returning `429` if full), runs `YapFileTranscriber` off the NIO event loop on a high-QoS `DispatchQueue`, and writes UTF-8 JSON responses (`Content-Type: application/json`).
- `YapServer` binds via `ServerBootstrap` exclusively on `host: "127.0.0.1"`, with `SO_REUSEADDR = 1`, storing the active `Channel` so `stop()` closes it cleanly and waits for `closeFuture`.

- [ ] **Step 4: Run HTTP server tests to verify pass**

Run: `swift test --filter HTTPServerTests`
Expected: PASS.

- [ ] **Step 5: Commit Task 5**

```bash
git add Package.swift Sources/YapServer/ Tests/YapServerTests/HTTPServerTests.swift
git commit -m "feat(m2): implement YapServer loopback HTTP endpoints and security guard"
```

---

### Task 6: `WS /v1/stream` Live Streaming Endpoint & Concurrency Resilience

**Files:**
- Create: `Sources/YapServer/WebSocketHandler.swift`
- Modify: `Sources/YapServer/YapServer.swift` (attach `NIOWebSocketServerUpgrader` for `/v1/stream`)
- Test: `Tests/YapServerTests/WebSocketStreamTests.swift`

**Interfaces:**
- Consumes: `YapEngine` (`YapModels`, `YapSession`, `TranscriptBuilder`, `AudioConverter`, `AudioSampleFormat`, `ContextBias`), `YapServer` (`SessionLimiter`, `SecurityGuard`), `NIOWebSocket`
- Produces:
  - `WS /v1/stream?lang=<code, default en>&format=<pcm_f32le|pcm_s16le>&beam=<uint, default 4>`
  - Client → Server frames: binary PCM frames; JSON text control frames `{"type":"context", ...}` and `{"type":"finish"}`
  - Server → Client JSON text frames: `partial`, `commit`, `replace`, `eou`, terminal `done` (`{"type":"done","text":...,"words":[...]}`), and `error` (`{"type":"error","message":...}`)

- [ ] **Step 1: Write failing WebSocket streaming & resilience tests**

In `Tests/YapServerTests/WebSocketStreamTests.swift` *(pins Review Focus #1 & #5)*:
- `testStreamRealSpeechAudioReceivesEventsAndDoneFrame`: connects with `URLSessionWebSocketTask` to `ws://127.0.0.1:<port>/v1/stream?lang=en&format=pcm_f32le`, streams real 16 kHz mono Float32 speech audio in 3200-byte chunks, sends `{"type":"finish"}`, asserts received frames include at least one `partial` or `commit` plus terminal `done` whose lowercased `text` contains `"hello"` and `"world"`.
- `testStreamRejectsOriginHeader`: attempts WebSocket upgrade with `Origin: https://evil.example`, asserts HTTP `403` upgrade rejection.
- `testStreamOddBytePCMFrameReturnsErrorAndClosesCleanly` *(Review Focus #1)*: sends a 3-byte binary frame on `pcm_f32le` stream, asserts server sends `{"type":"error", ...}` and closes cleanly without crashing.
- `testConcurrencyCapAndAbruptDisconnectReleasesSlot` *(Review Focus #5)*: starts server with `maxConcurrentSessions: 2`, opens 2 idle WS streams, verifies 3rd upgrade is rejected (`429`), cancels 1st client socket abruptly without sending `finish`, waits briefly for channel inactive cleanup, and verifies a new WS stream succeeds and `limiter.activeCount` returns to `0` after close.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter WebSocketStreamTests`
Expected: FAIL (WebSocket upgrade not yet wired).

- [ ] **Step 3: Implement `Sources/YapServer/WebSocketHandler.swift` and wire upgrader in `YapServer.swift`**

- `NIOWebSocketServerUpgrader.shouldUpgrade`: validate path == `/v1/stream`, validate `SecurityGuard`, validate `lang` against `models.validateLanguage` and `format` query param, and atomically call `sessionLimiter.tryAcquire()` (if denied, return failed future / HTTP `429` via HTTP fallback).
- `WebSocketHandler`: reassemble fragmented WebSocket frames (`fin == false` continuation frames) up to a bounded frame cap (e.g. 4 MiB); decode binary PCM via `AudioConverter.decodeRawPCM`; push into `YapSession` off the NIO event loop; encode `StreamEvent` + running text from `TranscriptBuilder` as JSON text frames; on `{"type":"finish"}`, run `session.finish()`, emit remaining events + `{"type":"done",...}`, and send normal close; guarantee `sessionLimiter.release()` exactly once in `channelInactive` / `deinit`.

- [ ] **Step 4: Run all `YapServerTests` to verify pass**

Run: `swift test --filter YapServerTests`
Expected: PASS (HTTP + WebSocket + Security + Review Focus #1, #2, #5 tests).

- [ ] **Step 5: Commit Task 6**

```bash
git add Sources/YapServer/WebSocketHandler.swift Sources/YapServer/YapServer.swift Tests/YapServerTests/WebSocketStreamTests.swift
git commit -m "feat(m2): implement WS /v1/stream live dictation endpoint and concurrency resilience"
```

---

### Task 7: `YapCLI` Server & Stream Commands — Milestone 2 Gate (Test Our Own Dictation API!)

**Files:**
- Modify: `Package.swift` (`YapCLI` depends on `YapServer`)
- Create: `Sources/YapCLI/StreamClient.swift`
- Modify: `Sources/YapCLI/Commands.swift`
- Modify: `Sources/YapCLI/main.swift`
- Test: `Tests/YapCLITests/ServeAndStreamTests.swift`

**Interfaces:**
- Consumes: `YapEngine`, `YapServer`
- Produces:
  - `yap serve [--port 18456] [--para <path>]` (foreground server printing bound URL and handling `SIGINT`/`SIGTERM` cleanly)
  - `yap stream <file.wav> [--url ws://127.0.0.1:18456/v1/stream?lang=en] [--realtime]` (streams WAV as 16 kHz f32le PCM chunks over WebSocket and prints live events + final text)

- [ ] **Step 1: Write failing end-to-end test for `yap stream` against `YapServer`**

In `Tests/YapCLITests/ServeAndStreamTests.swift`:
- `testStreamClientEndToEndAgainstLiveServer`: starts `YapServer(models: models, port: 0)`, invokes `StreamClient.streamWAV(wavURL:to:)`, asserts live events received and final text contains `"hello"` and `"world"`.

- [ ] **Step 2: Run test to verify failure**

Run: `swift test --filter ServeAndStreamTests`
Expected: FAIL (`StreamClient` undefined).

- [ ] **Step 3: Implement `StreamClient.swift` and wire `serve` & `stream` into `YapCLI`**

`StreamClient` decodes the WAV via `AudioConverter.decodeWAVTo16kMonoFloat`, opens a `URLSessionWebSocketTask`, streams 1600-sample (`6400`-byte) binary frames, sends `{"type":"finish"}`, prints each incoming JSON frame, and returns the final `done` transcript.

- [ ] **Step 4: Run automated suite + live manual Milestone 2 API verification**

Run:
```bash
swift test
```
Then run `yap serve --port 18456` in a background task and exercise our own live API directly with:
```bash
curl -s http://127.0.0.1:18456/v1/health
curl -s -X POST --data-binary @/tmp/yap-test.wav -H "Content-Type: audio/wav" "http://127.0.0.1:18456/v1/transcribe?lang=en"
swift run YapCLI stream /tmp/yap-test.wav --url "ws://127.0.0.1:18456/v1/stream?lang=en"
```
Expected: All unit/integration tests PASS; live `curl` HTTP health, HTTP transcribe, and WebSocket `yap stream` return accurate punctuated transcription. Stop background server cleanly.

- [ ] **Step 5: Commit Milestone 2**

```bash
git add Package.swift Sources/YapCLI/ Tests/YapCLITests/ServeAndStreamTests.swift
git commit -m "feat(m2): add yap serve and yap stream CLI commands for live API testing"
```

---

## Milestone 3: `YapMac` Core Mechanics

### Task 8: `AppSettings`, `PermissionService`, and `HotkeyMonitor`

**Files:**
- Modify: `Package.swift` (add `YapMac` library target + `YapMacTests` test target)
- Create: `Sources/YapMac/AppSettings.swift`
- Create: `Sources/YapMac/PermissionService.swift`
- Create: `Sources/YapMac/HotkeyStateMachine.swift`
- Create: `Sources/YapMac/HotkeyMonitor.swift`
- Test: `Tests/YapMacTests/AppSettingsTests.swift`
- Test: `Tests/YapMacTests/HotkeyStateMachineTests.swift`

**Interfaces:**
- Consumes: `Foundation`, `AVFoundation`, `ApplicationServices`, `Carbon`, `AppKit`
- Produces:
  - `public enum HotkeyPreset: String, CaseIterable, Codable, Sendable { case rightOption, leftOption, rightCommand, control }`
  - `public enum TriggerMode: String, CaseIterable, Codable, Sendable { case hold, toggle }`
  - `public final class AppSettings`: persisted via `UserDefaults` (injectable suite for tests), defaults: `hotkey = .rightOption`, `triggerMode = .hold`, `language = "en"`, `httpApiEnabled = false`, `httpPort = 18456`
  - `public struct PermissionStatus: Equatable, Sendable { public let microphoneGranted: Bool; public let accessibilityGranted: Bool }`
  - `public protocol PermissionChecking: Sendable { func status() -> PermissionStatus; func requestMicrophone() async -> Bool; func openMicrophoneSettings(); func openAccessibilitySettings() }`
  - `public struct HotkeyStateMachine: Sendable`: pure reducer accepting `HotkeyInput` (`.modifierChanged(keyCode:isPressed:)`, `.keyDown(keyCode:)`, `.escapePressed`, `.sessionEndedExternally`) and returning `HotkeyAction` (`.none`, `.start`, `.stop`, `.cancel(swallowKey: Bool)`)
  - `public final class HotkeyMonitor`: installs `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, ...)` monitoring `.flagsChanged` and `.keyDown`, swallowing `Esc` ONLY when `HotkeyAction.cancel(swallowKey: true)` is returned.

- [ ] **Step 1: Write failing tests for `AppSettings` and `HotkeyStateMachine`**

In `Tests/YapMacTests/AppSettingsTests.swift`:
- `testDefaultsAndPersistence`: verifies fresh `UserDefaults(suiteName:)` defaults (`rightOption`, `hold`, `"en"`, `httpApiEnabled == false`, `httpPort == 18456`), mutates each value, re-initializes `AppSettings` on same suite, and asserts persisted values match.

In `Tests/YapMacTests/HotkeyStateMachineTests.swift` *(pins Review Focus #4)*:
- `testHoldModeStartsOnPressAndStopsOnRelease`: asserts `rightOption` down → `.start`, `rightOption` up → `.stop`.
- `testHoldModeChordWithOtherKeyCancelsWithoutStopping`: asserts `rightOption` down → `.start`, then `keyDown(kVK_RightArrow)` → `.cancel(swallowKey: false)`, then `rightOption` up → `.none` (never triggers `.stop` / paste, never gets stuck).
- `testUnrelatedModifierReleaseDoesNotStopActiveHold`: asserts `rightOption` down → `.start`, `leftShift` up → `.none`, `rightOption` up → `.stop`.
- `testToggleModeStartsOnFirstTapStopsOnSecondAndCancelsOnEscape`: asserts first tap down/up → `.start`, `Esc` → `.cancel(swallowKey: true)`, idle `Esc` → `.none` (not swallowed when idle!).

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter "AppSettingsTests|HotkeyStateMachineTests"`
Expected: FAIL (`YapMac` undefined).

- [ ] **Step 3: Implement `AppSettings.swift`, `PermissionService.swift`, `HotkeyStateMachine.swift`, and `HotkeyMonitor.swift`**

- Map `HotkeyPreset` to exact macOS hardware keyCodes (`kVK_RightOption = 61`, `kVK_Option = 58`, `kVK_RightCommand = 54`, `kVK_Control = 59`) so `flagsChanged` distinguishes Right Option from Left Option precisely.
- `PermissionService` checks `AVCaptureDevice.authorizationStatus(for: .audio) == .authorized` and `AXIsProcessTrusted()`; opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone` and `Privacy_Accessibility`.

- [ ] **Step 4: Run tests to verify pass**

Run: `swift test --filter "AppSettingsTests|HotkeyStateMachineTests"`
Expected: PASS.

- [ ] **Step 5: Commit Task 8**

```bash
git add Package.swift Sources/YapMac/AppSettings.swift Sources/YapMac/PermissionService.swift Sources/YapMac/HotkeyStateMachine.swift Sources/YapMac/HotkeyMonitor.swift Tests/YapMacTests/AppSettingsTests.swift Tests/YapMacTests/HotkeyStateMachineTests.swift
git commit -m "feat(m3): implement AppSettings, PermissionService, and HotkeyMonitor with chord guard"
```

---

### Task 9: `MicCapture`, `TextInserter` (Slack/Electron-Safe), and `DictationController` — Milestone 3 Gate

**Files:**
- Create: `Sources/YapMac/MicCapture.swift`
- Create: `Sources/YapMac/TextInserter.swift`
- Create: `Sources/YapMac/DictationController.swift`
- Test: `Tests/YapMacTests/TextInserterTests.swift`
- Test: `Tests/YapMacTests/DictationControllerTests.swift`

**Interfaces:**
- Consumes: `YapEngine` (`YapModels`, `YapSession`, `TranscriptBuilder`, `StreamEvent`), `YapMac` (`AppSettings`, `PermissionChecking`, `HotkeyAction`), `AVFoundation`, `AppKit`, `CoreGraphics`
- Produces:
  - `public protocol AudioCapturing: AnyObject { func start(onSamples: @escaping @Sendable ([Float], Float) -> Void) throws; func stop() }` (`MicCapture` implements it via `AVAudioEngine` inputNode tap + `AVAudioConverter` to 16 kHz mono Float32 + RMS level for HUD waveform)
  - `public protocol PasteboardAccessing: AnyObject { var changeCount: Int { get }; func snapshot() -> [[NSPasteboard.PasteboardType: Data]]; func writeString(_ text: String); func restore(_ snapshot: [[NSPasteboard.PasteboardType: Data]]) }`
  - `public protocol PasteKeyPosting: Sendable { func postCommandV() throws }` (`CGEventPasteKeyPoster` posts `kVK_ANSI_V` keyDown + keyUp via `CGEvent` with `flags = .maskCommand` explicitly set, clearing Option/Control/Shift)
  - `public protocol TextInserting: Sendable { func insert(_ text: String) async throws }` (`TextInserter` implements clipboard-preserving paste with `restoreDelayNanoseconds: UInt64 = 250_000_000`)
  - `public enum DictationState: Equatable, Sendable { case idle; case listening(committedText: String, partialText: String, audioLevel: Float); case finalizing; case cancelled(reason: String); case error(message: String) }`
  - `public final class DictationController`: coordinates `PermissionChecking`, `AudioCapturing`, `YapModels` (or thin session factory closure for deterministic unit tests), and `TextInserting`; publishes `DictationState` updates on `@MainActor`.

- [ ] **Step 1: Write failing unit tests for `TextInserter` and `DictationController`**

In `Tests/YapMacTests/TextInserterTests.swift` *(pins Review Focus #3)*:
- `testInsertSnapshotsWritesPostsCmdVAndRestoresPreviousClipboard`: uses fake `PasteboardAccessing` + fake `PasteKeyPosting` + `restoreDelayNanoseconds: 10_000_000`; asserts original multi-representation clipboard items are restored after `postCommandV()` fires.
- `testInsertDoesNotRestoreIfUserCopiedNewContentDuringDelay` *(Review Focus #3)*: fake `postCommandV()` simulates user copying `"new user text"` (incrementing `changeCount`); asserts `TextInserter` leaves `"new user text"` untouched and does NOT call `restore`.
- `testCGEventFlagsStripAlternateModifier`: verifies the helper building the synthetic `CGEvent` for `kVK_ANSI_V` sets `flags == .maskCommand` with `.maskAlternate`, `.maskControl`, `.maskShift` cleared.

In `Tests/YapMacTests/DictationControllerTests.swift`:
- `testHappyPathStreamsPartialsFinalizesAndInsertsText`: simulates `.start` → audio chunks → streaming events → `.stop`; asserts state transitions `idle` → `listening(...)` → `finalizing` → `idle` and `TextInserting` receives exact final text once.
- `testSilenceOnlyProducesNoInsert`: simulates `.start` → `.stop` with empty transcript; asserts `TextInserting` is NEVER called.
- `testCancelAbortsSessionAndDoesNotInsert`: simulates `.start` → `.cancel`; asserts mic stops, state briefly shows `.cancelled` then `.idle`, and `TextInserting` is NEVER called.
- `testMissingPermissionsSurfacesActionableError`: fake `PermissionChecking` returns `accessibilityGranted: false`; simulates `.start`; asserts state transitions to `.error(message:)` mentioning Accessibility and mic never starts.

- [ ] **Step 2: Run tests to verify failure**

Run: `swift test --filter "TextInserterTests|DictationControllerTests"`
Expected: FAIL (`TextInserter`, `DictationController` undefined).

- [ ] **Step 3: Implement `MicCapture.swift`, `TextInserter.swift`, and `DictationController.swift`**

- `MicCapture`: configures `AVAudioEngine`, reads native `inputNode.outputFormat(forBus: 0)`, converts each buffer via `AVAudioConverter` into 16 kHz mono Float32, computes normalized RMS amplitude in `[0, 1]`, and delivers samples to callback; stops and removes tap cleanly in `stop()`.
- `TextInserter`: snapshots all `NSPasteboardItem` type→Data maps, writes UTF-8 `.string`, captures `writtenChangeCount = pasteboard.changeCount`, posts synthetic `Cmd+V` (`kVK_ANSI_V` down then up with `event.flags = .maskCommand`, `post(tap: .cgAnnotatedSessionEventTap)`), sleeps `restoreDelayNanoseconds` (default 250 ms for Electron/Slack IPC), then restores ONLY if `pasteboard.changeCount == writtenChangeCount`.
- `DictationController`: strict serial state transitions; drops stale audio callbacks after cancel/finish so late buffers can never push into a closed session.

- [ ] **Step 4: Run full test suite to verify Milestone 3 passes**

Run: `swift test`
Expected: PASS across `CTinyASRTests`, `YapEngineTests`, `YapServerTests`, `YapCLITests`, and `YapMacTests`.

- [ ] **Step 5: Commit Milestone 3**

```bash
git add Sources/YapMac/MicCapture.swift Sources/YapMac/TextInserter.swift Sources/YapMac/DictationController.swift Tests/YapMacTests/TextInserterTests.swift Tests/YapMacTests/DictationControllerTests.swift
git commit -m "feat(m3): implement MicCapture, Slack-safe TextInserter, and DictationController"
```

---

## Milestone 4: `YapApp` Menu Bar, Always-On-Top Overlay, Settings & `.app` Bundle

### Task 10: Always-On-Top `OverlayPanel`, `StatusBarController`, `SettingsView`, and `YapApp`

**Files:**
- Modify: `Package.swift` (add `YapApp` executable target depending on `YapEngine`, `YapServer`, `YapMac`)
- Create: `Sources/YapMac/OverlayPanel.swift`
- Create: `Sources/YapApp/StatusBarController.swift`
- Create: `Sources/YapApp/SettingsView.swift`
- Create: `Sources/YapApp/AppDelegate.swift`
- Create: `Sources/YapApp/main.swift`
- Test: `Tests/YapMacTests/OverlayPanelConfigTests.swift`

**Interfaces:**
- Consumes: `YapEngine` (`ModelManager`, `YapModels`), `YapServer` (`YapServer`), `YapMac` (`AppSettings`, `PermissionService`, `HotkeyMonitor`, `MicCapture`, `TextInserter`, `DictationController`, `DictationState`)
- Produces:
  - `public final class OverlayPanel: NSPanel` (in `YapMac`): pins `styleMask = [.borderless, .nonactivatingPanel]`, `level = .screenSaver`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`, `isFloatingPanel = true`, `hidesOnDeactivate = false`, `ignoresMouseEvents = true`, `canBecomeKey = false`, `canBecomeMain = false`, `public static func makePanel() -> OverlayPanel`, `public func update(state: DictationState, language: String)`.
  - `YapApp` executable: menu bar agent (`NSApplication.shared.setActivationPolicy(.accessory)`), loads immutable `YapModels` once at launch, runs built-in dictation in-process, starts/stops `YapServer` live when `AppSettings.httpApiEnabled` toggles (or port changes while enabled).

- [ ] **Step 1: Write failing test pinning the Always-On-Top Non-Focus-Stealing `OverlayPanel` invariants**

In `Tests/YapMacTests/OverlayPanelConfigTests.swift`:
- `testOverlayPanelNeverStealsFocusAndFloatsOverFullscreenSpaces`: instantiates `OverlayPanel` (initialized via `OverlayPanel.makePanel()`), and asserts:
  - `panel.styleMask.contains(.nonactivatingPanel)`
  - `panel.level == .screenSaver`
  - `panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle])`
  - `panel.isFloatingPanel == true`
  - `panel.hidesOnDeactivate == false`
  - `panel.ignoresMouseEvents == true`
  - `panel.canBecomeKey == false`
  - `panel.canBecomeMain == false`

- [ ] **Step 2: Run test to verify failure**

Run: `swift test --filter OverlayPanelConfigTests`
Expected: FAIL (`OverlayPanel` undefined).

- [ ] **Step 3: Implement `OverlayPanel`, `StatusBarController`, `SettingsView`, `AppDelegate`, and `main.swift`**

- `OverlayPanel` (in `Sources/YapMac/OverlayPanel.swift` so tests import it cleanly, rendered by `YapApp`): matte-glass rounded capsule (`NSVisualEffectView` with `.hudWindow` material + SwiftUI pill content showing live waveform bars + committed/partial text + language tag, finalizing spinner, or brief cancelled/error banner), positioned bottom-center of the screen containing `NSEvent.mouseLocation` (falling back to `NSScreen.main`), shown via `orderFrontRegardless()` (NEVER `makeKeyAndOrderFront` or `NSApp.activate`).
- `StatusBarController`: `NSStatusItem` with SF Symbol waveform icon + dot badge when listening or HTTP API enabled, dropdown with status, `Start Dictation`, `Local HTTP API` quick toggle, `Settings…`, `Quit yap`.
- `SettingsView`: clean 4-section native SwiftUI form matching [2026-12-30-yap-ui-workflow.html](../specs/2026-12-30-yap-ui-workflow.html): Dictation Trigger (preset picker + Hold/Toggle), Language (`en`/`es`/`it`/`pt` from `models.supportedLanguages`), Local HTTP & Streaming API (toggle switch, loopback port field, live status badge + copyable `curl` & `ws` snippet when enabled, clear port-in-use error if bind fails), and Permissions (Microphone & Accessibility live status + `Open System Settings` buttons + stale-TCC guidance).
- `AppDelegate`: loads `YapModels` once from `ModelManager.resolveModels(...)`, starts `HotkeyMonitor`, starts `YapServer` on launch ONLY if `settings.httpApiEnabled == true`, reacts to Settings toggle/port changes by calling `server.stop()` / `server.start()` without reloading `YapModels`.

- [ ] **Step 4: Build `YapApp` and run full test suite**

Run: `swift build --product YapApp && swift test`
Expected: Clean build of `YapApp` and all tests PASS.

- [ ] **Step 5: Commit Task 10**

```bash
git add Package.swift Sources/YapMac/OverlayPanel.swift Sources/YapApp/ Tests/YapMacTests/OverlayPanelConfigTests.swift
git commit -m "feat(m4): implement always-on-top OverlayPanel, menu bar UI, Settings, and YapApp"
```

---

### Task 11: Self-Contained `Yap.app` Bundle, Signing Helper, and End-to-End Verification — Milestone 4 Gate

**Files:**
- Create: `Resources/Info.plist`
- Create: `Resources/Yap.entitlements`
- Create: `scripts/setup-local-cert.sh`
- Create: `scripts/bundle-app.sh`
- Create: `README.md`

**Interfaces:**
- Consumes: `scripts/build-tinyasr.sh`, `YapCLI` (`model download`), release `YapApp` binary
- Produces:
  - `dist/Yap.app` containing:
    - `Contents/MacOS/YapApp`
    - `Contents/Info.plist` (`CFBundleIdentifier = com.yap.dictation`, `LSUIElement = true`, `NSMicrophoneUsageDescription`)
    - `Contents/Resources/models/en-es-it-pt.tzf` + `silero_vad.onnx`
    - Signed with Hardened Runtime (`--options runtime --entitlements Resources/Yap.entitlements`) using `${CODESIGN_IDENTITY:-"-"}` (auto-detecting local `"Yap Local Dev"` self-signed Keychain cert when present, else ad-hoc fallback).

- [ ] **Step 1: Create `Resources/Info.plist`, `Resources/Yap.entitlements`, `scripts/setup-local-cert.sh`, `scripts/bundle-app.sh`, and `README.md`**

- `Resources/Yap.entitlements`: enables `com.apple.security.device.audio-input = true` (Hardened Runtime microphone access, release-ready for future Developer ID + `notarytool`).
- `scripts/bundle-app.sh`: ensures `libtinyasr.a` and default models exist, runs `swift build -c release --product YapApp`, assembles `dist/Yap.app`, copies uncompressed `en-es-it-pt.tzf` and `silero_vad.onnx` into `Contents/Resources/models/`, signs with `codesign --force --options runtime --entitlements Resources/Yap.entitlements -s "$IDENTITY" dist/Yap.app`, and verifies via `codesign --verify --deep --strict dist/Yap.app`.
- `README.md`: concise build, test, local cert setup, API examples (`curl` + `yap stream`), and future Developer ID notarization instructions.

- [ ] **Step 2: Build and verify `dist/Yap.app` structure and offline model resolution**

Run:
```bash
chmod +x scripts/setup-local-cert.sh scripts/bundle-app.sh
./scripts/bundle-app.sh
codesign --verify --deep --strict dist/Yap.app
ls -lh dist/Yap.app/Contents/Resources/models/
```
Expected: `dist/Yap.app` verifies cleanly and contains uncompressed `en-es-it-pt.tzf` (~35–45 MiB) and `silero_vad.onnx` (~2 MiB).

- [ ] **Step 3: End-to-End Live macOS Verification Checklist (Milestone 4 Gate)**

Launch `open dist/Yap.app` and verify with the user:
1. **Offline startup:** Launches cleanly with empty cache dir, loads bundled models, menu bar icon appears, no Dock icon.
2. **Overlay above everything:** Switch to a native macOS **fullscreen** window (Slack, browser, or Terminal), hold **Right `⌥`** — overlay pill appears cleanly on top of the fullscreen window without switching Spaces or stealing focus.
3. **Slack / cursor insertion:** Place cursor inside a Slack message input (plus Notes/TextEdit and Terminal), hold **Right `⌥`**, speak a sentence, release — punctuated text drops directly at the cursor, and your previous clipboard contents remain intact afterwards.
4. **Local HTTP + WebSocket API toggle:** Verify `curl http://127.0.0.1:18456/v1/health` is refused while toggle is OFF; flip **Enable Local HTTP Service** ON in Settings; verify `curl /v1/health`, `POST /v1/transcribe`, and `yap stream` succeed while local hotkey dictation continues working; flip toggle OFF and confirm port closes cleanly.
5. **Rebuild persistence (with local self-signed cert):** Rebuild via `./scripts/bundle-app.sh`, relaunch, and confirm Accessibility permission remains active.

- [ ] **Step 4: Commit Milestone 4**

```bash
git add Resources/ scripts/setup-local-cert.sh scripts/bundle-app.sh README.md
git commit -m "feat(m4): package self-contained Yap.app with bundled TinyASR models and signing"
```
