import CryptoKit
import Foundation

// MARK: - Core agent & tool-calling models (Foundation-only)

enum AgentExecutionMode: String, Codable, CaseIterable, Equatable {
    case builtIn
    case externalAgent
}

enum SkillMode: String, Codable, CaseIterable, Equatable {
    case http
    case cli
}

struct SkillManifest: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var version: String
    var mode: SkillMode
    var enabled: Bool
    var summary: String
    var contentHash: String
    var installedAt: Date

    // HTTP Skill binding (e.g. ChatsHub)
    var serviceName: String = ""
    var baseURL: String = ""
    var statusPath: String = "/api/v2/status"
    var skillPath: String = ""
    var allowedPathPrefixes: [String] = []
    var tokenEnvName: String = ""
    var allowAutoScout: Bool = false
    /// Optional GET query template (e.g. `/api/v2/messages?q={query}`) for zero-LLM-overhead Scout probing.
    var scoutQueryPath: String = ""

    // CLI Skill binding (e.g. Feishu CLI)
    var executablePath: String = ""
    var allowedCommandPrefixes: [String] = []
    var envKeys: [String] = []

    init(
        id: String,
        name: String,
        version: String,
        mode: SkillMode,
        enabled: Bool,
        summary: String,
        contentHash: String,
        installedAt: Date,
        serviceName: String = "",
        baseURL: String = "",
        statusPath: String = "/api/v2/status",
        skillPath: String = "",
        allowedPathPrefixes: [String] = [],
        tokenEnvName: String = "",
        allowAutoScout: Bool = false,
        scoutQueryPath: String = "",
        executablePath: String = "",
        allowedCommandPrefixes: [String] = [],
        envKeys: [String] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.mode = mode
        self.enabled = enabled
        self.summary = summary
        self.contentHash = contentHash
        self.installedAt = installedAt
        self.serviceName = serviceName
        self.baseURL = baseURL
        self.statusPath = statusPath
        self.skillPath = skillPath
        self.allowedPathPrefixes = allowedPathPrefixes
        self.tokenEnvName = tokenEnvName
        self.allowAutoScout = allowAutoScout
        self.scoutQueryPath = scoutQueryPath
        self.executablePath = executablePath
        self.allowedCommandPrefixes = allowedCommandPrefixes
        self.envKeys = envKeys
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        mode = try c.decodeIfPresent(SkillMode.self, forKey: .mode) ?? .http
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
        installedAt = try c.decodeIfPresent(Date.self, forKey: .installedAt) ?? Date()
        serviceName = try c.decodeIfPresent(String.self, forKey: .serviceName) ?? ""
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        statusPath = try c.decodeIfPresent(String.self, forKey: .statusPath) ?? "/api/v2/status"
        skillPath = try c.decodeIfPresent(String.self, forKey: .skillPath) ?? ""
        allowedPathPrefixes = try c.decodeIfPresent([String].self, forKey: .allowedPathPrefixes) ?? []
        tokenEnvName = try c.decodeIfPresent(String.self, forKey: .tokenEnvName) ?? ""
        allowAutoScout = try c.decodeIfPresent(Bool.self, forKey: .allowAutoScout) ?? false
        scoutQueryPath = try c.decodeIfPresent(String.self, forKey: .scoutQueryPath) ?? ""
        executablePath = try c.decodeIfPresent(String.self, forKey: .executablePath) ?? ""
        allowedCommandPrefixes = try c.decodeIfPresent([String].self, forKey: .allowedCommandPrefixes) ?? []
        envKeys = try c.decodeIfPresent([String].self, forKey: .envKeys) ?? []
    }
}

enum MCPTransportKind: String, Codable, CaseIterable, Equatable {
    case stdio
    case http
}

struct MCPServerConfig: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var transport: MCPTransportKind
    var enabled: Bool
    var command: String = ""
    var args: [String] = []
    var endpointURL: String = ""
    var envKeys: [String] = []
    var hasBearerToken: Bool = false
}

