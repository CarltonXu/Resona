# Resona 架构

> *Where your voice resonates.* Resona 记录会议与日常声音，本地转写，
> 让 AI 在这些声音里越来越懂你。会议双语字幕是第一片叶子；
> 日常速记与 AI 洞察是它继续生长的方向。

设计原则只有三条：

1. **本地优先**：录音与逐字稿默认只存在用户 Mac 上；只有逐字稿文本会
   （在用户配置后）发给 LLM 服务。
2. **一条管线**：会议与速记是同一种 `Recording`，共享采集、转写、
   存储、资料库；`kind` 只决定采哪几路、跑哪种后处理。禁止为新场景
   复制第二套管线。
3. **LLM 可插拔**：所有 AI 功能共用一个 `LLMClient`（OpenAI 兼容接口）；
   功能服务只写 prompt，不碰 HTTP。

## 分层

```text
┌─ 表现层 (SwiftUI) ─────────────────────────────────────────────┐
│ ResonaApp        场景：主窗口 / 菜单栏 / 设置                   │
│ Views            主窗口、状态卡、洞察卡、资料库、设置页          │
│ SubtitleOverlay  会议双语字幕浮窗（非激活面板）                  │
│ OnboardingView   首次启动初始化向导                             │
│ Theme            设计令牌（颜色/卡片/电平条/胶囊开关）           │
├─ 状态层 ───────────────────────────────────────────────────────┤
│ AppState         唯一状态源：会话生命周期、资料库、洞察、向导    │
│ AppSettings      用户偏好 (UserDefaults) + API Key (钥匙串)     │
├─ 服务层 ───────────────────────────────────────────────────────┤
│ Capture          双轨采集：Core Audio Tap（系统声）+ 麦克风     │
│ ASRSidecar       与 Python worker 的帧协议客户端                 │
│ LLMClient        唯一 LLM 传输层（OpenAI 兼容 chat）            │
│ TranslationService  会议逐句翻译（prompt + 术语表）              │
│ InsightService      洞察生成：摘要/待办/标签/关键想法            │
│ RecordingStore   本地资料库读写（JSON + Markdown，含旧版兼容）   │
│ SetupService     一键安装识别引擎（venv + 模型下载）             │
│ HotKeyManager    全局快捷键 ⌥Space（Carbon，无需辅助功能权限）   │
├─ 模型层 ───────────────────────────────────────────────────────┤
│ Models           Recording / RecordingKind / Segment / Insight  │
└────────────────────────────────────────────────────────────────┘
        │ 16kHz PCM16 帧 (stdin)        ▲ 逐句 JSON (stdout)
        ▼                               │
┌─ asr/worker.py (Python sidecar) ───────────────────────────────┐
│ Silero VAD 断句 → SenseVoice 中英识别 → 识别纠正术语表           │
└────────────────────────────────────────────────────────────────┘
```

依赖方向严格向下：视图只读 `AppState` 并调用其方法；服务不依赖视图；
`AppState` 是唯一编排者。没有全局单例，服务由 `AppState` 持有并注入。

## 数据模型与存储

```text
~/Library/Application Support/Resona/
├── recordings/                 # v0.4 起：会议与速记统一存放
│   └── 20261222-183000/
│       ├── recording.json      # Recording 元数据（含 kind）
│       ├── segments.json       # 逐字稿（含译文）
│       ├── recording.md        # 可读导出
│       ├── insight.json        # AI 洞察（生成后才有）
│       ├── system.wav          # 会议声音轨（速记没有）
│       └── mic.wav             # 麦克风轨
├── meetings/                   # v0.3 旧目录：只读兼容，不迁移、不改名
│   └── …/meeting.json, meeting.md, segments.json, *.wav
└── engine/                     # 识别引擎 venv 与模型
```

兼容策略是**双读**而非迁移：`RecordingStore.list()` 合并两个根目录；
旧 `meeting.json` 缺 `kind` 字段，解码默认 `.meeting`；写回旧文件夹时
保留 `meeting.*` 文件名。用户数据在升级时零移动、零改名。

## 数据流

```text
会议：系统声 ─┐
              ├─ Capture ─ WAV 落盘
麦克风 ───────┘    └─ PCM 帧 ─▶ ASR worker ─▶ Segment ─▶ TranslationService
速记：麦克风 ────────（同一管线，单轨）            │        └▶ 双语字幕浮窗
                                                  ▼
                                        RecordingStore 落盘
                                                  │
                              详情页「生成洞察」 ─▶ InsightService ─▶ insight.json
```

