<p align="left">
  <img alt="yap." src="Resources/yap-logo.svg" width="64" height="64">
</p>

Yap is a local dictation app for macOS.

Hold a shortcut (Right Option by default, or any key you want), speak, and let go. While you talk, a small monochrome waveform appears on screen without stealing focus from whatever window you're in. When you stop, Yap pastes the text at your cursor and restores whatever was in your clipboard before. Press `Esc` anytime to cancel.

Download it at [mrthd.me/yap](https://mrthd.me/yap).

## Commitments

Yap is open source under the MIT license. You can read every file in this repo or build the app yourself.

Everything runs on your Mac. Your audio and transcripts stay on your machine, there are no accounts, and nothing is sent to a server.

`Yap.app` never connects to the internet. We don't collect analytics, usage stats, crash reports, or download tracking.

## Speech model

Yap uses [tinyasr](https://github.com/dkaraush/tinyasr), which combines Silero VAD with a quantized CTC speech recognition model.

The 4-language pack (English, Spanish, Italian, and Portuguese) is bundled inside the 36 MB download, so it works offline right after you install it without downloading extra model files.

## License

MIT. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