enum ExternalAgentPreset: String, Codable, CaseIterable, Equatable, Identifiable {
    case claudeCode
    case codex
    case httpGateway
    case customCLI

    var id: String { rawValue }
}

struct ExternalAgentConfig: Codable, Equatable {
    var preset: ExternalAgentPreset = .claudeCode
    var executablePath: String = ""
    var customArgsTemplate: [String] = ["{prompt}"]
    var gatewayURL: String = "http://127.0.0.1:8080/v1/chat/completions"
    var gatewayModel: String = "default"
    var readOnlyWorkingDir: String = ""
    var timeoutSeconds: Double = 45
}

// MARK: - Unified tool calling schema

struct AgentToolDefinition: Equatable, Sendable {
    let name: String
    let description: String
    let parametersSchema: [String: AnySendable]
}

struct AgentToolCall: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let argumentsJSON: String
}

struct AgentToolResult: Equatable, Sendable {
    let toolCallID: String
    let name: String
    let output: String
    let isError: Bool
}

enum AgentMessageRole: String, Equatable, Sendable {
    case user
    case assistant
    case tool
}

struct AgentChatMessage: Equatable, Sendable {
    let role: AgentMessageRole
    let text: String
    let toolCalls: [AgentToolCall]
    let toolResult: AgentToolResult?

    static func user(_ text: String) -> AgentChatMessage {
        AgentChatMessage(role: .user, text: text, toolCalls: [], toolResult: nil)
    }

    static func assistant(_ text: String, toolCalls: [AgentToolCall] = []) -> AgentChatMessage {
        AgentChatMessage(role: .assistant, text: text, toolCalls: toolCalls, toolResult: nil)
    }

    static func tool(_ result: AgentToolResult) -> AgentChatMessage {
        AgentChatMessage(role: .tool, text: result.output, toolCalls: [], toolResult: result)
    }
}

struct AgentTurnResponse: Equatable, Sendable {
    let text: String
    let toolCalls: [AgentToolCall]
}

/// Lightweight JSON-compatible value wrapper so schema definitions stay Sendable & Foundation-only.
enum AnySendable: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case array([AnySendable])
    case object([String: AnySendable])

    var foundationValue: Any {
        switch self {
        case .string(let v): return v
        case .bool(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .array(let arr): return arr.map(\.foundationValue)
        case .object(let dict): return dict.mapValues(\.foundationValue)
        }
    }

    static func from(jsonObject: Any?) -> AnySendable? {
        switch jsonObject {
        case let s as String: return .string(s)
        case let b as Bool: return .bool(b)
        case let i as Int: return .int(i)
        case let d as Double: return .double(d)
        case let a as [Any]: return .array(a.compactMap(from(jsonObject:)))
        case let o as [String: Any]:
            var mapped: [String: AnySendable] = [:]
            for (k, v) in o {
                if let wrapped = from(jsonObject: v) { mapped[k] = wrapped }
            }
            return .object(mapped)
        default:
            return nil
        }
    }
}

// MARK: - Skill security & prompt parsing

enum SkillSecurityPolicy {
    static let maxOutputChars = 10_000
    static let maxAgentSteps = 5

