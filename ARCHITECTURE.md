# Resona 架构（当前实现）

> *Where your voice resonates.* Resona 记录会议与日常声音，本地转写，
> 让 AI 在这些声音里越来越懂你。
>
> **第二曲线：耳 + 眼，不动手。** 静静听（双轨音频 → 逐字稿）、
> 静静看（用户把桌宠拖到窗口边缘吸附绑定后，才看那个窗口的来源，
> 并可手动触发一帧本地 OCR），然后发芽（纪要/洞察/待办/提示）。
> 不做 computer-use 操作代理：不点击、不键入、不滚动、不发送。
> 吸附微信等聊天窗口是设计待办，**未实现**（见蓝图 §2.9 的三项未决）。
>
> 本文是**当前代码实现快照**（v0.14 开发线，含吸附感知原型）。
> 目标架构、领域划分理由与迁移路线见
> [docs/ARCHITECTURE_BLUEPRINT.md](docs/ARCHITECTURE_BLUEPRINT.md)；
> 蓝图头部状态段写于迁移早期、部分已落后于落地进度，凡与代码
> 不一致处以代码为准。功能与隐私的用户向说明见
> [README.md](README.md) / [README.en.md](README.en.md)，本文不重复
> 安装放行流程（ad-hoc 未公证、macOS 15+「仍要打开」、xattr 备选、
> sha256 校验只在 README 维护一份）。

设计原则：

1. **本地优先**：录音、转写、声纹、OCR 默认只在本机；文本出境面
   逐项可枚举（见「隐私与数据出境」），音频永不发给 LLM。
2. **一条管线**：会议、速记、媒体导入是同一种 `Recording`，共享
   采集/解码、转写、存储、资料库；`kind`
   （`meeting` / `memo` / `imported`）只决定采哪几路、跑哪种后处理。
   禁止为新场景复制第二套管线。
3. **LLM 可插拔、单一传输**：所有 AI 功能共用 `LLMClient`
   （OpenAI 兼容 / Anthropic Messages 两协议）；功能服务只写
   prompt 与解析，不碰 HTTP。智能层是逐字稿的消费者，永远不是
   录制的前置条件：LLM 未配置/失败不影响录制与转写。
4. **状态只有一个所有者**：每份可变状态归一个 Store；视图直接
   观察所属 Store，无 `objectWillChange` 转发链；跨领域协作只经
   组合根编排或事件总线，Store 不直改对方内部状态。
5. **失败可见、不静默吞**：连接器失败与查无结果可区分；校验失败
   fail-closed；权限拒绝明示降级。不虚报能力（见「正名」）。

## 领域划分：七个领域 + 感知

蓝图 §2 按领域能力划为七个领域，其后 §2.9 新增感知领域。
当前代码已按此落地为 Store + 纯逻辑 Core + 平台服务三层：

