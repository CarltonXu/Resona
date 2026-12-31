import Foundation
import OSLog

/// Bridge connecting the Intelligence Agent Hub to Resona's Freefall desktop engine
/// without coupling Intelligence directly to AppKit / Accessibility frameworks.
struct DesktopAgentBridge {
    let attachedWindowSummary: @MainActor () -> String?
    let operate: @MainActor (_ goal: String, _ onStatus: @MainActor @escaping (String) -> Void) async throws -> String
    let watchVideo: @MainActor () -> String
    let freefallFallback: @MainActor (
        _ goal: String,
        _ extraContext: String,
        _ onPartial: (@Sendable (String) -> Void)?
    ) async throws -> String
}

/// Shared @MainActor hub owning Skills (`SkillService`), MCP servers (`MCPClientService`),
/// and External Local Agent runners (`ExternalAgentRunner`), plus live tool-call status
/// for Copilot / Pet Chat indicators.
@MainActor
final class AgentHubStore: ObservableObject {
    let skillService: SkillService
    let mcpService: MCPClientService
    let externalRunner: ExternalAgentRunner
    var desktopBridge: DesktopAgentBridge?

    /// Human-readable status while an agent step executes (e.g. "正在读取 chatshub-reader…").
    @Published var activeToolStatus: String?

    init() {
        self.skillService = SkillService()
        self.mcpService = MCPClientService()
        self.externalRunner = ExternalAgentRunner()
    }

    func reloadAll() {
        skillService.reload()
        mcpService.closeAllSessions()
        mcpService.reload()
        externalRunner.refreshDetectedBinaries()
    }
}

enum AgentToolsUnsupportedError: Error {
    case unsupported(Error)
}

/// Native Swift tool-calling ReAct runtime (Architecture #1) combining
/// progressive-disclosure Skills, bounded HTTP/CLI executors, local history search,
/// legacy connectors (Notion/Feishu/HTTP), and MCP tools.
enum AgentRuntime {
    private static let logger = Logger(subsystem: "com.carlton.resona", category: "Agent")