    static func sha256Hex(utf8String: String) -> String {
        let digest = SHA256.hash(data: Data(utf8String.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    /// Ensures a requested path resolves cleanly onto the exact bound origin (`scheme/host/port`)
    /// and matches at least one declared prefix when prefixes are specified.
    static func resolveBoundHTTPURL(
        baseURL: String,
        pathOrQuery: String,
        allowedPrefixes: [String]
    ) -> URL? {
        guard let base = normalizedBaseURL(baseURL) else { return nil }
        let trimmedPath = pathOrQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }
        // Reject full external URLs unless they match exact origin.
        let candidate: URL?
        if trimmedPath.lowercased().hasPrefix("http://") || trimmedPath.lowercased().hasPrefix("https://") {
            candidate = URL(string: trimmedPath)
        } else {
            let rel = trimmedPath.hasPrefix("/") ? String(trimmedPath.dropFirst()) : trimmedPath
            candidate = URL(string: rel, relativeTo: base.appendingPathComponent(""))?.absoluteURL
        }
        guard let resolved = candidate else { return nil }
        guard resolved.scheme?.lowercased() == base.scheme?.lowercased(),
              resolved.host?.lowercased() == base.host?.lowercased(),
              effectivePort(for: resolved) == effectivePort(for: base)
        else { return nil }

        if !allowedPrefixes.isEmpty {
            let path = resolved.path
            guard allowedPrefixes.contains(where: { prefix in
                let clean = prefix.hasPrefix("/") ? prefix : "/\(prefix)"
                return path.hasPrefix(clean)
            }) else { return nil }
        }
        return resolved
    }

    static func effectivePort(for url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    static func isCLIArgsAllowed(args: [String], allowedPrefixes: [String]) -> Bool {
        guard !args.isEmpty else { return false }
        let joined = args.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return false }
        // Reject shell metacharacters even though Process runs directly without a shell.
        let forbidden: Set<Character> = ["\n", "\r", ";", "|", "&", "`"]
        if joined.contains(where: { forbidden.contains($0) }) { return false }
        guard !allowedPrefixes.isEmpty else { return false }
        return allowedPrefixes.contains { prefix in
            let prefixParts = prefix.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !prefixParts.isEmpty, args.count >= prefixParts.count else { return false }
            return Array(args.prefix(prefixParts.count)) == prefixParts
        }
    }

    static func truncatedOutput(_ raw: String, limit: Int = maxOutputChars) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "\n…[truncated]"
    }

    /// Interpolates `{query}` safely (percent-encoding reserved query delimiters) and
    /// validates the resolved URL against the skill's bound origin and path prefixes.
    static func resolveScoutQueryURL(
        baseURL: String,
        template: String,
        allowedPrefixes: [String],
        query: String
    ) -> URL? {
        let trimmedTpl = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTpl.isEmpty, !trimmedQuery.isEmpty else { return nil }
        var valueCharset = CharacterSet.urlQueryAllowed
        valueCharset.remove(charactersIn: "&=+#")
        let encodedQuery = trimmedQuery.addingPercentEncoding(withAllowedCharacters: valueCharset) ?? trimmedQuery
        let filled: String
        if trimmedTpl.contains("{query}") {
            filled = trimmedTpl.replacingOccurrences(of: "{query}", with: encodedQuery)
        } else {
            let sep = trimmedTpl.contains("?") ? "&" : "?"
            filled = "\(trimmedTpl)\(sep)q=\(encodedQuery)"
        }
        return resolveBoundHTTPURL(baseURL: baseURL, pathOrQuery: filled, allowedPrefixes: allowedPrefixes)
    }
}

struct SkillScoutHit: Equatable {
    let title: String
    let snippet: String
    let url: URL?
}

/// Pure Foundation parser for read-only HTTP Skill search payloads (`hits` / `results` / `items` / `messages` / `data`).
enum SkillScoutHitParser {
    static func parse(data: Data, fallbackTitle: String, limit: Int) -> [SkillScoutHit] {
        guard limit > 0,
              let json = try? JSONSerialization.jsonObject(with: data)
        else { return [] }

        let objects: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            objects = arr
        } else if let dict = json as? [String: Any] {
            objects = extractItems(from: dict)
        } else {
            return []
        }

        return objects.prefix(limit).compactMap { item -> SkillScoutHit? in
            let titleCandidates = ["title", "subject", "channel", "chatName", "sender", "author", "name"]
            let title = titleCandidates.compactMap { item[$0] as? String }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                ?? fallbackTitle
            let snippetCandidates = ["snippet", "content", "text", "body", "summary", "message"]
            let rawSnippet = snippetCandidates.compactMap { item[$0] as? String }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            let cleanedSnippet = String(rawSnippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(900))
            guard !cleanedSnippet.isEmpty else { return nil }
            let urlStr = (item["url"] as? String) ?? (item["link"] as? String)
            return SkillScoutHit(
                title: String(title.prefix(120)),
                snippet: cleanedSnippet,
                url: urlStr.flatMap(URL.init(string:))
            )
        }
    }

