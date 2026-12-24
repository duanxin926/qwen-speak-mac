<p align="center">
  <a href="./README.md">English</a> | <strong>简体中文</strong>
</p>

<h1 align="center">QwenSpeak</h1>

<p align="center">
  基于本地 Apple Silicon MLX <code>Qwen3-TTS-0.6B</code> 的原生 macOS 菜单栏全局快捷键划词朗读工具。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Apple%20Silicon-M1--M5%20%C2%B7%20macOS%2014%2B-000000?style=flat-square&logo=apple" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/MLX-Qwen3--TTS--0.6B-2563EB?style=flat-square" alt="MLX Qwen3-TTS-0.6B" />
  <img src="https://img.shields.io/badge/License-MITNC--1.0-16A34A?style=flat-square" alt="License MITNC-1.0" />
</p>

<p align="center">
  <img src="./docs/media/qwenspeak-preview.png" alt="QwenSpeak 悬浮胶囊与偏好设置界面预览" width="600" />
</p>

## 核心亮点

- **约 125ms Metal 流式首包瞬发** — 本地热常驻 `mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit` 引擎，启动自动预热并编译 Metal 着色器，按下即刻开口。
- **100% 纯离线隐私保护** — 全程在 Apple Silicon 统一内存本地推理，仅绑定 `127.0.0.1` 随机令牌鉴权，选中文字绝不上传云端。
- **全局快捷键（`⌥R`）双通道无损取词** — 按一下朗读选中文字，再按一下立即停止；优先 `AXUIElement` 零干扰直取，自动回退纯净 `⌘C` 并完整还原剪贴板，兼容浏览器、飞书、Obsidian、Cursor 与 PDF。
- **顶部不抢焦灵动悬浮胶囊** — 居中浮现于菜单栏下方，全屏空间可见且绝不抢夺焦点，内置 5 根实时同步音频 RMS 的声波柱与当前句预览。
- **`0.8x–2.0x` 朗读中实时不变调变速** — 基于原生 `AVAudioEngine` + `AVAudioUnitTimePitch`，播放中途随时点击倍速按钮 0ms 生效，无需重新合成且不发尖变调。
- **6 款中英双语音色与显存驻留策略** — 内置 `Vivian`、`Serena`、`Dylan`、`Eric`、`Ryan`、`Uncle Fu`，支持始终热常驻或空闲 15 / 30 分钟自动释放显存。

## 安装使用

> **前置依赖**：Apple Silicon Mac（`macOS 14+`）并安装 [`uv`](https://docs.astral.sh/uv/)（`curl -LsSf https://astral.sh/uv/install.sh | sh`）。首次启动将自动创建隔离的 Python 3.12 MLX 环境并按需拉取模型（自动复用本地 HuggingFace / ModelScope 缓存，国内网络自动回退阿里云 PyPI 与 ModelScope 镜像）。

### 方式 A：下载预编译 Release（推荐）

1. 前往 [GitHub Releases](https://github.com/duanxin926/qwen-speak-mac/releases) 下载 `QwenSpeak-v0.1.0-macos-arm64.zip`。
2. 解压后将 `QwenSpeak.app` 拖入 `/Applications` 并打开（若首次遇到 ad-hoc 签名拦截，右键 → **打开** 或执行 `xattr -cr /Applications/QwenSpeak.app`）。

### 方式 B：源码一键编译安装

```bash
git clone https://github.com/duanxin926/qwen-speak-mac.git
cd qwen-speak-mac
./scripts/install.sh
open /Applications/QwenSpeak.app
```

## 辅助功能权限说明

首次在 Chrome、飞书、Obsidian、Cursor、PDF 等应用中全局划词朗读前，请在 **系统设置 → 隐私与安全性 → 辅助功能** 中勾选开启 **QwenSpeak**。

> **本地重新编译小贴士**：重新编译会产生新的 ad-hoc 签名 `CDHash`；若重编后 `⌥R` 无法取词，可执行以下命令刷新辅助功能授权后重新勾选：
> ```bash
> tccutil reset Accessibility com.duanxin.QwenSpeak
> ```

## 开源协议

本项目基于 [MIT + NO CLAUDE License (MITNC-1.0)](./LICENSE) 开源。