    @MainActor
    static func answer(
        question: String,
        recentSegments: [Segment],
        recordingID: String?,
        screenContext: String,
        history: [(question: String, answer: String)],
        client: LLMClient,
        settings: AppSettings,
        library: LibraryStore,
        searchConnectors: @escaping (String, String?, Int) async -> ConnectorSearchReport<SourceHit>,
        hub: AgentHubStore,
        transcriptSegmentLimit: Int = 15,
        extraGuidance: String = "",
        includeDesktopTools: Bool = false,
        onPartial: (@Sendable (String) -> Void)? = nil,
        onStepStart: (@MainActor @Sendable (UUID, PetChatStep.Kind, String, String?) -> Void)? = nil,
        onStepFinish: (@MainActor @Sendable (UUID, PetChatStep.Status, String?) -> Void)? = nil
    ) async throws -> String {
        let isChinese = settings.l10n.isChinese
        let startedAt = Date()
        defer { hub.activeToolStatus = nil }

        // Parallelize uncached MCP discovery with a 5s ceiling; servers whose previous
        // discovery errored are retried automatically after a 60s cooldown (or immediately on edit).
        let uncachedMCP = hub.mcpService.servers.filter {
            $0.enabled && hub.mcpService.shouldAttemptDiscovery(for: $0.id)
        }
        if !uncachedMCP.isEmpty {
            hub.activeToolStatus = isChinese ? "正在并发探测 MCP 工具…" : "Discovering MCP tools…"
            let mcpID = UUID()
            onStepStart?(mcpID, .tool, isChinese ? "探测 MCP 工具列表" : "Discovering MCP tools", "\(uncachedMCP.count) servers")
            let mcpService = hub.mcpService
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await withTaskGroup(of: Void.self) { inner in
                        for srv in uncachedMCP {
                            inner.addTask { @MainActor in
                                _ = try? await mcpService.refreshTools(for: srv.id)
                            }
                        }
                        await inner.waitForAll()
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(5))
                }
                _ = await group.next()
                group.cancelAll()
            }
            onStepFinish?(mcpID, .done, nil)
        }

        let enabledSkills = hub.skillService.skills.filter(\.enabled)
        let mcpTools = hub.mcpService.allEnabledTools

        var markdownBySkillID: [String: String] = [:]
        if enabledSkills.count <= 2 {
            for skill in enabledSkills {
                if let loaded = hub.skillService.loadSkillMarkdown(idOrName: skill.id) {
                    markdownBySkillID[skill.id] = loaded.markdown
                }
            }
        }
        let (catalogBlock, skillsInlined) = SkillPromptCatalog.inlinedCatalogBlock(
            skills: enabledSkills,
            markdownBySkillID: markdownBySkillID,
            isChinese: isChinese
        )

        let transcriptBudget = transcriptSegmentLimit == 0 ? 32_000 : 12_000
        let rawTranscriptForPrompt: String
        let excerpt: String
        if !recentSegments.isEmpty {
            let slice = transcriptSegmentLimit > 0
                ? Array(recentSegments.suffix(transcriptSegmentLimit))
                : recentSegments
            rawTranscriptForPrompt = InsightService.formatTranscript(slice)
            excerpt = MinutesPlanner.cap(rawTranscriptForPrompt, budget: transcriptBudget)
        } else {
            rawTranscriptForPrompt = ""
            excerpt = ""
        }
        let transcriptWasCapped = rawTranscriptForPrompt.count > excerpt.count

        var tools: [AgentToolDefinition] = []
        var mcpLookup: [String: MCPToolInfo] = [:]

        if transcriptWasCapped && !recentSegments.isEmpty {
            tools.append(AgentToolDefinition(
                name: "search_current_recording",
                description: "Search keywords inside the omitted/middle segments of the current recording's full transcript.",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("Keywords or speaker name to search in this recording")]),
                    ]),
                    "required": .array([.string("query")]),
                ]
            ))
        }

        if settings.historySourceEnabled {
            tools.append(AgentToolDefinition(
                name: "search_resona_history",
                description: "Search past meetings, memos, voice notes, and summaries stored locally in Resona.",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("Short keyword query")]),
                        "limit": .object(["type": .string("integer"), "description": .string("Max results (1-8)")]),
                    ]),
                    "required": .array([.string("query")]),
                ]
            ))
        }

        if settings.activeExternalConnectorCount > 0 {
            tools.append(AgentToolDefinition(
                name: "search_connectors",
                description: "Search enabled external knowledge connectors (Notion, Feishu, or Custom HTTP connector).",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("Search query keywords")]),
                    ]),
                    "required": .array([.string("query")]),
                ]
            ))
        }

        if !enabledSkills.isEmpty && !skillsInlined {
            tools.append(AgentToolDefinition(
                name: "load_skill",
                description: "Load the full SKILL.md manual and API instructions for an installed skill before invoking skill_http_request or skill_cli_exec.",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "skill_id": .object(["type": .string("string"), "description": .string("Skill ID or name from catalog")]),
                    ]),
                    "required": .array([.string("skill_id")]),
                ]
            ))
        }

        if enabledSkills.contains(where: { $0.mode == .http }) {
            tools.append(AgentToolDefinition(
                name: "skill_http_request",
                description: "Execute an authenticated HTTP GET or POST call strictly against the bound origin and allowed path prefixes of an installed HTTP skill.",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "skill_id": .object(["type": .string("string"), "description": .string("Target HTTP skill ID")]),
                        "method": .object(["type": .string("string"), "description": .string("GET or POST")]),
                        "path": .object(["type": .string("string"), "description": .string("Relative path and query string, e.g. /api/v2/messages?q=xxx")]),
                        "json_body": .object(["type": .string("string"), "description": .string("Optional JSON string body for POST")]),
                    ]),
                    "required": .array([.string("skill_id"), .string("path")]),
                ]
            ))
        }

        if enabledSkills.contains(where: { $0.mode == .cli }) {
            tools.append(AgentToolDefinition(
                name: "skill_cli_exec",
                description: "Execute an allowlisted read-only subcommand for an installed CLI skill (no shell, passes arguments directly).",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "skill_id": .object(["type": .string("string"), "description": .string("Target CLI skill ID")]),
                        "args": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                            "description": .string("Argument array, e.g. [\"msg\", \"search\", \"--query\", \"上线\"]"),
                        ]),
                    ]),
                    "required": .array([.string("skill_id"), .string("args")]),
                ]
            ))
        }

        for (index, mcpTool) in mcpTools.enumerated() {
            var candidateName = sanitizeToolName("mcp_\(mcpTool.serverID)_\(mcpTool.name)")
            if mcpLookup[candidateName] != nil {
                candidateName = sanitizeToolName("\(candidateName)_\(index)")
            }
            mcpLookup[candidateName] = mcpTool
            let desc = mcpTool.description.isEmpty
                ? "MCP tool '\(mcpTool.name)' from \(mcpTool.serverName)"
                : "[\(mcpTool.serverName)] \(mcpTool.description)"
            tools.append(AgentToolDefinition(
                name: candidateName,
                description: desc,
                parametersSchema: mcpTool.inputSchema
            ))
        }

        let hasDesktopTools = includeDesktopTools && (hub.desktopBridge != nil)
        if hasDesktopTools {
            tools.append(AgentToolDefinition(
                name: "desktop_operate",
                description: """
                Operate macOS applications, browsers, or the attached window via Freefall UI automation (Accessibility tree + Window screenshot vision + real mouse/keyboard input).
                Use this whenever the user asks to click/press/tap/toggle/select anything on screen, fill inputs/forms, scroll, switch tabs or settings views, open or close apps/URLs, or interact with GUI controls regardless of colloquial phrasing.
                Do NOT call this for pure questions, summaries, explanations, or reply drafts that only read screen text or transcripts.
                """,
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([
                        "goal": .object([
                            "type": .string("string"),
                            "description": .string("Complete, self-contained natural-language description of the UI action to perform, preserving button names, URLs, app names, or text to enter."),
                        ]),
                    ]),
                    "required": .array([.string("goal")]),
                ]
            ))
            tools.append(AgentToolDefinition(
                name: "watch_browser_video",
                description: "Attach to the active browser video and start real-time system audio transcription + visual keyframe analysis to summarize the video. Call when the user wants to watch/listen to the currently open video and get a summary.",
                parametersSchema: [
                    "type": .string("object"),
                    "properties": .object([:]),
                ]
            ))
        }

        let systemPrompt = buildSystemPrompt(
            catalogBlock: catalogBlock,
            skillsInlined: skillsInlined,
            extraGuidance: extraGuidance,
            hasDesktopTools: hasDesktopTools,
            isChinese: isChinese
        )

        var userParts: [String] = []
        if hasDesktopTools, let windowSummary = hub.desktopBridge?.attachedWindowSummary(),
           !windowSummary.isEmpty {
            userParts.append(windowSummary)
        }
        if !excerpt.isEmpty {
            userParts.append((isChinese ? "相关录音逐字稿：\n" : "Recording transcript:\n") + excerpt)
        }
        if !screenContext.isEmpty {
            userParts.append(screenContext)
        }
        if !history.isEmpty {
            let prior = history.suffix(6).map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            userParts.append((isChinese ? "此前对话上下文：\n" : "Previous turns:\n") + prior)
        }
        userParts.append((isChinese ? "当前问题/指令：" : "User question/request: ") + question)

        let baseQuestionPrompt = userParts.joined(separator: "\n\n")
        var conversation: [AgentChatMessage] = [
            .user(baseQuestionPrompt)
        ]
        var gatheredNotes: [String] = []

        final class TurnStreamBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var text = ""
            func reset() { lock.lock(); text = ""; lock.unlock() }
            func append(_ delta: String) -> String {
                lock.lock()
                text += delta
                let snap = text
                lock.unlock()
                return snap
            }
        }
        let streamBuffer = TurnStreamBuffer()

        for step in 0..<SkillSecurityPolicy.maxAgentSteps {
            try Task.checkCancellation()
            hub.activeToolStatus = step == 0
                ? (isChinese ? "正在分析并规划工具调用…" : "Planning tools…")
                : (isChinese ? "正在综合工具结果（第 \(step + 1) 步）…" : "Synthesizing step \(step + 1)…")
            let planStepID = UUID()
            onStepStart?(
                planStepID,
                .plan,
                step == 0
                    ? (isChinese ? "分析问题并规划步骤" : "Planning response & tools")
                    : (isChinese ? "综合第 \(step + 1) 轮结果" : "Synthesizing step \(step + 1)"),
                nil
            )

            streamBuffer.reset()
            let deltaCallback: (@Sendable (String) -> Void)?
            if let emit = onPartial {
                deltaCallback = { @Sendable delta in
                    emit(streamBuffer.append(delta))
                }
            } else {
                deltaCallback = nil
            }

            let turn: AgentTurnResponse
            do {
                turn = try await client.chatWithTools(
                    system: systemPrompt,
                    messages: conversation,
                    tools: tools,
                    temperature: 0.25,
                    onDelta: deltaCallback
                )
            } catch {
                onStepFinish?(planStepID, .failed, error.localizedDescription)
                onPartial?("")
                if step == 0 && isToolsUnsupportedError(error) {
                    throw AgentToolsUnsupportedError.unsupported(error)
                }
                throw error
            }

            if turn.toolCalls.isEmpty {
                let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    onStepFinish?(planStepID, .failed, nil)
                    throw CaptureError.message(settings.l10n.t("error.aiParse"))
                }
                onStepFinish?(planStepID, .done, nil)
                let ms = Int((Date().timeIntervalSince(startedAt) * 1000).rounded())
                Self.logger.info("AgentRuntime answered in \(step + 1) steps (\(ms)ms)")
                return text
            }

            onStepFinish?(
                planStepID,
                .done,
                isChinese ? "调用 \(turn.toolCalls.count) 项工具" : "\(turn.toolCalls.count) tool(s)"
            )
            // Clear any speculative pre-tool prose before running tools concurrently.
            onPartial?("")
            conversation.append(.assistant(turn.text, toolCalls: turn.toolCalls))

            let toolNames = turn.toolCalls.map(\.name).joined(separator: "、")
            hub.activeToolStatus = isChinese
                ? "正在并发执行工具：\(toolNames)…"
                : "Running tools: \(toolNames)…"

            let indexedResults = await withTaskGroup(of: (Int, AgentToolResult).self) { group in
                for (idx, call) in turn.toolCalls.enumerated() {
                    group.addTask { @MainActor in
                        let stepID = UUID()
                        let stepKind: PetChatStep.Kind = call.name == "desktop_operate" ? .action : (call.name == "watch_browser_video" ? .video : .tool)
                        let meta = toolStepMeta(call: call, mcpLookup: mcpLookup, isChinese: isChinese)
                        onStepStart?(stepID, stepKind, meta.title, meta.detail)
                        let res = await executeToolCall(
                            call: call,
                            recentSegments: recentSegments,
                            recordingID: recordingID,
                            library: library,
                            searchConnectors: searchConnectors,
                            mcpLookup: mcpLookup,
                            hub: hub,
                            isChinese: isChinese
                        )
                        let summary = res.isError
                            ? String(res.output.prefix(60))
                            : (isChinese ? "已返回数据 (\(res.output.count) 字)" : "\(res.output.count) chars")
                        onStepFinish?(stepID, res.isError ? .failed : .done, summary)
                        return (idx, res)
                    }
                }
                var collected: [(Int, AgentToolResult)] = []
                for await pair in group {
                    collected.append(pair)
                }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            for result in indexedResults {
                conversation.append(.tool(result))
                gatheredNotes.append("[\(result.name)] \(SkillSecurityPolicy.truncatedOutput(result.output, limit: 2_500))")
            }
        }

        // Max tool steps reached: collapse gathered tool outputs cleanly into a single plain user prompt
        // with tools disabled (prevents Anthropic/OpenAI errors from orphaned tool_use/tool blocks).
        hub.activeToolStatus = isChinese ? "正在整理最终结论…" : "Finalizing answer…"
        streamBuffer.reset()
        let finalDeltaCallback: (@Sendable (String) -> Void)?
        if let emit = onPartial {
            finalDeltaCallback = { @Sendable delta in
                emit(streamBuffer.append(delta))
            }
        } else {
            finalDeltaCallback = nil
        }
        let synthesisPrompt = """
        \(baseQuestionPrompt)

        --- Tool Results ---
        \(gatheredNotes.joined(separator: "\n\n"))

        \(isChinese ? "已达到单次调用上限，请基于以上已获取的信息直接给出完整回答。" : "Tool step limit reached. Please provide the best final answer based on gathered information.")
        """
        let finalTurn = try await client.chatWithTools(
            system: systemPrompt,
            messages: [.user(synthesisPrompt)],
            tools: [],
            temperature: 0.25,
            onDelta: finalDeltaCallback
        )
        let finalOut = finalTurn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalOut.isEmpty else {
            throw CaptureError.message(settings.l10n.t("error.aiParse"))
        }
        return finalOut
    }

    private static func toolStepMeta(
        call: AgentToolCall,
        mcpLookup: [String: MCPToolInfo],
        isChinese: Bool
    ) -> (title: String, detail: String?) {
        let args = parseArgs(call.argumentsJSON)
        switch call.name {
        case "search_current_recording":
            let q = args["query"] as? String
            return (isChinese ? "检索当前录音片段" : "Search recording transcript", q)
        case "search_resona_history":
            let q = args["query"] as? String
            return (isChinese ? "检索历史会议记录" : "Search past meetings", q)
        case "search_connectors":
            let q = args["query"] as? String
            return (isChinese ? "检索外部知识连接器" : "Search external connectors", q)
        case "load_skill":
            let id = args["skill_id"] as? String
            return (isChinese ? "加载 Skill 手册" : "Load Skill manual", id)
        case "skill_http_request":
            let skill = (args["skill_id"] as? String) ?? "skill"
            let path = args["path"] as? String
            return (isChinese ? "调用 \(skill) HTTP 接口" : "Call \(skill) HTTP API", path)
        case "skill_cli_exec":
            let skill = (args["skill_id"] as? String) ?? "cli"
            let cliArgs = (args["args"] as? [String])?.joined(separator: " ")
            return (isChinese ? "执行 \(skill) CLI" : "Run \(skill) CLI", cliArgs)
        case "desktop_operate":
            let goal = args["goal"] as? String
            return (isChinese ? "Freefall 桌面界面操作" : "Freefall desktop action", goal.map { String($0.prefix(60)) })
        case "watch_browser_video":
            return (isChinese ? "启动浏览器看视频分析" : "Start Browser Video Watch", nil)
        default:
            if let mcp = mcpLookup[call.name] {
                return (
                    isChinese ? "MCP · \(mcp.serverName)" : "MCP · \(mcp.serverName)",
                    mcp.name
                )
            }
            return (call.name, nil)
        }
    }

    @MainActor
    private static func executeToolCall(
        call: AgentToolCall,
        recentSegments: [Segment],
        recordingID: String?,
        library: LibraryStore,
        searchConnectors: @escaping (String, String?, Int) async -> ConnectorSearchReport<SourceHit>,
        mcpLookup: [String: MCPToolInfo],
        hub: AgentHubStore,
        isChinese: Bool
    ) async -> AgentToolResult {
        let args = parseArgs(call.argumentsJSON)

        switch call.name {
        case "search_current_recording":
            let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Empty query.", isError: true)
            }
            let terms = LibrarySearch.terms(from: query)
            let matches = recentSegments.filter { seg in
                let hay = seg.text.lowercased()
                return hay.contains(query.lowercased()) || terms.contains { hay.contains($0) }
            }.prefix(20)
            let formatted = matches.isEmpty
                ? "No segments in current recording matched '\(query)'."
                : InsightService.formatTranscript(Array(matches))
            return AgentToolResult(toolCallID: call.id, name: call.name, output: formatted, isError: false)

        case "search_resona_history":
            let query = (args["query"] as? String) ?? ""
            let limit = max(1, min(8, (args["limit"] as? Int) ?? 4))
            hub.activeToolStatus = isChinese ? "正在检索本地录音历史…" : "Searching local history…"
            let hits = library.historyHits(query: query, excludeRecordingID: recordingID, limit: limit)
            let formatted = hits.isEmpty
                ? "No matching local recordings found for '\(query)'."
                : hits.map { "[\($0.title)]: \($0.snippet)" }.joined(separator: "\n")
            return AgentToolResult(toolCallID: call.id, name: call.name, output: formatted, isError: false)

        case "search_connectors":
            let query = (args["query"] as? String) ?? ""
            hub.activeToolStatus = isChinese ? "正在检索内置连接器…" : "Searching connectors…"
            let report = await searchConnectors(query, recordingID, 4)
            let hits = report.hits
            let formatted = hits.isEmpty
                ? "No hits from connectors for '\(query)'."
                : hits.map { "[\($0.sourceName)] \($0.title): \($0.snippet)" }.joined(separator: "\n")
            return AgentToolResult(toolCallID: call.id, name: call.name, output: formatted, isError: false)

        case "load_skill":
            let skillID = (args["skill_id"] as? String) ?? ""
            hub.activeToolStatus = isChinese ? "正在读取 Skill 说明：\(skillID)…" : "Loading skill \(skillID)…"
            if let loaded = hub.skillService.loadSkillMarkdown(idOrName: skillID) {
                let output = """
                Skill: \(loaded.manifest.name) (id: \(loaded.manifest.id), version: \(loaded.manifest.version), mode: \(loaded.manifest.mode.rawValue))
                \(loaded.manifest.mode == .http ? "Base URL: \(loaded.manifest.baseURL)\nAllowed path prefixes: \(loaded.manifest.allowedPathPrefixes.joined(separator: ", "))" : "Executable: \(loaded.manifest.executablePath)\nAllowed prefixes: \(loaded.manifest.allowedCommandPrefixes.joined(separator: ", "))")

                --- SKILL.md ---
                \(SkillSecurityPolicy.truncatedOutput(loaded.markdown, limit: 8_000))
                """
                return AgentToolResult(toolCallID: call.id, name: call.name, output: output, isError: false)
            }
            return AgentToolResult(toolCallID: call.id, name: call.name, output: "Skill '\(skillID)' not found.", isError: true)

        case "skill_http_request":
            let skillID = (args["skill_id"] as? String) ?? ""
            let method = ((args["method"] as? String) ?? "GET").uppercased()
            let path = (args["path"] as? String) ?? ""
            let jsonBody = args["json_body"] as? String
            hub.activeToolStatus = isChinese ? "正在调用 \(skillID) 接口…" : "Calling \(skillID)…"
            do {
                let out = try await hub.skillService.executeHTTP(
                    skillID: skillID,
                    method: method,
                    pathOrQuery: path,
                    jsonBody: jsonBody
                )
                return AgentToolResult(toolCallID: call.id, name: call.name, output: out, isError: false)
            } catch {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Error: \(error.localizedDescription)", isError: true)
            }

        case "skill_cli_exec":
            let skillID = (args["skill_id"] as? String) ?? ""
            let cliArgs = (args["args"] as? [String]) ?? []
            hub.activeToolStatus = isChinese ? "正在执行 \(skillID) CLI…" : "Running \(skillID) CLI…"
            do {
                let out = try await hub.skillService.executeCLI(skillID: skillID, args: cliArgs)
                return AgentToolResult(toolCallID: call.id, name: call.name, output: out, isError: false)
            } catch {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Error: \(error.localizedDescription)", isError: true)
            }

        case "desktop_operate":
            guard let bridge = hub.desktopBridge else {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Desktop automation bridge is unavailable.", isError: true)
            }
            let goal = ((args["goal"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !goal.isEmpty else {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Missing required parameter: goal.", isError: true)
            }
            hub.activeToolStatus = isChinese ? "⚡ 正在通过 Freefall 操作界面…" : "⚡ Operating desktop UI…"
            do {
                let out = try await bridge.operate(goal) { status in
                    hub.activeToolStatus = status
                }
                return AgentToolResult(toolCallID: call.id, name: call.name, output: out, isError: false)
            } catch is CancellationError {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Cancelled by user.", isError: true)
            } catch {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Desktop operation failed: \(error.localizedDescription)", isError: true)
            }

        case "watch_browser_video":
            guard let bridge = hub.desktopBridge else {
                return AgentToolResult(toolCallID: call.id, name: call.name, output: "Desktop video bridge is unavailable.", isError: true)
            }
            let out = bridge.watchVideo()
            return AgentToolResult(toolCallID: call.id, name: call.name, output: out, isError: false)

        default:
            if let mcpInfo = mcpLookup[call.name] {
                hub.activeToolStatus = isChinese
                    ? "正在调用 MCP [\(mcpInfo.serverName)] · \(mcpInfo.name)…"
                    : "Calling MCP \(mcpInfo.serverName) · \(mcpInfo.name)…"
                do {
                    let out = try await hub.mcpService.callTool(
                        serverID: mcpInfo.serverID,
                        toolName: mcpInfo.name,
                        arguments: args
                    )
                    return AgentToolResult(toolCallID: call.id, name: call.name, output: out, isError: false)
                } catch {
                    return AgentToolResult(toolCallID: call.id, name: call.name, output: "MCP Error: \(error.localizedDescription)", isError: true)
                }
            }
            return AgentToolResult(toolCallID: call.id, name: call.name, output: "Unknown tool: \(call.name)", isError: true)
        }
    }

    /// Lightweight single-turn read-only GET lookup used by `ProactiveScoutTentacle`
    /// when an HTTP skill enables `allowAutoScout` without a fixed `scoutQueryPath`.
    @MainActor
    static func scoutLookupHTTP(
        skill: SkillManifest,
        markdown: String,
        query: String,
        limit: Int,
        client: LLMClient,
        skillService: SkillService
    ) async -> SourceSearchOutcome<SourceHit> {
        await withTaskGroup(of: SourceSearchOutcome<SourceHit>?.self) { group in
            group.addTask { @MainActor in
                await performScoutLookupHTTP(
                    skill: skill, markdown: markdown, query: query,
                    limit: limit, client: client, skillService: skillService
                )
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failed(.timeout)
        }
    }

    @MainActor
    private static func performScoutLookupHTTP(
        skill: SkillManifest,
        markdown: String,
        query: String,
        limit: Int,
        client: LLMClient,
        skillService: SkillService
    ) async -> SourceSearchOutcome<SourceHit> {
        let getTool = AgentToolDefinition(
            name: "skill_http_get",
            description: "Run one strictly read-only GET query against \(skill.baseURL) within prefixes \(skill.allowedPathPrefixes.joined(separator: ", ")).",
            parametersSchema: [
                "type": .string("object"),
                "properties": .object([
                    "path": .object(["type": .string("string"), "description": .string("Relative GET path + query string")]),
                ]),
                "required": .array([.string("path")]),
            ]
        )
        let system = """
        You are picking ONE read-only GET endpoint path to search "\(skill.name)" for keywords.
        If the documentation lists an HTTP GET search/query endpoint, call `skill_http_get(path)`.
        If no suitable read-only search endpoint exists, return plain text "NONE" without calling tools.
        --- SKILL.md ---
        \(SkillSecurityPolicy.truncatedOutput(markdown, limit: 4_500))
        """
        let turn: AgentTurnResponse
        do {
            turn = try await client.chatWithTools(
                system: system,
                messages: [.user("Search query keywords: \(query)")],
                tools: [getTool],
                temperature: 0.1
            )
        } catch {
            return .failed(.network(error.localizedDescription))
        }
        guard let call = turn.toolCalls.first(where: { $0.name == "skill_http_get" }) else {
            return .empty
        }
        let args = parseArgs(call.argumentsJSON)
        guard let path = args["path"] as? String, !path.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .empty
        }
        do {
            let (data, response) = try await skillService.executeHTTPData(skillID: skill.id, pathOrQuery: path)
            guard (200..<300).contains(response.statusCode) else {
                return .failed(.http(response.statusCode))
            }
            let parsed = SkillScoutHitParser.parse(data: data, fallbackTitle: skill.name, limit: limit)
            if !parsed.isEmpty {
                return .hits(parsed.map {
                    SourceHit(sourceName: skill.name, title: $0.title, snippet: $0.snippet, url: $0.url)
                })
            }
            let rawText = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawText.isEmpty || rawText == "[]" || rawText == "{}" {
                return .empty
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let total = obj["total"] as? Int, total == 0 {
                return .empty
            }
            return .hits([
                SourceHit(
                    sourceName: skill.name,
                    title: "\(skill.name): \(query)",
                    snippet: SkillSecurityPolicy.truncatedOutput(rawText, limit: 900),
                    url: nil
                )
            ])
        } catch SkillServiceError.httpStatus(let code, _) {
            return .failed(.http(code))
        } catch {
            return .failed(.network(error.localizedDescription))
        }
    }

    private static func buildSystemPrompt(
        catalogBlock: String,
        skillsInlined: Bool,
        extraGuidance: String,
        hasDesktopTools: Bool,
        isChinese: Bool
    ) -> String {
        var lines: [String] = []
        if isChinese {
            let skillRule = skillsInlined
                ? "1. 下方已直接内联可用 Skills 的完整 SKILL.md 说明，可直接调用 `skill_http_request` 或 `skill_cli_exec`，无需先调用 `load_skill`。"
                : "1. 如需调用某个 Skill（如 chatshub-reader、飞书等），先调用 `load_skill` 阅读其接口路径、参数说明，再调用 `skill_http_request` 或 `skill_cli_exec`。"
            lines.append("""
            你是 Resona 桌面智能中枢。你可以使用内置的历史检索、外部连接器、已安装的 Skills、MCP 工具以及桌面控制能力来帮助用户完成查询与操作。
            规则：
            \(skillRule)
            2. 严禁虚构不存在的记录或凭空猜测；工具返回错误时如实告知用户原因（例如未鉴权或无结果）。
            3. 如用户在询问“怎么回复某条消息”，站在用户视角给出可直接复制的回复草稿，并明确说明你只做建议、不会替用户发送。
            4. 使用结构清晰、重点突出的 Markdown 回答。
            """)
            if hasDesktopTools {
                lines.append("""
                桌面控制自主决策原则（Freefall 技术架构）：
                - 只要用户的语义意图是希望点击、勾选、切换、输入、填写、滚动、关闭/开启某个开关、跳转网页、打开或控制软件、整理画面、完成界面流程（无论表达多口语化，无需特定词汇），请果断主动调用 `desktop_operate(goal)` 连续执行真实界面操作，而不是只在文字里教用户怎么点。
                - 如果执行完一轮界面操作后，任务仍需进一步页面跳转、输入或确认，可继续追加调用 `desktop_operate` 完成端到端闭环。
                - 如果用户希望自动观看并总结当前浏览器里的视频，请调用 `watch_browser_video`。
                - 如果问题结合了「查信息 + 动手操作」（例如先查飞书/微信里的链接或代办，再去浏览器打开并点击），请先后串联对应工具完成。
                - 如果只是问答、总结页面内容、解释报错或起草回复，直接回答或检索数据源即可，不要误触桌面操作。
                - 当 `desktop_operate` 完成纯界面操作并返回结果后，简明扼要向用户确认执行情况即可，无需啰嗦铺垫。
                """)
            }
        } else {
            let skillRule = skillsInlined
                ? "1. Full SKILL.md instructions for enabled skills are already inlined below; invoke `skill_http_request` or `skill_cli_exec` directly without calling `load_skill` first."
                : "1. Before calling a Skill's executor (`skill_http_request` or `skill_cli_exec`), inspect its endpoints/flags via `load_skill`."
            lines.append("""
            You are Resona's intelligent desktop hub. You may invoke local history search, connectors, installed Skills, MCP tools, and desktop GUI automation to help the user.
            Rules:
            \(skillRule)
            2. Never fabricate facts or pretend an action was sent externally. Report auth/tool errors honestly.
            3. Respond in concise, well-structured Markdown.
            """)
            if hasDesktopTools {
                lines.append("""
                Desktop Action Autonomy (Freefall Architecture):
                - Whenever the user's intent involves clicking, toggling, selecting, typing, scrolling, navigating, opening/closing apps or completing UI workflows on screen (regardless of phrasing), proactively invoke `desktop_operate(goal)` to execute real desktop actions end-to-end instead of giving manual click instructions.
                - If post-action feedback shows another UI step is needed to finish the user's workflow, invoke `desktop_operate` again aggressively until done.
                - Invoke `watch_browser_video` when the user wants to watch and summarize the active browser video.
                - For pure Q&A, summarization, or reply drafting, answer directly or query data tools without clicking the UI.
                - Keep confirmations concise once `desktop_operate` completes a straightforward UI task.
                """)
            }
        }
        if !catalogBlock.isEmpty {
            lines.append(catalogBlock)
        }
        if !extraGuidance.isEmpty {
            lines.append(extraGuidance)
        }
        return lines.joined(separator: "\n\n")
    }

    private static func parseArgs(_ rawJSON: String) -> [String: Any] {
        guard let data = rawJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return dict
    }

    private static func sanitizeToolName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(String(cleaned).prefix(64))
    }

    private static func isToolsUnsupportedError(_ error: Error) -> Bool {
        let text = "\(error)".lowercased()
        let mentionsTools = text.contains("tool") || text.contains("function")
        let indicatesRejection = text.contains("unsupported")
            || text.contains("not support")
            || text.contains("unrecognized")
            || text.contains("unknown")
            || text.contains("invalid")
        return mentionsTools && indicatesRejection
    }
}
