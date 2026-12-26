import Foundation

/// A proactive insight ("sprout") or private Copilot answer generated during
/// a meeting by combining live transcript context with connected data sources.
struct LiveSproutItem: Identifiable, Equatable {
    var id: UUID = UUID()
    let title: String
    let answer: String
    let sources: [SourceHit]
    /// Localized note naming connector sources that failed during
    /// retrieval, so a partial answer is visibly partial (P1-6).
    var failureNote: String? = nil
    let createdAt: Date = Date()
    let isCopilotAnswer: Bool
    /// Reply-sprout record: shown only via its own copy-only
    /// bubble; the generic sprout bubble must never re-show it
    /// (recording/quiet/dismissed/detached suppression).
    var isReplySprout: Bool = false
}

/// Narrow context the Scout tentacle is allowed to see (blueprint
/// §3.4): settings/session *facts* as values and closures, connector
/// search, the LLM transport, and product callbacks. It never holds
/// `AppState`, never writes store state directly, and never persists
/// on its own — sprouts go back through `onSprout`.
struct ScoutContext {
    var isEnabled: () -> Bool
    var isConfigured: () -> Bool
    var isMeeting: () -> Bool
    var recentSegments: () -> [Segment]
    /// Attached-window source + screen text (already gated by
    /// the user's screen-text-to-LLM setting); empty when
    /// unattached or gated off.
    var screenContext: () -> String = { "" }
    var search: (String, String?, Int) async -> ConnectorSearchReport<SourceHit>
    var makeClient: () -> LLMChatClient
    var failureNote: (ConnectorSearchReport<SourceHit>) -> String?
    var onSprout: (LiveSproutItem, String?) -> Void
    var onFailure: (String) -> Void
}

/// Background tentacle that watches incoming finalized sentences during a
/// meeting, spots questions/actionable topics, queries connected data sources,
/// and surfaces concise "sprout" answers without interrupting the user.
/// One instance for the app's lifetime, owned by `IntelligenceStore`
/// and registered once on the event bus (weakly held there).
@MainActor
final class ProactiveScoutTentacle: ResonaTentacle {
    let id = "proactive-scout"

    private let context: ScoutContext
    private var policy = ScoutTriggerPolicy()
    private var analysisTask: Task<Void, Never>?
    /// Identity of the in-flight analysis; a cancelled task's
    /// unwind must not clear a newer analysis's state.
    private var analysisToken = 0

    init(context: ScoutContext) {
        self.context = context
    }

    /// Stop in-flight analysis (feature disabled / store teardown).
    func cancelAnalysis() {
        analysisToken += 1
        analysisTask?.cancel()
        analysisTask = nil
        policy.analysisFinished()
    }

    func handle(event: ResonaEvent) {
        switch event {
        case .sessionStarted:
            policy.sessionStarted(at: Date())
        case .transcriptCommitted(let newSegments, let recordingID):
            guard context.isEnabled(), context.isConfigured(), context.isMeeting()
            else { return }
            guard policy.committed(texts: newSegments.map(\.text), at: Date())
            else { return }
            let recent = Array(context.recentSegments().suffix(8))
            analysisToken += 1
            let token = analysisToken
            analysisTask = Task { @MainActor [weak self] in
                await self?.runScout(recentSegments: recent, recordingID: recordingID)
                guard let self, self.analysisToken == token else { return }
                self.analysisTask = nil
                self.policy.analysisFinished()
            }
        default:
            break
        }
    }

