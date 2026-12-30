import Foundation

enum LibraryQAEmptyError: Error {
    case noLocalEvidence
}

/// Connects `IntelligenceStore` Copilot, Ask Pet, Detail Recording Q&A,
/// Cross-Library Q&A, and Scout `allowAutoScout` HTTP Skills into the unified Agent Hub.
extension IntelligenceStore {
    var hasAgentCapabilities: Bool {
        agentHub.skillService.skills.contains(where: \.enabled)
            || agentHub.mcpService.servers.contains(where: \.enabled)
    }

    var canRunCopilotWithCurrentMode: Bool {
        if settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue {
            return true
        }
        return isConfigured
    }

    private var activeAgentModelLabel: String {
        let mode = AgentExecutionMode(rawValue: settings.agentExecutionMode) ?? .builtIn
        if mode == .externalAgent {
            return "External · \(agentHub.externalRunner.config.preset.rawValue)"
        }
        return currentModelName
    }

    // MARK: - Copilot & Ask Pet

    func executeAgentCopilot(
        question: String,
        recentSegments: [Segment],
        recordingID: String?,
        screenContextOverride: String?,
        history: [(question: String, answer: String)],
        includeDesktopTools: Bool = false,
        onPartial: (@Sendable (String) -> Void)?,
        onStepStart: (@MainActor @Sendable (UUID, PetChatStep.Kind, String, String?) -> Void)? = nil,
        onStepFinish: (@MainActor @Sendable (UUID, PetChatStep.Status, String?) -> Void)? = nil
    ) async throws -> LiveSproutItem {
        if let agentService {
            return try await agentService.executeCopilot(
                question: question,
                contextSegments: recentSegments,
                recordingID: recordingID,
                history: history,
                onPartial: onPartial
            )
        }
        let isChinese = settings.l10n.isChinese
        let mode = AgentExecutionMode(rawValue: settings.agentExecutionMode) ?? .builtIn

        if mode == .externalAgent {
            defer { agentHub.activeToolStatus = nil }
            let excerpt = InsightService.formatTranscript(Array(recentSegments.suffix(15)))
            let screenText = screenContextOverride ?? scoutScreenContext()
            let skillsBlock = SkillPromptCatalog.summaryBlock(
                skills: agentHub.skillService.skills,
                isChinese: isChinese
            )
            let answer = try await agentHub.externalRunner.ask(
                question: question,
                transcriptExcerpt: excerpt,
                screenContext: screenText,
                history: history,
                installedSkillsSummary: skillsBlock,
                isChinese: isChinese,
                onStatus: { status in
                    self.agentHub.activeToolStatus = status
                }
            )
            return LiveSproutItem(
                title: question,
                answer: answer,
                sources: [],
                failureNote: nil,
                isCopilotAnswer: true
            )
        }

        let desktopToolsAvailable = includeDesktopTools && agentHub.desktopBridge != nil
        if !hasAgentCapabilities && !desktopToolsAvailable {
            guard let scout = self.scoutForAgent else {
                throw SkillServiceError.missingContent(settings.l10n.t("error.aiNotConfigured"))
            }
            return try await scout.answerCopilot(
                question: question,
                recentSegments: recentSegments,
                recordingID: recordingID,
                screenContextOverride: screenContextOverride,
                history: history,
                onPartial: onPartial
            )
        }

        let client = LLMClient(settings: settings)
        let effectiveScreen = screenContextOverride ?? scoutScreenContext()
        do {
            let answer = try await AgentRuntime.answer(
                question: question,
                recentSegments: recentSegments,
                recordingID: recordingID,
                screenContext: effectiveScreen,
                history: history,
                client: client,
                settings: settings,
                library: library,
                searchConnectors: { [weak self] q, recID, limit in
                    guard let self else { return ConnectorSearchReport() }
                    return await self.searchConnectors(
                        query: q, currentRecordingID: recID,
                        perSourceLimit: limit, includeAutoScoutSkills: false,
                        excluding: self.settings.historySourceEnabled ? ["resona-history"] : []
                    )
                },
                hub: agentHub,
                includeDesktopTools: includeDesktopTools,
                onPartial: onPartial,
                onStepStart: onStepStart,
                onStepFinish: onStepFinish
            )
            return LiveSproutItem(
                title: question,
                answer: answer,
                sources: [],
                failureNote: nil,
                isCopilotAnswer: true
            )
        } catch AgentToolsUnsupportedError.unsupported {
            // Provider rejected OpenAI/Anthropic tool schemas: degrade gracefully to
            // Freefall's pure single-stream line protocol (needs zero tools schema!)
            // when desktop control is enabled, otherwise plain Scout Q&A.
            if desktopToolsAvailable, let bridge = agentHub.desktopBridge {
                var extraParts: [String] = []
                let excerpt = InsightService.formatTranscript(Array(recentSegments.suffix(15)))
                if !excerpt.isEmpty { extraParts.append("Transcript:\n\(excerpt)") }
                if !effectiveScreen.isEmpty { extraParts.append(effectiveScreen) }
                let answer = try await bridge.freefallFallback(
                    question,
                    extraParts.joined(separator: "\n\n"),
                    onPartial
                )
                return LiveSproutItem(
                    title: question,
                    answer: answer,
                    sources: [],
                    failureNote: nil,
                    isCopilotAnswer: true
                )
            }
            guard let scout = self.scoutForAgent else {
                throw SkillServiceError.missingContent(settings.l10n.t("error.aiNotConfigured"))
            }
            return try await scout.answerCopilot(
                question: question,
                recentSegments: recentSegments,
                recordingID: recordingID,
                screenContextOverride: screenContextOverride,
                history: history,
                onPartial: onPartial
            )
        }
    }

