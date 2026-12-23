<p align="center"><img src="Assets/brand/logo-auto.svg" alt="Resona" width="520"></p>

<p align="center">
  <strong>Where your voice resonates.</strong>
</p>

<p align="center">
  <a href="README.md">简体中文</a> | English
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.4%2B-000000?logo=apple" alt="macOS 14.4+">
  <img src="https://img.shields.io/badge/Arch-arm64%20%2B%20x86__64-5C52F2" alt="Universal Binary">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-blue.svg" alt="License: Apache-2.0"></a>
</p>

Resona (from *Resonance*) is a local-first macOS voice workspace for meetings, courses, podcasts, and everyday thoughts. It captures audio locally, transcribes in real time, translates bilingually, and turns spoken words into living Smart Minutes and AI insights.

**Local-first by design**: audio recordings and transcripts stay on your Mac by default.

---

## Features

- **Dual-Track Capture**: Core Audio Process Tap for system/meeting audio (`Speaker 1`) + `AVAudioEngine` for your microphone (`Speaker 2`) — no virtual audio cable required. Automatically falls back to system-only capture when no microphone is connected.
- **Meetings & Media + Quick Memo**: Start a dual-track recording from the main workspace, or press the customizable global hot key (default `⌥ Space`) from any app for a mic-only quick memo without interrupting an active recording.
- **Native On-Device ASR**: Integrated `sherpa-onnx` C API (Silero VAD + SenseVoice Chinese/English recognition with ~0.6s streaming previews) — no Python required (Python sidecar remains as a fallback).
- **Floating Bilingual Subtitle Panel**: Non-activating always-on-top HUD with position memory, edge snapping, macOS frosted glass, and a collapsible waveform capsule.
- **Live Markdown Smart Minutes**: Continuously updates structured Markdown minutes while recording (callouts, topic chapters with timestamps, checklists, Markdown tables, and Mermaid flowchart cards), then finalizes title, brief summary, and minutes on stop.
- **Word-Level Playback Sync & Click-to-Seek**: Plays mixed or isolated tracks (`All Audio` / `Theirs Only` / `Mine Only`) with synchronized word-by-word karaoke highlighting across original text and translation. Click any word to seek there, drag to select & copy, or toggle translation visibility on the fly.
- **AI Insights & Persistent Q&A**: Side-by-side right AI Inspector with versioned Insights (summary, tags, action items, key ideas), persistent per-recording Q&A history, and cross-recording daily/weekly Markdown digests.
- **Pluggable Multi-Protocol AI**: Supports **OpenAI-compatible** providers (Qwen, DeepSeek, OpenAI, local Ollama, custom) and **Anthropic Messages API** (Claude) with built-in connection latency testing. API keys are stored in the macOS Keychain.
- **Bilingual UI & Adaptive Appearance**: Complete Chinese & English UI (`L10n`), supporting System, Light, and Dark modes across every window.

---

## Requirements

- **OS**: macOS 14.4+ (Universal Binary for Apple Silicon `arm64` & Intel `x86_64`)
- **Disk**: ~1.5 GB for local SenseVoice + Silero VAD models

---

## Getting Started

### Option 1: Download Prebuilt DMG

Download the latest `Resona-v*-macos-universal.dmg` from [Releases](../../releases), open it, and drag `Resona.app` into Applications. We recommend also downloading the matching `.sha256` file and verifying integrity before installing, e.g. run `shasum -a 256 -c Resona-v*-macos-universal.dmg.sha256` in your Downloads folder and confirm it prints `OK`.

> **Note (ad-hoc signed, not notarized)**: Releases are ad-hoc signed and not notarized by Apple, so Gatekeeper blocks the first launch. On macOS 15 and later, right-clicking and choosing **Open** no longer bypasses this block. Use this flow instead:
>
> 1. Double-click `Resona.app` and dismiss the block prompt with **Done** / **OK** (do not move it to Trash).
> 2. Open **System Settings → Privacy & Security** and scroll to the **Security** section.
> 3. Next to the message that Resona was blocked, click **Open Anyway** and authenticate with your Mac password (or Touch ID).
> 4. Open `Resona.app` again and click **Open** in the confirmation dialog; it will launch normally from then on.
>
> Alternatively, remove the quarantine attribute in Terminal (same effect — pick one):
>
> ```bash
> xattr -cr /Applications/Resona.app
> ```
>
> Only do this for builds downloaded from this repository's Releases page whose sha256 checksum you have verified.

### Option 2: Build from Source

```bash
git clone https://github.com/CarltonXu/Resona.git
cd Resona
chmod +x scripts/*.sh

# Fetch universal2 native sherpa-onnx libraries (~20 MB)
./scripts/fetch_native_asr.sh

# Build for host arch (or pass --universal with full Xcode installed)
./scripts/build_app.sh
open build/Resona.app

# Optional: package a Universal DMG
./scripts/make_dmg.sh --universal
```

---

## Automated Releases (GitHub Actions)

- `.github/workflows/ci.yml` verifies `scripts/check_l10n.py` alignment and `swift build` on pushes and PRs.
- `.github/workflows/release.yml` triggers on version tags (`v*`), bundles the universal2 `sherpa-onnx` libraries, builds a Universal macOS DMG (`arm64` + `x86_64`) + SHA256 checksum, and publishes a GitHub Release automatically.

---

## Architecture & Privacy

- See [ARCHITECTURE.md](ARCHITECTURE.md) for module layering, on-disk storage layout, and multi-platform design.
- ASR correction glossary ([asr/glossary-asr.tsv](asr/glossary-asr.tsv)) and translation glossary ([asr/glossary-translation.tsv](asr/glossary-translation.tsv)) are maintained separately.
- **Privacy**: Audio never leaves your Mac. Transcript text is sent only to the AI provider you configure (or stays 100% offline with local Ollama).

---

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

---

## License

[Apache License 2.0](LICENSE) © 2026 Carlton Xu