    private func runScout(recentSegments: [Segment], recordingID: String) async {
        guard !recentSegments.isEmpty else { return }
        var contextText = InsightService.formatTranscript(recentSegments)
        let screen = context.screenContext()
        if !screen.isEmpty {
            contextText += "\n\n" + screen
        }
        let client = context.makeClient()

        // Step 1: Detect if there is a concrete question/topic worth researching.
        let extractSystem = """
        你是会议后台智能哨兵。判断最近几句对话中是否存在需要查阅历史资料、\
        确认过往结论或整理方案雏形的问题/需求。
        如果有，只输出 JSON：{"needed": true, "title": "不超过14字的主题", "query": "2-4个核心检索关键词"}
        如果只是寒暄或普通陈述，只输出：{"needed": false}
        """
        let reply: String
        do {
            reply = try await client.chat(system: extractSystem, user: contextText, temperature: 0.1)
        } catch {
            if !Task.isCancelled { context.onFailure("\(error)") }
            return
        }
        // Cancelled during extraction: do not claim the query in a
        // (possibly new) session's dedup set, and do not send the
        // keyword to external sources.
        guard !Task.isCancelled,
              let parsed = Self.parseJSON(reply),
              (parsed["needed"] as? Bool) == true,
              let query = parsed["query"] as? String, !query.isEmpty
        else { return }
        // Same topic already researched this session: do not spend
        // another retrieval + synthesis round on it.
        guard policy.claimQuery(query) else { return }

        let title = (parsed["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? query
        let report = await context.search(query, recordingID, 3)
        // Disabled/cancelled during retrieval: no second LLM call,
        // no further transcript leaves the machine.
        guard !Task.isCancelled else { return }
        let hits = report.hits

        let hitsText = hits.isEmpty
            ? "（外部连接器暂无直接匹配结果，请结合当前会议上下文直接给出简明思路或行动建议雏形）"
            : hits.map { "[\($0.sourceName)] \($0.title)：\($0.snippet)" }.joined(separator: "\n")

        let synthSystem = """
        你是 Resona 会议后台助手。请结合「当前对话上下文」与「关联连接器检索结果」，\
        用 2–4 句话精炼给出答案或方案雏形，直接供参会者参考，不要废话。
        """
        let synthUser = "主题：\(title)\n\n当前对话：\n\(contextText)\n\n关联连接器：\n\(hitsText)"
        let answer: String
        do {
            answer = try await client.chat(system: synthSystem, user: synthUser, temperature: 0.2)
        } catch {
            if !Task.isCancelled { context.onFailure("\(error)") }
            return
        }
        guard !answer.isEmpty, !Task.isCancelled else { return }

        let item = LiveSproutItem(
            title: title, answer: answer, sources: hits,
            failureNote: context.failureNote(report),
            isCopilotAnswer: false)
        context.onSprout(item, recordingID)
    }

    /// Answer a direct user question (from Whisper voice mode or text input)
    /// using live meeting context + all configured connectors.
    /// Returns the item on success; throws on LLM failure so the
    /// store can surface it in the Copilot card.
    func answerCopilot(
        question: String, recentSegments: [Segment], recordingID: String?,
        screenContextOverride: String? = nil,
        history: [(question: String, answer: String)] = [],
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> LiveSproutItem {
        let report = await context.search(question, recordingID, 4)
        let hits = report.hits
        var contextText = recentSegments.isEmpty
            ? "（当前无正在进行的会议上下文）"
            : InsightService.formatTranscript(Array(recentSegments.suffix(15)))
        let screen = screenContextOverride ?? context.screenContext()
        if !screen.isEmpty {
            contextText += "\n\n" + screen
        }
        // Pet-chat follow-ups: prior Q&A in this conversation
        // (already privacy-gated by the caller — empty when
        // watching is paused or the screen-text gate is off).
        if !history.isEmpty {
            let block = history.map {
                "用户：\($0.question)\nResona：\($0.answer)"
            }.joined(separator: "\n\n")
            contextText += "\n\n此前问答（同一对话，可追问）：\n" + block
        }
        let hitsText = hits.isEmpty
            ? "（未从历史记录/Notion/飞书检索到额外文档）"
            : hits.map { "[\($0.sourceName)] \($0.title)：\($0.snippet)" }.joined(separator: "\n")

        let client = context.makeClient()
        let system = """
        你是 Resona 桌面智能助手（八爪鱼中枢）。用户在开会或工作时向你私密提问或下达指令。\
        请结合「当前会议上下文」（含吸附窗口画面文字，如有）与「多个连接器检索结果」，简洁、结构化、直接地回答用户的问题或生成方案雏形。\
        若用户问该怎么回复某条消息，站在用户立场给出可直接复制的回复文本（可附一两条备选），只建议、绝不声称已填入或发送。
        """
        let user = "用户问题/指令：\(question)\n\n会议上下文：\n\(contextText)\n\n多个连接器检索：\n\(hitsText)"
        let answer: String
        if let onPartial {
            final class StreamBox: @unchecked Sendable {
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
            let box = StreamBox()
            answer = try await client.chatStream(system: system, user: user, temperature: 0.2) { delta in
                onPartial(box.append(delta))
            }
        } else {
            answer = try await client.chat(system: system, user: user, temperature: 0.2)
        }
        return LiveSproutItem(
            title: question, answer: answer, sources: hits,
            failureNote: context.failureNote(report),
            isCopilotAnswer: true)
    }

    private static func parseJSON(_ raw: String) -> [String: Any]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}") {
            text = String(text[s...e])
        }
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
