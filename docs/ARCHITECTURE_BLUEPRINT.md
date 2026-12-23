# Resona 架构蓝图

> 状态：**目标架构与迁移路线**。Store 划分、注册机制等均为待落地设计；
> 第一阶段已落地的只有 §4 的核心语义子集（SessionID 标记回调、
> stopping 收尾排空与超时、耳语不丢稿、转写提交游标）与最小特征测试，
> 见分支 `fix/p0-core-stabilization`。凡与当前代码不一致处，以代码为准，
> 并已在各节「现状与目标的差距」中标注。
>
> 基线：v0.13.2（main `81a736a`）只读审计，见
> `Resona_v0.13.2_审计与拆分建议.md`（2026-12-23）。
> 路线由 Carlton 批准：**不为减少行数强拆；先以架构方式修核心 P0 +
> 最小特征测试，再定蓝图，然后按功能垂直切片迁移，多 target 最后。**
>
> 与 `ARCHITECTURE.md` 的关系：那份文档停在 v0.6.0 增补，记录的是
> 当时的分层与多平台设想；本文是其后继的目标蓝图。两者冲突时
> （如「没有全局单例」与 `OctopusPetController.shared` 并存），
> 以本文的差距标注为准，旧文档在迁移收尾阶段统一修订（见 §5.1 阶段 6）。

## 0. 现状速览（为什么需要蓝图）

好的部分先说清，迁移时不许弄丢：

- **一条管线基本守住**：会议与速记同为 `Recording`，`kind` 只决定
  采哪几路、跑哪种后处理，没有第二套采集/转写/存储代码。
- **LLM 统一走 `LLMClient`**：翻译、洞察、纪要、问答、Scout 都不
  各自碰 HTTP。
- **已有两处真协议接缝**：`ASREngine`（原生 sherpa-onnx / Python
  sidecar 可换）、`KnowledgeSource`（历史/Notion/飞书/自定义 HTTP）。
- **密钥进钥匙串**（`AppSettings` 的 `saveSecret`），不落 UserDefaults。
- **L10n 中英对齐**（审计时 400/400），数据表大不是问题。

问题不在「文件大」，而在边界与状态所有权：

- `AppState.swift` 1831 行、76 个 `@Published`，同时是会话编排者、
  资料库、洞察/QA/纪要、向导/安装、导入、Copilot 的状态源；
  `SetupService.swift`、`MediaImportService.swift`、`Views.swift`
  三处 `extension AppState` 继续往上挂职责。
- `settings` / `updater` / `voiceprints` 的 `objectWillChange`
  全部转发到 `AppState`，任一设置变化触发全树刷新，抵消了
  `LiveMeterState` 隔离高频电平的优化的一半。
- `Views.swift` 4219 行：MainView、SettingsView、Sidebar、
  Transcript、Home、Playback、AIInspector、Markdown 渲染混在一处，
  且直接观察整个 `AppState`。
- `OctopusPetController.shared` 单例与旧文档「没有全局单例」矛盾；
  `ProactiveScoutTentacle` 弱引用**整个** `AppState` 并直接改它的
  `liveSprouts`、调用它的持久化方法——事件总线本应隔离的耦合，
  从后门回来了。
- `ResonaEventBus` 强引用 tentacle、无注销、同 id 注册静默保留
  第一个（审计 P2-13：主动 Scout 永远是第一个实例）。

蓝图的目标不是把这些文件切小，而是让**下一次改动只碰该碰的地方**。

---

## 1. 原则

### 1.1 行数不是目标

大文件是症状，不是病因。`L10n.swift` 847 行是纯数据表，按域分文件
即可，不需要「治理」；`Views.swift` 4219 行的问题是七个呈现面共用
一个状态源，机械切成七个文件而仍全部观察 `AppState`，问题原样保留。

因此：

- **不设行数 KPI**。约 600 行只作为「复查触发线」：超过时问一句
  「这里是不是混了两个领域」，答案为否就保留。
- 拆分的验收标准是 §1.2 四条，不是 diff 里删了多少行。
- 纯搬家（同 target 挪文件/目录）允许作为切片的准备动作，但
  **不算架构进展**，不单独庆祝、不单独排期。

### 1.2 四条判断标准

每个边界决策、每个切片、每次 code review，用这四条检验：

| 标准 | 检验问题 | 红旗信号 |
|---|---|---|
| **变化局部性** | 加一个连接器 / AI 任务 / 导出目标，要改几个既有文件？理想是「新增文件 + 一行注册」。 | 改中心文件（`AppState`/`Views`）的 switch/if 链；为一个功能改三个无关模块。 |
| **状态所有权** | 每份可变状态有且只有一个所有者；谁能写、谁只能读，一句话说清。 | 同一状态多处可写；视图直接改 Store 内部状态；`objectWillChange` 转发链。 |
| **依赖方向** | 依赖只指向更稳定的层：呈现 → 领域 Store → 服务/平台；领域之间经命令/事件，不互相 import 内部类型。 | 服务引用视图；tentacle 引用整个 `AppState`；单例被任意层直达。 |
| **失败隔离** | 一个模块失败（连接器超时、Scout 抛错、翻译失败、桌宠崩溃）不拖垮录制主线，且失败可见、不静默吞。 | `try?` 后返回空数组装作无结果；后台任务失败无任何 UI 痕迹；停止收尾被迟到回调打乱。 |

补充约定：

- **命令向下、事件向上**。上层对下层发命令（`start`、`search`、
  `generate`），下层以事件/返回值报告结果；下层不回调上层的
  具体类型。现状的回调闭包（如 `HotKeyManager.onPressed`）是可接受的
  最小形式，不必为统一而改成总线。
- **组合根只有一个**。所有 Store/服务的创建与接线集中在一处
  （目标形态的 `AppState` 退化为组合根，或独立的
  `AppComposition`）；其余代码拿到的是它真正需要的依赖，
  不是整个组合根。
- **协议只做接缝**。只在「已有两个实现」或「需要测试替身」的
  边界引入协议（现有 `ASREngine`、`KnowledgeSource`，
  待补 `LLMClient`、`RecordingStore` 两处，见 §5）。
  其余具体类型注入即可，不全协议化（§6）。

---

## 2. 按领域能力划边界

### 2.0 总览

七个领域 + 一个组合根。依赖方向自上而下，横向协作经组合根编排
或事件，不直连对方内部状态。

```text
呈现面 Presentation   主窗口 / 字幕浮窗 / 桌宠 / 菜单栏 / 设置 / 向导
        │ 命令 ↓            ↑ 只读状态（各自观察所属 Store）
        ▼
领域 Store            SessionStore      LibraryStore     IntelligenceStore
（状态所有权层）       （会话+采集编排）  （资料库+回放）   （翻译/纪要/洞察/QA/Scout）
        │                   │                  │
        ▼                   ▼                  ▼
能力服务              转写管线           RecordingStore    LLMClient（唯一传输）
                      ASREngine/         （文件即数据）     连接器 Connectors
                      PartialCommit/                       KnowledgeSource×N
                      声纹跟踪
        │
        ▼
平台层 Platform       权限 / 热键 / 更新 / 引擎安装 / 密钥 / 设置持久化
```

