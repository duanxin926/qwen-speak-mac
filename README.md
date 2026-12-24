<p align="center">
  <strong>English</strong> | <a href="./README.zh-CN.md">简体中文</a>
</p>

<h1 align="center">QwenSpeak</h1>

<p align="center">
  Native macOS menu-bar hotkey TTS reader powered by local Apple Silicon MLX <code>Qwen3-TTS-0.6B</code>.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1--M5%20%C2%B7%20macOS%2014%2B-000000?style=flat-square&logo=apple" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/MLX-Qwen3--TTS--0.6B-2563EB?style=flat-square" alt="MLX Qwen3-TTS-0.6B" />
  <img src="https://img.shields.io/badge/License-MITNC--1.0-16A34A?style=flat-square" alt="License MITNC-1.0" />
</p>

<p align="center">
  <img src="./docs/media/qwenspeak-preview.png" alt="QwenSpeak Floating Capsule and Preferences Preview" width="600" />
</p>

## Highlights

- **~125ms Metal Streaming First-Chunk Latency** — Hot-resident local `mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit` daemon pre-compiles Metal shaders on startup for instant speech synthesis.
- **100% Offline & Private** — Runs completely on-device via Apple Silicon unified memory with local loopback token auth (`127.0.0.1`); zero text ever leaves your Mac.
- **Global Hotkey (`⌥R`) & Lossless Dual-Channel Capture** — Press once to read any selection, press again to stop immediately. Uses `AXUIElement` first, falling back to clean `⌘C` with full clipboard backup/restore across browsers, Electron apps, and PDFs.
- **Non-Activating Floating HUD Capsule** — Sleek top-center frosted capsule stays visible over full-screen spaces with a live 5-bar RMS waveform and sentence preview without stealing focus.
- **0ms Pitch-Preserved Speed Control (`0.8x–2.0x`)** — Built on `AVAudioEngine` + `AVAudioUnitTimePitch`, letting you adjust speed mid-sentence without re-synthesizing or chipmunk distortion.
- **6 Bilingual Voices & Smart Memory Policy** — Includes `Vivian`, `Serena`, `Dylan`, `Eric`, `Ryan`, and `Uncle Fu`, plus configurable hot residency or 15/30-minute idle VRAM auto-unload.

## Installation

> **Prerequisite:** Apple Silicon Mac (`macOS 14+`) with [`uv`](https://docs.astral.sh/uv/) installed (`curl -LsSf https://astral.sh/uv/install.sh | sh`). On first launch, QwenSpeak automatically bootstraps its isolated Python 3.12 MLX environment and downloads `Qwen3-TTS-0.6B-8bit` (supporting both HuggingFace and ModelScope caches/mirrors).

### Option A: Prebuilt Release (Recommended)

1. Download `QwenSpeak-v0.1.0-macos-arm64.zip` from [GitHub Releases](https://github.com/duanxin926/qwen-speak-mac/releases).
2. Unzip and drag `QwenSpeak.app` into `/Applications`, then open it (if Gatekeeper warns on ad-hoc signed builds, right-click → **Open** or run `xattr -cr /Applications/QwenSpeak.app`).

### Option B: Build from Source

```bash
git clone https://github.com/duanxin926/qwen-speak-mac.git
cd qwen-speak-mac
./scripts/install.sh
open /Applications/QwenSpeak.app
```

## Accessibility Permission

To capture selected text in third-party apps (Chrome, Arc, Obsidian, Cursor, PDFs, etc.), enable **QwenSpeak** once in **System Settings → Privacy & Security → Accessibility**.

> **Tip for local rebuilds:** Rebuilding with an ad-hoc signature changes the app's `CDHash`. If `⌥R` stops capturing text after a local rebuild, refresh the permission entry with:
> ```bash
> tccutil reset Accessibility com.duanxin.QwenSpeak
> ```

## License

Released under the [MIT + NO CLAUDE License (MITNC-1.0)](./LICENSE).
