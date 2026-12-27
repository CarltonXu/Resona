import Foundation

/// The insight ("发芽") layer: one LLM pass over a recording's transcript
/// producing structured summary / todos / tags / key ideas. This is the
/// first sprout of "AI understands you from your voice"; weekly reviews,
/// memory profiles and exports build on the same Insight records.
final class InsightService {
    private let client: LLMChatClient

    private final class LockedStreamBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func append(_ delta: String) -> String {
            lock.lock()
            text += delta
            let snap = text
            lock.unlock()
            return snap
        }
    }

    init(client: LLMChatClient) {
        self.client = client
    }

    var isConfigured: Bool { client.isConfigured }

    func generate(recording: Recording, segments: [Segment],
                  source: AttachedWindowContext? = nil,
                  screenTexts: [ScreenTextEntry] = []) async throws -> Insight {
        let rawTranscript = Self.formatTranscript(segments)
        guard !rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message("这条记录还没有逐字稿，无法生成洞察")
        }
        let transcript = MinutesPlanner.cap(rawTranscript, budget: MinutesPlanner.transcriptCharBudget)
        let system = """
        你是 Resona 的洞察引擎。用户把会议或日常录音交给你，你从逐字稿中提炼\
        结构化洞察。只输出一个 JSON 对象，不要解释、不要代码围栏，字段如下：
        {"title": "不超过20字的标题", "summary": "不超过三句话的摘要", \
        "todos": ["明确的待办事项"], "tags": ["2-5个主题标签"], \
        "ideas": ["值得保留的关键想法或决定"]}
        没有待办或想法时给空数组。不要编造逐字稿里没有的内容；\
        保留人名、产品名、数字与日期原样。用逐字稿的主要语言输出。
        """
        var user = "记录类型：\(recording.kind.displayName(L10n(mode: "zh")))\n标题：\(recording.title)"
        let context = MinutesSourceComposer.contextBlock(
            source: source ?? recording.sourceContext,
            screenTexts: screenTexts, isChinese: true)
        if !context.isEmpty { user += "\n\n" + context }
        user += "\n\n逐字稿：\n\(transcript)"
        let reply = try await client.chat(system: system, user: user, temperature: 0.3)
        return try Self.parse(reply, model: client.modelName)
    }

    /// Lightweight pass on recording stop: generate a short title and
    /// 1-2 sentence overview description.
    func summarizeTitleAndDescription(
        recording: Recording,
        segments: [Segment]
    ) async throws -> (title: String?, summary: String?) {
        let transcript = segments
            .sorted { $0.start < $1.start }
            .map { $0.text }
            .joined(separator: " ")
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, nil) }
        let snippet = String(trimmed.prefix(3000))
        let system = """
        你是 Resona 的语音记录助手。根据逐字稿生成一个简短标题与一句话简介。
        只输出一个 JSON 对象，不要解释或代码围栏：
        {"title": "不超过18字的标题", "summary": "1-2句话的简短内容概括"}
        用逐字稿的主要语言输出，不要编造内容。
        """
        let user = "类型：\(recording.kind.displayName(L10n(mode: "zh")))\n内容：\n\(snippet)"
        let reply = try await client.chat(system: system, user: user, temperature: 0.2)
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return (nil, nil) }
        let title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            title?.isEmpty == false ? title : nil,
            summary?.isEmpty == false ? summary : nil
        )
    }

    /// Live / final Smart Minutes in rich Markdown (headings, callouts,
    /// checklists, tables, and mermaid flowcharts when applicable).
    ///
    /// Incremental contract (P1-8): when `existingMarkdown` is a prior
    /// draft, `segments` must be only the delta since that draft (the
    /// store's `MinutesPlanner` cursor decides); the draft is capped
    /// head+tail so the prompt stays bounded in long meetings. With
    /// no draft, `segments` is the full transcript, capped to a
    /// character budget with an explicit omission marker.
    func generateMinutesMarkdown(
        recording: Recording,
        segments: [Segment],
        existingMarkdown: String = "",
        isFinal: Bool = true,
        template: MinutesTemplate = .default,
        scratchpad: String = "",
        source: AttachedWindowContext? = nil,
        screenTexts: [ScreenTextEntry] = [],
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let rawTranscript = Self.formatTranscriptForMinutes(segments)
        guard !rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message("insight.noTranscript")
        }
        let hasDraft = !isFinal
            && !existingMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Delta is capped too: a manual/final pass after a long
        // gap must stay bounded like a full pass.
        let transcript = MinutesPlanner.cap(
            rawTranscript, budget: MinutesPlanner.transcriptCharBudget)
        let phaseNote = isFinal
            ? "录音已结束，请输出最终精炼版智能纪要（允许彻底合并同类议题、删减铺垫与已被推翻的讨论，只保留高价值结论与行动项）。"
            : "录音仍在进行中，请基于新增内容滚动更新纪要：将新信息合并进已有议题，精简过时或被后续推翻的表述，不要流水账追加。"
        let tplNote = template.promptGuidance.isEmpty ? "" : "\n        \(template.promptGuidance)"
        let system = """
        你是 Resona 的高信噪比智能纪要引擎（参考飞书智能纪要与首席幕僚标准）。\(phaseNote)\(tplNote)

        降噪与组织铁律：
        1. 彻底过滤寒暄、试音、口头禅（“嗯/那个/就是”）、无实质增量的重复确认、已放弃或未收敛的发散闲聊。
        2. 严禁写成按时间线或发言人逐条复述的流水账（禁止“02:15 张三表示… / 02:40 李四认为…”写法，禁止汇总“发言时间 / 发言人 / 表述”列表或表格）。
        3. 按「主题与结论」合并同类项：同一议题无论前后谈过几次，都归入同一个 `## 议题` 下，只保留核心观点、分歧点与最终结论/依据（精准保留人名、产品名、数字、指标、日期）；关键决策或待办后可附轻量时间点（如 `[04:18]`）以便点击回听原话。
        4. 不要编造逐字稿与画面文字里没有的信息；使用逐字稿的主要语言输出。

        排版规范（直接输出 Markdown，不要用 ```markdown 包裹整篇）：
        - 开头用 `> ` 引用块给出 **1-3 句核心结论（TL;DR）**，让人一眼看懂本次最核心产出。
        - 用 `## ` 划分精炼章节（例如 `## 关键决策`、`## 核心议题`、`## 待办事项`、`## 待确认与风险`）；无对应内容的章节直接省略，宁缺毋滥。
        - 仅将明确做出承诺的事项写入待办：`- [ ] 事项 — 负责人 · 截止时间`（未提到负责人或截止时间就省略对应字段，不要凑“待定”废话）。
        - 仅在确实存在**多方案/多维度对比或排期分工**时才画 Markdown 表格；仅在确实讨论了**清晰步骤流转或系统链路**时才附 ` ```mermaid ` 流程图，切忌为了凑格式而硬画图表。
        """
        var user = "记录类型：\(recording.kind.displayName(L10n(mode: "zh")))\n标题：\(recording.title)"
        let cleanNotes = scratchpad.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanNotes.isEmpty {
            user += "\n\n用户会中手写要点（高优先级参考，请融入核心结论与待办）：\n\(cleanNotes)"
        }
        let context = MinutesSourceComposer.contextBlock(
            source: source ?? recording.sourceContext,
            screenTexts: screenTexts, isChinese: true)
        if !context.isEmpty { user += "\n\n" + context }
        if hasDraft {
            let draft = MinutesPlanner.cap(
                existingMarkdown, budget: MinutesPlanner.draftCharBudget)
            user += "\n\n上一版纪要（请在此基础上滚动更新，保留已有正确内容）：\n\(draft)"
            user += "\n\n自上一版以来的新增逐字稿：\n\(transcript)"
        } else {
            user += "\n\n最新逐字稿：\n\(transcript)"
        }
        var reply: String
        if let onPartial {
            let buf = LockedStreamBuffer()
            reply = try await client.chatStream(system: system, user: user, temperature: 0.25) { delta in
                let full = buf.append(delta)
                onPartial(Self.stripOuterMarkdownFence(full, allowUnclosed: true))
            }
        } else {
            reply = try await client.chat(system: system, user: user, temperature: 0.25)
        }
        return Self.stripOuterMarkdownFence(reply, allowUnclosed: false)
    }

    private static func stripOuterMarkdownFence(_ raw: String, allowUnclosed: Bool) -> String {
        var reply = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if reply.hasPrefix("```markdown") {
            reply = String(reply.dropFirst("```markdown".count))
            if !allowUnclosed && reply.hasSuffix("```") {
                reply = String(reply.dropLast(3))
            }
            reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return reply
    }

    /// Multimodal keyframe understanding helper for Video Watch Mode.
    func describeVideoKeyframe(
        imageData: Data,
        ocrText: String,
        windowTitle: String,
        isChinese: Bool
    ) async throws -> String? {
        guard let llm = client as? LLMClient else { return nil }
        let system = isChinese
            ? "你是视频关键帧视觉观察员。请用 1-2 句简洁客观的话概括这帧画面里展示的核心内容（如 PPT 标题、图表趋势、代码主题、演示步骤等）。不要废话。"
            : "You are a concise video keyframe observer. Summarize what this frame visually shows (slide title, chart trend, code topic, demo step) in 1-2 brief factual sentences."
        var user = isChinese ? "窗口标题：\(windowTitle)" : "Window title: \(windowTitle)"
        let cleanOCR = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanOCR.isEmpty {
            user += (isChinese ? "\n画面已识别文字：\n" : "\nOCR text:\n") + String(cleanOCR.prefix(500))
        }
        let reply = try await llm.chatWithImages(
            system: system,
            user: user,
            images: [imageData],
            temperature: 0.2
        )
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Deep audio-visual fusion summary for a finished Video Watch session.
    func generateVideoAnalysisMarkdown(
        title: String,
        appName: String,
        pageURL: String?,
        segments: [Segment],
        keyframes: [VideoKeyframeNote],
        isChinese: Bool,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let rawTranscript = Self.formatTranscriptForMinutes(segments)
        let cappedTranscript = MinutesPlanner.cap(
            rawTranscript,
            budget: MinutesPlanner.transcriptCharBudget
        )
        let hasAudio = !cappedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasFrames = !keyframes.isEmpty
        guard hasAudio || hasFrames else {
            throw CaptureError.message(isChinese ? "未采集到视频语音或画面内容，无法生成分析" : "No video audio or frames captured to analyze.")
        }

        let system = isChinese ? """
        你是 Resona 的音画融合视频深度分析专家。你会收到视频的系统语音逐字稿以及按时间点采集的关键画面描述。
        请输出一份结构清晰、信息密度高、真正省时间的 Markdown 视频分析报告（不要用 ```markdown 包裹整篇）：
        1. 开头用 `> ` 引用块给出 **核心结论 / TL;DR**（2-3 句话说清视频讲了什么、最终结论是什么）。
        2. 划分合理章节：`## 内容脉络与重点`、`## 关键画面与演示解析`（如有画面/PPT/代码对齐）、`## 核心收获与可落地建议`；无内容可省略。
        3. 在关键结论、转折或画面要点后附带时间戳 `[mm:ss]`，方便用户点击跳转回听原声。
        4. 忠实于语音与画面证据，不编造视频里未出现的内容。
        """ : """
        You are Resona's multimodal video analyst. You will receive the system audio transcript and timestamped visual keyframe timeline of a watched video.
        Produce a high-signal Markdown analysis (do not wrap the entire output in ```markdown):
        1. Start with a `> ` blockquote **TL;DR** (2-3 crisp sentences capturing the thesis and takeaways).
        2. Organize clear sections: `## Key Themes & Breakdown`, `## Visuals, Slides & Demos` (aligning visual frames with audio), and `## Takeaways & Actionable Notes`.
        3. Cite exact timestamps `[mm:ss]` next to key points so the user can click to jump back to that audio moment.
        4. Stay strictly grounded in the transcript and frame timeline.
        """
        let user = VideoAnalysisComposer.buildAnalysisUserPrompt(
            title: title,
            appName: appName,
            pageURL: pageURL,
            transcript: cappedTranscript,
            keyframes: keyframes,
            isChinese: isChinese
        )
        let reply: String
        if let onPartial {
            let buf = LockedStreamBuffer()
            reply = try await client.chatStream(system: system, user: user, temperature: 0.25) { delta in
                let full = buf.append(delta)
                onPartial(Self.stripOuterMarkdownFence(full, allowUnclosed: true))
            }
        } else {
            reply = try await client.chat(system: system, user: user, temperature: 0.25)
        }
        return Self.stripOuterMarkdownFence(reply, allowUnclosed: false)
    }

    /// Answer a question grounded in one recording's transcript.
    func ask(question: String, recording: Recording, segments: [Segment],
             source: AttachedWindowContext? = nil,
             screenTexts: [ScreenTextEntry] = [],
             emptyTranscriptMessage: String = "这条记录还没有逐字稿，无法提问。",
             onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let rawTranscript = Self.formatTranscript(segments)
        guard !rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message(emptyTranscriptMessage)
        }
        let transcript = MinutesPlanner.cap(rawTranscript, budget: MinutesPlanner.transcriptCharBudget)
        let system = """
        你是 Resona 的记录问答助手。只根据给出的逐字稿与画面文字回答，引用相关时间点\
        （如 [03:25]）；逐字稿与画面文字里没有的信息明确说没有，不要编造。\
        用提问的语言回答，简洁直接。
        """
        var user = "标题：\(recording.title)"
        let context = MinutesSourceComposer.contextBlock(
            source: source ?? recording.sourceContext,
            screenTexts: screenTexts, isChinese: true)
        if !context.isEmpty { user += "\n\n" + context }
        user += "\n\n逐字稿：\n\(transcript)\n\n问题：\(question)"
        if let onPartial {
            let buf = LockedStreamBuffer()
            return try await client.chatStream(system: system, user: user, temperature: 0.2) { delta in
                onPartial(buf.append(delta))
            }
        }
        return try await client.chat(system: system, user: user, temperature: 0.2)
    }

    func polishMemoText(_ rawText: String) async throws -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let system = """
        你是一个语音听写文字润色器。请保留说话者的原意、所有专有名词、数字与语言风格，仅去除口头禅（嗯/啊/那个/就是）、明显口误重复并补全标点。直接输出最终文本，不要解释。
        """
        return try await client.chat(system: system, user: trimmed, temperature: 0.1)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func askAcrossLibrary(
        question: String,
        chunks: [LibraryEvidenceChunk],
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let context = LibrarySearchScorer.formatPromptContext(chunks: chunks)
        let system = """
        你是 Resona 的跨会议资料库问答助手。请只依据下方多条本地记录片段作答，严禁编造记录里不存在的承诺、人名或日期。
        引用依据时请附上可点击来源链接，格式严格使用 `[《记录标题》 mm:ss](resona://recording/<recordingID>?t=<sec>)`（直接复用片段中给出的 recordingID 与 t=秒数）。
        用提问的语言直接、结构化回答；若检索片段未涉及，请明确告知未找到相关记录。
        """
        let user = "检索到的相关记录片段：\n\(context)\n\n问题：\(question)"
        if let onPartial {
            let buf = LockedStreamBuffer()
            return try await client.chatStream(system: system, user: user, temperature: 0.2) { delta in
                onPartial(buf.append(delta))
            }
        }
        return try await client.chat(system: system, user: user, temperature: 0.2)
    }

    static func speakerLabel(for segment: Segment) -> String {
        if let name = segment.speakerName, !name.isEmpty {
            if let role = segment.speakerRole, !role.isEmpty {
                return "\(name)（\(role)）"
            }
            return name
        }
        return segment.track.displayName(L10n(mode: "zh"))
    }

    static func formatTranscript(_ segments: [Segment]) -> String {
        segments.sorted { $0.start < $1.start }
            .map { "[\($0.timeLabel)] \(speakerLabel(for: $0))：\($0.text)" }
            .joined(separator: "\n")
    }

    /// Merge consecutive utterances by the same speaker into cohesive turns
    /// without per-sentence timestamps so minutes prompts stay concise and focus
    /// on substance rather than chronological speaking logs.
    static func formatTranscriptForMinutes(_ segments: [Segment]) -> String {
        let sorted = segments.sorted { $0.start < $1.start }
        var turns: [(speaker: String, lines: [String])] = []
        for seg in sorted {
            let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let speaker = speakerLabel(for: seg)
            if let last = turns.last, last.speaker == speaker {
                turns[turns.count - 1].lines.append(trimmed)
            } else {
                turns.append((speaker: speaker, lines: [trimmed]))
            }
        }
        return turns.map { "\($0.speaker)：\($0.lines.joined(separator: " "))" }
            .joined(separator: "\n")
    }

    /// Cross-recording daily/weekly digest in Markdown.
    func digest(periodLabel: String, entries: [(recording: Recording, segments: [Segment], insight: Insight?)]) async throws -> String {
        guard !entries.isEmpty else { throw CaptureError.message("所选时段内暂无可用记录。") }
        var blocks: [String] = []
        for entry in entries {
            var block = "### \(entry.recording.title)"
            if let insight = entry.insight {
                block += "\n摘要：\(insight.summary)"
                if !insight.todos.isEmpty {
                    block += "\n待办：" + insight.todos.joined(separator: "；")
                }
                if !insight.ideas.isEmpty {
                    block += "\n想法：" + insight.ideas.joined(separator: "；")
                }
            } else {
                let text = entry.segments.map { $0.text }.joined(separator: " ")
                block += "\n逐字稿摘录：" + String(text.prefix(1200))
            }
            blocks.append(block)
        }
        let system = """
        你是 Resona 的复盘助手。把用户这段时间的会议与速记汇总成一份\
        Markdown 复盘：## 概览、## 重要决定、## 待办汇总、## 想法与灵感。\
        只用给出的内容，不要编造；保留人名、产品名、日期。用中文输出。
        """
        let combined = MinutesPlanner.cap(blocks.joined(separator: "\n\n"), budget: 36_000)
        let user = "时间范围：\(periodLabel)\n\n" + combined
        return try await client.chat(system: system, user: user, temperature: 0.3)
    }

    /// Tolerant parse: models occasionally wrap JSON in fences or prose.
    static func parse(_ reply: String, model: String) throws -> Insight {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw CaptureError.message("洞察结果无法解析，请重试")
        }
        func strings(_ key: String) -> [String] {
            (object[key] as? [Any] ?? [])
                .compactMap { $0 as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        let summary = (object["summary"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw CaptureError.message("洞察结果为空，请重试")
        }
        let title = (object["title"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Insight(
            title: title.isEmpty ? nil : title,
            summary: summary,
            todos: strings("todos"),
            tags: strings("tags"),
            ideas: strings("ideas"),
            generatedAt: Date(),
            model: model
        )
    }
}