共享内核只有 `Models.swift` 的值类型（`Recording`、`Segment`、
`Insight`、`QAEntry`、`Track`、`RecordingKind` 等）：纯数据、
无行为依赖，任何领域可引用；它不引用任何领域。

以下每节统一写：职责、拥有的状态、对外命令与事件、依赖谁/不依赖谁、
现状对应文件、现状与目标的差距。命令/事件名为目标语义，
与现状同名者已注明。

### 2.1 会话与采集（Session & Capture）

- **职责**：一次录制会话的完整生命周期——准备、采集（系统声/麦克风
  双轨）、暂停/恢复、停止收尾、落盘交接。会议与速记同一管线，
  `kind` 参数化采哪几路、是否实时翻译、是否出浮窗。
  媒体导入是「无采集的会话」：文件解码后走同一转写管线入资料库，
  不另建管线（但其 `kind` 语义需修正，见差距）。
- **拥有的状态**：会话状态机（§4）、当前 `SessionID`/`Recording`、
  实时 `segments` 与 `partialSegments`、电平/计时
  （`LiveMeterState` 的隔离方式保留）、耳语 Copilot 的输入路由模式。
- **对外命令**：`start(kind:)`、`pause()`、`resume()`、
  `stop()`（异步收尾，§4）、`toggle(kind:)`、
  `importMedia(from:)`。
- **对外事件**：`sessionStarted`、`transcriptCommitted`、
  `sessionFinished`（现状 `ResonaEvent` 已有此三者，目标是补齐
  `SessionID` 归属与失败事件 `sessionFailed`）。
- **依赖**：转写管线（喂 PCM、收 segment）、资料库（创建/保存
  Recording）、平台层（权限、热键触发）、设置（采哪几路）。
- **不依赖**：呈现面（浮窗/桌宠只观察它）、智能层内部实现
  （翻译/纪要是订阅者，不是会话的组成部分）、连接器。
- **现状对应**：`AppState.swift` 的 Session 段（`start`/`stop`/
  `pause`/`append`/`appendPartial` 等）、`Capture.swift`
  （`MicrophoneRecorder`/`SystemTapRecorder`/`M4AAudioWriter`/
  `PCM16Converter`）、`MediaImportService.swift`
  （`extension AppState`）、`LiveMeterState`。
- **差距**：
  - 会话状态与资料库/洞察/向导状态同居 `AppState`，76 个
    `@Published` 无所有权划分；目标是独立 `SessionStore`，
    它可以长期作为会话编排者存在，不必再细拆。
  - `stop()` 同步落盘与引擎异步 final segment 竞态（P0-2）；
    目标语义见 §4，**第一阶段目标，未实现**。
  - 耳语 Copilot 开启时麦克风 partial/final 被整体 divert、
    不入逐字稿且无超时（P0-3）；目标是输入路由为显式模式：
    耳语段落仍入逐字稿并打标，或超时自动退出 + 常驻提示，
    二选一由 P0 修复时定，蓝图只要求「不静默吞」。
  - 录制中麦克风设备变化无监听、拔耳机后静默无声（P1-6）；
    目标是采集层监听设备变化并以事件上报会话，界面明示。
  - 媒体导入 `kind` 冒充 `.meeting`（P2-13）；目标是导入记录
    有可辨识的来源标记（新增 `kind` case 或来源字段，
    须满足 §6 数据兼容：旧数据解码不受影响）。

### 2.2 转写管线（Transcription Pipeline）

- **职责**：PCM 帧 → VAD 断句 → ASR → partial/final segment 的
  纯管线；含 partial 提前提交判定、识别纠正术语表、说话人
  声纹提取与会话内聚类。输入是音频帧与轨道标识，输出是
  带归属的 segment 流；不知道 UI、不知道资料库、不知道 LLM。
- **拥有的状态**：引擎实例与加载状态、每轨 partial 提交跟踪
  （`PartialCommitTracker`）、会话内说话人聚类
  （`SessionSpeakerTracker`）、待排空的回调队列。
- **对外命令**：`start(settings:)`、`feed(track:pcm16:)`、
  `waitUntilIdle()`、`stop()`（现状 `ASREngine` 协议即此形状，
  保留）。
- **对外事件**：partial segment、final segment、引擎错误；
  目标是每条都带 `SessionID` + `Track`（§4.3）。
- **依赖**：平台层（模型文件路径、原生库加载）、设置
  （引擎模式/语言提示/模型族）。
- **不依赖**：会话状态机（只被喂帧、只产 segment）、呈现面、
  智能层、连接器。
- **现状对应**：`ASREngine.swift`（协议 + 工厂 + 术语表）、
  `NativeASREngine.swift`（sherpa-onnx C shim）、
  `ASRSidecar.swift`（Python worker 帧协议）、
  `TranscriptHelper.swift`（`TranscriptSplitter` +
  `PartialCommitTracker`）、`VoiceprintService.swift`
  （`SessionSpeakerTracker` 部分）。
- **差距**：
  - 中文长句提前提交后拼空格导致前缀匹配失败、首句反复 commit
    并持久化（P0-1，`TranscriptHelper.swift:130-175`）；
    目标是提交判定基于字符偏移/句子计数，不依赖空格分隔假设，
    并有特征测试锁定（§5.2）。
  - segment 回调无会话归属，迟到回调可串到下一条记录（P0-2
    的一半）；目标见 §4.3。
  - 声纹档案（`VoiceprintStore`，跨会话持久）与会话内聚类
    （`SessionSpeakerTracker`，单会话）同文件；目标是前者归
    资料库侧的档案管理、后者留管线，接口为「给 segment 标注
    speaker」，不互相持有对方状态。
  - 逐字高亮是字符权重估算而非词级时间戳（P2-11）；管线若
    未来产出词级时间戳，segment 模型以可选字段扩展，
    不改现有字段语义。

### 2.3 资料库（Library）

- **职责**：录制记录的本地存储与检索——列表、筛选、搜索、详情
  加载、收藏/重命名/删除、占用统计、回放、导出原语。
  文件即数据：一条记录一个文件夹（JSON + Markdown + 音频），
  双读兼容 v0.3 `meetings/` 旧目录（§6）。
- **拥有的状态**：记录列表与筛选/搜索词、当前选中记录及其
  segments/insights/QA/纪要、回放状态（`PlaybackController`）、
  搜索索引、声纹档案（跨会话部分）。
- **对外命令**：`refresh()`、`select(id:)`、`toggleFavorite`、
  `rename`、`delete`、`export(...)`（目标形态见 §3.3）、
  回放 `play/pause/seek`。
- **对外事件**：记录新增/更新/删除（供首页概览、Scout 历史源
  失效缓存等订阅；现状靠 `refreshLibrary()` 全量重读，
  目标是事件驱动的增量刷新，但全量重读可保留为兜底）。
