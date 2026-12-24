# QwenSpeak

原生 macOS 快捷键划词朗读应用（Swift 6 菜单栏 App + 本地 MLX `Qwen3-TTS-0.6B` 热常驻流式语音引擎）。

## 核心特性

- **100% 本地离线推理**：直接加载本机 Apple Silicon Metal 加速的 `mlx-community/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit`（优先纯离线读取本地 ModelScope 缓存），无需云端 API，隐私零外泄。
- **~120–180ms 热常驻首包瞬发**：守护进程启动时预热模型并编译 Metal Shader；支持按需释放显存或空闲 `15 / 30` 分钟自动休眠并在下次朗读时无缝唤醒。
- **一键划词朗读，再按即停**：默认全局快捷键 **`⌥R`（Option + R）**，支持在偏好设置中点击录制任意自定义快捷键；采用 `AXUIElement` 零干扰直取 + 通用 `⌘C` 无损剪贴板还原双通道取词，完美兼容 Safari、Chrome、Arc、飞书、Obsidian、Cursor 与 PDF。
- **顶部灵动悬浮胶囊（HUD Capsule）**：不抢焦点的深色毛玻璃悬浮胶囊（全屏空间可见），带 5 根实时同步音频 RMS 的声波柱、当前句预览、**`0.8x–2.0x` 不变调实时倍速切换**（`AVAudioUnitTimePitch` 0ms 生效）、暂停/继续与停止。
- **6 款高质量音色**：`Vivian`（默认）、`Serena`、`Dylan`、`Eric`、`Ryan`、`Uncle Fu`，支持菜单栏一键切换与试听。
- **无孤儿进程保障**：主程序退出自动优雅关闭 Python 守护进程；Python 端内置 2 秒父 PID 看门狗，主进程异常终止也会自动释放显存并退出。

## 快速构建与安装

```bash
# 1. 初始化 Python 3.12 MLX 运行时（自动使用阿里云 PyPI 镜像）
./scripts/install.sh

# 2. 编译 arm64 Release 二进制、生成图标、打包并签名安装至 /Applications/QwenSpeak.app
./scripts/build_app.sh

# 3. 启动应用
open /Applications/QwenSpeak.app
```

> **首次使用权限提示**：若要在 Chrome / 飞书 / Obsidian / Cursor 等 App 中全局划词朗读，请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 `QwenSpeak.app`（也可在菜单栏 →「偏好设置与快捷键…」中一键直达）。

## 开发与测试

```bash
# 运行 Python 清洗、QPCM 协议及本地真实 MLX 流式集成测试
"$HOME/Library/Application Support/QwenSpeak/venv/bin/python" -m unittest discover -s Tests -p "test_*.py" -v

# 运行 Swift 6 核心自测（兼容无完整 Xcode 的 Command Line Tools 环境）
swift run QwenSpeakCoreSelfTest

# 导出原生界面 @2x 预览图（无需录屏权限）
/Applications/QwenSpeak.app/Contents/MacOS/QwenSpeak --dump-ui-preview /tmp/qwenspeak-preview.png
```

## 项目结构

```text
├── daemon/
│   ├── qwen_tts_daemon.py     # 本地 127.0.0.1 流式 HTTP 守护进程 + MLX 引擎 + 看门狗
│   ├── protocol.py            # QPCM 二进制流式音频帧编解码
│   └── text_cleaner.py        # Markdown 噪音清洗与语义分句
├── Sources/
│   ├── QwenSpeakCore/         # 协议解析、快捷键模型与设置持久化核心库
│   ├── QwenSpeakCoreSelfTest/ # 零依赖 Swift 6 核心单元测试运行器
│   └── QwenSpeak/             # Swift 6 原生菜单栏、HUD 胶囊、AVAudioEngine 与偏好设置
├── Tests/
│   ├── QwenSpeakCoreTests/    # XCTest 单元测试
│   └── test_text_cleaner_and_protocol.py  # Python 单测与真实 MLX 集成测试
└── scripts/                   # 环境初始化、图标生成与 .app 打包签名脚本
```
