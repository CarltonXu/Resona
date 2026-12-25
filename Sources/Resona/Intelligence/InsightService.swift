import Foundation

/// The insight ("发芽") layer: one LLM pass over a recording's transcript
/// producing structured summary / todos / tags / key ideas. This is the
/// first sprout of "AI understands you from your voice"; weekly reviews,
/// memory profiles and exports build on the same Insight records.
final class InsightService {
    private let client: LLMChatClient

    init(client: LLMChatClient) {
        self.client = client
    }

    var isConfigured: Bool { client.isConfigured }

    func generate(recording: Recording, segments: [Segment],
                  source: AttachedWindowContext? = nil,
                  screenTexts: [ScreenTextEntry] = []) async throws -> Insight {
        let transcript = Self.formatTranscript(segments)
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message("这条记录还没有逐字稿，无法生成洞察")
        }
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
        source: AttachedWindowContext? = nil,
        screenTexts: [ScreenTextEntry] = [],
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let rawTranscript = Self.formatTranscript(segments)
        guard !rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message("insight.noTranscript")
        }
        let hasDraft = !existingMarkdown
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Delta is capped too: a manual/final pass after a long
        // gap must stay bounded like a full pass.
        let transcript = MinutesPlanner.cap(
            rawTranscript, budget: MinutesPlanner.transcriptCharBudget)
        let phaseNote = isFinal
            ? "录音已结束，请输出完整、精炼的最终版智能纪要。"
            : "录音仍在进行中，请基于目前为止的逐字稿实时滚动更新智能纪要，保留已有正确结构并补充新进展。"
        let system = """
        你是 Resona 的实时智能纪要引擎。\(phaseNote)
        请直接输出排版丰富的 Markdown 文档（不要用 ```markdown 外层围栏包裹整篇文档）：
        - 用 `> ` 引用块总结当前核心结论（1-3 句）
        - 用 `## ` 划分议题章节，标题可附带时间点如 `## 方案讨论 (02:15)`
        - 重点内容用 **加粗**，待办事项用 `- [ ] 事项`
        - 涉及方案对比、分工或时间安排时，用标准 Markdown 表格 `| 列1 | 列2 |`
        - 如果讨论了流程、步骤、架构或因果关系，可附加一个 ` ```mermaid ` 流程图（如 `flowchart LR` 或 `A --> B --> C`）
        不要编造逐字稿与画面文字里没有的内容；用逐字稿的主要语言输出。
        """
        var user = "记录类型：\(recording.kind.displayName(L10n(mode: "zh")))\n标题：\(recording.title)"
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
            final class StreamBuffer: @unchecked Sendable {
                var text = ""
            }
            let buf = StreamBuffer()
            reply = try await client.chatStream(system: system, user: user, temperature: 0.25) { delta in
                buf.text += delta
                onPartial(Self.stripOuterMarkdownFence(buf.text, allowUnclosed: true))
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

    /// Answer a question grounded in one recording's transcript.
    func ask(question: String, recording: Recording, segments: [Segment],
             source: AttachedWindowContext? = nil,
             screenTexts: [ScreenTextEntry] = [],
             onPartial: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let transcript = Self.formatTranscript(segments)
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CaptureError.message("insight.noTranscript")
        }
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
            final class StreamBuffer: @unchecked Sendable {
                var text = ""
            }
            let buf = StreamBuffer()
            return try await client.chatStream(system: system, user: user, temperature: 0.2) { delta in
                buf.text += delta
                onPartial(buf.text)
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

    /// Cross-recording daily/weekly digest in Markdown.
    func digest(periodLabel: String, entries: [(recording: Recording, segments: [Segment], insight: Insight?)]) async throws -> String {
        guard !entries.isEmpty else { throw CaptureError.message("digest.empty") }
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
        let user = "时间范围：\(periodLabel)\n\n" + blocks.joined(separator: "\n\n")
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