- **依赖**：`RecordingStore`（文件读写）、共享内核模型。
- **不依赖**：会话（会话落盘后资料库才看见；实时会话的
  segments 不经资料库）、智能层（洞察产物以文件形式交接：
  `insight.json`、纪要 Markdown、QA 记录）、呈现面。
- **现状对应**：`RecordingStore.swift`、`PlaybackController.swift`、
  `AppState.swift` 的 Library 段（`refreshLibrary`、选中态、
  导出、搜索索引）、`VoiceprintService.swift` 的
  `VoiceprintStore` 部分。
- **差距**：
  - 列表/选中/搜索/导出状态在 `AppState`，与会话状态互相
    触发刷新；目标是独立 `LibraryStore`，视图直接观察它。
  - 导出只有 Markdown/音频两条硬编码路径写在 `AppState`
    （含保存面板交互）；目标是导出目标注册制（§3.3），
    资料库只提供记录快照，不认识具体目标。
  - 中文历史检索切词失效、Scout 全量扫描（P1-7）；目标是
    搜索索引有明确的中文分词策略与增量更新，连接器侧
    只查索引不扫全库。
  - 回放双轨同步靠硬纠偏、主轨选择不确定（P2-11）；
    目标是回放时钟单一权威、主轨规则写明并可测。

### 2.4 智能层（Intelligence）

- **职责**：一切「读逐字稿、产文本」的 AI 能力——实时翻译、
  智能纪要、洞察（摘要/待办/标签/关键想法/自动标题）、
  单记录问答、日报/周报、Scout 主动提示与 Copilot 问答。
  共同点：组 prompt → 经 `LLMClient` 调用 → 解析/落盘产物。
  智能层是逐字稿的**消费者**，永远不是录制的**前置条件**：
  LLM 未配置、超时、报错时，录制与转写不受影响。
- **拥有的状态**：各任务的运行态/错误态、实时纪要草稿、
  live sprouts、Copilot 对话态、翻译并发队列。
- **对外命令**：`translate(segment:)`、`generateMinutes`、
  `generateInsight`、`ask(question:)`、`generateDigest`、
  `askCopilot`；目标形态统一为 AI 任务注册制（§3.2）。
- **对外事件**：任务完成/失败、sprout 就绪
  （现状 `tentacleInsightReady`）、译文回填。
- **依赖**：`LLMClient`（唯一传输）、连接器（Scout/Copilot
  检索）、资料库（读记录、写产物文件）、设置（模型/目标语言）。
- **不依赖**：采集与 ASR 内部、呈现面（产物以状态/文件交接，
  浮窗与主窗口各自渲染）、会话状态机内部（只订阅
  `transcriptCommitted` 等事件）。
- **现状对应**：`LLMClient.swift`、`TranslationService.swift`、
  `InsightService.swift`、`ScoutTentacle.swift`、
  `AppState.swift` 的洞察/QA/纪要/digest/Copilot 段。
- **差距**：
  - 任务状态散在 `AppState`（`insightRunning`、`qaRunning`、
    `minutesRunning`、`digestRunning`、`copilotThinking`…），
    新增 AI 任务必然再加一组 `@Published` 并改 `Views`；
    目标是任务注册制 + 统一任务状态（§3.2）。
  - 翻译无并发上限、实时纪要全量重发 O(n²)（P1-8）；
    目标是翻译有界并发 + 纪要增量更新（或分段摘要），
    长会成本与延迟有上限，超限降级可见。
  - Scout 弱引用整个 `AppState`、直接写 `liveSprouts` 并
    调用持久化；目标是只拿窄上下文（设置快照、连接器检索、
    产物回调），见 §3.4。
  - `LLMClient` 无协议接缝，智能层不可测；目标是补一处
    协议（§1.2），prompt 组装与解析可离线测。

### 2.5 连接器（Connectors）

- **职责**：把外部知识源变成统一的检索接口——Resona 历史记录、
  Notion、飞书、自定义 HTTP（现状称「MCP / Agent」，实为 HTTP
  桥，非 MCP 协议，命名待正，见 §6）。连接器只做
  「查询 → `SourceHit` 列表」与连接测试，不做合成、不碰 UI。
- **拥有的状态**：无长驻状态；每次查询按设置快照构造源实例。
  凭据不归连接器所有——从设置/钥匙串只读注入。
- **对外命令**：`search(query:limit:)`、`testConnection()`
  （现状 `KnowledgeSource` 协议已有 search，目标是把
  testConnection 也收进协议或描述符，见 §3.1）。
- **对外事件**：无。结果与失败都以返回值报告（目标：失败
  必须可区分，见差距）。
- **依赖**：网络（`URLSession`）、资料库（仅历史源读索引）、
  设置快照（开关与凭据）。
- **不依赖**：智能层（谁调用谁合成）、会话、呈现面。
- **现状对应**：`ConnectorService.swift`（四个
  `KnowledgeSource` 实现 + `ConnectorRegistry`）。
- **差距**：
  - `ConnectorRegistry.activeSources` 硬编码 if 链组装源，
    新连接器必须改此文件并改 `AppSettings`、`Views` 设置页；
    目标是描述符注册制（§3.1）。
  - 失败静默返回空数组，与「查无结果」不可区分（P1-7）；
    目标是结果类型区分 `hits / empty / failed(reason)`，
    Scout/Copilot 界面能明示「某源不可用」。
  - 查询无超时/取消的统一约束；目标是注册表层统一超时，
    单源慢不拖住整组检索（失败隔离）。

### 2.6 呈现面（Presentation Surfaces）

- **职责**：五个呈现面各自只做渲染与手势转发——主窗口
  （资料库/详情/洞察）、字幕浮窗（非激活面板）、桌宠、
  菜单栏、设置/向导。呈现面不拥有业务状态；它拥有的只是
  纯 UI 状态（展开/折叠、滚动位置、窗口几何）。
- **拥有的状态**：窗口位置/尺寸/吸附、浮窗折叠与展开态、
  桌宠悬停/拖拽/菜单态、详情页 tab、重命名草稿等
  （现状多在 `AppState`，目标是下沉到各呈现面自己的
  控制器或 Store 的 UI 分区）。
- **对外命令**：无业务命令；向所属 Store 发命令
  （开始/停止、选中记录、生成洞察…）。
- **对外事件**：无；几何变化等只持久化到设置。
- **依赖**：所属领域 Store 的只读状态 + 命令接口、
  `Theme` 设计令牌、`L10n` 字符串表。
- **不依赖**：服务层内部（不直接调 `RecordingStore`/
  `LLMClient`/连接器）、其他呈现面（浮窗不引用桌宠，
  两者都只观察 SessionStore）。
- **现状对应**：`Views.swift`（MainView/SettingsView/Sidebar/
  Transcript/Home/PlaybackBar/AIInspector/Markdown）、
  `SubtitleOverlay.swift`、`OctopusPet.swift`、
  `OnboardingView.swift`、`ResonaApp.swift`（场景与菜单栏）、
  `Theme.swift`、`L10n.swift`。
