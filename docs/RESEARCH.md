# Resona 同类软件调研：本地录音 / 转写 / AI 会议 / 语音速记

> 调研日期：2026-12-22。Star 数为 2026-12-21～22 前后公开检索快照，只表示量级、会持续变化，不等于产品质量。MacWhisper 为闭源商业软件，没有可比的 GitHub star，单独列为功能参照。
>
> Resona 定位：macOS 本地优先 AI 声音伙伴——双轨会议录音 + 中英互译字幕 + 日常速记 + AI 洞察，SwiftUI，Apache-2.0，先给同事用、可能开源。
>
> 采纳标准：高频、刚需、与本地优先定位一致、实现成本合理。凡是需要持续监控、云端账号体系、虚拟驱动、跨平台铺开的功能，默认暂缓。

## 1. 结论先行

同类高 star 项目验证了三条刚需主线，Resona 应按这个顺序补齐，而不是堆功能：

1. **听写速记是最高频入口**：Handy 约 43k star，核心只是「快捷键说话 → 本地转写 → 粘贴到光标处」。Resona 的日常速记必须做到同等顺手：全局快捷键、按住说/切换说、结果既进速记库、也可一键粘贴到当前应用。
2. **无 bot 的本地会议记录是第二主线**：Meetily 约 33.6k、anarlog（原 Hyprnote）约 12–13k、Cicada 约 4.8k、HuiYi 约 430 star，共同点都是直接听系统声音 + 麦克风、不进会议当机器人、本地转写、会后纪要。Resona 双轨路线与此一致，且双轨天然区分「我 / 对方」，是相对单轨混录的差异化。
3. **文件转写 + 导出是不可缺的存量需求**：Buzz 约 23.6k、Vibe 约 8.5k、MacWhisper（闭源）都以拖入音视频文件、批量处理、导出字幕/文档立足。只做实时会议、不做文件导入，会丢掉「已有录音回听整理」这一大场景。

一句话取舍：**先把「快捷键速记、双轨会议、文件导入、术语词典、纪要待办、搜索导出」做扎实；持续屏幕录制、同传语音回注、云同步团队版、声纹认人明确不做或暂缓。**

## 2. 项目与 star 量级

