import Foundation
import OSLog

/// The one HTTP client for every LLM feature (translation, insight, and
/// whatever sprouts next). Talks to any OpenAI-compatible chat endpoint
/// (Qwen/DashScope compatible mode, OpenAI, OpenRouter, Ollama, ...).
/// Provider choice is a settings decision, not an architecture decision;
/// feature services own prompts, this type owns transport.
/// Transport seam for the intelligence layer (blueprint §2.4):
/// feature services depend on this protocol, so prompt assembly and
/// parsing can be exercised with a fake in tests. `LLMClient` is the
/// only production implementation; provider choice stays a settings
/// decision inside it.
protocol LLMChatClient: AnyObject {
    var isConfigured: Bool { get }
    var modelName: String { get }
    func chat(system: String, user: String, temperature: Double) async throws -> String
    func chatStream(
        system: String,
        user: String,
        temperature: Double,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String
    func resolveContextTokenBudget() async -> Int
}

extension LLMChatClient {
    /// Default fallback for test doubles or non-streaming clients.
    func chatStream(
        system: String,
        user: String,
        temperature: Double,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let full = try await chat(system: system, user: user, temperature: temperature)
        if !full.isEmpty { onDelta(full) }
        return full
    }

    func resolveContextTokenBudget() async -> Int { 18_000 }
}

private final class OllamaMetadataCache: @unchecked Sendable {
    static let shared = OllamaMetadataCache()
    private let lock = NSLock()
    private var entries: [String: (contextTokens: Int, fetchedAt: Date)] = [:]
    private let ttl: TimeInterval = 300

    func get(key: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let item = entries[key], Date().timeIntervalSince(item.fetchedAt) < ttl else {
            return nil
        }
        return item.contextTokens
    }