- **差距**：
  - 所有视图观察整个 `AppState` + 转发链，任一状态变化
    全树 diff；目标是每视图只观察所属 Store，
    删除 `objectWillChange` 转发（§5 切片出口标准之一）。
  - `OctopusPetController.shared` 单例被 `ResonaApp` 直达；
    目标是组合根持有并注入，与浮窗控制器同等待遇。
  - 浮窗恢复位置不 clamp、内容比窗口宽 16pt、滚动抢夺
    （P1-4/5、P2-10）；目标是几何常量单一定义、恢复时按
    当前屏幕集 clamp、用户回看时不被 partial 拽回。
    这些是呈现面内部问题，不需要动领域层——正是边界
    划清后「变化局部性」的示例。
  - 桌宠透明区挡点击、空闲常驻重绘、双击误停无确认
    （P2-12）；同上，呈现面内解决，停止录制这类业务命令
    须经 SessionStore 且可加确认，不由手势直达。

### 2.7 平台层（Platform）

- **职责**：与 macOS 系统打交道的薄层——权限（麦克风/系统声）、
  全局热键、自动更新、识别引擎安装（venv/模型/原生库下载）、
  密钥存储、偏好持久化。未来 Windows/Intel 路线（旧文档
  已述）只换这一层，领域层不动。
- **拥有的状态**：权限状态、引擎就绪状态与安装进度、
  更新状态机（`UpdateState`）、全部用户偏好
  （`AppSettings`，含钥匙串凭据的读写）。
- **对外命令**：`refreshPermissions()`、`applyHotKeySetting()`、
  `checkForUpdates()`、`installEngine()`、设置读写。
- **对外事件**：热键按下、权限变化、更新可用、安装进度；
  现状以回调 + `@Published` 实现，目标是保持此最小形式，
  不强行上总线。
- **依赖**：系统框架（AVFoundation/Carbon/Keychain/
  UserDefaults）、网络（更新与模型下载）。
- **不依赖**：领域 Store 的内部状态（更新/安装不认识
  会话与资料库）、呈现面（向导/设置页只是它的渲染）。
- **现状对应**：`AppSettings.swift`、`HotKeyManager.swift`、
  `UpdateService.swift`、`SetupService.swift`
  （`extension AppState`）、`AppState.swift` 的权限/向导段。
- **差距**：
  - 安装与向导状态挂在 `AppState` 上；目标是独立
    Setup/Onboarding Store（叶子切片，§5.3）。
  - 更新与模型下载无完整性校验：Release 有 sha256 但
    `UpdateService` 不校验就替换 App，模型/dylib 经镜像
    下载后 dlopen（P1-9）；目标是校验失败即中止并明示，
    这是平台层的失败隔离底线，优先级高于任何拆分。
  - `AppSettings` 是 435 行的偏好总表，所有领域都读它；
    目标不是拆它，而是各领域只读自己需要的设置快照/分区，
    设置变化只通知相关领域（替代全转发）。

### 2.8 组合根与跨领域协作

- 组合根（目标：瘦身后的 `AppState` 或 `AppComposition`）
  只做三件事：创建各 Store/服务、把依赖注入、编排跨领域
  流程（如「会话结束 → 刷新资料库 → 按设置自动生成标题/
  摘要/纪要」）。
- 跨领域协作只允许两种形式：组合根编排（命令序列）、
  事件订阅（`ResonaEventBus`）。禁止 Store 之间互相持有
  引用并直改对方状态；现状 Scout 直改 `AppState` 是
  反例，迁移时消除。
- `ResonaApp` 只持有组合根并把各 Store 分发给呈现面，
  不再直达单例。

### 2.9 感知（Perception）：耳 + 眼，不动手

> Carlton 拍板（2026-12-24）：Resona 是耳 + 眼、**不动手**——
> 静静听、静静看、然后发芽。不做 computer-use 操作代理，
> 不替用户点击/输入，不自动发送任何消息。参考 Tako 的窗口
> 吸附交互，只借「吸附绑定」这一件事，不借它的操作能力。
> 本节是第二曲线的领域定义；`feat/window-attach-prototype`
> 是 prototype-first 的手感验证片，不是完整感知系统。

**模型：四件事，各归其主。**

| 部件 | 是什么 | 归谁 |
|---|---|---|
| 耳 | 音频管线：双轨采集 → 转写 → segment 流 | Session + 转写管线（§2.1/§2.2，不变） |
| 眼 | 窗口画面：吸附窗口的标题/App 身份 + 手动一帧 OCR 文字 | 感知领域（本节新增 `PerceptionStore` + `PerceptionCore` 纯逻辑） |
| 记忆 | 记录与产物：逐字稿、纪要、洞察、来源上下文、画面文字 | 资料库（§2.3）；新字段可选、旧版兼容（§6） |
| 发芽 | 读耳+眼的产物、长出纪要/洞察/待办/提示 | 智能层（§2.4）；感知只供上下文，不自己合成 |

**吸附 = 注意力指向 + 上下文绑定。** 把章鱼桌宠拖到某个窗口
边缘吸附，是用户用手势说「我在看这个，你也看着这个」：

- 吸附即绑定：目标窗口的 App 名 + 窗口标题成为当前上下文，
  经组合根接缝进入 Session（录制来源落盘）与 Intelligence
  （纪要/洞察上下文），不直达 `AppState` 后门、不绕过 Store。
- 吸附跟随：目标窗口移动/缩放时桌宠贴边跟随；目标关闭、
  最小化或离开当前 Space 时明确摘下、回到自由状态并明示，
  不静默悬空、不假装还在看。
- 随时可摘：拖走即摘，或菜单摘下。默认不吸附、不自动看
  任何窗口；只有显式拖拽才绑定，启动时不恢复吸附。
- 状态明示：吸附时耳机环/气泡显示正在看哪个窗口
  （App · 标题）；看时明示，不看时不装看。

**隐私边界（硬约束，不是设置项）：**

- **只看吸附的那个窗口。** 不扫全屏、不枚举内容、不后台
  轮询其他窗口画面；窗口枚举只用于吸附候选的几何与标题，
  且只在拖拽/吸附期间。
- **本地 OCR。** 画面一帧经 ScreenCaptureKit 截吸附窗口、
  Vision 本地识别；图片不落盘、不出境。OCR 文字是文本，
  随纪要/洞察上下文发给用户已配置的 LLM——这条出境面与
  逐字稿同级，须在触发处明示（见下）。
- **手动触发。** 原型期 OCR 只由用户点「看一眼画面文字」
  触发一帧，不做连续截帧、不做吸附即自动 OCR。将来若做
  周期感知，须另行拍板并重过本节隐私评审。
- **显式授权、优雅降级。** 屏幕录制/辅助功能权限只在用户
  触发相关动作时引导申请，文案中英文；拒绝或未授权时降级
  纯听模式（吸附绑定标题/App 仍可工作、录制不阻塞），
  并明示降级原因，不反复弹窗。