| 领域 | 职责 | 状态所有者（Store/控制器） | 纯逻辑（Foundation-only，进核心测试） | 平台/服务文件 |
|---|---|---|---|---|
| 会话与采集 Session | 会话生命周期、双轨采集编排、暂停/恢复、停止收尾排空、媒体导入、耳语路由 | `SessionStore`（含 `LiveMeterState` 电平隔离） | `SessionCore`（状态机/开关决策/设备变化策略）、`SessionLifecycle`（SessionID 归属与排空门） | `Capture`（Process Tap + 麦克风 + AAC writer）、`MediaImportService` |
| 转写管线 Transcription | PCM → VAD 断句 → ASR → partial/final segment；partial 提交游标；声纹提取与会话内聚类 | 引擎实例归会话持有；声纹档案 `VoiceprintStore` | `TranscriptHelper`（切分 + 提交游标） | `ASREngine` 协议、`NativeASREngine`（sherpa-onnx C shim）、`ASRSidecar`（Python 回退）、`VoiceprintService` |
| 资料库 Library | 列表/筛选/中文搜索、详情、收藏/重命名/删除、占用统计、回放、导出注册制 | `LibraryStore`（含 `PlaybackController`） | `LibraryCore`（搜索索引/分组/Markdown 导出原语） | `RecordingStore`（文件即数据、双读兼容） |
| 智能层 Intelligence | 实时翻译（有界并发）、实时/最终纪要（增量）、洞察、问答、日报/周报、Scout 发芽、Copilot | `IntelligenceStore` | `IntelligenceCore`（任务状态机/翻译队列/纪要增量计划/Scout 触发策略/连接器结果聚合） | `LLMClient`、`TranslationService`、`InsightService`、`ScoutTentacle` |
| 连接器 Connectors | 历史/Notion/飞书/自定义 HTTP 统一检索；描述符注册制；统一超时与失败语义 | 无长驻状态，按设置快照构造源 | 结果类型在 `IntelligenceCore` | `ConnectorService`（`KnowledgeSource` ×4 + `ConnectorRegistry`） |
| 呈现面 Presentation | 主窗口、字幕浮窗、桌宠、菜单栏、设置、向导；只渲染与转发手势 | `SubtitleOverlayController`、`OctopusPetController`（组合根持有注入，无单例） | `PresentationCore`（浮窗几何/滚动策略/主窗布局）、`Pet*Core`（桌宠物理/行为/面板/吸附/衣橱） | `Views`、`SubtitleOverlay`、`OctopusPet`、`OnboardingView`、`ResonaApp`、`Theme`、`L10n` |
| 平台层 Platform | 权限、全局热键、自动更新、引擎/模型安装、密钥、偏好 | `UpdateService`（更新状态机）、`SetupStore`（向导/安装状态）、`AppSettings`（偏好 + 钥匙串） | `UpdateCore`（版本/校验/决策）、`SetupCore`（资产 pin/校验/就绪判定） | `HotKeyManager`、`UpdateService`、`SetupService` |
| 感知 Perception（新增） | 吸附绑定（注意力指向 + 来源上下文）、贴边跟随（内/外侧）、持续本地 OCR、权限降级 | `PerceptionStore` | `PerceptionCore`（吸附几何/窗口匹配/OCR 去重/纪要来源与画面文字合成） | `WindowAttachService`（CGWindowList / Accessibility 只读 / ScreenCaptureKit / Vision） |
| 桌宠语音 PetVoice（新增） | 名字与唤醒词、喊名字唤醒（本地 KWS）、自然语言快指令、点击语音、语音回复（系统 TTS）；只建议不代发边界不变 | `PetVoiceStore`（监听状态机/麦克风/气泡/朗读的唯一所有者） | `VoiceCore`（名字策略/拼音关键词/唤醒词剔除/指令路由/监听状态机/朗读策略） | `WakeWordService`（sherpa-onnx KWS C shim + 系统拼音转写）、`SpeechOutput`（AVSpeechSynthesizer）、`PetVoiceViews`（设置区/语音气泡）；接线只在 `PetVoiceWiring`（组合根扩展） |

组合根是 `AppState`：只创建各 Store、注入依赖、接线跨领域钩子
（会话结束 → 刷新资料库 + 自动标题/摘要/纪要；segment 提交 →
实时纪要/翻译；感知绑定/画面文字 → Session/Intelligence）、
持有共享错误横幅与少量呈现状态。它不再拥有领域状态。
`ResonaEventBus` 弱引用 tentacle、支持注销、同 id 重复注册明示；
Scout 只拿窄上下文（设置/会话事实、连接器检索、LLM、产物回调），
不持有 `AppState`。

共享内核是 `Models.swift` 的值类型（`Recording`、`Segment`、
`Insight`、`QAEntry`、`Track`、`RecordingKind`、`SessionState`）：
纯数据，任何领域可引用，它不引用任何领域。新字段一律可选带
默认值，旧数据解码不受影响（如 `sourceContext`、`isFavorite`；
未知 `kind` 回退 `.meeting`）。

## 数据模型与存储

文件即数据：一条记录一个文件夹，JSON + Markdown + 音频，
不用数据库。用户可直接备份、grep、迁移。

