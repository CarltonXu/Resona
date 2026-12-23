<p align="center"><img src="Assets/brand/logo-auto.svg" alt="Resona" width="520"></p>

<p align="center">
  <strong>Where your voice resonates.</strong> —— 你的声音，在此共鸣。
</p>

<p align="center">
  简体中文 | <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.4%2B-000000?logo=apple" alt="macOS 14.4+">
  <img src="https://img.shields.io/badge/Arch-arm64%20%2B%20x86__64-5C52F2" alt="Universal Binary">
  <img src="https://img.shields.io/badge/Swift-5.9-F05138?logo=swift&logoColor=white" alt="Swift 5.9">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-blue.svg" alt="License: Apache-2.0"></a>
</p>

Resona 源自 Resonance（共鸣）：两根弦同频，谓之知音。它不只是一个会议字幕工具——你可以把线上会议、网课播客、日常想法与随口一说都交给它，本地转写、双语互译、实时沉淀为智能纪要与可追溯的记录；AI 在这些声音里越来越懂你。

**本地优先**：音频与逐字稿默认只保存在你的 Mac 上。

---

## 核心功能

- **双轨实时采集**：Core Audio Process Tap 采集系统声音（`说话人 1`），`AVAudioEngine` 独立采集麦克风（`说话人 2`），无需任何虚拟声卡；无麦克风硬件时自动降级为仅系统声音录制。
- **会议 & 媒体 + 随口速记**：主窗口一键开启双轨录制，或在任意 App 按全局快捷键（默认 `⌥ Space`，可在设置自定义）开启/结束纯麦克风速记，且不会打断正在进行的录制。
- **本地流式识别（原生优先）**：内置原生 `sherpa-onnx` C API 集成（Silero VAD 断句 + SenseVoice 中英识别，支持 0.6s 流式预览），无需安装 Python（Python sidecar 仅作回退）。
- **实时双语字幕浮窗**：非激活式置顶面板，不抢会议软件焦点；支持位置记忆、边缘吸附、毛玻璃质感以及收起为共振波形胶囊。
- **实时智能纪要（Markdown）**：录制过程中实时滚动生成结构化 Markdown 纪要（含核心概览、时间点议题、表格与 Mermaid 流程图卡片），录制结束自动完善标题、简短摘要与最终版纪要。
- **飞书妙记式回放定位**：回放双轨或单轨音频时，原文与译文同步**逐字高亮推进**；**单击任意中文词或英文单词**即可精准跳转对应时间点播放，拖拽即可划词复制；支持一键关闭/开启译文展示。
- **AI 洞察与记录问答**：右侧并排检查器面板提供结构化「AI 洞察」（支持多版本历史切换）、针对单条记录的持久化「问这条记录」，以及跨记录的 AI 日报 / 周报导出。
- **多协议可插拔 AI**：支持 **OpenAI 兼容协议**（通义千问 / DeepSeek / OpenAI / 本地 Ollama / 自定义）与 **Anthropic Messages 协议**（Claude），内置连接测试；API Key 存于 macOS 钥匙串。
- **中英界面 + 深浅外观**：完整覆盖主窗口、设置、向导、浮窗与菜单栏，支持跟随系统、浅色与深色模式。
- **零门槛初始化向导**：自动检测麦克风硬件、引导系统音频授权、一键下载识别模型（支持镜像加速、速率显示与本地模型导入）并测试 AI 连通性。

---

## 系统要求

- **操作系统**：macOS 14.4+（支持 Apple Silicon `arm64` 与 Intel `x86_64` 通用包）
- **磁盘空间**：约 1.5 GB（用于本地 SenseVoice + Silero VAD 模型）
- **可选依赖**：无需本地 Python 环境；原生识别库可随包分发或通过向导自动下载

---

## 安装与使用

### 方式一：下载 GitHub Releases 预编译包（推荐）

前往 [Releases](../../releases) 页面下载最新版本的 `Resona-v*-macos-universal.dmg`，打开后将 `Resona.app` 拖入「应用程序」文件夹。建议同时下载同名的 `.sha256` 文件并校验完整性，例如在下载目录执行 `shasum -a 256 -c Resona-v*-macos-universal.dmg.sha256`，输出 `OK` 再安装。

> **注意（ad-hoc 签名，未公证）**：当前安装包为 ad-hoc 签名、未经 Apple 公证（notarization），首次打开会被 Gatekeeper 拦截。macOS 15 及更高版本起，右键点击选择「打开」已不能绕过该拦截，请按以下流程放行：
>
> 1. 双击打开 `Resona.app`，在拦截提示中点「完成」/「好」（不要移到废纸篓）。
> 2. 打开「系统设置 → 隐私与安全性」，滚动到「安全性」区域。
> 3. 在「已阻止使用 Resona」一类提示旁点击「仍要打开」，按提示输入 Mac 登录密码（或使用 Touch ID）确认。
> 4. 再次打开 `Resona.app`，在确认弹窗中点击「打开」即可；此后可正常启动。
>
> 也可以改用终端去除隔离标记（效果相同，二选一）：
>
> ```bash
> xattr -cr /Applications/Resona.app
> ```
>
> 请只对从本仓库 Releases 页面下载、且 sha256 校验通过的安装包执行上述放行。

### 方式二：从源码本地构建

```bash
git clone https://github.com/CarltonXu/Resona.git
cd Resona
chmod +x scripts/*.sh

# 拉取原生 sherpa-onnx 库（arm64 + x86_64 universal2，约 20 MB）
./scripts/fetch_native_asr.sh

# 构建当前架构 App（或加 --universal 构建通用包，需完整 Xcode）
./scripts/build_app.sh
open build/Resona.app

# 可选：打包拖拽安装 DMG
./scripts/make_dmg.sh --universal
```

开发模式（复用已有模型目录）：

```bash
./scripts/run_dev.sh /path/to/models-root
```

---

## 发布与 GitHub Actions 自动构建

仓库内置了 `.github/workflows/ci.yml` 与 `.github/workflows/release.yml`：

1. 日常推送或 PR 会自动校验中英文文案对齐（`scripts/check_l10n.py`）并执行 `swift build`。
2. 推送版本 Tag（例如 `git tag v0.7.0 && git push origin v0.7.0`）时，GitHub Actions 会在 `macos-15` Runner 上自动拉取原生库、构建 **arm64 + x86_64 Universal DMG**、生成 SHA256 校验文件并发布到 GitHub Release。

---

## 架构与术语表

- 详细分层、数据目录结构与多平台演进路线见 [ARCHITECTURE.md](ARCHITECTURE.md)。
- 识别纠正术语表（[asr/glossary-asr.tsv](asr/glossary-asr.tsv)）与翻译术语表（[asr/glossary-translation.tsv](asr/glossary-translation.tsv)）分开维护，互不污染。

---

## 隐私说明

录音与语音转写默认全部在本机完成，音频文件不会离开你的 Mac。仅当你主动配置并启用翻译、智能纪要、AI 洞察或问答时，逐字稿文本才会发送到你选择的 AI 服务；选择本地 Ollama 则可实现 100% 离线运行。

---

## 参与贡献

欢迎提交 Issue 与 Pull Request！开发规范与检查要求请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## License

[Apache License 2.0](LICENSE) © 2026 Carlton Xu