- **不动手。** 感知层没有任何点击、键入、滚动、发送的
  通路；Accessibility 只读窗口标题/几何，不写 AX 属性、
  不执行 AX 动作。这是与 computer-use 代理的根本区别，
  代码评审时按此查。

**数据与接缝：**

- `AttachedWindowContext`（App 名、bundle id、窗口标题、
  吸附时间）以可选字段进 `Recording`，旧记录解码不受影响，
  旧版读新记录忽略未知字段。纪要头部与记录元数据展示
  「来源：App · 标题」。
- OCR 产物 `ScreenTextEntry`（时间、来源、去重清洗后的
  文字）存记录文件夹独立文件 `screen-text.json`，旧版
  读不到也不崩；纪要以「画面文字」段落呈现并标注来源，
  重生成时替换不叠加。去重/清洗是纯逻辑，进核心测试。
- 纯逻辑（吸附几何、窗口匹配归一、OCR 去重、纪要来源/
  画面文字合成）进 `PerceptionCore`（Foundation-only），
  平台调用（CGWindowList / Accessibility / ScreenCaptureKit /
  Vision）隔离在感知服务文件，呈现面只渲染吸附状态。

**微信/聊天吸附：只设计，不实现（本片明确不做）。**

吸附微信/聊天窗口在模型上与会议窗口同构（绑定标题 + 手动
一帧 OCR），但有三件未决事项，解决前不实现、不预埋半成品：

1. **授权粒度**：聊天内容含第三方发言，吸附即看的授权
   应细到「哪个会话」还是「整个 App」？第三方隐私提示
   怎么明示？须 Carlton 拍板。
2. **去重与增量**：聊天画面滚动时一帧 OCR 大面积重复，
   需要按消息粒度去重/排序，而不是整帧文本去重；没有
   可靠去重就不进记忆，避免污染纪要与洞察。
3. **不发送的红线复核**：聊天场景最容易滑向「帮我回一句」，
   吸附聊天前须再次确认不动手边界在产品文案与代码通路上
   都成立（无发送入口、无输入框定位）。

同理，浏览器/文档吸附只借同一绑定模型；任何「看完自动
操作」的诉求都先回本节评审，不在功能片里顺手加。

---

## 3. 扩展点：不改中心文件地接入

总规则：**新增能力 = 新增文件 + 在注册表加一行（+ 必要的
L10n 文案）**。若一次接入必须改 `AppState`/`Views` 的
switch 或 if 链，说明注册机制缺位，先补机制再接入。
注册表集中在一处（目标：`Composition/Registries.swift`
一类文件），由组合根在启动时组装；设置页按描述符
**通用渲染**开关/字段，不为每个新能力手写设置 UI。

以下协议草图为目标设计示意，非现状代码。

### 3.1 新连接器

现状接缝已对：实现 `KnowledgeSource`。缺的是注册与失败语义。

```swift
// 目标示意
struct ConnectorDescriptor {
    let id: String                 // 稳定标识，设置持久化用
    let displayNameKey: String     // L10n key
    let fields: [SettingField]     // 通用渲染：开关/文本/密钥字段
    let make: (SettingsSnapshot) -> KnowledgeSource?  // 未配置返回 nil
}
```

接入步骤：

1. 新文件实现 `KnowledgeSource`：`search(query:limit:)`
   返回区分失败的结果类型（§2.5 差距），自带超时；
   凭据只从注入的设置快照读，不自己碰钥匙串。
2. 在注册表加一条 `ConnectorDescriptor`（id、文案 key、
   字段声明、工厂闭包）。
3. 补 L10n 中英文案（对齐校验须过）。
4. 不改：`ConnectorRegistry` 组装逻辑（改为遍历注册表）、
   `AppState`、`Views` 设置页（通用渲染）、Scout/Copilot
   （经注册表 `searchAll` 自动获得新源）。

验收：禁用/未配置时源不参与检索；源失败时界面能区分
「无结果」与「源不可用」；单源超时不拖住其余源。

### 3.2 新 AI 任务

现状每个任务在 `InsightService` 加方法、在 `AppState`
加一组运行态、在 `Views` 加卡片。目标是任务描述符：

```swift
// 目标示意
struct AITaskDescriptor {
    let id: String
    let titleKey: String
    let scope: Scope               // .liveSession / .recording / .library
    let run: (AITaskContext) async throws -> AITaskOutput
    // AITaskContext 只提供：逐字稿快照、LLMClient、连接器检索、
    // 产物落盘口；不提供 AppState
}
```

接入步骤：

1. 新文件写任务：组 prompt、调 `context.llm`、解析、
   产物经 `context` 落盘（新产物文件类型须满足 §6 兼容：
   旧版本读不到它也不崩）。
2. 注册表加一条描述符，声明作用域与触发方式
   （手动 / 停止后自动 / 实时订阅）。
3. 统一任务状态（idle/running/failed/done）由智能层
   Store 按 id 管理，呈现面按描述符通用渲染入口与状态；
   需要专属卡片 UI 时，卡片文件随任务文件同目录新增，
   不改 `Views` 中心文件。
4. 不改：`LLMClient`（除非新传输协议）、会话、资料库
   内部。

验收：LLM 未配置/失败时任务明示失败且不影响录制；
任务可取消；长逐字稿有截断/分段策略，不无界全量重发。

### 3.3 新导出目标

现状导出是 `AppState.exportMarkdown/exportAudio` 两条
硬编码路径。目标是导出器注册制，资料库只交快照：

```swift
// 目标示意
struct ExportTargetDescriptor {
    let id: String
    let titleKey: String
    let export: (RecordingSnapshot) async throws -> ExportResult
    // RecordingSnapshot = Recording + segments + insight? + 音频 URL?
}
```

接入步骤：

1. 新文件实现导出（如飞书文档、Obsidian、纯文本、SRT）：
   只读快照，写目标端；需要凭据的走设置快照 + 钥匙串。
2. 注册表加一条描述符；导出菜单按注册表通用渲染。
3. 保存面板/分享交互由呈现面统一处理，导出器不碰
   AppKit 面板（需要文件路径的目标由呈现面传入）。
4. 不改：`RecordingStore`（`markdown(...)` 保留为
   导出原语之一）、`AppState`、详情页结构。

验收：导出失败明示原因且不改动源记录；大记录导出
不阻塞 UI（异步 + 进度或至少可取消）。

### 3.4 新 tentacle 与生命周期

tentacle 是订阅领域事件的独立能力模块（Scout 是第一个，
声纹标注、桌宠动画、未来的周报触发都属此类）。
现状 `ResonaTentacle` 协议 + `ResonaEventBus` 是对的
起点，生命周期语义待补齐：

**注册**

- 组合根在启动时按注册表创建并注册；tentacle 只拿到
  窄上下文（它声明需要的：设置快照、连接器检索、
  产物回调、LLM 客户端），**不拿 `AppState`**。
