# Contributing to Resona

Thank you for your interest in contributing to **Resona**!

## Development Setup

- **macOS**: 14.4+
- **Toolchain**: Swift 5.9+ (Command Line Tools or Xcode; full Xcode is required for `--universal` arm64 + x86_64 builds)

```bash
chmod +x scripts/*.sh
./scripts/fetch_native_asr.sh   # Optional: downloads sherpa-onnx universal2 dylibs
./scripts/build_app.sh
open build/Resona.app
```

## Architecture Guidelines

Please read [ARCHITECTURE.md](ARCHITECTURE.md) before making structural changes. In particular:

1. **Single Pipeline**: Meetings and memos share one `Recording` capture/ASR/storage pipeline; parameterize behavior via `RecordingKind` rather than duplicating pipelines.
2. **Unified LLM Transport**: All AI features must go through `LLMClient` (supporting OpenAI-compatible and Anthropic Messages endpoints).
3. **Localization Alignment**: Whenever you add or modify user-facing strings in `Sources/Resona/Presentation/L10n.swift`, update **both** `zh` and `en` tables and run:
   ```bash
   python3 scripts/check_l10n.py
   ```
4. **CLT Compatibility**: Keep `Sources/` buildable with Swift Command Line Tools (avoid SwiftUI macro plugins such as `@Observable`).

## Pull Request Checklist

- [ ] `python3 scripts/check_l10n.py` passes with zero missing/extra keys.
- [ ] `./scripts/build_app.sh` succeeds cleanly.
- [ ] Changes respect local-first privacy (no unexpected network calls).