    private static func extractItems(from dict: [String: Any]) -> [[String: Any]] {
        for key in ["hits", "results", "items", "messages", "records", "list"] {
            if let arr = dict[key] as? [[String: Any]] { return arr }
        }
        if let dataArr = dict["data"] as? [[String: Any]] { return dataArr }
        if let dataDict = dict["data"] as? [String: Any] {
            for key in ["hits", "results", "items", "messages", "records", "list"] {
                if let arr = dataDict[key] as? [[String: Any]] { return arr }
            }
        }
        return []
    }
}

struct ParsedSkillBootstrapHint: Equatable {
    var baseURL: String
    var serviceName: String
    var skillName: String
    var version: String
    var apiPrefix: String
    var statusPath: String
    var skillPath: String
    var tokenEnvName: String
}

/// Extracts structured HTTP Skill connection facts from pasted agent install prompts
/// (such as ChatsHub's `chatshub-reader` setup instructions) without auto-executing anything.
enum SkillPromptInstallParser {
    static func parse(_ text: String) -> ParsedSkillBootstrapHint? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Find ENV BASE URL or explicit http(s)://... (skipping 0.0.0.0 bind notices).
        let envBasePattern = #"([A-Z0-9_]+_BASE_URL)\s*=\s*(https?://[^\s\n"'，。]+)"#
        var baseURL = firstMatch(pattern: envBasePattern, in: trimmed, group: 2) ?? ""
        if baseURL.isEmpty {
            let urlPattern = #"https?://[^\s\n"'，。]+"#
            let allURLs = allMatches(pattern: urlPattern, in: trimmed)
            baseURL = allURLs.first(where: { !$0.contains("0.0.0.0") }) ?? ""
        }
        if let parsedURL = URL(string: baseURL),
           let scheme = parsedURL.scheme,
           let host = parsedURL.host {
            let portPart = parsedURL.port.map { ":\($0)" } ?? ""
            baseURL = "\(scheme)://\(host)\(portPart)"
        }
        guard !baseURL.isEmpty else { return nil }