- 同 id 重复注册是编程错误：目标是断言/日志明示，
  不再静默保留第一个（P2-13 的 Scout 双实例由此消除；
  Scout 全程只建一次）。
- 注册表声明每个 tentacle 的启用条件（设置开关、
  仅会议、需 LLM 已配置等），由总线在分发前过滤，
  tentacle 内部不再自查全局状态。

**注销与启停**

- 总线提供 `unregister(id:)`，且只弱引用 tentacle
  （所有权在组合根）；设置中关闭某能力 = 注销或停用，
  其进行中的异步任务被取消。
- tentacle 必须能处理「会话中途被停用」：不持有
  会话内部引用，产物回调在注销后自动失效。

**失败隔离**

- `handle(event:)` 同步部分只做轻量判定，重活进
  tentacle 自己的异步任务；总线分发不被单个 tentacle
  阻塞。
- tentacle 抛错/超时只影响自己：总线捕获并记录，
  必要时以非打扰方式明示（如 sprout 区一条失败提示），
  绝不中断录制、转写、落盘。
- 背压：高频事件（`transcriptCommitted`）下 tentacle
  自行节流（现状 Scout 的时间窗 + 信号词判定是合格
  示例）；总线不保证逐条投递给慢消费者时，须在
  协议注释写明，tentacle 按「可能合并」设计。
- 顺序：tentacle 之间不保证执行顺序；有顺序依赖的
  能力应合并为一个 tentacle 或经组合根编排，
  不许靠注册次序耦合。

接入步骤：新文件实现 `ResonaTentacle` + 注册表一行
（id、启用条件、上下文需求）+ L10n 文案（如有 UI）。
不改：会话、总线分发逻辑、`AppState`、`Views`。

### 3.5 新记录类型与新呈现面（附带约定）

- 新 `RecordingKind`（访谈、播客…）：在会话层声明
  采集轨与后处理分发，资料库/呈现面按 kind 描述符
  通用渲染；旧数据解码默认 `.meeting` 的兼容不变。
- 新呈现面（如灵动岛式小窗）：只观察所属 Store，
  由组合根创建并注入；不新增单例、不直达服务层。

---

## 4. 会话生命周期目标语义

> 本节是**第一阶段目标**。已实现子集：ASR partial/final/error 回调带 SessionID 并校验归属（电平、翻译回填未带）、
> `stop()` 进入 `stopping` 后等引擎 flush 完成与回调排空（4 秒超时）
> 再落盘发布、媒体导入同法替代固定 sleep。未实现：`preparing`/
> `finalizing` 独立状态、事件带 SessionID、翻译/声纹回填归属校验。
> 现状 `SessionState` 仍为 `idle / starting / recording / paused /
> stopping / error(String)`。

### 4.1 SessionID

- 每次会话在采集开始时生成 `SessionID`，全程不变。
  第一阶段实现为独立 `UUID`（不落盘、不改磁盘格式）；
  目标形态可与 `Recording.id` 统一，届时再定。
- 所有异步回调（ASR partial/final、翻译回填、声纹标注、
  电平、引擎错误）必须携带 `SessionID`；无归属的回调
  视为缺陷，不进入状态。
- 事件（`sessionStarted/transcriptCommitted/
  sessionFinished/sessionFailed`）一律带 `SessionID`，
  tentacle 据此丢弃过期会话的事件。

### 4.2 状态机

```text
idle ──start──▶ preparing ──就绪──▶ recording ⇄ paused
                  │                    │            │
                  │失败回滚            └────stop────┘
                  ▼                         ▼
                idle                     stopping ──▶ finalizing ──▶ idle
                                              （排空回调）  （落盘+交接）
```

| 状态 | 语义 | 允许的命令 |
|---|---|---|
| `idle` | 无会话；可开始新会话或导入媒体。 | `start`、`importMedia` |
| `preparing` | 建记录目录、开采集轨、启 ASR 引擎；任一步失败回滚已开资源并回 `idle`，错误明示，不留半开会话。 | 无（不可暂停/停止排队冒充成功；用户取消则走回滚） |
| `recording` | 采集中，segment 实时入列。 | `pause`、`stop` |
| `paused` | 采集暂停（目标语义：不喂 ASR、不写音频轨，计时冻结）；恢复后同一 `SessionID` 继续，时间轴连续性规则写明并可测。 | `resume`、`stop` |
| `stopping` | 已停采集与喂帧，正在排空引擎回调（等 final segment 到齐或超时，§4.4）。界面明示「收尾中」，不可开始新会话。 | 无（重复 `stop` 幂等，无副作用） |
| `finalizing` | 回调已排空，落盘（segments/Markdown/元数据）、发 `sessionFinished`、触发停止后自动任务（标题/摘要/纪要，按设置）。 | 无 |

- `error` 不是常驻状态：失败以「回滚到 `idle` + 错误
  明示」表达；录制中途的致命错误（设备丢失、引擎崩溃）
  走 `stopping → finalizing` 的抢救落盘路径，已录部分
  不丢，再回 `idle` 并明示。
- 状态转移只发生在 SessionStore 一处；呈现面只读
  状态渲染（菜单栏/浮窗/桌宠据此禁用按钮），不自行
  推断「是否在录」。

### 4.3 迟到事件归属

回调到达时按 `SessionID` 与当前状态分类处理，不猜测：

| 情形 | 处理 |
|---|---|
| 属当前会话且 `recording/paused` | 正常入列（partial 只显示不落盘，final 入列并触发翻译/事件）。 |
| 属当前会话且 `stopping` | final segment 入列（这正是排空要等的尾句）；partial 仍走提交游标（稳定句可提前提交），预览随收尾清除。 |
| 属当前会话且 `finalizing/idle` | 已过排空截止：丢弃并记日志计数，不回写已落盘记录，不刷新 UI。 |
| 属旧会话（ID 不符） | 一律丢弃并记日志；**绝不串入新会话**（P0-2 的核心防线）。 |
| 翻译/声纹等后处理回填 | 按 `SessionID + segmentID` 定位；记录已落盘则走资料库更新路径或丢弃，规则在实现时二选一写明，不允许「有时刷新有时不」。 |

### 4.4 停止收尾与超时兜底

1. `stop()` 是异步收尾：停采集 → 停喂帧 → 通知引擎
   排空（`waitUntilIdle` 语义）→ 收齐 final segment →
   落盘 → 发事件 → 回 `idle`。调用方不假设同步完成。
2. **排空有截止时间**（实现时定值，建议秒级）：超时
   未到齐的尾句按 §4.3 丢弃并记日志，收尾照常完成；
   不允许无限等待把界面卡在 `stopping`。
3. 媒体导入同理：以引擎排空信号判定完成，
   不用固定 `sleep` 猜测（现状 150ms 等待一并消除）。
4. 收尾期间应用退出：已落盘部分完整，未落盘的
   partial 不伪装成记录；下次启动的空记录清理
   （现状 `pruneEmptyInterruptedRecordings`）保留。