会话由 `AppState.start(kind:)` 参数化：

| | meeting | memo |
|---|---|---|
| 采集轨 | 按设置（系统声 + 麦克风） | 仅麦克风 |
| 实时翻译 | 是 | 否 |
| 字幕浮窗 | 是 | 否 |
| 入口 | 主按钮 / 菜单栏 | ⌥Space / 菜单栏 / 主窗口 |
| 后处理 | 逐字稿 + 译文 | AI 洞察 |

快捷键在会议进行中按下不会打断会议——速记只在空闲时启动、
只结束自己的会话。

## 扩展点（发芽方向）

新功能应长在现有骨架上，而不是另起炉灶：

- **周报 / 回顾**：遍历一周 `Recording` + `Insight`，经 `LLMClient`
  生成回顾；产物存为新的 JSON 记录类型，复用资料库列表。
- **记忆画像**：从 `Insight.tags / ideas / todos` 聚合用户偏好与
  进行中事项，作为后续 prompt 的上下文注入 `InsightService`。
- **导出 / 同步**：`RecordingStore.markdown(...)` 已是导出原语；
  飞书、Obsidian 等目标只需新增 exporter，读同一份 segments/insight。
- **新记录类型**：给 `RecordingKind` 加 case（如访谈、播客），
  在 `captureTracks(for:)` 与后处理分发处各加一分支即可。
- **原生 ASR（v0.5.0 已落地）**：`ASREngine` 协议是边界。
  `NativeASREngine` 经 `CSherpa` C shim 调用 sherpa-onnx C API
  （Silero VAD + SenseVoice，与 worker.py 同参数）；shim 以 dlopen
  运行时加载官方 universal2 dylib（arm64+x86_64），因此无原生库时
  App 仍可构建运行并回退 `ASRSidecar`（Python）。设置可切换
  自动/原生/Python。库由 `scripts/fetch_native_asr.sh` 拉取到
  `Vendor/`（不入仓），build 时拷入 `Contents/Frameworks`；
  初始化向导也可直接下载到 Application Support。
- **存储升级**：资料库量级上来后，`RecordingStore` 内部可换 SQLite
  索引，公开接口不变。

## 多平台扩展（Windows / Intel Mac）

原则：**核心层平台无关，平台层薄隔离**。新平台只重写平台层，
不复制核心逻辑；两端数据格式一致，资料库可直接拷贝互通。

### 核心层（平台无关，直接复用）

| 模块 | 为什么无关 |
|---|---|
| `Models` 数据模型 | 纯值类型 + JSON 编码，无平台 API |
| 存储格式 | 一条记录一个文件夹（JSON/Markdown/WAV），文件即数据 |
| ASR 帧协议 | stdin 16kHz PCM16 帧 + stdout 逐句 JSON，worker 本身跨平台 |
| `LLMClient` / 翻译 / 洞察 | OpenAI 兼容 HTTP + prompt，纯逻辑 |
| 术语表 | TSV 文本 |

`asr/worker.py` 已是跨平台的：sherpa-onnx 提供 macOS（arm64/x86_64）、
Windows、Linux 的 wheel，SenseVoice int8 模型与 Silero VAD 是 ONNX
文件，同一份模型全平台通用。原生 ASR 集成时同样走 sherpa-onnx
各平台静态库，帧协议边界不变。

### 平台层（每平台一份实现，接口对齐）

| 能力 | macOS 现实现 | Windows 对应 |
|---|---|---|
| 系统声采集 | Core Audio Process Tap | WASAPI loopback（渲染端点回环） |
| 麦克风采集 | AVAudioEngine | WASAPI capture / Media Foundation |
| 全局快捷键 | Carbon `RegisterEventHotKey` | Win32 `RegisterHotKey` |
| 密钥存储 | Keychain | Credential Manager |
| 常驻入口 | 菜单栏 MenuBarExtra | 系统托盘 NotifyIcon |
| 字幕浮窗 | 非激活 NSPanel | 置顶无边框窗口（不抢焦点） |
| 数据目录 | `~/Library/Application Support/Resona` | `%APPDATA%\Resona`（内部结构一致） |
| 偏好存储 | UserDefaults | 注册表或 settings.json |

平台相关常量已收敛：Bundle ID / Keychain service 只出现在
`Info.plist` 与 `AppSettings`，数据目录统一经 `RecordingStore` /
`SetupService` 的 Application Support 拼接，视图里不散落路径逻辑
（设置页有一处展示文案除外）。

### Windows 路线

