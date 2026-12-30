# yap.

100% local, open-source macOS dictation powered by [tinyasr](https://github.com/dkaraush/tinyasr) (Silero VAD + CTC beam search).

Zero cloud calls. Zero accounts. Zero telemetry, crash pings, or analytics. Everything stays on your Mac.

- **Self-contained 36 MB download:** Ships with 4 offline languages bundled right inside `Yap.app` (`en`, `es`, `it`, `pt`) — no extra model downloads after install.
- **Minimal monochrome Whisper Ribbon:** A compact `142×30pt` floating ribbon tracks your voice smoothly at 60–120 Hz without stealing window focus, then pastes punctuated text at your cursor and restores your clipboard.
- **Your shortcut, your way:** Defaults to **Right Option (`⌥`)** in hold mode; customize to any modifier, key combo, or F-key (Hold or Toggle) during the 3-step setup or anytime in Settings. `Esc` cancels at any time.
- **Two permissions only:** Microphone (hear your voice locally) and Accessibility (global shortcut + cursor paste).

## Download

Grab the latest macOS Apple Silicon (macOS 15+) installer from [GitHub Releases](https://github.com/maddygoround/yap/releases/latest) (`Yap-0.1.0-arm64.dmg`), drag `Yap.app` to **Applications**, and verify the SHA-256 checksum if you like:

```bash
shasum -a 256 -c Yap-0.1.0-arm64.dmg.sha256
```

> **Note on ad-hoc signed releases (macOS 15+):** Until `yap` is signed with an Apple Developer ID certificate, macOS may block the first launch of a browser-downloaded build. After dragging `Yap.app` to Applications, either open **System Settings → Privacy & Security → Open Anyway**, or run:
>
> ```bash
> xattr -cr /Applications/Yap.app
> ```

## Build From Source

### Prerequisites

- macOS 15.0 or later (Apple Silicon)
- Swift 6.1+ (Xcode Command Line Tools)
- `rustc` and `cargo` (to build the pinned `libtinyasr.a` static library)

### Quick Start

```bash
# 1. Build the pinned libtinyasr.a static library and C header
./scripts/build-tinyasr.sh

# 2. Run the test suite
swift test

# 3. Build and verify the self-contained app bundle (dist/Yap.app)
./scripts/bundle-app.sh

# 4. Launch yap
open dist/Yap.app

# Optional: package a compressed monochrome .dmg + .sha256
./scripts/build-dmg.sh
```

Default models (`en-es-it-pt.tzf` and `silero_vad.onnx`) are cached in `~/Library/Application Support/yap/models` (override with `YAP_MODELS_DIR`). `./scripts/bundle-app.sh` copies them directly into `dist/Yap.app/Contents/Resources/models/` so `Yap.app` runs completely offline.

## CLI Usage

`yap` also includes a standalone CLI and loopback (`127.0.0.1`) HTTP/WebSocket server for local scripting:

```bash
swift run yap model download [--dir <path>]
swift run yap transcribe path/to/audio.wav --lang en [--beam <n>] [--json]
swift run yap serve [--port 18456]
swift run yap stream path/to/audio.wav --url ws://127.0.0.1:18456/v1/stream?lang=en --realtime
```

Supported languages in the bundled pack: `en`, `es`, `it`, `pt`.

## Persistent Local Code Signing (Optional)

Ad-hoc signed rebuilds generate a new signature hash each build, so macOS resets Accessibility permission across local rebuilds. To keep permissions persistent while developing locally, create a self-signed `"Yap Local Dev"` certificate once in your login Keychain:

```bash
./scripts/setup-local-cert.sh
```

Both `./scripts/bundle-app.sh` and `./scripts/build-dmg.sh` automatically pick up `"Yap Local Dev"` when present, use `CODESIGN_IDENTITY` when set, and fall back to ad-hoc (`-`) otherwise.

## Release Signing & Notarization

`Resources/Yap.entitlements` requests only `com.apple.security.device.audio-input`, and `./scripts/bundle-app.sh` signs with Hardened Runtime (`--options runtime`). With a `Developer ID Application` certificate and a `notarytool` keychain profile stored:

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_KEYCHAIN_PROFILE="yap-notary" \
./scripts/build-dmg.sh
```

## License

MIT License — see [LICENSE](LICENSE). Third-party open-source attributions (`tinyasr`, Silero VAD, SwiftNIO) are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