```text
~/Library/Application Support/Resona/
├── recordings/                  # 当前根：会议/速记/导入统一存放
│   └── 20261222-183000/
│       ├── recording.json       # Recording 元数据（含 kind、可选 sourceContext 来源）
│       ├── segments.json        # 逐字稿（含译文、说话人标注；partial 不落盘）
│       ├── recording.md         # 可读导出
│       ├── minutes.md           # 智能纪要（生成后才有；含来源头/画面文字段）
│       ├── insight.json         # 最新洞察（生成后才有）
│       ├── insights.json        # 洞察多版本历史
│       ├── qa.json              # 单记录问答历史
│       ├── screen-text.json     # 手动 OCR 画面文字（有才写；旧版读不到不崩）
│       ├── voiceprints.json     # 本记录声纹 embedding 侧车（有才写）
│       ├── system.m4a           # 系统/会议轨 AAC（速记没有；导入为解出的音轨）
│       └── mic.m4a              # 麦克风轨 AAC（设备变化恢复分片在收尾合并）
├── meetings/                    # v0.3 旧目录：只读双读兼容，不迁移、不改名
│   └── …/meeting.json, meeting.md, segments.json, *.wav
├── voiceprints.json             # 跨会话声纹档案（本机）
└── engine/                      # 识别引擎与模型（向导下载，校验后落位）
```

兼容策略是**双读**而非迁移：`RecordingStore.list()` 合并两个根；
旧 `meeting.json` 缺 `kind` 默认 `.meeting`；写回旧文件夹保留
`meeting.*` 文件名；音轨解析优先 `.m4a`、回退旧 `.wav`。
升级时用户数据零移动、零改名。

## 数据流

```text
会议：系统声 ─┐
              ├─ Capture ─ AAC 落盘（system.m4a / mic.m4a）
麦克风 ───────┘    └─ PCM 帧 ─▶ ASR 引擎 ─▶ Segment ─┬─▶ 字幕浮窗
速记：麦克风 ────────（同一管线，单轨）               ├─▶ 实时翻译（有界队列）
导入：文件解码 ──────（同一管线，无采集）             ├─▶ 实时纪要（增量）
                                                      ├─▶ Scout（发芽）
吸附窗口 ─▶ PerceptionStore ─来源/画面文字─▶ 纪要与洞察上下文
                                                      ▼
                                            RecordingStore 落盘
                                                      │
                        详情页 ─▶ 洞察 / 问答 / 日报周报（IntelligenceStore）
```

会话由 `SessionStore.start(kind:)` 参数化：

| | meeting | memo | imported |
|---|---|---|---|
| 采集轨 | 按设置（系统声 + 麦克风） | 仅麦克风 | 无采集，文件解码 |
| 实时翻译 | 按设置 | 否 | 否（可事后批量翻译） |
| 字幕浮窗 | 是 | 否 | 否 |
| 入口 | 主按钮 / 菜单栏 / 桌宠 | ⌥Space（可自定义）/ 菜单栏 / 主窗口 | 文件选择 / 拖拽到桌宠 |
| 后处理 | 逐字稿 + 译文 + 纪要/洞察 | AI 洞察 | 逐字稿 + 纪要/洞察 |

会话语义要点（蓝图 §4 已落地子集）：ASR partial/final/error 回调
带 `SessionID` 并校验归属，迟到回调不串入下一条记录；
`stop()` 进入 `stopping` 后等引擎 flush 与回调排空（有超时兜底）
再落盘发布，媒体导入同法替代固定 sleep；耳语段落完整入逐字稿
并同时作为 Copilot 问题；录制中麦克风设备变化走恢复分片、
收尾合并，不静默无声。尚未独立成状态的 `preparing`/`finalizing`
与事件带 SessionID、翻译/声纹回填归属校验，仍是蓝图目标，
不要按已实现引用。

## 感知与桌宠（第二曲线实现面）

