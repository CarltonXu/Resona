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

Resona 源自 Resonance（共鸣）：两根弦同频，谓之知音。它是 macOS 上的本地优先声音工作台——线上会议、网课播客、日常想法与随口一说，都可以本地转写、双语互译，实时沉淀为智能纪要与可追溯的记录。

**第二曲线：耳 + 眼，不动手。** Resona 静静听（双轨音频与逐字稿）、静静看（你把桌宠拖到某个窗口边缘吸附后，它才绑定那个窗口，并持续陪伴感知：节流本地 OCR 那个窗口的画面文字，变化才入纪要上下文），然后发芽（纪要、洞察、待办与提示）。它不替你点击、键入、滚动或发送任何消息，不是 computer-use 操作代理。吸附是通用窗口能力（会议、文档、微信等聊天窗口同理），不做任何 App 的特殊抓取；它只看你吸附的那一个窗口，暂停/摘下立即停。

**本地优先**：音频与逐字稿默认只保存在你的 Mac 上；只有你配置并触发的 AI / 连接器功能，才会把下文逐项列明的文本发往你选择的服务端点。

> 本页按当前源码实现对齐；已发布 DMG 可能落后于源码，某个版本具体包含什么以该版本 Release 说明为准。窗口吸附明确标注为原型。

---

## 核心功能

### 听：采集、转写、回放

- **双轨录制与随口速记**：Core Audio Process Tap 采集系统/会议声音，`AVAudioEngine` 独立采集麦克风，无需虚拟声卡；无麦克风硬件时降级为仅系统声音。主窗口一键双轨录制，或在任意 App 按全局快捷键（默认 `⌥ Space`，可自定义）开启/结束纯麦克风速记，不打断正在进行的录制。会议、速记、导入共用一条管线，`kind` 只决定采哪几路、跑哪种后处理。
- **本地转写**：原生 `sherpa-onnx` C API（Silero VAD 断句 + SenseVoice 中英日韩粤识别，含流式预览），无需 Python（Python sidecar 仅作回退）；也可切换 Whisper 多语言模型（small，约 99 语种）。识别纠正术语表只作用于原文，翻译术语表只作用于译文。
- **AAC 存储与媒体导入**：新录音双轨存为 AAC `.m4a`（旧 `.wav` 仍可回放）；可导入音频/视频文件（m4a、mp3、wav、aac、flac、caf、aiff、mp4、mov、m4v），走同一转写管线入资料库，标记为「导入」而非冒充会议。
- **声纹**：本地声纹模型做会话内说话人聚类，并可登记说话人档案跨会话匹配（档案存本机，可改名/删除）。声纹标注是辅助识别，不保证百分之百准确。
- **实时双语字幕浮窗**：非激活式置顶面板，不抢会议软件焦点；位置记忆、边缘吸附、毛玻璃、可收起为共振波形胶囊。
- **回放定位（如实说明）**：双轨/单轨回放时原文与译文同步高亮推进，点词可跳转、拖拽划词复制。但高亮与点词定位是**字符权重估算**（按字符与标点权重把一句时长摊到文本上），**不是词级时间戳**，不要把它当逐词精准对齐。

### 想：翻译、纪要、洞察、发芽

- **实时翻译**：逐句翻译，有界并发队列（长会不无界堆请求）；目标语言可设自动（中英互译、其他语种转中文）或指定语种。
- **实时智能纪要**：录制中滚动生成结构化 Markdown 纪要（增量更新，不每轮全量重发），结束时完善标题、摘要与最终版；含议题时间点、表格、清单。纪要里的 Mermaid 代码块在 App 内是**解析为横向步骤卡片**展示，**不是 Mermaid 真渲染**（不支持其完整语法与布局）；导出的 Markdown 仍保留原始代码块，可在支持 Mermaid 的工具里渲染。
- **AI 洞察与记录问答**：结构化洞察（摘要/待办/标签/关键想法，多版本历史）、单条记录持久化问答、跨记录日报/周报导出。
- **Scout 发芽 + 耳语 Copilot**：会议中 Scout 后台留意问题与可行动话题，检索已启用数据源后长出简短提示（sprout）；也可打字或「耳语」提问 Copilot。耳语说的话**会完整进入逐字稿**（不静默吞稿），同时作为问题发给 Copilot。Scout 默认开启，隐私细节见下。
- **连接器**：Resona 历史记录（本地索引检索）、Notion、飞书文档、自定义 HTTP 接口，四者统一为检索源；单源失败会明示「源不可用」，不装作查无结果。自定义连接器是普通 HTTP 桥（POST `{"query": "...", "limit": N}`，读 `hits`/`results`），**不是 MCP 协议**，文档与界面均不再称它为 MCP。
- **多协议可插拔 AI**：OpenAI 兼容协议（通义千问 / DeepSeek / OpenAI / 本地 Ollama / 自定义）与 Anthropic Messages 协议（Claude），内置连接测试；所有 AI 功能共用一个 `LLMClient` 传输层。API Key 与连接器密钥存 macOS 钥匙串。