5. 验收场景（特征测试 + 真机各一份）：停止瞬间
   说最后一句不丢；停止后立刻开始新会话，旧尾句
   不串入；引擎不回调时收尾在截止时间内完成。

---

## 5. 垂直切片迁移顺序

### 5.1 总顺序

```text
阶段0 核心 P0 稳定化（架构方式修，不顺手拆分）
  → 阶段1 最小特征测试（安全网，先于任何 Store 拆分）
  → 阶段2 样板切片（一个叶子功能走通模板并验收）
  → 阶段3 叶子切片逐个复制模板（Setup/Onboarding、Library、
        Intelligence/Connectors、呈现面解耦）
  → 阶段4 Session 切片最后（会话+转写管线）
  → 阶段5 多 target（最后，前置条件见 §5.5）
  → 阶段6 文档收尾（ARCHITECTURE.md/README 与实现对齐）
```

每阶段独立可交付、独立可回滚；不设「大重构分支」
长期悬空。P1/P2 体验修复（浮窗几何、桌宠、翻译并发等）
按所属领域穿插在对应切片前后，不等全迁移完。

### 5.2 最小特征测试的位置

特征测试（characterization tests）锁的是**现状行为**，
不是理想行为，位置在 P0 修复之后、Store 拆分之前：

- P0 修复自带回归用例：第一批已落地为纯逻辑测试
  （`Tests/CoreTests` + `scripts/run_core_tests.sh`，CI 已接入），
  覆盖转写提交游标（含修订拆/并/插入）与会话收尾判定规则；
  停止尾句不丢不串、耳语不吞稿的集成行为靠真机冒烟验收
  （见交付说明），尚无自动化集成用例。
- 拆分前补齐四处纯逻辑：`TranscriptHelper` 提交判定、
  声纹向量数学、版本比较（`UpdateService`）、
  `RecordingStore` 旧数据兼容（v0.3 `meetings/` 双读、
  缺字段默认值）。基线无 test target，需新建
  （阶段0/1 的并行工作若已建好，则在此基础上扩充）。
- 之后每个切片：先为该领域补特征测试再动结构；
  切片完成时测试全绿且用例不改（改用例 = 行为变了，
  须单独说明）。
- macOS SwiftUI 部分无法在 Linux VM 编译验证；
  每阶段在 Carlton 的 Mac 或 CI 上编译 + 冒烟
  （启动、录一段、停止、回放、导出）后才算出口。

### 5.3 样板切片与叶子顺序

**样板切片选 Update（自动更新）**：它已有独立
`UpdateService: ObservableObject`，状态自包含，
却仍经 `AppState` 转发 `objectWillChange` 并在
`Views` 里渲染——麻雀虽小，五脏俱全（状态所有权、
观察方式、设置交互、平台失败隔离），且不碰录制数据，
风险最低。样板要验证的模板动作：

1. 盘点该领域的状态/命令/事件，写进切片说明；
2. 补特征测试（版本比较、状态机转移）；
3. Store 独立持有状态，视图直接观察 Store，
   删除对应的 `objectWillChange` 转发；
4. 组合根负责创建与注入，`AppState` 只留一行持有；
5. 编译 + 冒烟 + 行为对照（更新检查/跳过版本/
   完整性校验失败明示，P1-9 在此切片一并落地）。

样板验收通过后，模板冻结，后续切片照抄动作清单，
不再逐个发明拆法。叶子顺序（审计建议，蓝图确认）：

| 顺序 | 切片 | 理由 |
|---|---|---|
| 1（样板） | Update | 已半独立，验证模板，零数据风险。 |
| 2 | Onboarding / Setup | `extension AppState` 之一，状态与会话无关；引擎安装校验（P1-9 另一半）在此。 |
| 3 | Library（含 Playback、导出注册制） | 状态量大但与会话只经落盘交接；搜索索引中文分词（P1-7）在此。 |
| 4 | Intelligence + Connectors + Scout | 任务/连接器注册制（§3.1/3.2）、Scout 去 `AppState` 直达、翻译并发与纪要增量（P1-8）；依赖 Library 的记录快照接口，故在其后。 |
| 5 | 呈现面解耦 | 浮窗/桌宠/主窗口改观察各 Store、去桌宠单例、几何与滚动问题（P1-4/5、P2-10/12）随切片修；`Views.swift` 按呈现面分文件是此切片的副产品，不是目标本身。 |
| 6（最后） | Session + 转写管线 | 风险最高、与 P0 竞态面重叠；等其余领域都已离开 `AppState`，会话编排者自然显形。`SessionStore` 可长期保留为编排者，不必再细拆。 |

纯拆文件（同 target 按 `Features/{Session,Library,
Insight,Settings,Onboarding,Overlay,Pet,Connectors} +
Core + Services` 分目录）只在某切片需要时作为其
第一步机械动作执行，不单独成阶段、不改逻辑。

### 5.4 每阶段出口标准

通用出口（每切片都查）：

- [ ] 特征测试全绿，用例未改（或改动有单独说明）；
- [ ] Mac/CI 编译通过 + 冒烟清单过（启动/录制/停止/
      回放/导出/设置切换）；
- [ ] 该领域状态只有一个所有者，`AppState` 中对应
      `@Published` 与转发链已删净（grep 可查）；
- [ ] 视图只观察所属 Store，不再经 `AppState` 中转；
- [ ] 新增能力走注册表（§3），未往中心文件加分支；
- [ ] 失败路径明示（不静默返回空/吞错）。

阶段专属出口：

- **阶段0（P0）**：三件套各有回归用例或真机复现
  记录；会话收尾符合 §4 语义（或明确标注未达项）；
  未顺手做结构拆分。
- **阶段1（特征测试）**：test target 建成，四处纯逻辑
  用例入仓，CI/Mac 可一键跑。
- **阶段2（样板）**：模板动作清单冻结成文；
  Carlton 验收样板体验无回归。
- **阶段3（叶子切片）**：每切片满足通用出口；
  `extension AppState` 三处随所属切片消除。
- **阶段4（Session）**：`AppState` 只剩组合根职责；
  §4 状态机与迟到事件规则有测试覆盖；
  `OctopusPetController.shared` 已消除（或在阶段3
  呈现面切片提前消除）。
- **阶段5（多 target）**：见 §5.5 前置条件全满足，
  且拆分后构建脚本/DMG/更新链路冒烟通过。
- **阶段6（文档）**：`ARCHITECTURE.md` 与 README
  与实现对齐（功能清单、隐私段、MCP 命名、Mermaid
  实为步骤卡片等审计差距逐项关闭）。

### 5.5 多 target 最后与前置条件

多 target（设想：`ResonaCore` 无 AppKit/SwiftUI 的
模型+管线纯逻辑 / `ResonaServices` / App 本体）的
收益是编译速度与边界强制，代价是资源路径、C shim
（`CSherpa`）、Info.plist 嵌入、构建/DMG 脚本都要动。
**前置条件（全满足才启动）**：