    // MARK: - Unified Recording & Cross-Library Q&A

    func executeAgentRecordingQA(
        question: String,
        recording: Recording,
        segments: [Segment],
        screenTexts: [ScreenTextEntry],
        history: [(question: String, answer: String)] = [],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String) {
        if let agentService {
            return try await agentService.executeRecordingQA(
                question: question,
                recording: recording,
                segments: segments,
                screenTexts: screenTexts,
                history: history,
                onPartial: onPartial
            )
        }
        let mode = AgentExecutionMode(rawValue: settings.agentExecutionMode) ?? .builtIn
        if mode == .builtIn && !hasAgentCapabilities {
            let answer = try await insightService.ask(
                question: question,
                recording: recording,
                segments: segments,
                screenTexts: screenTexts,
                history: history,
                emptyTranscriptMessage: settings.l10n.t("insight.noTranscript"),
                onPartial: onPartial
            )
            return (answer, currentModelName)
        }

        let isChinese = settings.l10n.isChinese
        let screenContext = MinutesSourceComposer.contextBlock(
            source: recording.sourceContext,
            screenTexts: screenTexts,
            isChinese: isChinese
        )
        let titleHeader = isChinese ? "当前记录标题：\(recording.title)" : "Recording title: \(recording.title)"
        let combinedContext = screenContext.isEmpty ? titleHeader : "\(titleHeader)\n\n\(screenContext)"

        if mode == .externalAgent {
            defer { agentHub.activeToolStatus = nil }
            let transcript = MinutesPlanner.cap(InsightService.formatTranscript(segments), budget: 12_000)
            let skillsBlock = SkillPromptCatalog.summaryBlock(
                skills: agentHub.skillService.skills,
                isChinese: isChinese
            )
            let answer = try await agentHub.externalRunner.ask(
                question: question,
                transcriptExcerpt: transcript,
                screenContext: combinedContext,
                history: history,
                installedSkillsSummary: skillsBlock,
                isChinese: isChinese,
                onStatus: { status in
                    self.agentHub.activeToolStatus = status
                }
            )
            return (answer, activeAgentModelLabel)
        }

        let client = LLMClient(settings: settings)
        let guidance = isChinese
            ? "回答时请优先依据当前记录逐字稿，可引用关键时间点（如 [03:25]）；如需外部事实再使用已安装的 Skills 或 MCP 工具补充。"
            : "Ground your answer in the provided recording transcript with timestamps (e.g. [03:25]), and consult Skills or MCP tools when external facts are needed."
        do {
            let answer = try await AgentRuntime.answer(
                question: question,
                recentSegments: segments,
                recordingID: recording.id,
                screenContext: combinedContext,
                history: history,
                client: client,
                settings: settings,
                library: library,
                searchConnectors: { [weak self] q, recID, limit in
                    guard let self else { return ConnectorSearchReport() }
                    return await self.searchConnectors(
                        query: q, currentRecordingID: recID,
                        perSourceLimit: limit, includeAutoScoutSkills: false,
                        excluding: self.settings.historySourceEnabled ? ["resona-history"] : []
                    )
                },
                hub: agentHub,
                transcriptSegmentLimit: 0,
                extraGuidance: guidance,
                onPartial: onPartial
            )
            return (answer, activeAgentModelLabel)
        } catch AgentToolsUnsupportedError.unsupported {
            let answer = try await insightService.ask(
                question: question,
                recording: recording,
                segments: segments,
                screenTexts: screenTexts,
                history: history,
                emptyTranscriptMessage: settings.l10n.t("insight.noTranscript"),
                onPartial: onPartial
            )
            return (answer, currentModelName)
        }
    }