### 看：桌宠与吸附感知原型

- **章鱼桌宠（C 形象）**：靛蓝身体 + 青色发光共振耳机环，耳机环即状态指示（在听/耳语/吸附看/思考）；程序化绘制，无图片精灵。能爬也能反应：goo 软体（身体/腿/吸附丝/伸出的手臂液态融合、弹簧皮肤）、自主爬行与站窗口顶、眼睛追鼠标、摸头与戳一戳反应、拖拽抛掷弹跳撞墙贴住、录音律动、发芽冒芽；表情与闲置小动作齐全（开心弧眼、重眼睑、得意坏笑、心虚口哨、晕眩螺旋、打哈欠伸懒腰、摊成一滩、探头、击掌、涂鸦、伸手够静止的光标被发现会心虚）；吸附时丝先伸出试探、逐根黏住、拉走时逐根绷断留痕，头侧向窗口。透明区点击穿透。**活动程度开关**：安静（只反应不爬）/ 活泼（也会自己爬）；录制中不自主爬行。双击停录需确认，不误停。
- **吸附持续感知**：把桌宠拖到某个窗口边缘松手，即吸附绑定该窗口（App 名 + 窗口标题成为来源上下文；窗口贴屏幕边缘时桌宠趴在窗口内容内侧，外侧有空间时趴外侧；贴边跟随移动/缩放/跨屏；窗口关闭、最小化或离开当前 Space 时明确摘下并提示）。吸附窗口四边有流光边框明示「正在看」，暂停时变暗。吸附期间持续陪伴感知：每约 10 秒本地 OCR（Vision）吸附窗口一帧，画面文字有实质变化才去重入纪要「画面文字」段（带时间戳/来源）与 Scout/Copilot 上下文，发芽基于听+看；菜单可看当前所见摘要、暂停/恢复。关闭持续感知后仍可手动「看一眼」。拖走或菜单随时摘下；默认不吸附、启动不恢复吸附。桌宠可戴圣诞帽（自动/常戴/不戴，菜单与设置切换）。

### 平台

- **模型下载校验**：向导/设置一键下载原生库、SenseVoice 与 Silero VAD，Whisper 与声纹模型按需单独安装（支持镜像加速、速率显示、本地模型导入）。下载资产逐项 pin 了 SHA-256 与字节数，镜像下载同样校验，校验不过即中止并删除、不加载（fail-closed）。本地导入的模型是你显式信任的选择，只做合理性检查（文件齐全/大小下限），无 pin 校验。
- **自动更新校验**：检查 GitHub Release 新版，下载后必须与同名 `.sha256` 资产校验一致才替换 App；缺校验文件、校验含糊或不一致一律中止（fail-closed），不静默替换。
- **中英界面 + 深浅外观**：主窗口、设置、向导、浮窗、菜单栏完整中英（当前各 446 个文案 key，脚本校验对齐），支持跟随系统/浅色/深色。
- **零门槛初始化向导**：检测麦克风硬件、引导系统音频授权、下载模型、测试 AI 连通性。

---

## 系统要求

- **操作系统**：macOS 14.4+（Apple Silicon `arm64` 与 Intel `x86_64` 通用包）
- **磁盘空间**：SenseVoice 模型约 1 GB；再装 Whisper 约 +0.64 GB、声纹模型约 +28 MB、原生库约 +21 MB。只用 SenseVoice 约 1.5 GB 预留足够。
- **可选依赖**：无需本地 Python；原生识别库可随包分发或由向导下载。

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

## 隐私说明

本地优先不是口号，下面逐项列明什么会离开这台 Mac、发给谁。没列的就不发。