        let tokenEnv = firstMatch(pattern: #"\b([A-Z0-9_]+_TOKEN)\b"#, in: trimmed, group: 1) ?? "API_TOKEN"
        let serviceName = firstMatch(pattern: #"service\s*(?:=|为)\s*([a-zA-Z0-9_-]+)"#, in: trimmed, group: 1)
            ?? (trimmed.lowercased().contains("chatshub") ? "chatshub" : "")
        let skillPathMatch = firstMatch(pattern: #"(/api/v[0-9]+/skill/([a-zA-Z0-9._-]+))"#, in: trimmed, group: 1)
        let skillFromPath = firstMatch(pattern: #"/api/v[0-9]+/skill/([a-zA-Z0-9._-]+)"#, in: trimmed, group: 1)
        let skillFromTitle = firstMatch(pattern: #"(?:安装或更新|install|update)\s+([a-zA-Z0-9._-]+)\s+v?([0-9]+\.[0-9]+\.[0-9]+)"#, in: trimmed, group: 1)
        let skillName = skillFromPath ?? skillFromTitle ?? "custom-skill"
        let version = firstMatch(pattern: #"v?([0-9]+\.[0-9]+\.[0-9]+)"#, in: trimmed, group: 1) ?? ""
        let apiPrefix = firstMatch(pattern: #"(/api/v[0-9]+)"#, in: trimmed, group: 1) ?? "/api/v2"
        let statusPath = firstMatch(pattern: #"(/api/v[0-9]+/status)"#, in: trimmed, group: 1) ?? "\(apiPrefix)/status"
        let skillPath = skillPathMatch ?? "\(apiPrefix)/skill/\(skillName)"

        return ParsedSkillBootstrapHint(
            baseURL: baseURL,
            serviceName: serviceName,
            skillName: skillName,
            version: version,
            apiPrefix: apiPrefix,
            statusPath: statusPath,
            skillPath: skillPath,
            tokenEnvName: tokenEnv
        )
    }

    private static func firstMatch(pattern: String, in text: String, group: Int) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              group < m.numberOfRanges
        else { return nil }
        let range = m.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return ns.substring(with: range)
    }

    private static func allMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }
}

/// Progressive-disclosure summary + tool formatting for LLM prompts.
enum SkillPromptCatalog {
    static func summaryBlock(skills: [SkillManifest], isChinese: Bool) -> String {
        let enabled = skills.filter(\.enabled)
        guard !enabled.isEmpty else { return "" }
        let header = isChinese
            ? "已安装的外部能力 Skills（仅列出摘要；需要调用时先用 `load_skill` 读取具体接口说明再执行工具）："
            : "Installed Skills (summary only; call `load_skill` first to read full instructions before using a skill tool):"
        let lines = enabled.map { s -> String in
            let kindTag = s.mode == .http ? "HTTP \(s.baseURL)" : "CLI"
            let desc = s.summary.isEmpty ? s.serviceName : s.summary
            return "- id: `\(s.id)` | \(s.name) v\(s.version) [\(kindTag)] — \(desc)"
        }
        return ([header] + lines).joined(separator: "\n")
    }

    /// Inline full `SKILL.md` guides directly into the system prompt when only 1–2 skills
    /// are enabled and their combined markdown fits within `maxTotalChars`, saving step-1 `load_skill`
    /// round-trips on fast Q&A. Falls back cleanly to `summaryBlock` when larger.
    static func inlinedCatalogBlock(
        skills: [SkillManifest],
        markdownBySkillID: [String: String],
        maxSkillCount: Int = 2,
        maxTotalChars: Int = 6_000,
        isChinese: Bool
    ) -> (block: String, fullyInlined: Bool) {
        let enabled = skills.filter(\.enabled)
        guard !enabled.isEmpty else { return ("", false) }
        guard enabled.count <= maxSkillCount else {
            return (summaryBlock(skills: enabled, isChinese: isChinese), false)
        }
        var sections: [String] = []
        var totalChars = 0
        for s in enabled {
            guard let md = markdownBySkillID[s.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !md.isEmpty else {
                return (summaryBlock(skills: enabled, isChinese: isChinese), false)
            }
            totalChars += md.count
            guard totalChars <= maxTotalChars else {
                return (summaryBlock(skills: enabled, isChinese: isChinese), false)
            }
            let endpointInfo = s.mode == .http
                ? "Base URL: \(s.baseURL) | Allowed prefixes: \(s.allowedPathPrefixes.joined(separator: ", "))"
                : "Executable: \(s.executablePath) | Allowed prefixes: \(s.allowedCommandPrefixes.joined(separator: ", "))"
            sections.append("""
            ### Skill: \(s.name) (id: `\(s.id)`, v\(s.version), mode: \(s.mode.rawValue))
            \(endpointInfo)
            --- SKILL.md ---
            \(md)
            """)
        }
        let header = isChinese
            ? "已安装的外部能力 Skills（完整说明已内联下方，可直接调用 `skill_http_request` / `skill_cli_exec`，无需先调用 `load_skill`）："
            : "Installed Skills (full SKILL.md manuals inlined below — invoke `skill_http_request` / `skill_cli_exec` directly without calling `load_skill` first):"
        return (([header] + sections).joined(separator: "\n\n"), true)
    }
}

/// Parses safe CLI argument substitutions for external local agents.
enum ExternalAgentCommandPolicy {
    static func resolvedArgs(template: [String], prompt: String) -> [String] {
        if template.contains(where: { $0.contains("{prompt}") }) {
            return template.map { $0.replacingOccurrences(of: "{prompt}", with: prompt) }
        }
        return template + [prompt]
    }
}

// MARK: - LLM protocols, URL resolution & OpenAI Responses codec (Foundation-only)

enum LLMAPIProtocol: String, Codable, CaseIterable, Equatable {
    case openai
    case openaiResponses = "openai_responses"
    case anthropic

    static func from(_ raw: String) -> LLMAPIProtocol {
        LLMAPIProtocol(rawValue: raw) ?? .openai
    }

    var endpointSuffix: String {
        switch self {
        case .openai: return "/chat/completions"
        case .openaiResponses: return "/responses"
        case .anthropic: return "/messages"
        }
    }
}

enum LLMURLPolicy {
    private static let knownEndpoints = [
        "/chat/completions",
        "/responses",
        "/messages",
    ]

    /// Standardized Base URL resolution:
    /// - Full endpoints pasted in (`/chat/completions`, `/responses`, `/messages`) are
    ///   normalized to the selected protocol without duplicating leaves.
    /// - Base URLs already ending in a versioned segment (`/v1`, `/v1beta`, `/v3`, `/v4`,
    ///   `/openai`) append the endpoint leaf directly.
    /// - Plain base URLs without a `/v1` segment (e.g. `https://agione.pro/hyperone/xapi/api`)
    ///   automatically prepend `/v1` before `/responses`, `/chat/completions`, or `/messages`.
    static func endpointURL(baseURL: String, apiProtocol: LLMAPIProtocol) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        for suffix in knownEndpoints {
            if lower.hasSuffix(suffix) {
                let root = String(trimmed.dropLast(suffix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                guard !root.isEmpty else { return nil }
                return validatedURL(root + apiProtocol.endpointSuffix)
            }
        }
        if hasVersionOrOpenAISuffix(trimmed) {
            return validatedURL(trimmed + apiProtocol.endpointSuffix)
        }
        return validatedURL(trimmed + "/v1" + apiProtocol.endpointSuffix)
    }

    private static func hasVersionOrOpenAISuffix(_ baseURL: String) -> Bool {
        guard let url = URL(string: baseURL),
              let last = url.pathComponents.last(where: { !$0.isEmpty && $0 != "/" })?.lowercased()
        else { return false }
        if last == "openai" { return true }
        return last.range(of: #"^v[0-9]+[a-z0-9_-]*$"#, options: .regularExpression) != nil
    }

    static func validatedURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    /// True when the configured Base URL targets a local Ollama daemon or `provider == "ollama"`.
    static func isLikelyOllama(baseURL: String, provider: String = "") -> Bool {
        if provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ollama" {
            return true
        }
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return false
        }
        return url.port == 11434
    }

    /// Root server URL for Ollama `/api/...` routes (`http://localhost:11434`).
    static func ollamaRootURL(baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
        guard !trimmed.isEmpty else { return nil }
        for suffix in ["/v1/chat/completions", "/v1/responses", "/v1/messages", "/v1", "/api/chat", "/api"] {
            if trimmed.lowercased().hasSuffix(suffix) {
                trimmed = String(trimmed.dropLast(suffix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                break
            }
        }
        return validatedURL(trimmed)
    }

    static func ollamaShowURL(baseURL: String) -> URL? {
        ollamaRootURL(baseURL: baseURL)?.appendingPathComponent("api/show")
    }

    /// Model-listing endpoint: Ollama `/api/tags` when Ollama, otherwise OpenAI-compat `<root>/v1/models`.
    static func modelsListingURL(baseURL: String, provider: String = "") -> URL? {
        if isLikelyOllama(baseURL: baseURL, provider: provider) {
            return ollamaRootURL(baseURL: baseURL)?.appendingPathComponent("api/tags")
        }
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\t"))
        guard !trimmed.isEmpty else { return nil }
        var root = trimmed
        for suffix in knownEndpoints {
            if root.lowercased().hasSuffix(suffix) {
                root = String(root.dropLast(suffix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                break
            }
        }
        if hasVersionOrOpenAISuffix(root) {
            return validatedURL(root + "/models")
        }
        return validatedURL(root + "/v1/models")
    }
}

enum LLMErrorParser {
    static func extractMessage(statusCode: Int, data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errDict = json["error"] as? [String: Any],
               let msg = errDict["message"] as? String,
               !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "HTTP \(statusCode): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            if let errStr = json["error"] as? String,
               !errStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "HTTP \(statusCode): \(errStr.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            for key in ["message", "detail", "msg"] {
                if let msg = json[key] as? String,
                   !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "HTTP \(statusCode): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))"
                }
            }
        }
        if let plain = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plain.isEmpty {
            return "HTTP \(statusCode): \(String(plain.prefix(240)))"
        }
        return nil
    }
}

enum LLMResponsesCodec {
    static func buildPayload(
        model: String,
        system: String,
        messages: [AgentChatMessage],
        tools: [AgentToolDefinition] = [],
        stream: Bool = true,
        reasoningEffort: String? = nil
    ) -> [String: Any] {
        var inputItems: [[String: Any]] = []
        for msg in messages {
            switch msg.role {
            case .user:
                inputItems.append([
                    "type": "message",
                    "role": "user",
                    "content": [
                        ["type": "input_text", "text": msg.text]
                    ],
                ])
            case .assistant:
                if !msg.text.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [
                            ["type": "output_text", "text": msg.text]
                        ],
                    ])
                }
                for tc in msg.toolCalls {
                    inputItems.append([
                        "type": "function_call",
                        "call_id": tc.id,
                        "name": tc.name,
                        "arguments": tc.argumentsJSON,
                    ])
                }
            case .tool:
                if let res = msg.toolResult {
                    inputItems.append([
                        "type": "function_call_output",
                        "call_id": res.toolCallID,
                        "output": res.output,
                    ])
                }
            }
        }

        var payload: [String: Any] = [
            "model": model,
            "input": inputItems,
            "stream": stream,
        ]
        let cleanSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSystem.isEmpty {
            payload["instructions"] = cleanSystem
        }
        if let effort = reasoningEffort?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           !effort.isEmpty, effort != "off", effort != "none" {
            payload["reasoning"] = ["effort": effort]
        }
        if !tools.isEmpty {
            payload["tools"] = tools.map { tool in
                [
                    "type": "function",
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.parametersSchema.mapValues(\.foundationValue),
                ] as [String: Any]
            }
        }
        return payload
    }

    static func parseResponse(data: Data) -> AgentTurnResponse? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return parseResponseObject(obj)
    }

    static func parseResponseObject(_ rawObject: [String: Any]) -> AgentTurnResponse? {
        let obj = (rawObject["response"] as? [String: Any]) ?? rawObject
        var texts: [String] = []
        var calls: [AgentToolCall] = []

        if let outputItems = obj["output"] as? [[String: Any]] {
            for item in outputItems {
                let kind = item["type"] as? String
                if kind == "function_call",
                   let name = item["name"] as? String, !name.isEmpty {
                    let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                    let args = (item["arguments"] as? String) ?? "{}"
                    calls.append(AgentToolCall(id: callID, name: name, argumentsJSON: args))
                } else if kind == "message",
                          let content = item["content"] as? [[String: Any]] {
                    for part in content {
                        if let t = part["text"] as? String, !t.isEmpty {
                            texts.append(t)
                        }
                    }
                }
            }
        }

        if texts.isEmpty, let outputText = obj["output_text"] as? String, !outputText.isEmpty {
            texts.append(outputText)
        }

        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.isEmpty && calls.isEmpty {
            return nil
        }
        return AgentTurnResponse(text: joined, toolCalls: calls)
    }
}