    func executeAgentLibraryQA(
        question: String,
        candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)],
        history: [(question: String, answer: String)] = [],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String) {
        if let agentService {
            return try await agentService.executeLibraryQA(
                question: question,
                candidates: candidates,
                history: history,
                onPartial: onPartial
            )
        }
        let chunks = LibrarySearchScorer.selectEvidence(question: question, candidates: candidates)
        let mode = AgentExecutionMode(rawValue: settings.agentExecutionMode) ?? .builtIn

        if mode == .builtIn && !hasAgentCapabilities {
            guard !chunks.isEmpty else {
                throw LibraryQAEmptyError.noLocalEvidence
            }
            let answer = try await insightService.askAcrossLibrary(
                question: question,
                chunks: chunks,
                history: history,
                onPartial: onPartial
            )
            return (answer, currentModelName)
        }

        let isChinese = settings.l10n.isChinese
        let evidenceContext: String
        if chunks.isEmpty {
            evidenceContext = isChinese
                ? "（本地录音资料库暂未匹配到相关历史片段；请直接使用已安装的 Skills 或 MCP 工具查询。）"
                : "(No matching snippets in local recordings; please query installed Skills or MCP tools directly.)"
        } else {
            let formatted = LibrarySearchScorer.formatPromptContext(chunks: chunks)
            evidenceContext = (isChinese
                ? "本地历史记录相关证据片段（引用具体会议时请使用 `[《记录标题》 mm:ss](resona://recording/<recordingID>?t=<sec>)` 格式保留链接）：\n"
                : "Matching local recording evidence (cite local meetings using `[<title> mm:ss](resona://recording/<recordingID>?t=<sec>)`):\n")
                + formatted
        }

        if mode == .externalAgent {
            defer { agentHub.activeToolStatus = nil }
            let skillsBlock = SkillPromptCatalog.summaryBlock(
                skills: agentHub.skillService.skills,
                isChinese: isChinese
            )
            let answer = try await agentHub.externalRunner.ask(
                question: question,
                transcriptExcerpt: evidenceContext,
                screenContext: "",
                history: history,
                installedSkillsSummary: skillsBlock,
                isChinese: isChinese,
                onStatus: { status in
                    self.agentHub.activeToolStatus = status
                }
            )
            return (answer, activeAgentModelLabel)
        }

        let client = LLMClient(settings: settings)
        let guidance = isChinese
            ? "这是跨库全局问答。请结合本地历史证据片段，并按需调用 Skills / MCP 工具补全外部资料；引用本地记录时务必保留可点击链接 `[《记录标题》 mm:ss](resona://recording/<recordingID>?t=<sec>)`。"
            : "This is a cross-library Q&A. Combine local recording evidence with Skills/MCP tools as needed, preserving clickable citations `[<title> mm:ss](resona://recording/<recordingID>?t=<sec>)`."
        do {
            let answer = try await AgentRuntime.answer(
                question: question,
                recentSegments: [],
                recordingID: nil,
                screenContext: evidenceContext,
                history: history,
                client: client,
                settings: settings,
                library: library,
                searchConnectors: { [weak self] q, recID, limit in
                    guard let self else { return ConnectorSearchReport() }
                    return await self.searchConnectors(
                        query: q, currentRecordingID: recID,
                        perSourceLimit: limit, includeAutoScoutSkills: false,
                        excluding: self.settings.historySourceEnabled ? ["resona-history"] : []
                    )
                },
                hub: agentHub,
                extraGuidance: guidance,
                onPartial: onPartial
            )
            return (answer, activeAgentModelLabel)
        } catch AgentToolsUnsupportedError.unsupported {
            guard !chunks.isEmpty else {
                throw LibraryQAEmptyError.noLocalEvidence
            }
            let answer = try await insightService.askAcrossLibrary(
                question: question,
                chunks: chunks,
                history: history,
                onPartial: onPartial
            )
            return (answer, currentModelName)
        }
    }

    // MARK: - Auto-Scout HTTP Skills Bridge (Read-only Practice A + Practice B)

    func searchAutoScoutSkills(
        query: String,
        perSourceLimit: Int
    ) async -> ConnectorSearchReport<SourceHit> {
        let candidates = agentHub.skillService.skills.filter {
            $0.enabled && $0.mode == .http && $0.allowAutoScout
        }
        guard !candidates.isEmpty else { return ConnectorSearchReport() }

        let client = LLMClient.fastTask(settings: settings)
        let skillService = agentHub.skillService

        typealias IndexedOutcome = (Int, String, String, SourceSearchOutcome<SourceHit>)
        let outcomes = await withTaskGroup(of: IndexedOutcome?.self) { group in
            for (idx, skill) in candidates.enumerated() {
                group.addTask { @MainActor in
                    if !skill.scoutQueryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // Practice A: 0-token direct read-only GET template
                        let outcome = await skillService.searchHTTP(skill: skill, query: query, limit: perSourceLimit)
                        return (idx, "skill:\(skill.id)", skill.name, outcome)
                    } else if client.isConfigured,
                              let loaded = skillService.loadSkillMarkdown(idOrName: skill.id),
                              !loaded.markdown.isEmpty {
                        // Practice B: lightweight single-step read-only GET selection from SKILL.md
                        let outcome = await AgentRuntime.scoutLookupHTTP(
                            skill: skill,
                            markdown: loaded.markdown,
                            query: query,
                            limit: perSourceLimit,
                            client: client,
                            skillService: skillService
                        )
                        return (idx, "skill:\(skill.id)", skill.name, outcome)
                    }
                    return nil
                }
            }
            var collected: [IndexedOutcome] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected.sorted { $0.0 < $1.0 }
        }
        return ConnectorAggregation.report(outcomes.map {
            (sourceID: $0.1, sourceName: $0.2, outcome: $0.3)
        })
    }
}