- **音频永不出境**：录音、转写、声纹、OCR 都在本机完成；音频文件不发给任何 LLM 或连接器。逐字稿与记录默认只存本机 Application Support。
- **密钥进钥匙串**：LLM API Key、Notion token、飞书 App Secret、自定义连接器 token 只存 macOS 钥匙串，不写 UserDefaults 明文、不进日志与导出。
- **AI 功能（你配置后才有）**：实时翻译发逐句文本；纪要/洞察/问答/日报周报发逐字稿全文或节选；都只发往你配置的 LLM 端点。选本地 Ollama 可全离线。未配置 LLM 时这些功能不可用，录制与转写不受影响。
- **Scout 默认开启（明示，可关）**：会议中 Scout 会把**最近几句逐字稿**、以及从已启用数据源**检索到的片段**，发送到你配置的 AI 服务生成提示；历史记录检索本身只在本机索引进行，但命中的历史片段会随上下文发给 LLM；提炼出的检索关键词会发往你已启用的 Notion/飞书/自定义接口。设置里关闭 Scout 即停止发送逐字稿；关闭历史源只停用历史检索。Copilot（打字/耳语提问）同理：问题 + 最近逐字稿 + 检索片段发往已配置 LLM。耳语内容完整进入逐字稿，不存在「说了但没记」的暗道。
- **连接器数据流**：Notion/飞书/自定义 HTTP 连接器只在 Scout/Copilot 检索或你点连接测试时，把检索关键词（及你的凭据）发往对应服务端点，取回标题与片段；自定义接口的端点由你填写，数据就发往那个端点，请确认它可信。连接器默认除历史源外均关闭，需你逐个启用并填凭据。
- **吸附持续感知**：只看你吸附的那一个窗口，不扫全屏、不看其他窗口画面；窗口枚举只用于拖拽/吸附时的候选几何与标题。吸附期间节流截取该窗口帧做本地 OCR，**图片不落盘、不出境**，只保留清洗去重后的画面文字；流光边框明示正在看，菜单可暂停、拖走/菜单摘下立即停。OCR 文字与吸附来源会存进记录；画面文字是否随纪要/洞察/Scout/Copilot 上下文发往已配置 LLM 由单独设置控制（与 Scout 同级边界，菜单明示当前状态），关掉则只留在本机纪要段。屏幕录制权限只在你显式开启持续感知/点看一眼时引导申请；未授权降级纯听并明示，不反复弹窗，录制不阻塞。辅助功能只读窗口标题/几何，不点击、不键入、不发送；不做微信等任何 App 的特殊抓取。

---

## 架构、测试与术语表

- 当前实现架构（七个领域 + 感知领域、各 Store 所有权、数据格式、隐私边界）见 [ARCHITECTURE.md](ARCHITECTURE.md)；目标蓝图与迁移路线见 [docs/ARCHITECTURE_BLUEPRINT.md](docs/ARCHITECTURE_BLUEPRINT.md)。两者冲突时以代码与蓝图的差距标注为准。
- 核心特征测试（纯逻辑，当前 418 项）：`bash scripts/run_core_tests.sh`；中英对齐：`python3 scripts/check_l10n.py`（当前 446/446）；构建：`swift build`。
- CI 现状如实说明：GitHub 上 `ci.yml` 目前跑 L10n 对齐 + `swift build`；核心测试步骤因 workflow 权限限制**待维护者手动补入**，补入前请本地跑 `run_core_tests.sh`，不要假设 CI 已覆盖。版本 Tag 触发 `release.yml` 构建 Universal DMG + sha256 并发布 Release。
- 识别纠正术语表（[asr/glossary-asr.tsv](asr/glossary-asr.tsv)）与翻译术语表（[asr/glossary-translation.tsv](asr/glossary-translation.tsv)）分开维护，互不污染。

---

## 参与贡献

欢迎提交 Issue 与 Pull Request！开发规范与检查要求请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。提 PR 前请本地跑通核心测试、L10n 对齐与构建（见上；CI 核心测试步骤待手动补入）。

---

## License

[Apache License 2.0](LICENSE) © 2026 Carlton Xu

桌宠的 goo 软体形态、吸附丝、表情与闲置动效、流光监控边框与可切换帽子的设计想法改编自开源项目 [Tako](https://github.com/JoeSangAI/Tako)（JoeSangAI），按其 MIT License 使用，版权与许可全文见 [NOTICE](NOTICE)。