    func set(key: String, contextTokens: Int) {
        lock.lock()
        entries[key] = (contextTokens, Date())
        lock.unlock()
    }
}

enum LLMTier: Sendable {
    case primary
    case fast
}

final class LLMClient: LLMChatClient {
    private static let logger = Logger(subsystem: "com.carlton.resona", category: "LLM")
    private let settings: AppSettings
    private let tier: LLMTier
    private let modelOverride: String?
    private let reasoningEffortOverride: String?
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config)
    }()

    init(
        settings: AppSettings,
        tier: LLMTier = .primary,
        modelOverride: String? = nil,
        reasoningEffortOverride: String? = nil
    ) {
        self.settings = settings
        self.tier = tier
        let trimmedModel = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        self.reasoningEffortOverride = reasoningEffortOverride
    }

    /// Lightweight client targeting the live Fast Task Model (`translationFastModel`)
    /// with `"low"` Responses reasoning effort for high-frequency tasks (translation,
    /// reply sprout, proactive scout, title/summary). Reads settings dynamically so
    /// edits in Settings apply immediately without restarting.
    static func fastTask(settings: AppSettings) -> LLMClient {
        LLMClient(
            settings: settings,
            tier: .fast,
            reasoningEffortOverride: "low"
        )
    }

    var isConfigured: Bool { settings.translationConfigured }
    var modelName: String {
        if let modelOverride { return modelOverride }
        if tier == .fast {
            let fast = settings.translationFastModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fast.isEmpty { return fast }
        }
        return settings.translationModel
    }
    private var effectiveTimeout: TimeInterval {
        tier == .fast ? 35 : 120
    }
    private var effectiveReasoningEffort: String? {
        guard apiProtocol == .openaiResponses else { return nil }
        return reasoningEffortOverride ?? settings.responsesReasoningEffort
    }

    /// Lightweight connectivity check; returns round-trip latency in ms.
    func testConnection() async throws -> Int {
        let start = Date()
        _ = try await chat(system: "Reply with OK only.", user: "ping", temperature: 0)
        return max(1, Int(Date().timeIntervalSince(start) * 1000))
    }

    /// Resolves per-model effective transcript token budget before Map-Reduce chunking kicks in.
    /// Queries Ollama `/api/show` (5-min cached) so small local 4K–8K models never overflow silently.
    func resolveContextTokenBudget() async -> Int {
        let isOllama = LLMURLPolicy.isLikelyOllama(
            baseURL: settings.translationBaseURL,
            provider: settings.translationProvider
        )
        guard isOllama else { return 18_000 }
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return 6_000 }
        let cacheKey = "\(settings.translationBaseURL)|\(model)"
        if let cached = OllamaMetadataCache.shared.get(key: cacheKey) {
            return cached
        }
        if let showURL = LLMURLPolicy.ollamaShowURL(baseURL: settings.translationBaseURL) {
            var req = URLRequest(url: showURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 4.0
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "name": model,
                "verbose": true,
            ])
            if let (data, resp) = try? await Self.session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let ctxLen = OllamaContextParser.extractContextLength(fromJSONData: data, modelName: model) {
                let budget = min(20_000, max(2_048, ctxLen - 1_200))
                OllamaMetadataCache.shared.set(key: cacheKey, contextTokens: budget)
                return budget
            }
        }
        let fallback = OllamaContextParser.fallbackContextLength(for: model)
            .map { min(20_000, max(2_048, $0 - 1_200)) } ?? 6_000
        OllamaMetadataCache.shared.set(key: cacheKey, contextTokens: fallback)
        return fallback
    }

    /// Queries the active provider (`/api/tags` on Ollama or `/v1/models` on OpenAI-compatible APIs)
    /// for selectable model IDs.
    func fetchAvailableModels() async throws -> [String] {
        guard let url = LLMURLPolicy.modelsListingURL(
            baseURL: settings.translationBaseURL,
            provider: settings.translationProvider
        ) else {
            throw CaptureError.message(settings.l10n.t("error.aiBadURL"))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 8.0
        let key = settings.apiKey
        if !key.isEmpty {
            if apiProtocol == .anthropic {
                req.setValue(key, forHTTPHeaderField: "x-api-key")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
        let (data, resp) = try await perform {
            try await Self.session.data(for: req)
        }
        try validateHTTP(response: resp, body: data)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var names: [String] = []
        if let models = obj["models"] as? [[String: Any]] {
            // Ollama /api/tags
            names = models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
        } else if let dataArr = obj["data"] as? [[String: Any]] {
            // OpenAI / Anthropic /v1/models
            names = dataArr.compactMap { $0["id"] as? String }
        }
        var seen: Set<String> = []
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted()
    }

    var apiProtocol: LLMAPIProtocol { LLMAPIProtocol.from(settings.translationAPIProtocol) }

    /// One chat completion with bounded retry for transient 429/5xx/network hiccups.
    func chat(system: String, user: String, temperature: Double) async throws -> String {
        let startedAt = Date()
        let maxAttempts = 3
        for attempt in 0..<maxAttempts {
            do {
                if apiProtocol == .openaiResponses {
                    let turn = try await performResponses(
                        system: system,
                        messages: [.user(user)],
                        tools: [],
                        onDelta: nil
                    )
                    logSuccess(kind: "responses", startedAt: startedAt, usage: nil)
                    return turn.text
                }
                let (request, isAnthropic) = try buildRequest(
                    system: system, user: user, temperature: temperature, stream: false
                )

                let (data, response) = try await perform {
                    try await Self.session.data(for: request)
                }
                try validateHTTP(response: response, body: data)

                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw CaptureError.message(settings.l10n.t("error.aiParse"))
                }
                logSuccess(kind: isAnthropic ? "anthropic" : "chat", startedAt: startedAt, usage: object["usage"] as? [String: Any])

                if isAnthropic {
                    guard let content = object["content"] as? [[String: Any]],
                          let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
                    else {
                        throw CaptureError.message(settings.l10n.t("error.aiParse"))
                    }
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    guard let choices = object["choices"] as? [[String: Any]],
                          let message = choices.first?["message"] as? [String: Any],
                          let content = message["content"] as? String
                    else {
                        throw CaptureError.message(settings.l10n.t("error.aiParse"))
                    }
                    return content.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let isLast = attempt == maxAttempts - 1
                guard !isLast, Self.isTransientError(error) else {
                    Self.logger.error("LLM chat failed (\(self.modelName)): \(error.localizedDescription)")
                    throw error
                }
                let baseDelay = 0.6 * pow(2.0, Double(attempt))
                let jitter = Double.random(in: 0...0.25)
                try await Task.sleep(for: .seconds(baseDelay + jitter))
            }
        }
        throw CaptureError.message(settings.l10n.t("error.aiParse"))
    }

    /// Streaming SSE chat completion for OpenAI Chat, OpenAI Responses, and Anthropic Messages endpoints.
    func chatStream(
        system: String,
        user: String,
        temperature: Double,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let startedAt = Date()
        if apiProtocol == .openaiResponses {
            let turn = try await performResponses(
                system: system,
                messages: [.user(user)],
                tools: [],
                onDelta: onDelta
            )
            logSuccess(kind: "responses-stream", startedAt: startedAt, usage: nil)
            return turn.text
        }
        let (request, isAnthropic) = try buildRequest(
            system: system, user: user, temperature: temperature, stream: true
        )
        return try await streamTextRequest(
            request,
            isAnthropic: isAnthropic,
            startedAt: startedAt,
            logTag: isAnthropic ? "anthropic-stream" : "chat-stream",
            onDelta: onDelta
        )
    }

    private func streamTextRequest(
        _ request: URLRequest,
        isAnthropic: Bool,
        startedAt: Date,
        logTag: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let (bytes, response) = try await perform {
            try await Self.session.bytes(for: request)
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            try validateHTTP(response: response, body: errData)
        }

        var sawSSE = false
        var nonSSELines: [String] = []
        var accumulated = ""
        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            if trimmedLine.hasPrefix("event:") {
                sawSSE = true
                continue
            }
            guard trimmedLine.hasPrefix("data:") else {
                if !sawSSE { nonSSELines.append(trimmedLine) }
                continue
            }
            sawSSE = true
            let payloadStr = trimmedLine.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadStr == "[DONE]" { break }
            guard let payloadData = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
            else { continue }

            if let errMsg = Self.extractStreamError(object: obj, data: payloadData) {
                throw CaptureError.message(errMsg)
            }

            if isAnthropic {
                let type = obj["type"] as? String
                if type == "content_block_delta",
                   let delta = obj["delta"] as? [String: Any],
                   let deltaType = delta["type"] as? String,
                   deltaType == "text_delta",
                   let text = delta["text"] as? String, !text.isEmpty {
                    accumulated += text
                    onDelta(text)
                } else if type == "message_stop" {
                    break
                }
            } else {
                if let choices = obj["choices"] as? [[String: Any]],
                   let delta = choices.first?["delta"] as? [String: Any],
                   let text = delta["content"] as? String, !text.isEmpty {
                    accumulated += text
                    onDelta(text)
                }
            }
        }
        if !sawSSE && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            if let data = joined.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let errMsg = LLMErrorParser.extractMessage(statusCode: 400, data: data) {
                    throw CaptureError.message(errMsg)
                }
                let parsed = try parseToolCompletionJSON(object: obj, isAnthropic: isAnthropic)
                if !parsed.text.isEmpty {
                    onDelta(parsed.text)
                    logSuccess(kind: "stream-json-fallback", startedAt: startedAt, usage: obj["usage"] as? [String: Any])
                    return parsed.text
                }
            }
        }
        let finalTrimmed = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalTrimmed.isEmpty else {
            throw CaptureError.message(settings.l10n.t("error.aiParse"))
        }
        logSuccess(kind: logTag, startedAt: startedAt, usage: nil)
        return finalTrimmed
    }

    /// Multi-turn tool-calling completion step for OpenAI Chat, OpenAI Responses,
    /// and Anthropic Messages endpoints. Streams text deltas live via `onDelta` when provided.
    func chatWithTools(
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition],
        temperature: Double = 0.2,
        onDelta: (@Sendable (String) -> Void)? = nil
    ) async throws -> AgentTurnResponse {
        let proto = apiProtocol
        if proto == .openaiResponses {
            return try await performResponses(
                system: system,
                messages: messages,
                tools: tools,
                onDelta: onDelta
            )
        }
        let isAnthropic = proto == .anthropic
        guard let url = LLMURLPolicy.endpointURL(
            baseURL: settings.translationBaseURL,
            apiProtocol: proto
        ) else {
            throw CaptureError.message(settings.l10n.t("error.aiBadURL"))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let wantsStream = (onDelta != nil)
        if wantsStream {
            request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        }
        request.timeoutInterval = effectiveTimeout
        let key = settings.apiKey

        var payload: [String: Any]
        if isAnthropic {
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload = buildAnthropicToolPayload(
                system: system, messages: messages, tools: tools, temperature: temperature
            )
        } else {
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            payload = buildOpenAIToolPayload(
                system: system, messages: messages, tools: tools, temperature: temperature
            )
        }
        if wantsStream {
            payload["stream"] = true
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            return try await performToolStream(
                request: request,
                isAnthropic: isAnthropic,
                onDelta: onDelta
            )
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await perform {
            try await Self.session.data(for: request)
        }
        try validateHTTP(response: response, body: data)

        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CaptureError.message(settings.l10n.t("error.aiParse"))
        }
        return try parseToolCompletionJSON(object: object, isAnthropic: isAnthropic)
    }

    private func parseToolCompletionJSON(
        object: [String: Any],
        isAnthropic: Bool
    ) throws -> AgentTurnResponse {

        if isAnthropic {
            guard let content = object["content"] as? [[String: Any]] else {
                throw CaptureError.message(settings.l10n.t("error.aiParse"))
            }
            var textParts: [String] = []
            var calls: [AgentToolCall] = []
            for block in content {
                let type = block["type"] as? String
                if type == "text", let t = block["text"] as? String {
                    textParts.append(t)
                } else if type == "tool_use",
                          let id = block["id"] as? String,
                          let name = block["name"] as? String {
                    let inputObj = block["input"] as? [String: Any] ?? [:]
                    let argsData = try? JSONSerialization.data(withJSONObject: inputObj)
                    let argsStr = argsData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    calls.append(AgentToolCall(id: id, name: name, argumentsJSON: argsStr))
                }
            }
            return AgentTurnResponse(
                text: textParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                toolCalls: calls
            )
        } else {
            guard let choices = object["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any]
            else {
                throw CaptureError.message(settings.l10n.t("error.aiParse"))
            }
            let text = (message["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawCalls = message["tool_calls"] as? [[String: Any]] ?? []
            let calls: [AgentToolCall] = rawCalls.compactMap { item in
                guard let id = item["id"] as? String,
                      let fn = item["function"] as? [String: Any],
                      let name = fn["name"] as? String
                else { return nil }
                let args = (fn["arguments"] as? String) ?? "{}"
                return AgentToolCall(id: id, name: name, argumentsJSON: args)
            }
            return AgentTurnResponse(text: text, toolCalls: calls)
        }
    }

    private func buildOpenAIToolPayload(
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition],
        temperature: Double
    ) -> [String: Any] {
        var encodedMsgs: [[String: Any]] = [
            ["role": "system", "content": system]
        ]
        for msg in messages {
            switch msg.role {
            case .user:
                encodedMsgs.append(["role": "user", "content": msg.text])
            case .assistant:
                var item: [String: Any] = ["role": "assistant"]
                if !msg.text.isEmpty || msg.toolCalls.isEmpty {
                    item["content"] = msg.text
                }
                if !msg.toolCalls.isEmpty {
                    item["tool_calls"] = msg.toolCalls.map { tc in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.argumentsJSON,
                            ],
                        ] as [String: Any]
                    }
                }
                encodedMsgs.append(item)
            case .tool:
                if let res = msg.toolResult {
                    encodedMsgs.append([
                        "role": "tool",
                        "tool_call_id": res.toolCallID,
                        "content": res.output,
                    ])
                }
            }
        }
        var payload: [String: Any] = [
            "model": modelName,
            "messages": encodedMsgs,
            "temperature": temperature,
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersSchema.mapValues(\.foundationValue),
                    ] as [String: Any],
                ] as [String: Any]
            }
        }
        return payload
    }

    private func buildAnthropicToolPayload(
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition],
        temperature: Double
    ) -> [String: Any] {
        var encodedMsgs: [[String: Any]] = []
        for msg in messages {
            switch msg.role {
            case .user:
                encodedMsgs.append(["role": "user", "content": msg.text])
            case .assistant:
                var blocks: [[String: Any]] = []
                if !msg.text.isEmpty {
                    blocks.append(["type": "text", "text": msg.text])
                }
                for tc in msg.toolCalls {
                    let inputDict = (try? JSONSerialization.jsonObject(
                        with: Data(tc.argumentsJSON.utf8)
                    ) as? [String: Any]) ?? [:]
                    blocks.append([
                        "type": "tool_use",
                        "id": tc.id,
                        "name": tc.name,
                        "input": inputDict,
                    ])
                }
                encodedMsgs.append(["role": "assistant", "content": blocks])
            case .tool:
                if let res = msg.toolResult {
                    encodedMsgs.append([
                        "role": "user",
                        "content": [[
                            "type": "tool_result",
                            "tool_use_id": res.toolCallID,
                            "content": res.output,
                            "is_error": res.isError,
                        ] as [String: Any]],
                    ])
                }
            }
        }
        var payload: [String: Any] = [
            "model": modelName,
            "max_tokens": 8192,
            "system": system,
            "messages": encodedMsgs,
            "temperature": temperature,
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": tool.parametersSchema.mapValues(\.foundationValue),
                ] as [String: Any]
            }
        }
        return payload
    }

    private func performToolStream(
        request: URLRequest,
        isAnthropic: Bool,
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> AgentTurnResponse {
        let (bytes, response) = try await perform {
            try await Self.session.bytes(for: request)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            try validateHTTP(response: response, body: errData)
        }

        var sawSSE = false
        var nonSSELines: [String] = []
        var streamedText = ""
        var openAICalls: [Int: (id: String, name: String, args: String)] = [:]
        var anthropicCalls: [Int: (id: String, name: String, args: String)] = [:]

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("event:") {
                sawSSE = true
                continue
            }
            guard line.hasPrefix("data:") else {
                if !sawSSE { nonSSELines.append(line) }
                continue
            }
            sawSSE = true
            let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadStr == "[DONE]" { break }
            guard let d = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            else { continue }

            if let errMsg = Self.extractStreamError(object: obj, data: d) {
                throw CaptureError.message(errMsg)
            }

            if isAnthropic {
                let type = obj["type"] as? String ?? ""
                if type == "content_block_start",
                   let idx = obj["index"] as? Int,
                   let block = obj["content_block"] as? [String: Any],
                   (block["type"] as? String) == "tool_use",
                   let id = block["id"] as? String,
                   let name = block["name"] as? String {
                    anthropicCalls[idx] = (id: id, name: name, args: "")
                } else if type == "content_block_delta",
                          let idx = obj["index"] as? Int,
                          let delta = obj["delta"] as? [String: Any] {
                    let dtype = delta["type"] as? String ?? ""
                    if dtype == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                        streamedText += text
                        onDelta?(text)
                    } else if dtype == "input_json_delta",
                              let part = delta["partial_json"] as? String,
                              var entry = anthropicCalls[idx] {
                        entry.args += part
                        anthropicCalls[idx] = entry
                    }
                } else if type == "message_stop" {
                    break
                }
            } else if let choices = obj["choices"] as? [[String: Any]],
                      let delta = choices.first?["delta"] as? [String: Any] {
                if let text = delta["content"] as? String, !text.isEmpty {
                    streamedText += text
                    onDelta?(text)
                }
                if let tcs = delta["tool_calls"] as? [[String: Any]] {
                    for tc in tcs {
                        let idx = (tc["index"] as? Int) ?? 0
                        var entry = openAICalls[idx] ?? (id: "", name: "", args: "")
                        if let id = tc["id"] as? String, !id.isEmpty { entry.id = id }
                        if let fn = tc["function"] as? [String: Any] {
                            if let name = fn["name"] as? String, !name.isEmpty { entry.name += name }
                            if let args = fn["arguments"] as? String, !args.isEmpty { entry.args += args }
                        }
                        openAICalls[idx] = entry
                    }
                }
            }
        }

        if !sawSSE && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            if let obj = try? JSONSerialization.jsonObject(with: Data(joined.utf8)) as? [String: Any] {
                let parsed = try parseToolCompletionJSON(object: obj, isAnthropic: isAnthropic)
                if !parsed.text.isEmpty { onDelta?(parsed.text) }
                return parsed
            }
        }

        let sourceCalls = isAnthropic ? anthropicCalls : openAICalls
        let calls: [AgentToolCall] = sourceCalls.keys.sorted().compactMap { idx in
            guard let item = sourceCalls[idx], !item.name.isEmpty else { return nil }
            let id = item.id.isEmpty ? "call_\(idx)" : item.id
            let args = item.args.trimmingCharacters(in: .whitespacesAndNewlines)
            return AgentToolCall(id: id, name: item.name, argumentsJSON: args.isEmpty ? "{}" : args)
        }
        let trimmed = streamedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !calls.isEmpty else {
            throw CaptureError.message(settings.l10n.t("error.aiParse"))
        }
        return AgentTurnResponse(text: trimmed, toolCalls: calls)
    }

    // MARK: - OpenAI Responses API transport (SSE + JSON fallback)

    private func performResponses(
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition],
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> AgentTurnResponse {
        do {
            return try await executeResponsesRequest(
                system: system,
                messages: messages,
                tools: tools,
                reasoningEffort: effectiveReasoningEffort,
                onDelta: onDelta
            )
        } catch let err as CaptureError {
            // Automatic fallback if gateway/model rejects the optional `reasoning` field.
            let msg = err.localizedDescription.lowercased()
            if effectiveReasoningEffort != nil,
               effectiveReasoningEffort != "off",
               msg.contains("reasoning") {
                return try await executeResponsesRequest(
                    system: system,
                    messages: messages,
                    tools: tools,
                    reasoningEffort: nil,
                    onDelta: onDelta
                )
            }
            throw err
        }
    }

    private func executeResponsesRequest(
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition],
        reasoningEffort: String?,
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> AgentTurnResponse {
        let payload = LLMResponsesCodec.buildPayload(
            model: modelName,
            system: system,
            messages: messages,
            tools: tools,
            stream: true,
            reasoningEffort: reasoningEffort
        )
        return try await executeResponsesPayload(payload, onDelta: onDelta)
    }

    private func executeResponsesPayload(
        _ payload: [String: Any],
        onDelta: (@Sendable (String) -> Void)?
    ) async throws -> AgentTurnResponse {
        guard let url = LLMURLPolicy.endpointURL(
            baseURL: settings.translationBaseURL,
            apiProtocol: .openaiResponses
        ) else {
            throw CaptureError.message(settings.l10n.t("error.aiBadURL"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = effectiveTimeout
        let key = settings.apiKey
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await perform {
            try await Self.session.bytes(for: request)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            try validateHTTP(response: response, body: errData)
        }

        var sawSSE = false
        var nonSSELines: [String] = []
        var streamedText = ""
        var completedTurn: AgentTurnResponse?
        var pendingCalls: [String: (callID: String, name: String, args: String)] = [:]
        var callOrder: [String] = []
        var completedCallsByID: [String: AgentToolCall] = [:]

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("event:") {
                sawSSE = true
                continue
            }
            guard line.hasPrefix("data:") else {
                if !sawSSE { nonSSELines.append(line) }
                continue
            }
            sawSSE = true
            let payloadStr = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadStr == "[DONE]" { break }
            guard let d = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            else { continue }

            let eventType = obj["type"] as? String ?? ""
            if eventType == "error" || eventType == "response.failed" {
                let errMsg = LLMErrorParser.extractMessage(statusCode: 400, data: d)
                    ?? (obj["message"] as? String)
                    ?? settings.l10n.t("error.aiParse")
                throw CaptureError.message(errMsg)
            }
            if eventType == "response.output_text.delta",
               let delta = obj["delta"] as? String, !delta.isEmpty {
                streamedText += delta
                onDelta?(delta)
            } else if eventType == "response.output_item.added",
                      let item = obj["item"] as? [String: Any],
                      (item["type"] as? String) == "function_call",
                      let itemID = item["id"] as? String {
                let callID = (item["call_id"] as? String) ?? itemID
                let name = (item["name"] as? String) ?? ""
                let args = (item["arguments"] as? String) ?? ""
                pendingCalls[itemID] = (callID: callID, name: name, args: args)
                if !callOrder.contains(itemID) { callOrder.append(itemID) }
            } else if eventType == "response.function_call_arguments.delta",
                      let itemID = obj["item_id"] as? String,
                      let delta = obj["delta"] as? String,
                      var entry = pendingCalls[itemID] {
                entry.args += delta
                pendingCalls[itemID] = entry
            } else if eventType == "response.function_call_arguments.done",
                      let itemID = obj["item_id"] as? String,
                      let fullArgs = obj["arguments"] as? String,
                      var entry = pendingCalls[itemID] {
                entry.args = fullArgs
                pendingCalls[itemID] = entry
            } else if eventType == "response.output_item.done",
                      let item = obj["item"] as? [String: Any],
                      (item["type"] as? String) == "function_call",
                      let itemID = item["id"] as? String,
                      let name = item["name"] as? String, !name.isEmpty {
                let callID = (item["call_id"] as? String) ?? itemID
                let args = (item["arguments"] as? String) ?? pendingCalls[itemID]?.args ?? "{}"
                completedCallsByID[itemID] = AgentToolCall(id: callID, name: name, argumentsJSON: args)
                if !callOrder.contains(itemID) { callOrder.append(itemID) }
            } else if eventType == "response.completed" {
                completedTurn = LLMResponsesCodec.parseResponseObject(obj)
            }
        }

        if !sawSSE && !nonSSELines.isEmpty {
            let joinedJSON = nonSSELines.joined(separator: "\n")
            if let parsed = LLMResponsesCodec.parseResponse(data: Data(joinedJSON.utf8)) {
                if !parsed.text.isEmpty { onDelta?(parsed.text) }
                return parsed
            }
        }

        var calls: [AgentToolCall] = []
        for itemID in callOrder {
            if let doneCall = completedCallsByID[itemID] {
                calls.append(doneCall)
            } else if let pending = pendingCalls[itemID], !pending.name.isEmpty {
                calls.append(AgentToolCall(
                    id: pending.callID,
                    name: pending.name,
                    argumentsJSON: pending.args.isEmpty ? "{}" : pending.args
                ))
            }
        }
        if calls.isEmpty, let fallbackCalls = completedTurn?.toolCalls {
            calls = fallbackCalls
        }

        let finalText = streamedText.isEmpty ? (completedTurn?.text ?? "") : streamedText
        let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !calls.isEmpty else {
            throw CaptureError.message(settings.l10n.t("error.aiParse"))
        }
        return AgentTurnResponse(text: trimmed, toolCalls: calls)
    }

    // MARK: - Shared request & error helpers

    private func buildRequest(
        system: String,
        user: String,
        temperature: Double,
        stream: Bool
    ) throws -> (request: URLRequest, isAnthropic: Bool) {
        let proto = apiProtocol
        let isAnthropic = proto == .anthropic
        guard let url = LLMURLPolicy.endpointURL(
            baseURL: settings.translationBaseURL,
            apiProtocol: proto
        ) else {
            throw CaptureError.message(settings.l10n.t("error.aiBadURL"))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        let key = settings.apiKey

        var payload: [String: Any]
        if isAnthropic {
            if !key.isEmpty {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload = [
                "model": modelName,
                "max_tokens": 8192,
                "system": system,
                "messages": [
                    ["role": "user", "content": user],
                ],
                "temperature": temperature,
            ]
        } else {
            if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            payload = [
                "model": modelName,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
                "temperature": temperature,
            ]
        }
        if stream {
            payload["stream"] = true
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = effectiveTimeout
        return (request, isAnthropic)
    }

    /// Multimodal completion accepting inline JPEG images for frame understanding.
    /// Falls back cleanly to standard HTTP error so callers may degrade to OCR-only.
    func chatWithImages(
        system: String,
        user: String,
        images: [Data],
        temperature: Double = 0.25
    ) async throws -> String {
        try await chatWithImagesStream(
            system: system,
            user: user,
            images: images,
            temperature: temperature,
            onDelta: { _ in }
        )
    }

    /// Streaming SSE multimodal completion accepting inline JPEG images across
    /// OpenAI Chat, OpenAI Responses, and Anthropic Messages so line-by-line
    /// execution begins on the first streamed line without waiting for full generation.
    func chatWithImagesStream(
        system: String,
        user: String,
        images: [Data],
        temperature: Double = 0.25,
        detail: String = "low",
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard !images.isEmpty else {
            return try await chatStream(
                system: system, user: user, temperature: temperature, onDelta: onDelta
            )
        }
        let startedAt = Date()
        let encodedImages = images.map { $0.base64EncodedString() }
        let proto = apiProtocol
        if proto == .openaiResponses {
            var contentBlocks: [[String: Any]] = [
                ["type": "input_text", "text": user]
            ]
            for b64 in encodedImages {
                contentBlocks.append([
                    "type": "input_image",
                    "image_url": "data:image/jpeg;base64,\(b64)",
                ])
            }
            var payload: [String: Any] = [
                "model": modelName,
                "stream": true,
                "input": [
                    [
                        "type": "message",
                        "role": "user",
                        "content": contentBlocks,
                    ] as [String: Any]
                ],
            ]
            if !system.isEmpty {
                payload["instructions"] = system
            }
            if let effort = effectiveReasoningEffort, !effort.isEmpty, effort != "off" {
                payload["reasoning"] = ["effort": effort]
            }
            let turn = try await executeResponsesPayload(payload, onDelta: onDelta)
            logSuccess(kind: "responses-vision-stream", startedAt: startedAt, usage: nil)
            return turn.text
        }

        let isAnthropic = proto == .anthropic
        guard let url = LLMURLPolicy.endpointURL(
            baseURL: settings.translationBaseURL,
            apiProtocol: proto
        ) else {
            throw CaptureError.message(settings.l10n.t("error.aiBadURL"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = effectiveTimeout
        let key = settings.apiKey

        let payload: [String: Any]
        if isAnthropic {
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            var blocks: [[String: Any]] = encodedImages.map { b64 in
                [
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": b64,
                    ],
                ]
            }
            blocks.append(["type": "text", "text": user])
            payload = [
                "model": modelName,
                "max_tokens": 4096,
                "stream": true,
                "system": system,
                "messages": [["role": "user", "content": blocks]],
                "temperature": temperature,
            ]
        } else {
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            var blocks: [[String: Any]] = [
                ["type": "text", "text": user]
            ]
            for b64 in encodedImages {
                blocks.append([
                    "type": "image_url",
                    "image_url": [
                        "url": "data:image/jpeg;base64,\(b64)",
                        "detail": detail,
                    ],
                ])
            }
            payload = [
                "model": modelName,
                "stream": true,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": blocks],
                ],
                "temperature": temperature,
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return try await streamTextRequest(
            request,
            isAnthropic: isAnthropic,
            startedAt: startedAt,
            logTag: isAnthropic ? "anthropic-vision-stream" : "chat-vision-stream",
            onDelta: onDelta
        )
    }

    private func perform<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let err as CancellationError {
            throw err
        } catch let err as URLError {
            switch err.code {
            case .cancelled:
                throw CancellationError()
            case .timedOut:
                throw CaptureError.message(settings.l10n.t("error.aiTimeout"))
            case .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid:
                throw CaptureError.message(settings.l10n.t("error.aiTLS"))
            case .notConnectedToInternet, .networkConnectionLost,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                throw CaptureError.message(settings.l10n.t("error.aiOffline"))
            default:
                throw CaptureError.message(err.localizedDescription)
            }
        } catch {
            throw CaptureError.message(error.localizedDescription)
        }
    }

    private static func isTransientError(_ error: Error) -> Bool {
        let desc = "\(error)".lowercased()
        return desc.contains("http 429")
            || desc.contains("http 502")
            || desc.contains("http 503")
            || desc.contains("http 504")
            || desc.contains("rate limit")
            || desc.contains("timeout")
            || desc.contains("超时")
    }

    private static func extractStreamError(object: [String: Any], data: Data) -> String? {
        if let err = object["error"] as? [String: Any] {
            return (err["message"] as? String)
                ?? LLMErrorParser.extractMessage(statusCode: 400, data: data)
        }
        if (object["type"] as? String) == "error" {
            return LLMErrorParser.extractMessage(statusCode: 400, data: data)
                ?? (object["message"] as? String)
        }
        return nil
    }

    private func logSuccess(kind: String, startedAt: Date, usage: [String: Any]?) {
        let ms = Int((Date().timeIntervalSince(startedAt) * 1000).rounded())
        let promptTokens = (usage?["prompt_tokens"] as? Int) ?? (usage?["input_tokens"] as? Int) ?? 0
        let completionTokens = (usage?["completion_tokens"] as? Int) ?? (usage?["output_tokens"] as? Int) ?? 0
        if promptTokens > 0 || completionTokens > 0 {
            Self.logger.info("LLM \(kind) model=\(self.modelName) latency=\(ms)ms in=\(promptTokens) out=\(completionTokens)")
        } else {
            Self.logger.debug("LLM \(kind) model=\(self.modelName) latency=\(ms)ms")
        }
    }

    private func validateHTTP(response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if let detailed = LLMErrorParser.extractMessage(statusCode: code, data: body) {
                throw CaptureError.message(detailed)
            }
            throw CaptureError.message(settings.l10n.tf("error.aiHTTP", code))
        }
    }
}