1. 阶段3/4 完成，领域边界已在单 target 内稳定
   至少两个切片周期无反复；
2. 依赖方向可机械检查：Core 候选文件不 import
   AppKit/SwiftUI，循环依赖为零；
3. 特征测试覆盖 Core 候选模块，拆分后测试随模块走；
4. 资源（L10n、术语表、图标）与 `Vendor/` 原生库
   的打包路径有清单，`build_app.sh`/`make_dmg.sh`
   改造有冒烟方案；
5. 可见性（internal/public）逐模块有意声明，
   不是全 public 图省事。

不满足时，单 target + 目录边界就是正确形态，
不为「看起来专业」提前拆 target。

---

## 6. 明确不做什么

- **不强拆**：不以行数立项；大而内聚的文件（如
  L10n 数据表）只按域分文件，不重构。
- **不全协议化**：协议只出现在 §1.2 的接缝处
  （已有 `ASREngine`/`KnowledgeSource`，待补
  `LLMClient`/`RecordingStore`）；其余具体类型注入。
  不为每个服务造 protocol + mock + 工厂三件套。
- **不大重写**：不换 UI 框架、不换存储引擎
  （JSON 文件即数据保留；SQLite 索引至多是
  `RecordingStore` 内部实现，公开接口不变）、
  不重写 ASR 管线。每切片行为不变、独立回滚。
- **数据格式兼容**：`recordings/` 与 v0.3
  `meetings/` 双读不迁移、不改名；新字段一律可选
  带默认值（`kind`、`isFavorite` 的既有做法）；
  新产物文件旧版本读不到也不崩；用户数据在升级时
  零移动。任何破坏兼容的变更须单独决策，不混在
  重构切片里。
- **本地优先与隐私边界**：
  - 音频永不发给 LLM；发出的只有逐字稿文本，
    且仅在用户配置了 LLM 服务后、由具体功能触发。
  - 各功能的数据出境面须可枚举：实时翻译（逐句
    文本）、纪要/洞察/问答/日报周报（逐字稿全文或
    节选）、Scout/Copilot（最近数句 + 连接器检索
    片段）、连接器查询（关键词发往 Notion/飞书/
    自定义端点；历史源为本地检索，但命中片段会
    随 Scout/Copilot 上下文发给 LLM）；感知（§2.9）新增：
    吸附窗口的 App/标题与手动一帧的本地 OCR 文字随纪要/
    洞察上下文发给 LLM，画面图片本身不落盘、不出境。
  - **待办（明示问题）**：Scout 与历史源现状默认
    开启（`proactiveScoutEnabled`、
    `historySourceEnabled` 默认 `true`），且 README
    隐私段与之不符。目标是首次启用前明示「会把
    最近对话与检索片段发给已配置的 LLM」并取得
    确认，或改默认关——二选一由 Carlton 决策，
    在决策前此项作为已知差距挂账，不假装已解决。
  - 密钥只进钥匙串；日志与导出不带凭据；
    自定义连接器端点由用户填写，界面明示数据
    将发往该端点。
- **不虚报能力**：自定义 HTTP 连接器不称 MCP
  （除非真实现 MCP 协议）；Mermaid 现状是解析成
  步骤卡片，不称真渲染；逐字高亮是估算，不称
  精准。命名与文档在阶段6统一对齐，此前新代码
  不扩大虚报面。

---

## 附录 A：现状文件 → 目标领域映射

| 现状文件 | 行数 | 目标领域 | 备注 |
|---|---:|---|---|
| `AppState.swift` | 1831 | 组合根 + 各 Store（逐切片迁出） | Session 最后迁 |
| `Views.swift` | 4219 | 呈现面（按面分文件） | 含一处 `extension AppState` |
| `SubtitleOverlay.swift` | 1058 | 呈现面·浮窗 | 几何常量收敛 |
| `OnboardingView.swift` | 942 | 呈现面·向导 | 状态归 Setup Store |
| `L10n.swift` | 847 | 呈现面基础设施 | 数据表，按域分文件即可 |
| `OctopusPet.swift` | 691 | 呈现面·桌宠 | 去单例 |
| `Theme.swift` | 689 | 呈现面基础设施 | 设计令牌，保留 |
| `Capture.swift` | 623 | 会话与采集 | 设备变化监听待补 |
| `SetupService.swift` | 463 | 平台层·引擎安装 | `extension AppState` 待消除 |
| `UpdateService.swift` | 453 | 平台层·更新 | 样板切片；补完整性校验 |
| `AppSettings.swift` | 435 | 平台层·偏好/密钥 | 各领域读设置分区 |
| `ConnectorService.swift` | 421 | 连接器 | 注册制 + 失败语义 |
| `MediaImportService.swift` | 394 | 会话与采集（导入） | `extension AppState` 待消除 |
| `RecordingStore.swift` | 326 | 资料库 | 待补协议接缝 |
| `TranscriptHelper.swift` | 296 | 转写管线 | P0-1 所在 |
| `Models.swift` | 241 | 共享内核 | 纯值类型，保留 |
| `VoiceprintService.swift` | 233 | 管线（聚类）+ 资料库（档案） | 两部分分开 |
| `PlaybackController.swift` | 214 | 资料库·回放 | 单一时钟权威 |
| `InsightService.swift` | 205 | 智能层 | 任务注册制后拆分 |
| `ScoutTentacle.swift` | 170 | 智能层·tentacle | 去 `AppState` 直达 |
| `NativeASREngine.swift` | 173 | 转写管线 | 协议实现，保留 |
| `ASRSidecar.swift` | 151 | 转写管线 | 协议实现，保留 |
| `LLMClient.swift` | 127 | 智能层·唯一传输 | 待补协议接缝 |
| `ASREngine.swift` | 115 | 转写管线 | 协议 + 工厂 + 术语表 |
| `TranslationService.swift` | 76 | 智能层 | 有界并发待补 |
| `ResonaApp.swift` | 76 | 组合根装配 + 菜单栏 | 去单例直达 |
| `HotKeyManager.swift` | 57 | 平台层·热键 | 保留 |
| `EventBus.swift` | 38 | 跨领域事件 | 补注销/弱引用/失败隔离 |
| `SessionLifecycle.swift` | 90 | 会话与采集 | 第一阶段新增：会话归属/收尾排空纯逻辑 |

## 附录 B：切片评审清单（贴在每个迁移 PR 里）

1. 本切片动了哪个领域？状态所有权前后各是谁？
2. 特征测试：新增/沿用哪些用例？行为有无变化？
3. `AppState` 删了哪些 `@Published`/转发/extension？
   （只增不删的切片不合格。）
4. 新能力是否走注册表？中心文件是否零新增分支？
5. 失败路径：本领域失败时用户看见什么？录制主线
   是否不受影响？
6. 数据兼容：旧记录/旧设置读得了吗？新字段可选吗？
7. 隐私：本切片新增了哪条数据出境面？明示了吗？
8. 出口标准（§5.4 通用项）逐项勾选，冒烟记录附上。
