# yap

Local macOS menu-bar dictation and an optional loopback HTTP/WebSocket transcription API powered by [tinyasr](https://github.com/dkaraush/tinyasr) (Silero VAD + CTC beam search).

Everything runs on-device with no cloud requests once the models are present. By default, `Yap.app` listens for **Right Option (`⌥`)** in hold mode (configurable in Settings), shows a minimal floating pill above fullscreen windows, and pastes punctuated text at the cursor while restoring your previous clipboard.

## Prerequisites

- macOS 15.0 or later
- Swift 6.1+ (Xcode Command Line Tools)
- `rustc` and `cargo` (to build the pinned `libtinyasr.a` static library)

## Quick Start

```bash
# 1. Build the pinned libtinyasr.a static library and C header
./scripts/build-tinyasr.sh

# 2. Run the test suite
swift test

# 3. Download models and try the CLI
swift run yap model download
swift run yap transcribe path/to/audio.wav --lang en

# 4. Build and sign the self-contained app bundle (dist/Yap.app)
./scripts/bundle-app.sh

# 5. Launch the menu-bar app
open dist/Yap.app
```

Default models (`en-es-it-pt.tzf` and `silero_vad.onnx`) are cached in `~/Library/Application Support/yap/models` (override with `YAP_MODELS_DIR`). `./scripts/bundle-app.sh` copies them uncompressed into `dist/Yap.app/Contents/Resources/models/` so `Yap.app` runs completely offline with zero-copy loading.

## CLI Usage

```bash
yap model download [--dir <path>]
yap transcribe <file.wav> [--lang <code>] [--beam <n>] [--json]
yap serve [--port <n>] [--para <path>]
yap stream <file.wav> [--url <ws-url>] [--realtime]
```

Supported languages in the default pack: `en`, `es`, `it`, `pt`.

## Local HTTP & WebSocket API

The API binds exclusively to `127.0.0.1` (default port `18456`) and rejects requests with non-loopback `Host` headers or browser `Origin` headers.

In `Yap.app`, the API is **OFF by default**. Turn on **Enable Local HTTP Service** in Settings to expose it while continuing to use hotkey dictation, or run it standalone with `swift run yap serve`.

```bash
# Health check
curl http://127.0.0.1:18456/v1/health

# Loaded model metadata
curl http://127.0.0.1:18456/v1/models

# Batch transcription (WAV or raw PCM with Content-Type: application/octet-stream)
curl -X POST --data-binary @clip.wav \
  -H "Content-Type: audio/wav" \
  "http://127.0.0.1:18456/v1/transcribe?lang=en"

# Streaming WebSocket transcription
swift run yap stream clip.wav --url "ws://127.0.0.1:18456/v1/stream?lang=en" --realtime
```

## Persistent Local Code Signing

Ad-hoc signed rebuilds get a new cdhash, so macOS resets Accessibility permission after each rebuild. Create and trust a local `"Yap Local Dev"` certificate once in your login Keychain:

```bash
./scripts/setup-local-cert.sh
```

`./scripts/bundle-app.sh` automatically signs with `"Yap Local Dev"` when present, uses `CODESIGN_IDENTITY` when set, and falls back to ad-hoc (`-`) otherwise.

Grant **Microphone** and **Accessibility** access to `Yap` in System Settings on first launch.

## Release Signing & Notarization

`Resources/Yap.entitlements` enables only `com.apple.security.device.audio-input` and `scripts/bundle-app.sh` signs with Hardened Runtime (`--options runtime`). To produce a notarized release build with a Developer ID certificate:

```bash
export CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
./scripts/bundle-app.sh

# Re-sign with a secure timestamp for notarization
codesign --force --options runtime --timestamp \
  --entitlements Resources/Yap.entitlements \
  -s "$CODESIGN_IDENTITY" \
  dist/Yap.app

ditto -c -k --keepParent dist/Yap.app dist/Yap.zip
xcrun notarytool submit dist/Yap.zip \
  --apple-id "$APPLE_ID" \
  --team-id "$APPLE_TEAM_ID" \
  --password "$APP_SPECIFIC_PASSWORD" \
  --wait
xcrun stapler staple dist/Yap.app
```
