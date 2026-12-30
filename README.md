<p align="left">
  <img alt="yap." src="Resources/yap-logo.svg" width="64" height="64">
</p>

**A free, open source macOS dictation app that works completely offline.**

Yap is a small, private speech-to-text app for Mac. Press a shortcut, talk, and your words appear in whatever text field you are in. Everything happens on your own Mac without sending audio or data to the cloud.

<p align="center">
  <img alt="Yap dictating a commit message in macOS Terminal using the floating monochrome Whisper Ribbon" src="Resources/yap-demo.gif" width="740">
</p>

## Why Yap?

Most dictation tools ask for an account, a monthly subscription, or permission to send your voice to a remote server. Yap is built around a simpler promise:

- **Free and open source:** MIT licensed, so you can read every line, modify it for yourself, or build it from source.
- **Private:** Your voice and transcripts stay on your Mac. No accounts, no cloud servers, and nobody training models on what you say.
- **No tracking:** `Yap.app` never connects to the internet. We don't collect analytics, crash logs, usage stats, or even count downloads.
- **Simple:** One app, one job. Turn what you say into text at your cursor and stay out of the way.

## How it works

1. Press your shortcut (Right Option by default, or any key you set in Settings, in Hold or Toggle mode).
2. Speak while a small monochrome waveform floats on screen without stealing focus from your window.
3. Let go (or press `Esc` anytime to cancel).
4. Yap pastes the text right at your cursor and puts your previous clipboard back.

The whole pipeline runs locally on your Mac:

- Silence is filtered with [Silero VAD](https://github.com/snakers4/silero-vad).
- Speech recognition runs on [tinyasr](https://github.com/dkaraush/tinyasr), a lightweight quantized CTC model.
- The English speech model ships inside the 36 MB download, so Yap works offline from the first launch without downloading extra files.
- Built natively for macOS 15+ (Apple Silicon), asking only for Microphone and Accessibility permissions.

## Download

Download the latest macOS release at [mrthd.me/yap](https://mrthd.me/yap).

## Acknowledgments

Yap wouldn't exist without [tinyasr](https://github.com/dkaraush/tinyasr) by [@dkaraush](https://github.com/dkaraush). Their lightweight quantized speech model is what lets Yap bundle an entire offline English dictation engine inside a 36 MB app and run fast on your Mac.

Thanks as well to [Silero VAD](https://github.com/snakers4/silero-vad) for lightweight voice activity detection.

## License

MIT License. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