- **桌宠是呈现面，感知是领域**：`OctopusPetController` 只管面板
  几何与手势，向 `PerceptionStore` 问吸附/跟随决策；绑定状态、
  预览、提示、权限态、待入会话的 OCR 条目归 `PerceptionStore`
  独占。C 形象（靛蓝 + 青色发光共振耳机环）为 Tako 式 goo 软体
  （`GooPetView` CALayer 液态融合 + 弹簧皮肤，形态/吸附丝/表情/
  闲置动效按 MIT 改编自 Tako，见 NOTICE），耳机环即状态指示；
  能爬也能反应（爬行、站窗口顶、抛掷弹跳撞墙贴住、眼睛追鼠标、
  摸头/戳、录音律动、发芽、闲置小动作），活动程度开关分安静/
  活泼，录制中不自主爬行，透明区点击穿透，双击停录需确认。
  桌宠面板固定紧凑 240×168（本体居中、身体感知钳制，透明边距可
  出屏，本体可贴屏幕四边）；菜单/气泡/提示在独立固定尺寸辅助
  面板（纯几何放置：完整入屏、不盖桌宠）；吸附窗口四边流光边框
  明示正在看（点击穿透、深浅色跟随、暂停变暗）。hosting view
  `sizingOptions = []` + autoresizing-only，永不参与尺寸协商
  （v0.14.2 约束重入崩溃的根因防线）。桌宠可戴圣诞帽
  （auto/常戴/不戴，持久化；帽子切换想法改编自 Tako MIT）。
- **吸附 = 注意力指向 + 上下文绑定**：拖到窗口边缘松手才绑定
  （默认不吸附、启动不恢复）；目标 App 名 + 窗口标题经组合根
  接缝进入 Session（`Recording.sourceContext` 落盘）与
  Intelligence（纪要/洞察上下文），不直达 `AppState` 后门。
  跟随窗口移动/缩放/跨屏；窗口贴屏幕边缘时趴内容内侧、外侧有
  空间时趴外侧（迟滞防抖）；关闭/最小化/离开 Space 明确摘下并
  提示；拖走或菜单随时摘；流光边框 + 气泡明示看的是哪个窗口。
- **持续陪伴感知**：吸附期间（默认开、可关、可暂停）每约 10 秒
  ScreenCaptureKit 只截吸附窗口、Vision 本地识别，图片不落盘；
  实质变化才去重清洗（`PerceptionCore` 纯逻辑）存
  `screen-text.json`，纪要「画面文字」受管段持续更新（时间戳/
  来源、重生成替换不叠加），并进入 Scout/Copilot 上下文；
  菜单明示当前所见摘要与隐私边界。画面文字发 LLM 由单独设置
  控制（同 Scout 边界类）；关持续感知后保留手动「看一眼」。
  未授权屏幕录制降级纯听并明示，不自动弹窗、不阻塞录制。
- **不动手通路不存在**：`WindowAttachService` 的 Accessibility
  只读标题/几何，不写 AX 属性、不执行 AX 动作；感知层没有点击、
  键入、滚动、发送的代码路径。通用吸附窗口 OCR，不做微信等
  单 App 的消息级抓取。

## 隐私与数据出境

| 数据 | 去向 | 触发条件 |
|---|---|---|
| 音频文件、声纹 embedding、OCR 图片 | 不出境 | —（OCR 图片不落盘） |
| 逐句文本 | 已配置 LLM | 实时翻译开启 |
| 逐字稿全文/节选 | 已配置 LLM | 纪要/洞察/问答/日报周报 |
| 最近几句逐字稿 + 检索片段（含历史命中片段） | 已配置 LLM | Scout（**默认开，可关**）/ Copilot 提问 |
| 检索关键词 | Notion / 飞书 / 自定义 HTTP 端点 | Scout/Copilot 检索或连接测试，且该源已启用 |
| 吸附来源（App/标题）+ OCR 文字 | 存本机记录；画面文字随纪要/洞察/Scout/Copilot 上下文发已配置 LLM（单独设置可关） | 已吸附且持续感知开启（可暂停/摘下即停）；发 LLM 另需该设置开启 |
| 模型/更新包下载 | GitHub（或用户选的镜像）拉取 | 向导安装 / 检查更新；下载后校验，见下 |

