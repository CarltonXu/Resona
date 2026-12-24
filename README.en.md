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

Resona (from *Resonance* — two strings at the same frequency) is a local-first voice workspace for macOS. Online meetings, courses, podcasts, everyday thoughts and offhand remarks are transcribed locally, translated bilingually, and turned into live Smart Minutes and traceable records.

**The second curve: ears + eyes, no hands.** Resona quietly listens (dual-track audio and transcript) and quietly watches (only after you drag the desktop pet onto a window edge to attach does it bind that window and continuously perceive it: throttled local OCR of that window's screen text, entering minutes context only when it materially changes), then sprouts minutes, insights, todos and suggestions. It never clicks, types, scrolls or sends anything for you; it is not a computer-use agent. Attach is a generic window capability (meetings, documents, WeChat and other chat windows alike) with no per-app scraping; it looks only at the one window you attached to, and pause/detach stops it at once.

**Local-first by design**: audio and transcripts stay on your Mac by default. Only the AI / connector features you configure and trigger send the specific text itemized below to the endpoints you chose.

> This page is aligned with the current source implementation. A published DMG may lag the source; what a given version contains is defined by that version's Release notes. Window attach is explicitly a prototype.

---

## Features

### Listen: capture, transcription, playback

- **Dual-track recording & quick memo**: Core Audio Process Tap captures system/meeting audio and `AVAudioEngine` captures your microphone independently — no virtual audio cable. Falls back to system-only capture when no microphone hardware is present. Start a dual-track recording from the main window, or press the customizable global hot key (default `⌥ Space`) from any app for a mic-only quick memo without interrupting an active recording. Meetings, memos and imports share one pipeline; `kind` only decides which tracks are captured and which post-processing runs.
- **On-device transcription**: native `sherpa-onnx` C API (Silero VAD segmentation + SenseVoice Chinese/English/Japanese/Korean/Cantonese recognition with streaming previews) — no Python required (the Python sidecar is only a fallback). A Whisper multilingual model (small, ~99 languages) can be selected instead. The ASR correction glossary applies only to the original text; the translation glossary only to translations.
- **AAC storage & media import**: new recordings store both tracks as AAC `.m4a` (legacy `.wav` still plays back). Audio/video files (m4a, mp3, wav, aac, flac, caf, aiff, mp4, mov, m4v) can be imported through the same transcription pipeline into the library, marked as "imported" rather than masquerading as meetings.
- **Voiceprints**: a local voiceprint model clusters speakers within a session, and enrolled speaker profiles can be matched across sessions (profiles stay on this Mac and can be renamed/deleted). Voiceprint labels assist identification; they are not guaranteed to be perfectly accurate.
- **Floating bilingual subtitle panel**: non-activating always-on-top HUD that never steals focus from your meeting app, with position memory, edge snapping, frosted glass, and a collapsible resonance-waveform capsule.
- **Playback seek (stated honestly)**: original text and translation highlight in sync during dual- or single-track playback; click a word to seek, drag to select and copy. But highlighting and click-to-seek use **character-weight estimation** (a segment's duration spread over its text by character and punctuation weights), **not word-level timestamps** — do not treat it as exact per-word alignment.

### Think: translation, minutes, insights, sprouts

- **Live translation**: sentence-by-sentence translation through a bounded-concurrency queue (long meetings do not pile up unbounded requests). Target language can be automatic (Chinese↔English, other languages to Chinese) or a chosen language.
- **Live Smart Minutes**: structured Markdown minutes update while recording (incrementally, not re-sent in full every pass) and are finalized with title, summary and final minutes on stop, including timestamped topics, tables and checklists. Mermaid code blocks in minutes are **parsed into horizontal step cards** in the app — that is **not real Mermaid rendering** (full syntax and layout are not supported). Exported Markdown keeps the original code block, which Mermaid-capable tools can render.
- **AI insights & record Q&A**: structured insights (summary / todos / tags / key ideas, with version history), persistent per-recording Q&A, and cross-recording daily/weekly digests.
- **Scout sprouts + Whisper Copilot**: during meetings, Scout watches for questions and actionable topics in the background, searches enabled sources, and sprouts short suggestions. You can also ask Copilot by typing or by whispering. Whispered speech **enters the transcript in full** (nothing is silently swallowed) and is also sent as your Copilot question. Scout is on by default; see Privacy below.
- **Connectors**: Resona history (local index search), Notion, Feishu Docs, and a custom HTTP endpoint, unified as search sources. A failing source is reported as unavailable, never disguised as "no results". The custom connector is a plain HTTP bridge (POST `{"query": "...", "limit": N}`, reading `hits`/`results`); it is **not the MCP protocol**, and neither the UI nor the docs call it MCP anymore.
- **Pluggable multi-protocol AI**: OpenAI-compatible providers (Qwen, DeepSeek, OpenAI, local Ollama, custom) and the Anthropic Messages API (Claude), with built-in connection testing. All AI features share one `LLMClient` transport. API keys and connector secrets live in the macOS Keychain.

### Watch: desktop pet & attach-perception prototype

- **Octopus pet (design C)**: indigo body with a glowing cyan resonance headphone ring; the ring is the state indicator (listening / whispering / attached-watching / thinking). Drawn procedurally, no image sprites. It can crawl and react: a goo soft body (body, legs, attach strands and the reaching arm liquid-fused, spring skin), autonomous crawling and standing on window tops, eyes following the mouse, head-pat and poke reactions, drag-and-throw bounce with wall splats, recording pulse, and sprouting when Scout finds something. The full expression and idle set is there: happy arc eyes, heavy lids, smirk, guilty whistle, dizzy spirals, yawn-stretch, puddle, peeking, high-fives, doodles, and an arm that sneaks toward a still cursor and looks guilty when caught. On attach the strands feel for the edge first, stick one by one, and snap one by one (leaving stains) when pulled off, head turned side-on to the window. Transparent areas are click-through. An **activity-level setting** chooses Quiet (reacts only, no crawling) or Lively (also crawls on its own); it never crawls autonomously while recording. Double-click stop requires confirmation, so it cannot stop a recording by accident.
- **Attached continuous perception**: drag the pet to a window edge and release to attach and bind that window (app name + window title become source context; when the window is flush with a screen edge the pet perches inside the content, with room outside it perches outside; it follows moves/resizes/across displays; if the window closes, minimizes or hides, it detaches explicitly with a notice; switching desktops (Spaces) keeps the attachment — pet and border show/hide with the target window's desktop, continuous perception pauses, and switching back resumes in place). A flowing border on the window's four edges shows it is being watched, dimming when paused. While attached it continuously perceives: local OCR (Vision) of the attached window about every 10 seconds, with materially changed screen text deduplicated into the minutes' Screen Text section (timestamped, attributed) and Scout/Copilot context, so sprouts are based on hearing + seeing; the menu shows a current-screen summary and pause/resume. Attached to a chat window there is also a **reply sprout**: once a new message from the other side settles for a few seconds, a recommended reply (+ alternatives) is drafted in the background and bubbled — copy with one click, never filled in, never sent; on by default but restrained (cooldown, 10-minute dismiss snooze, recording/quiet mode records without bubbling), switchable in menu and Settings. With continuous perception off, manual look-once remains. Drag away or use the menu to detach at any time; nothing is attached by default and attachment is not restored on launch. The pet can wear a Santa hat (auto/always/never, switchable in menu and Settings).
- **Name & voice (Xiaoming)**: the pet is called Xiaoming by default; renaming it in Settings changes the wake phrase. Say the name twice to wake it (sherpa-onnx Chinese keyword spotting, local and on by default, switchable in the menu and Settings; only the wake phrase is spotted, audio is never stored or uploaded, listening state is shown, and the ~15 MB wake model downloads once with integrity verification). Then just talk: start/stop recording, memo, go play / come back, detach, pause/resume watching, open the main window and more run locally at once; open questions go to Ask Xiaoming with attached-window/recording context, suggestion only, never sent for you. Long-press the pet (or use the menu / chat mic button) to talk instead; speech is transcribed locally. Replies are spoken with the system voice and synced to the bubble, switchable and interruptible by click; silent while recording by default to avoid echo, and the wake phrase is stripped from live transcripts so minutes stay clean.

### Platform

- **Verified model downloads**: the wizard/settings download the native library, SenseVoice and Silero VAD in one click, with Whisper and voiceprint models installed separately on demand (mirror acceleration, speed display, and local model import supported). Every downloaded asset is pinned by SHA-256 and byte size; mirror downloads are verified the same way, and a mismatch aborts the install and deletes the file without loading it (fail-closed). A locally imported model is your explicit trust choice and gets only sanity checks (required files / size floors), no pin verification.
- **Verified auto-update**: new GitHub Releases are checked, and a downloaded package must match its sibling `.sha256` asset before the app is replaced. A missing checksum file, an ambiguous checksum set, or a mismatch all abort the update (fail-closed) instead of silently replacing the app.
- **Bilingual UI & adaptive appearance**: complete Chinese and English UI across the main window, settings, wizard, overlay and menu bar (currently 446 keys per language, alignment-checked by script), with System / Light / Dark appearance.
- **Zero-friction setup wizard**: detects microphone hardware, guides system-audio permission, downloads models, and tests AI connectivity.

---

## Requirements

- **OS**: macOS 14.4+ (Universal Binary for Apple Silicon `arm64` & Intel `x86_64`)
- **Disk**: the SenseVoice model is ~1 GB; Whisper adds ~0.64 GB, the voiceprint model ~28 MB, and the native library ~21 MB. Budgeting ~1.5 GB is enough for SenseVoice only.
- **Optional dependencies**: no local Python needed; the native recognition library can ship with the app or be downloaded by the wizard.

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

Development mode (reuse an existing models directory):

```bash
./scripts/run_dev.sh /path/to/models-root
```

---

## Privacy

Local-first is itemized, not a slogan: here is exactly what can leave this Mac, and to whom. Anything not listed is not sent.

- **Audio never leaves**: recording, transcription, voiceprints and OCR all run on this Mac; audio files are never sent to any LLM or connector. Transcripts and recordings live in local Application Support by default.
- **Secrets in the Keychain**: the LLM API key, Notion token, Feishu app secret and custom-connector token are stored only in the macOS Keychain — never as plaintext in UserDefaults, logs or exports.
- **AI features (only after you configure them)**: live translation sends sentence text; minutes/insights/Q&A/digests send the full transcript or excerpts; all only to the LLM endpoint you configured. A local Ollama endpoint keeps everything offline. With no LLM configured these features are unavailable and recording/transcription are unaffected.
- **Scout is on by default (disclosed, can be turned off)**: during meetings, Scout sends the **most recent transcript lines** plus **snippets retrieved from enabled sources** to your configured AI service to generate suggestions. History search itself runs only against the local index, but matching history snippets are sent to the LLM as context; extracted search keywords go to your enabled Notion/Feishu/custom endpoints. Turning Scout off in Settings stops transcript sending; turning the history source off only disables history search. Copilot (typed or whispered questions) works the same way: question + recent transcript + retrieved snippets go to the configured LLM. Whispered speech enters the transcript in full; there is no "said but not recorded" back channel.
- **Connector data flow**: the Notion/Feishu/custom-HTTP connectors send search keywords (and your credentials) to their respective endpoints only when Scout/Copilot searches or when you tap Test Connection, and receive titles and snippets back. The custom endpoint is one you enter, and data goes to that endpoint — make sure you trust it. Except for the history source, connectors are off by default and must be enabled and credentialed one by one.
- **Attached continuous perception**: it watches only the one window you attached to — no full-screen scanning, no other windows' contents; window enumeration is used only for candidate geometry and titles while dragging/attaching. While attached it captures throttled frames of that window for local OCR; **the image is never written to disk or sent anywhere**, only cleaned, deduplicated screen text is kept. The flowing border shows it is watching; pause in the menu or detach to stop at once. OCR text and the attached source are stored with the recording; whether screen text joins minutes/insight/Scout/Copilot LLM context is a separate setting (same boundary class as Scout, stated in the pet menu) — off keeps it in the local minutes section only. Screen Recording permission is requested only when you explicitly enable continuous perception or tap look-once; without it Resona degrades to listen-only with a visible notice, never blocks recording, and does not nag. Accessibility is read-only for window titles/geometry — no clicking, typing or sending, and no per-app (e.g. WeChat) scraping. The reply sprout is bounded by the same screen-text-to-LLM master gate: off means nothing is generated or sent; suggestions and their trigger record land in the daily Seen record / current recording's sprouts and delete with it.

---

## Architecture, Tests & Glossaries

- Current implementation architecture (seven domains + the perception domain, Store ownership, on-disk format, privacy boundaries): [ARCHITECTURE.md](ARCHITECTURE.md) (Chinese). Target blueprint and migration route: [docs/ARCHITECTURE_BLUEPRINT.md](docs/ARCHITECTURE_BLUEPRINT.md). Where they conflict, the code and the blueprint's gap notes win.
- Core characterization tests (pure logic, currently 418 checks): `bash scripts/run_core_tests.sh`. L10n alignment: `python3 scripts/check_l10n.py` (currently 446/446). Build: `swift build`.
- CI, stated honestly: `ci.yml` on GitHub currently runs L10n alignment + `swift build`. The core-test step is **pending manual addition by the maintainer** due to workflow-permission limits; until it lands, run `run_core_tests.sh` locally and do not assume CI covers it. Version tags trigger `release.yml` to build the Universal DMG + sha256 and publish a Release.
- The ASR correction glossary ([asr/glossary-asr.tsv](asr/glossary-asr.tsv)) and translation glossary ([asr/glossary-translation.tsv](asr/glossary-translation.tsv)) are maintained separately and never pollute each other.

---

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request, and run the core tests, L10n alignment and build locally first (see above; the CI core-test step is pending manual addition).

---

## License

[Apache License 2.0](LICENSE) © 2026 Carlton Xu

The desktop pet's goo soft-body form, attach strands, expressions, idle motion, flowing monitoring border and outfit design (the corgi hood, Santa outfit and whale-maid outfit are close adaptations: shapes, entrance beats, spring motion and landing splash) are adapted from [Tako](https://github.com/JoeSangAI/Tako) (JoeSangAI) under its MIT License; see [NOTICE](NOTICE) for the copyright and licence text.
