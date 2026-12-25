import Foundation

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
}

final class LLMClient: LLMChatClient {
    private let settings: AppSettings
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config)
    }()

    init(settings: AppSettings) {
        self.settings = settings
    }

    var isConfigured: Bool { settings.translationConfigured }
    var modelName: String { settings.translationModel }

    /// Lightweight connectivity check; returns round-trip latency in ms.
    func testConnection() async throws -> Int {
        let start = Date()
        _ = try await chat(system: "Reply with OK only.", user: "ping", temperature: 0)
        return max(1, Int(Date().timeIntervalSince(start) * 1000))
    }

    /// One chat completion; supports both OpenAI-compatible and Anthropic
    /// Messages endpoints.
    func chat(system: String, user: String, temperature: Double) async throws -> String {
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
    }

    /// Streaming SSE chat completion for OpenAI-compatible and Anthropic Messages endpoints.
    func chatStream(
        system: String,
        user: String,
        temperature: Double,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let (request, isAnthropic) = try buildRequest(
            system: system, user: user, temperature: temperature, stream: true
        )

        let (bytes, response) = try await perform {
            try await Self.session.bytes(for: request)
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 16_384 { break }
            }
            try validateHTTP(response: response, body: errData)
        }

        var accumulated = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedLine.hasPrefix("data:") else { continue }
            let payloadStr = trimmedLine.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadStr == "[DONE]" { break }
            guard let payloadData = payloadStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
            else { continue }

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
        return accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Shared request & error helpers

    private func buildRequest(
        system: String,
        user: String,
        temperature: Double,
        stream: Bool
    ) throws -> (request: URLRequest, isAnthropic: Bool) {
        let base = settings.translationBaseURL
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let isAnthropic = settings.translationAPIProtocol == "anthropic"
        let endpoint = isAnthropic ? "/messages" : "/chat/completions"
        guard let url = URL(string: base + endpoint) else {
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
                "model": settings.translationModel,
                "max_tokens": 4096,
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
                "model": settings.translationModel,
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
        request.timeoutInterval = 120
        return (request, isAnthropic)
    }

    private func perform<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let err as URLError {
            switch err.code {
            case .timedOut:
                throw CaptureError.message(settings.l10n.t("error.aiTimeout"))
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

    private func validateHTTP(response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if let errObj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let errDict = errObj["error"] as? [String: Any],
               let msg = errDict["message"] as? String, !msg.isEmpty {
                throw CaptureError.message("HTTP \(code): \(msg)")
            }
            throw CaptureError.message(settings.l10n.tf("error.aiHTTP", code))
        }
    }
}