密钥（LLM API Key、Notion token、飞书 App Secret、自定义连接器
token）只进 macOS 钥匙串，不落 UserDefaults 明文、不进日志与
导出。历史源检索只查本机索引；连接器凭据从设置/钥匙串只读注入，
连接器不拥有凭据。屏幕录制/辅助功能权限只在用户触发相关动作时
引导申请；拒绝降级纯听（吸附绑定仍可工作、录制不阻塞）并明示。

## 完整性校验（fail-closed）

- **模型/引擎下载**：`SetupCore.SetupAssets` 逐项 pin 上游资产的
  SHA-256 与字节数（上游无 checksum 文件，pin 为实测值，
  trust-on-first-use 如 lockfile）；直连与镜像下载都必须先过
  校验才解压/加载/dlopen，不符即删除并中止、向用户说明。
  解压目录写 verified marker；无匹配 marker 的既有目录在
  安装/修复时重下，不信任 pin 之前的存量。本地导入模型是用户
  显式信任，只做文件齐全/大小下限的合理性检查。
- **自动更新**：Release 包必须与同名 `.sha256` 资产校验一致才
  替换 App；无校验资产、多个含糊校验资产或不一致一律中止。
  手动下载安装的 sha256 校验与 Gatekeeper 放行流程见 README。

## 正名（如实，不夸大）

- **所谓 MCP = HTTP 桥**：自定义连接器是普通 HTTP 搜索端点
  （POST `{"query", "limit"}` → `hits`/`results`），不是 MCP
  协议；界面默认名已改为「自定义 HTTP 接口」，旧默认名自动迁移。
- **Mermaid = 步骤卡片**：App 内把纪要的 Mermaid 代码块解析为
  横向步骤卡片（只认 `A --> B` 链与节点标签），不是 Mermaid
  真渲染；导出 Markdown 保留原始代码块。
- **逐字高亮 = 字符权重估算**：回放高亮与点词 seek 按字符/标点
  权重摊分句时长（`Views` 内 `TranscriptTiming`），不是词级
  时间戳；ASR 管线未来若产出词级时间戳，以可选字段扩展
  `Segment`，不改现有字段语义。

## 扩展点（注册制）

新增能力 = 新增文件 + 注册表一行（+ L10n 文案），不改中心文件
的 switch/if 链：

- **新连接器**：实现 `KnowledgeSource`，在
  `ConnectorService` 描述符表加一行（id、文案、工厂、连接测试）；
  组装、超时、失败聚合归 `ConnectorRegistry`。结果必须区分
  命中/为空/失败原因。
- **新 AI 任务**：任务描述符 + `IntelligenceStore` 统一任务状态；
  上下文只给逐字稿快照、`LLMClient`、连接器检索与产物落盘口，
  不给 `AppState`。LLM 失败明示且不影响录制；长逐字稿有
  截断/增量策略。
- **新导出目标**：实现导出器并在 `LibraryStore` 导出注册表加
  一行；资料库只交记录快照，保存面板归呈现面。现注册：Markdown、
  混音音频、系统轨、麦克风轨。
- **新 tentacle**：实现 `ResonaTentacle` + 注册一行，只拿窄上下文；
  总线弱引用、可注销、失败隔离（抛错/超时只影响自己）。
  Scout 是第一个。
- **新记录类型**：`RecordingKind` 加 case，在会话层声明采集轨与
  后处理分发；旧数据解码兼容不变。
- **新 ASR 引擎/模型族**：`ASREngine` 协议是边界（原生
  sherpa-onnx / Python sidecar 可换；SenseVoice / Whisper 模型族
  可切换）。原生库经 `CSherpa` C shim dlopen 运行时加载，
  无原生库时 App 仍可构建运行并回退 Python；库由
  `scripts/fetch_native_asr.sh` 拉取到 `Vendor/`（不入仓）或
  向导下载到 Application Support。

## 测试与 CI

