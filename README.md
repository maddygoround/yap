<p align="left">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Resources/yap-logo-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="Resources/yap-logo-light.svg">
    <img alt="yap." src="Resources/yap-logo-light.svg" height="44">
  </picture>
</p>

Yap is a local dictation app for macOS.

Hold a shortcut (Right Option by default, or any key you want), speak, and let go. While you talk, a small monochrome waveform appears on screen without stealing focus from whatever window you're in. When you stop, Yap types the text at your cursor and restores whatever was in your clipboard before. Press `Esc` anytime to cancel.

## Commitments

Yap is open source under the MIT license. You can read every file in this repo or build the app yourself from scratch.

Everything runs on your Mac. Your audio and transcripts stay on your machine, there are no accounts, and nothing is sent to a server.

`Yap.app` never connects to the internet. We don't collect analytics, usage stats, crash reports, or download tracking.

## Speech model

Yap uses [tinyasr](https://github.com/dkaraush/tinyasr), which combines Silero VAD with a quantized CTC speech recognition model.

The 4-language pack (English, Spanish, Italian, and Portuguese) is bundled inside the 36 MB `.dmg`, so the app works offline right after you install it without downloading extra model files.

## Download

Download the latest macOS 15+ (Apple Silicon) `.dmg` from [Releases](https://github.com/maddygoround/yap/releases/latest) and drag `Yap.app` into Applications.

On first launch, Yap asks for two permissions: Microphone (to record your voice locally) and Accessibility (to catch your global shortcut and paste text).

Current releases are ad-hoc signed rather than Apple Developer ID notarized, so macOS 15 will block the first launch of a browser download. Go to System Settings > Privacy & Security > Open Anyway, or clear the quarantine flag in Terminal:

```bash
xattr -cr /Applications/Yap.app
```

To verify the `.dmg` checksum:

```bash
shasum -a 256 -c Yap-0.1.0-arm64.dmg.sha256
```

## Build from source

Requires macOS 15+, Swift 6.1+ (Xcode Command Line Tools), and Rust (`rustc` and `cargo`) to build `tinyasr`.

```bash
./scripts/build-tinyasr.sh
swift test
./scripts/bundle-app.sh
open dist/Yap.app
```

Run `./scripts/build-dmg.sh` to build a `.dmg`. If you want to transcribe audio files from the terminal, there is also a CLI (`swift run yap --help`).

## License

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
