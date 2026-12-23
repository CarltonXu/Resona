import Foundation

/// A proactive insight ("sprout") or private Copilot answer generated during
/// a meeting by combining live transcript context with connected data sources.
struct LiveSproutItem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let answer: String
    let sources: [SourceHit]
    let createdAt: Date = Date()
    let isCopilotAnswer: Bool
}

/// Background tentacle that watches incoming finalized sentences during a
/// meeting, spots questions/actionable topics, queries connected data sources,
/// and surfaces concise "sprout" answers without interrupting the user.
@MainActor
final class ProactiveScoutTentacle: ResonaTentacle {
    let id = "proactive-scout"

    private weak var appState: AppState?
    private var segmentsSinceLastCheck = 0
    private var lastAnalyzedAt: Date = .distantPast
    private var isAnalyzing = false

    init(appState: AppState) {
        self.appState = appState
    }

    func handle(event: ResonaEvent) {
        guard let appState,
              appState.settings.proactiveScoutEnabled,
              appState.insightConfigured,
              appState.currentKind == .meeting
        else { return }

        switch event {
        case .sessionStarted:
            segmentsSinceLastCheck = 0
            lastAnalyzedAt = Date()
        case .transcriptCommitted(let newSegments, let recordingID):
            segmentsSinceLastCheck += newSegments.count
            let elapsed = Date().timeIntervalSince(lastAnalyzedAt)
            let hasSignal = newSegments.contains { seg in
                let t = seg.text
                return t.contains("？") || t.contains("?") || t.contains("查一下")
                    || t.contains("之前") || t.contains("需求") || t.contains("方案")
            }
            let ready = !isAnalyzing && ((hasSignal && elapsed >= 15) || (segmentsSinceLastCheck >= 5 && elapsed >= 30))
            guard ready else { return }
            segmentsSinceLastCheck = 0
            lastAnalyzedAt = Date()
            isAnalyzing = true
            let recent = Array(appState.segments.suffix(8))
            Task { @MainActor [weak self] in
                await self?.runScout(recentSegments: recent, recordingID: recordingID)
                self?.isAnalyzing = false
            }
        default:
            break
        }
    }

    private func runScout(recentSegments: [Segment], recordingID: String) async {
        guard let appState, !recentSegments.isEmpty else { return }
        let contextText = InsightService.formatTranscript(recentSegments)
        let client = LLMClient(settings: appState.settings)

        // Step 1: Detect if there is a concrete question/topic worth researching.
        let extractSystem = """
        你是会议后台智能哨兵。判断最近几句对话中是否存在需要查阅历史资料、\
        确认过往结论或整理方案雏形的问题/需求。
        如果有，只输出 JSON：{"needed": true, "title": "不超过14字的主题", "query": "2-4个核心检索关键词"}
        如果只是寒暄或普通陈述，只输出：{"needed": false}
        """
        guard let reply = try? await client.chat(system: extractSystem, user: contextText, temperature: 0.1),
              let parsed = Self.parseJSON(reply),
              (parsed["needed"] as? Bool) == true,
              let query = parsed["query"] as? String, !query.isEmpty
        else { return }

        let title = (parsed["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? query
        let hits = await appState.connectors.searchAll(
            query: query,
            settings: appState.settings,
            store: appState.store,
            currentRecordingID: recordingID,
            perSourceLimit: 3
        )

        let hitsText = hits.isEmpty
            ? "（外部数据源暂无直接匹配结果，请结合当前会议上下文直接给出简明思路或行动建议雏形）"
            : hits.map { "[\($0.sourceName)] \($0.title)：\($0.snippet)" }.joined(separator: "\n")

        let synthSystem = """
        你是 Resona 会议后台助手。请结合「当前对话上下文」与「关联数据源检索结果」，\
        用 2–4 句话精炼给出答案或方案雏形，直接供参会者参考，不要废话。
        """
        let synthUser = "主题：\(title)\n\n当前对话：\n\(contextText)\n\n关联数据源：\n\(hitsText)"
        guard let answer = try? await client.chat(system: synthSystem, user: synthUser, temperature: 0.2),
              !answer.isEmpty
        else { return }

        let item = LiveSproutItem(title: title, answer: answer, sources: hits, isCopilotAnswer: false)
        appState.liveSprouts.insert(item, at: 0)
        appState.persistSproutAsQA(item, recordingID: recordingID)
        appState.eventBus.publish(.tentacleInsightReady(title: title, body: answer, recordingID: recordingID))
    }

    /// Answer a direct user question (from Whisper voice mode or text input)
    /// using live meeting context + all configured connectors.
    func answerCopilot(question: String, recentSegments: [Segment], recordingID: String?) async {
        guard let appState, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard appState.insightConfigured else {
            appState.lastError = appState.settings.l10n.t("error.aiNotConfigured")
            return
        }
        appState.copilotThinking = true
        defer { appState.copilotThinking = false }

        let hits = await appState.connectors.searchAll(
            query: question,
            settings: appState.settings,
            store: appState.store,
            currentRecordingID: recordingID,
            perSourceLimit: 4
        )
        let contextText = recentSegments.isEmpty
            ? "（当前无正在进行的会议上下文）"
            : InsightService.formatTranscript(Array(recentSegments.suffix(15)))
        let hitsText = hits.isEmpty
            ? "（未从历史记录/Notion/飞书检索到额外文档）"
            : hits.map { "[\($0.sourceName)] \($0.title)：\($0.snippet)" }.joined(separator: "\n")

        let client = LLMClient(settings: appState.settings)
        let system = """
        你是 Resona 桌面智能助手（八爪鱼中枢）。用户在开会或工作时向你私密提问或下达指令。\
        请结合「当前会议上下文」与「多数据源检索结果」，简洁、结构化、直接地回答用户的问题或生成方案雏形。
        """
        let user = "用户问题/指令：\(question)\n\n会议上下文：\n\(contextText)\n\n多数据源检索：\n\(hitsText)"

        do {
            let answer = try await client.chat(system: system, user: user, temperature: 0.2)
            let item = LiveSproutItem(
                title: question,
                answer: answer,
                sources: hits,
                isCopilotAnswer: true
            )
            appState.liveSprouts.insert(item, at: 0)
            if let recordingID {
                appState.persistSproutAsQA(item, recordingID: recordingID)
            }
            appState.eventBus.publish(.tentacleInsightReady(
                title: question, body: answer, recordingID: recordingID ?? ""
            ))
        } catch {
            appState.lastError = "\(error)"
        }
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