- **核心特征测试**：`bash scripts/run_core_tests.sh` 编译
  Foundation-only 的 Core 文件 + `Tests/CoreTests/main.swift`
  直接运行（不用 SwiftPM test target：App 可执行 target 带
  linker unsafeFlags，测试 bundle 是不必要的构建风险）。
  当前 **418 项**全过，覆盖转写提交游标、会话生命周期与
  SessionID 归属、更新版本/校验、安装资产 pin 与就绪判定、
  资料库搜索/分组/Markdown 与旧数据双读、智能层任务/队列/
  纪要增量/连接器结果/Scout 策略、呈现几何/滚动/桌宠物理与
  行为、会话状态机/设备变化决策、导入 kind、感知吸附几何/
  窗口匹配/OCR 去重/纪要来源合成。
- **L10n 对齐**：`python3 scripts/check_l10n.py`，当前中英各
  **446** key 对齐。
- **构建**：`swift build`（Mac 上；Linux VM 无法编译 macOS
  SwiftUI 部分，每片在 Mac 真机或 CI 编译 + 冒烟后才算出口）。
- **CI 现状（如实）**：GitHub 上 `.github/workflows/ci.yml`
  目前跑 L10n 对齐 + `swift build`。核心测试步骤因 workflow
  权限限制**待维护者手动补入**（把
  `bash scripts/run_core_tests.sh` 加为一步）；补入前不要假设
  CI 已跑核心测试，提 PR 前本地跑。`release.yml` 在版本 Tag 时
  构建 arm64 + x86_64 Universal DMG、生成 sha256 并发布 Release。

## 约束与取舍

- **不用 `@State` 等 SwiftUI 宏**：Command Line Tools 缺宏插件，
  视图状态放 Store/`AppSettings`，视图用 `@ObservedObject`
  直接观察所属 Store；保持 CLT 可构建（不用 `@Observable`）。
- **JSON 文件而非数据库**：单机单用户量级；SQLite 索引至多是
  `RecordingStore` 内部实现，公开接口不变。
- **术语表分开维护**：`asr/glossary-asr.tsv` 只作用于原文，
  `asr/glossary-translation.tsv` 只作用于译文。
- **不强拆、不全协议化、不大重写**：行数不是目标（呈现面已按
  Store 观察解耦，`Views.swift`/`OctopusPet.swift`/`GooPetView.swift`/`PresentationCore.swift` 已按职责分文件）；
  协议只在已有两个实现或
  需测试替身的接缝（`ASREngine`、`KnowledgeSource`、
  `LLMChatClient`）。多 target 最后做，前置条件见蓝图 §5.5。
- **数据兼容红线**：双读不迁移、新字段可选带默认值、新产物
  文件旧版读不到不崩；破坏兼容须单独决策。

## 多平台路线（未来，未实现）

原则：核心层平台无关，平台层薄隔离。`Models`/存储格式/ASR
帧协议/`LLMClient`/术语表与各 Core 纯逻辑可复用；每平台重写
采集、热键、密钥、常驻入口、浮窗、数据目录。Intel Mac 已由
Universal Binary 覆盖（`./scripts/build_app.sh --universal`，
需完整 Xcode，部署目标 macOS 14.4 不变）。Windows 设想
（Tauri 2 壳 + WASAPI loopback 等）只是路线记录，**尚无实现**，
细节与顺序建议见蓝图 §2.7 及本文历史版本；不要按已支持引用。

## 已知差距（挂账，不假装解决）

- 蓝图头部状态段与附录行数停在迁移早期，与当前 Store 落地
  进度不一致；以本文与代码为准，蓝图修订另行排期。
- 会话 `preparing`/`finalizing` 独立状态、事件带 SessionID、
  翻译/声纹回填归属校验未落地（见上）。
- `GooPetView+OutfitFestival.swift`（约 900 行）为单个
  `drawFestivalOutfit` 函数，纯移动拆分下不可再分；其余桌宠
  绘制与纯逻辑已按职责分文件（`GooPetView+*`、`Pet*Core`）。
- CI 核心测试步骤待维护者手动补入（见上）。
- 聊天（微信等）吸附、周期感知、Windows 版均未实现。