1. **壳选型**：推荐 **Tauri 2**（Rust 壳 + Web 前端）——体积小、
   托盘/全局快捷键/置顶窗都有成熟插件，核心逻辑（帧协议客户端、
   LLM、存储）用 Rust 或 TypeScript 重写一遍但只写一次，未来 Linux
   也能复用。WinUI 3 原生感最好但只能 Windows、且要再学一套
   XAML；Electron 最快但体积与内存对常驻小工具不友好，且与
   「本地优先、轻量」定位相悖。结论：Tauri，除非未来决定只做
   Windows 原生体验。
2. **采集**：WASAPI loopback 录系统声（无需虚拟声卡，与 macOS
   Process Tap 同级体验），麦克风走 capture 端点；两路统一转
   16kHz PCM16 喂同一帧协议。注意 Windows 隐私设置里的麦克风
   权限与会议软件独占模式（exclusive mode）会让 loopback 静音，
   需在向导里检测提示。
3. **ASR**：原生 sherpa-onnx（Windows 官方 DLL + 同一模型，
   C shim 逻辑可移植），不再需要 Python
   venv；原生集成后换 sherpa-onnx Windows 静态库。
4. **分发**：MSIX 或 NSIS 安装包 + 代码签名证书（SmartScreen 信誉
   需积累）；自动更新走 Tauri updater。

### Intel Mac 路线

- **Universal Binary**：`./scripts/build_app.sh --universal` 产出
  arm64 + x86_64 通用包；需要完整 Xcode（仅 Command Line Tools
  时交叉编译可能缺 SDK 组件，脚本会给出明确提示）。部署目标
  macOS 14.4 不变（Process Tap 的系统下限与芯片无关）。
- **模型与依赖**：SenseVoice int8 / Silero VAD 是 ONNX 文件，
  Intel 直接可用；Python 需 x86_64 或 universal2 构建，
  sherpa-onnx 有 macosx x86_64 wheel，向导按 `uname -m` 装对应包。
- **性能预期**：M4 上 SenseVoice 实时率约 0.008；近几年 Intel
  （i5/i7 四核以上）预计实时率 0.05–0.2，逐句字幕仍跟得上，
  但模型加载与洞察生成更慢。降级策略：线程数按物理核数封顶、
  长会议转写允许句间延迟增大、UI 不阻塞；不做功能阉割。
- **验证**：无 Intel 真机时，用 Rosetta 在 Apple Silicon 上跑
  x86_64 切片做冒烟（采集权限与性能数字仅供参考，真机为准）。

### 顺序建议

先 Intel Universal（改动最小、覆盖存量 Mac），原生 ASR 去掉
Python 依赖后，再启动 Windows（Tauri 壳 + 平台层四件套：
采集/快捷键/托盘/密钥）。核心层与数据格式在两个阶段都不动。

## 约束与取舍

- **不用 `@State`**：当前 Command Line Tools 缺 SwiftUI 宏插件，
  视图状态统一放 `AppState` / `AppSettings`，视图用 `@ObservedObject`。
- **ASR 原生优先、Python 回退**：v0.5.0 起原生 sherpa-onnx 为默认，
  协议边界已预留（见上）。
- **JSON 文件而非数据库**：单机、单用户、量级小；文件即数据，
  用户可直接备份、grep、迁移。
- **术语表分开维护**：识别纠正（`glossary-asr.tsv`）只作用于原文，
  翻译术语（`glossary-translation.tsv`）只作用于译文，互不污染。


## v0.6.0 增补

- **本地化与外观**：`L10n.swift` 单一字符串表（zh/en 各 218 key，
  `scripts/check_l10n.py` 校验对齐）；语言与外观均支持跟随系统，
  经 `preferredColorScheme` 作用于主窗口/设置/向导/浮窗。
- **回放**：`PlaybackController` 双 AVAudioPlayer 同步播放双轨 WAV，
  逐字稿点击 seek、播放高亮当前句；音频文件即存储格式，无转码。
- **资料库管理**：收藏/重命名/删除/导出/占用统计都在
  `RecordingStore` + `AppState`，Recording 新增 `isFavorite`（旧数据默认 false）。
- **AI 扩展**：洞察（含自动标题）、单记录问答、跨记录日报/周报
  共用 `InsightService` + `LLMClient`，无新传输代码。
- **浮窗**：位置持久化、边缘吸附、可收起胶囊；共振波形
  `ResonanceWave`（Theme）由实时电平驱动，菜单栏图标同为电平指示。
- **分发**：`scripts/make_dmg.sh` 生成拖拽安装 DMG；
  同类产品功能取舍见 `docs/RESEARCH.md`。