| 项目 | Star 量级（2026-12-21～22 快照） | 许可证 / 形态 | 一句话定位 | 来源 |
|---|---:|---|---|---|
| Handy | 约 43k（43,411） | MIT，跨平台桌面 | 完全离线听写：快捷键说话、粘贴到任意输入框 | [GitHub](https://github.com/cjpais/handy) |
| Meetily | 约 33.6k（33,621） | MIT，Win/macOS/Linux | 隐私优先 AI 会议纪要：本地 Whisper/Parakeet、无会议 bot | [GitHub](https://github.com/Zackriya-Solutions/meetily) |
| Buzz | 约 23.6k（23,582～23,588） | MIT，桌面 | 离线转写/翻译音视频文件、YouTube 链接与麦克风 | [GitHub](https://github.com/chidiwilliams/buzz) |
| screenpipe | 约 22.8k（22,831） | source-available（商业使用受限，非纯开源），Rust | 持续录制屏幕+音频、本地可搜索、供 AI agent 调用 | [GitHub](https://github.com/screenpipe/screenpipe) |
| OpenWhispr | 约 13.9k（13,890） | MIT，跨平台桌面 | 听写粘贴 + 会议转写 + 笔记，本地或 BYOK 云模型 | [GitHub](https://github.com/OpenWhispr/openwhispr) |
| anarlog（原 Hyprnote） | 约 12–13k（12,392～12,701，增长快） | MIT（enterprise 目录商业许可），Rust/GPUI | 本地优先 AI 会议笔记本，Granola 的开源替代 | [审计与更名说明](https://www.solosoft.dev/post/anarlog-audit-hyprnote-privacy-defaults-release-posthog/)、[评测](https://andrew.ooo/posts/anarlog-review-local-first-ai-meeting-notes-granola-alternative/) |
| Vibe | 约 8.5k（8,498～8,513） | MIT，跨平台桌面 | 完全离线音视频转写，多格式导出 | [GitHub](https://github.com/thewh1teagle/vibe) |
| VoiceInk | 约 7.4k（7,432） | GPL-3.0，macOS 原生 Swift | 本地听写：全局快捷键、按应用模式、个人词典 | [GitHub](https://gittrend.io/repo/Beingpax/VoiceInk) |
| Whispering（Epicenter） | 约 4.9k（4,861，为 monorepo star，非单 app） | AGPL-3.0，桌面/浏览器 | 自选转写服务商（本地或云端）+ 文本润色变换 | [对比页](https://reveneau.com/open-source/alternatives-to/wispr-flow)、[工具页](https://whipscribe.com/tools/whispering) |
| Cicada 知了 | 约 4.8k（4,814） | Apache-2.0，Swift 起家、多平台 | 任意会议/直播实时双语字幕、同传、AI 纪要 | [GitHub](https://github.com/wquguru/cicada) |
| HuiYi 会译 | 约 430（2026-12-22 核验） | Apache-2.0，Win/Mac/Android | 本地双语字幕、发言人区分、纪要与 Word 导出 | [使用文档](https://queqiaoai.top/docs/tech/huiyi-ai-meeting-assistant-guide.html)、[项目分析](https://stringers.io/github/gh_LingyiChen-AI__huiyi.html) |
| MacWhisper | 闭源，无可比 star | 闭源商业（免费版 + 一次性 Pro） | Mac 文件转写工作台：批量、监视文件夹、听写、会议录制 | [官网](https://www.macwhisper.org/)、[App Store](https://apps.apple.com/sg/app/whisper-transcription/id1668083311?platform=mac) |

补充观察：

- **量级分层很清楚**：听写（Handy 43k）> 会议纪要（Meetily 33.6k）> 文件转写（Buzz 23.6k）> 全能型（OpenWhispr 13.9k、anarlog 12–13k）。功能越聚焦、入口越顺手，star 越高；「什么都做」不是高 star 的原因。
- **中文场景有真实需求但盘子小**：Cicada 建库约一个半月到 4.8k，HuiYi 约 430。两者共同卖点是「不配 key 也能出双语字幕、本地识别、中文办公导出（Word/Markdown）」。Resona 的中英互译正落在这个缝里，但不能指望只靠双语字幕起量，必须叠加速记与纪要的高频场景。
- **本地优先要落到默认设置**：anarlog 的公开审计指出其遥测、崩溃上报、云同步等默认值为开，与「local by default」宣传存在张力。Resona 开源时应把遥测默认关、数据路径可查作为可信度卖点，而不是口号。
- **screenpipe 的 22.8k 不可直接对标**：它是持续屏幕+音频录制供 agent 用的 source-available 产品，商业使用需付费许可，存储占用为每月数 GB 量级。它验证的是「本地可搜索记忆 + MCP/API」的需求，不是「应该持续录屏」。

## 3. 各项目功能要点（查证摘要）

### Handy（约 43k，MIT）
全局快捷键按住录音/切换录音，Silero VAD 过滤静音，本地 Whisper（Small～Large）或 Parakeet V3 转写，结果直接粘贴进当前应用；支持自定义 Whisper 模型、Raycast 集成（历史、词典、切模型/语言）。启示：**单点做到极致顺手**就是最高频刚需。

### Meetily（约 33.6k，MIT）
同时采集麦克风与系统音频、无会议 bot，本地 Whisper/Parakeet 实时转写并支持说话人分离；纪要可用本地 Ollama，也可接 Claude/Groq/OpenRouter/OpenAI 兼容端点；支持导入已有音频再处理。启示：转写本地、纪要可插拔，是已被验证的隐私架构。

### Buzz（约 23.6k，MIT）
转写/翻译音视频文件、YouTube 链接和实时麦克风；多后端（Whisper、faster-whisper、whisper.cpp、Hugging Face 模型）；导出 TXT/SRT/VTT；有说话人识别、监视文件夹与插件。启示：文件入口 + 字幕导出是存量刚需。

### screenpipe（约 22.8k，source-available）
事件驱动持续录屏 + 音频转写 + 无障碍树/OCR，本地 SQLite 全文搜索，通过 MCP/REST API/SDK 把历史交给 agent；说话人识别、自然语言搜索。启示只取两点：**全文搜索**与**本地 MCP/API 读接口**；持续录屏本身不采纳（见第 6 节）。

### OpenWhispr（约 13.9k，MIT）
全局快捷键听写自动粘贴，另有翻译快捷键与 AI 助手快捷键；本地 whisper.cpp/Parakeet 或 BYOK 云端；自定义词典、LLM 清理润色；会议转写与笔记系统。启示：听写、翻译、会议、笔记四入口可以共存，但要分主次，避免界面膨胀。

### anarlog / Hyprnote（约 12–13k，MIT）
不进会议、听设备音频；本地 SQLite 存笔记与逐字稿，录音为本地文件，可导出 Markdown；会中手写粗笔记、会后 AI 合成可编辑纪要；转写与纪要分别可选本地模型（Ollama/LM Studio 等）或 BYOK；自带 CLI + 本地 MCP server 供 Claude Code 等检索会议。启示：**手写要点 + AI 纪要合并**、**本地库可被 agent 检索**，都是低成本高价值。

### Vibe（约 8.5k，MIT）
离线转写音视频文件、麦克风与系统音频，录制时实时预览；Whisper/Parakeet/Nemotron 多模型；导出 SRT/VTT/TXT/HTML/PDF/JSON/DOCX；批量转写、CLI、手机扫码录音回传。启示：导出格式齐全与批量队列是文件型用户的决策项。

### VoiceInk（约 7.4k，GPL-3.0，macOS 原生）
本地模型听写、全局键盘/鼠标快捷键与 push-to-talk、按应用/网址自动切换模式、个人词典、AI 助手模式。启示：macOS 原生体验 + 按场景模式，是 Resona 同为 SwiftUI 可直接借鉴的交互层。

### Whispering（约 4.9k monorepo，AGPL-3.0）
自选转写服务商（本地 Parakeet/Moonshine/whisper.cpp 或任意 OpenAI 兼容端点），转写后可按自写 prompt 做「变换」润色，再粘贴到光标处；重写版把录音/逐字稿/结果都存为普通文件。启示：**prompt 变换**（口语→邮件/周报/工单）与**文件即数据**值得采纳。

### Cicada 知了（约 4.8k，Apache-2.0）
听系统声音出实时双语字幕（自动识别语言、字幕条只在有人说话时出现、鼠标划过变透明）；边听边写结构化纪要（总结、议题、结论、待办、术语表，点结论跳回原话）；按住说话键把译后语音送回会议（同传）；记录本地保存，可导出 Markdown/Word/SRT；会议挂断或长时间静音自动结束。启示：双语字幕交互细节与「结论可溯源到原话」是中文会议场景的标杆。

### HuiYi 会译（约 430，Apache-2.0）
同时听电脑声音与麦克风，SenseVoice/Whisper 本地识别 + CAM++ 声纹分发言人；不配大模型 key 也能出字幕与免费机翻，纪要/整理稿可接 Ollama 或国产大模型；15 个纪要模板、词库按拼音近似纠错人名专名、导出 Word/Markdown/SRT/VTT、WebDAV/S3 同步；文件/链接离线转写并生成去口头语整理稿。启示：**无 key 可用、中文模板、拼音纠错、Word 导出**是打动中文同事的关键细节。

### MacWhisper（闭源，功能参照）
拖拽音视频、批量队列、监视文件夹自动转写、YouTube/媒体链接、会议系统音频录制与自动启停检测、全系统听写、说话人识别与改名/合并、点逐字稿跳到对应音频、全文搜索历史、AI 标题/摘要/待办与自定义 prompt、导出 TXT/MD/CSV/JSON/DOCX/PDF/HTML/SRT/VTT、CLI 与 Notion/Obsidian/webhook 集成。启示：这是「转写工作台」的完整形态，Resona 只取其中高频子集（见第 5 节），不照抄集成清单。

## 4. 功能矩阵

图例：● 明确具备；◐ 部分具备/可选/实验性；— 未查证或不具备（不等于断言没有）。Resona 列为建议目标态，非现状。

| 功能 | Handy | Meetily | Buzz | screenpipe | OpenWhispr | anarlog | Vibe | VoiceInk | Whispering | Cicada | HuiYi | MacWhisper | Resona 目标 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 系统音频+麦克风、无 bot | — | ● | ◐ | ● | ● | ● | ● | — | — | ● | ● | ● | ● |
| 实时转写/字幕 | ◐ | ● | ● | ● | ● | ● | ◐ | ● | ◐ | ● | ● | ● | ● |
| 双语字幕/中英互译 | — | — | ◐ | — | ● | — | ◐ | — | — | ● | ● | ● | ● |
| 全局快捷键听写粘贴 | ● | — | — | — | ● | — | — | ● | ● | — | — | ● | ● |
| 文件导入转写 | — | ● | ● | — | ◐ | — | ● | — | — | — | ● | ● | ● |
| 批量队列/监视文件夹 | — | — | ● | — | — | — | ● | — | — | — | — | ● | ◐ |
| 说话人分离 | — | ● | ● | ● | ● | ◐ | ● | — | — | ◐ | ● | ● | ● |
| AI 纪要/待办 | — | ● | — | ◐ | ● | ● | ● | ◐ | ◐ | ● | ● | ● | ● |
| 自定义词典/术语 | ● | — | — | — | ● | — | — | ● | — | ● | ● | — | ● |
| 全文搜索历史 | ● | ◐ | — | ● | ● | ● | — | ◐ | ◐ | ● | ● | ● | ● |
| 导出 MD/SRT/文档 | — | ◐ | ● | ◐ | ◐ | ● | ● | — | ◐ | ● | ● | ● | ● |
| 本地模型 + BYOK 可插拔 | ● | ● | ● | ● | ● | ● | ● | ● | ● | ◐ | ● | ● | ● |
| 会议自动检测/日历 | — | — | — | — | ● | ◐ | — | — | — | ◐ | — | ● | ◐ |
| CLI / MCP / 本地 API | ◐ | ◐ | — | ● | ◐ | ● | ● | — | — | — | ◐ | ● | ◐ |
| 持续屏幕录制/OCR | — | — | — | ● | — | — | — | — | — | — | — | — | — |
| 同传语音回注会议 | — | — | — | — | — | — | — | — | — | ● | ● | — | — |

读矩阵的方法：纵向看，● 越密的功能越是行业共识（本地模型可插拔、实时转写、纪要、导出）；横向看，没有一个项目全 ●，高 star 项目都是在两三列做到极致。Resona 的目标列刻意保留三个 ◐（批量/监视、会议检测、CLI/MCP）和两个 —（持续录屏、同传回注）。

## 5. 采纳清单（按优先级）

### P0：不做就站不住（先于一切新功能）

| # | 功能 | 理由（证据） | 成本/注意 |
|---|---|---|---|
| P0-1 | 双轨录音可靠性：暂停/继续、崩溃后恢复未完成录音、双路电平、设备切换（耳机拔插）自动续录、长时间静音提示 | 会议类共同底座（Meetily/anarlog/Cicada/HuiYi）；录丢一次，用户永久流失 | 中。先做恢复与设备切换，再谈新功能 |
| P0-2 | 全局快捷键速记：按住说 + 切换说两种模式，结果进速记库，并可一键粘贴到当前应用光标处 | Handy 43k、VoiceInk、OpenWhispr、Whispering 共同验证的最高频入口 | 中。粘贴需辅助功能权限，必须可关、失败时降级为复制到剪贴板 |
| P0-3 | 文件导入转写：拖拽音频/视频进库离线转写，与会议记录同一套逐字稿/纪要/导出 | Buzz 23.6k、Vibe、MacWhisper、HuiYi 的存量场景 | 低–中。复用现有 ASR 管线，先单文件、后队列 |
| P0-4 | 说话人区分基础版：双轨先分「我/对方」，系统轨内再做分离；支持改名、合并、整段改派 | Meetily/Buzz/HuiYi/MacWhisper 均为标配；双轨是 Resona 的先天优势 | 中。先做改名/合并 UI，分离算法可后置优化 |
| P0-5 | 术语词典：人名/产品名/专名表，注入 ASR 提示 + 转写后纠错；手动改错后一键加入词典 | VoiceInk/OpenWhispr/Handy 词典、HuiYi 拼音近似纠错、Cicada 术语表 | 低。中文同事的 HyperBDR 类专名是刚需，收益立竿见影 |
| P0-6 | 纪要结构化：模板（周会/客户会/面试/速记整理）、结论与待办带负责人/截止、每条可点跳回逐字稿原话与时间戳；会中可手写要点并入纪要 | Cicada 结论溯源、anarlog 手写+AI 合并、HuiYi 15 模板 | 中。模板先做 4 个，手写要点一个文本框即可 |
| P0-7 | 本地库全文搜索 + 导出：搜逐字稿/纪要/速记；导出 Markdown/TXT/SRT/VTT/DOCX，双语对照可导出 | screenpipe/anarlog/OpenWhispr 搜索；Buzz/Vibe/MacWhisper 导出 | 低–中。DOCX 对中文办公是硬需求（HuiYi/Cicada 均支持 Word） |
| P0-8 | 数据路径透明：转写、翻译、纪要三条链路分别标示「本地/云端/未启用」；无 key 也能录音、出字幕、存记录、导出；遥测默认关 | HuiYi「不配 key 能用」；anarlog 默认值争议的反面教材；Meetily 本地转写+可插拔纪要 | 低。主要是 UI 与默认值，开源可信度收益大 |
| P0-9 | 模型一键管理：首次启动自动下载推荐模型，标明大小/语言/速度；SenseVoice 与 Whisper 类引擎可切换，VAD 过滤静音 | Handy/Meetily/Vibe 多模型；HuiYi 首次下载约 260MB 模型 | 中。给同事用时，装不上等于不存在 |
| P0-10 | 逐字稿可编辑：点句回听原声、改字、改说话人、重新转写、重新生成纪要，互不覆盖 | MacWhisper 点稿跳音频、anarlog 可编辑纪要 | 中。回听依赖录音保留策略，默认保留并可设自动清理 |

### P1：站住之后的高价值增强

| # | 功能 | 理由 | 成本/注意 |
|---|---|---|---|
| P1-1 | 会议开始提示：检测到会议应用出声/日历临近时弹提示「开始记录？」，只提示不自动录 | MacWhisper 自动启停、OpenWhispr 会议检测；自动录涉及同意与隐私 | 中。默认提示、可关；永不默认自动录 |
| P1-2 | 日历只读导入：会议标题、参会人自动填入记录与纪要模板 | OpenWhispr 日历集成 | 低–中。只读本地日历，不做账号体系 |
| P1-3 | Prompt 变换/按场景模式：速记一键变邮件、周报条目、工单描述；按目标应用预设模式 | Whispering 变换、VoiceInk 按应用模式、MacWhisper 自定义 prompt | 低。复用现有 LLM 通道，预设 4–6 个即可 |
| P1-4 | 跨记录 AI 问答：对本地库提问，回答带记录名与时间戳引用 | screenpipe 自然语言搜索、MacWhisper 对逐字稿提问 | 中。先做关键词检索+引用，再考虑向量 |
| P1-5 | 本地只读 CLI/MCP：让 Claude Code 等 agent 检索/导出本地会议与速记 | anarlog CLI+MCP、screenpipe MCP、MacWhisper CLI | 中。只读、本地、需用户显式开启 |
| P1-6 | 批量队列与监视文件夹：多文件排队转写；指定文件夹有新录音自动入库 | Buzz/Vibe/MacWhisper | 低–中。P0-3 之后顺手做 |
| P1-7 | 字幕条细节：只在有人说话时出现、鼠标划过变透明/穿透、快捷键切换字幕/纪要/隐藏 | Cicada 字幕条交互 | 低。双语会议体验的分水岭 |
| P1-8 | 录音保留与清理策略：按天数自动删原始录音、只留逐字稿；占用空间可见 | HuiYi 默认不保留/可选保留 30 天；screenpipe 存储占用教训 | 低。默认保留但给出明确清理入口 |

### P2：有余力再评估

- YouTube/媒体链接转写（Buzz/MacWhisper 有）：依赖下载工具维护与版权边界，文件导入可替代大部分场景。
- 手机扫码录音回传电脑转写（Vibe 有）：对面对面访谈有用，但引入局域网服务与配对安全面。
- 导出到 Obsidian/Notion/webhook（MacWhisper 有）：先用 Markdown 导出 + P1-5 的 MCP 覆盖，集成清单不逐个做。
- 插件系统（Buzz 有）：生态未成型前是负担，先把内部管线接口留干净。

## 6. 不采纳清单及理由

| 功能 | 代表项目 | 不采纳理由 |
|---|---|---|
| 持续屏幕录制 + OCR + 键盘记录 | screenpipe | 与「声音伙伴」定位冲突；隐私与公司合规风险最高，存储每月数 GB，性能占用大；其 star 来自 agent 记忆赛道，不证明会议用户需要录屏 |
| 同传语音回注（虚拟麦克风把译音说进会议）+ 声音克隆 | Cicada、HuiYi | 需虚拟音频驱动、延迟与回声控制复杂；会议礼仪与冒充风险；Resona 先把双语字幕做到可信，回注列为远期可选、永不默认 |
| 会议 bot 加入通话 | Otter/Fireflies 类（Meetily/anarlog 明确以无 bot 为卖点） | 参会人可见、平台政策风险、与本地优先冲突 |
| 云同步、团队空间、公开分享链接 | OpenWhispr/anarlog 的付费层 | 需要账号、服务器与安全运营；与本地优先和 Apache-2.0 社区版定位冲突；同事间分享用导出文件解决 |
| 跨会议声纹认人（自动认出「这是张三」） | HuiYi CAM++、MacWhisper/OpenWhispr 声纹 | 生物特征合规与误认成本高；先做分离+手动命名，声纹如做必须本地、显式 opt-in、可删除 |
| Windows/Linux/Android 铺开 | 多数跨平台项目 | 稀释 macOS 原生质量；Resona 先在 Mac 上对同事可用，开源后由社区决定移植 |
| 语音 Agent 直接操控电脑/截图上下文 | OpenWhispr 助手模式 | 安全边界与权限面过大，偏离记录与洞察主线 |
| 花哨可视化（鱼骨图等）与自研 ASR 模型 | Cicada 鱼骨图 | 低频、不可编辑、维护贵；模型用现成 SenseVoice/Whisper 生态 |

## 7. 对 Resona 的差异化建议

1. **双轨即卖点**：多数同类是单轨混录再靠声纹分离；Resona 双轨天然分开「我/对方」，纪要里「谁承诺了什么」更可信。UI 与 README 都应把这一点讲在前面。
2. **中文办公细节**：无 key 可用、Word/Markdown 导出、术语词典拼音纠错、飞书/腾讯会议场景的会议提示——这是 Cicada/HuiYi 验证过、而英文项目（Meetily/Handy）不做的部分。
3. **速记与会议同一库**：Handy 只做听写、Meetily 只做会议；Resona 把日常速记、会议、文件转写放进同一个可搜索本地库，再在其上做 AI 洞察（周回顾、待办汇总、主题追踪），这正是「声音伙伴」区别于工具的定位，但洞察必须排在 P0 之后。
4. **开源可信度**：Apache-2.0 + 遥测默认关 + 数据路径三链路标示 + 本地库为普通文件/SQLite 可导出。anarlog 的默认值争议说明，这一条本身就是传播点。

## 8. 来源

- Handy：https://github.com/cjpais/handy
- Meetily：https://github.com/Zackriya-Solutions/meetily
- Buzz：https://github.com/chidiwilliams/buzz
- screenpipe：https://github.com/screenpipe/screenpipe
- OpenWhispr：https://github.com/OpenWhispr/openwhispr
- anarlog（原 Hyprnote）：https://www.solosoft.dev/post/anarlog-audit-hyprnote-privacy-defaults-release-posthog/ ；https://andrew.ooo/posts/anarlog-review-local-first-ai-meeting-notes-granola-alternative/
- Vibe：https://github.com/thewh1teagle/vibe
- VoiceInk：https://gittrend.io/repo/Beingpax/VoiceInk
- Whispering：https://reveneau.com/open-source/alternatives-to/wispr-flow ；https://whipscribe.com/tools/whispering
- Cicada 知了：https://github.com/wquguru/cicada
- HuiYi 会译：https://queqiaoai.top/docs/tech/huiyi-ai-meeting-assistant-guide.html ；https://stringers.io/github/gh_LingyiChen-AI__huiyi.html
- MacWhisper：https://www.macwhisper.org/ ；https://apps.apple.com/sg/app/whisper-transcription/id1668083311?platform=mac

> 说明：star 数与功能均来自 2026-12-22 当日公开检索结果的快照，个别项目（anarlog、OpenWhispr）增长较快，引用时请以量级为准；功能矩阵中「—」表示本次未查证到，不构成「该项目没有此功能」的断言。
