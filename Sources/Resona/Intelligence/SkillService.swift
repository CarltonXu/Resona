import Foundation

/// URLSession delegate that blocks HTTP redirects strictly so Bearer tokens and
/// bound-origin Skills can never be redirected off-host.
final class NoRedirectURLSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirectURLSessionDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum SkillServiceError: LocalizedError {
    case notFound(String)
    case disabled(String)
    case invalidMode(String)
    case invalidURL(String)
    case disallowedCommand([String])
    case executableNotFound(String)
    case httpStatus(Int, String)
    case bootstrapMismatch(String)
    case hashMismatch(expected: String, actual: String)
    case missingContent(String)
    case processTimeout

    var errorDescription: String? {
        switch self {
        case .notFound(let id): return "Skill not found: \(id)"
        case .disabled(let id): return "Skill is disabled: \(id)"
        case .invalidMode(let msg): return "Skill mode mismatch: \(msg)"
        case .invalidURL(let msg): return "Blocked HTTP target outside bound origin/prefixes: \(msg)"
        case .disallowedCommand(let args): return "Blocked CLI arguments not in allowlist: \(args.joined(separator: " "))"
        case .executableNotFound(let path): return "Executable not found or not executable: \(path)"
        case .httpStatus(let code, let detail): return "HTTP \(code): \(detail)"
        case .bootstrapMismatch(let msg): return "Skill verification failed: \(msg)"
        case .hashMismatch(let expected, let actual):
            return "SHA-256 mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)"
        case .missingContent(let msg): return msg
        case .processTimeout: return "Skill CLI execution timed out"
        }
    }
}

struct SkillBootstrapPreview: Equatable {
    let hint: ParsedSkillBootstrapHint
    let healthService: String
    let healthBaseURL: String
    let healthSkillName: String
    let healthSkillVersion: String
    let healthContentHash: String
    let statusHTTPCode: Int
    let authorizedSourcesSummary: String
    let skillMarkdown: String
    let computedSHA256: String
    let hashMatched: Bool
    let checksPassed: Bool
    let verificationLog: [String]
    let manifest: SkillManifest
}

struct SkillInstallReport: Equatable {
    let skillID: String
    let name: String
    let version: String
    let statusHTTPCode: Int
    let authorizedSourcesSummary: String
    let backupFileName: String?
    let installDirectoryPath: String
}

/// Manages installed Skills (`skills/<id>/SKILL.md` + `resona-skill.json`), Keychain secrets,
/// ChatsHub-compatible 4-step verification installer, and bounded HTTP / CLI execution.
@MainActor
final class SkillService: ObservableObject {
    @Published private(set) var skills: [SkillManifest] = []

    private var rootDirProvider: () -> URL
    private let redirectBlockedSession: URLSession

    init(rootDirProvider: @escaping () -> URL = { DataStoragePaths.skillsURL() }) {
        self.rootDirProvider = rootDirProvider
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        self.redirectBlockedSession = URLSession(
            configuration: config,
            delegate: NoRedirectURLSessionDelegate.shared,
            delegateQueue: nil
        )
        reload()
    }

    // MARK: - Persistence & Keychain

    func reload() {
        let root = rootDirProvider()
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else {
            skills = []
            return
        }
        let decoder = RecordingStore.decoder()
        var loaded: [SkillManifest] = []
        for dir in children {
            let manifestURL = dir.appendingPathComponent("resona-skill.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(SkillManifest.self, from: data)
            else { continue }
            loaded.append(manifest)
        }
        skills = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func skillDirectory(id: String) -> URL {
        rootDirProvider().appendingPathComponent(sanitizeID(id), isDirectory: true)
    }

    func loadSkillMarkdown(idOrName: String) -> (manifest: SkillManifest, markdown: String)? {
        let key = idOrName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let manifest = skills.first(where: { $0.id == key || $0.name == key }) else {
            return nil
        }
        let mdURL = skillDirectory(id: manifest.id).appendingPathComponent("SKILL.md")
        let markdown = (try? String(contentsOf: mdURL, encoding: .utf8)) ?? ""
        return (manifest, markdown)
    }

    func secretValue(skillID: String, key: String) -> String {
        AppKeychain.load(account: keychainAccount(skillID: skillID, key: key))
    }

    func setSecretValue(_ value: String, skillID: String, key: String) {
        AppKeychain.save(value, account: keychainAccount(skillID: skillID, key: key))
    }

    func setEnabled(_ enabled: Bool, for skillID: String) {
        guard var manifest = skills.first(where: { $0.id == skillID }) else { return }
        manifest.enabled = enabled
        _ = try? saveManifest(manifest, markdown: nil)
        reload()
    }

    func setAllowAutoScout(_ allow: Bool, for skillID: String) {
        guard var manifest = skills.first(where: { $0.id == skillID }) else { return }
        manifest.allowAutoScout = allow
        _ = try? saveManifest(manifest, markdown: nil)
        reload()
    }

    func setScoutQueryPath(_ path: String, for skillID: String) {
        guard var manifest = skills.first(where: { $0.id == skillID }) else { return }
        manifest.scoutQueryPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try? saveManifest(manifest, markdown: nil)
        reload()
    }

    func deleteSkill(id: String) {
        if let manifest = skills.first(where: { $0.id == id }) {
            if !manifest.tokenEnvName.isEmpty {
                AppKeychain.delete(account: keychainAccount(skillID: id, key: manifest.tokenEnvName))
            }
            for envKey in manifest.envKeys {
                AppKeychain.delete(account: keychainAccount(skillID: id, key: envKey))
            }
        }
        try? FileManager.default.removeItem(at: skillDirectory(id: id))
        reload()
    }

    // MARK: - Manual Install / Update

    func installOrUpdateManualHTTP(
        id: String? = nil,
        name: String,
        version: String,
        serviceName: String,
        baseURL: String,
        statusPath: String = "/api/v2/status",
        skillPath: String = "",
        allowedPrefixes: [String],
        tokenEnvName: String,
        token: String,
        markdown: String,
        allowAutoScout: Bool,
        scoutQueryPath: String = ""
    ) throws -> SkillManifest {
        guard let normalized = SkillSecurityPolicy.normalizedBaseURL(baseURL) else {
            throw SkillServiceError.invalidURL(baseURL)
        }
        let skillID = sanitizeID(id ?? name)
        let effectiveMD = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "# \(name)\n\nHTTP Base URL: \(normalized.absoluteString)\nAllowed prefixes: \(allowedPrefixes.joined(separator: ", "))\n"
            : markdown
        let cleanTokenEnv = tokenEnvName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTokenEnv = cleanTokenEnv.isEmpty ? "API_TOKEN" : cleanTokenEnv
        if !token.isEmpty {
            setSecretValue(token, skillID: skillID, key: resolvedTokenEnv)
        }
        let manifest = SkillManifest(
            id: skillID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            version: version.isEmpty ? "1.0.0" : version,
            mode: .http,
            enabled: true,
            summary: Self.extractSummary(from: effectiveMD, fallback: "\(serviceName.isEmpty ? name : serviceName) HTTP Skill"),
            contentHash: SkillSecurityPolicy.sha256Hex(utf8String: effectiveMD),
            installedAt: Date(),
            serviceName: serviceName,
            baseURL: normalized.absoluteString,
            statusPath: statusPath,
            skillPath: skillPath,
            allowedPathPrefixes: allowedPrefixes.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
            tokenEnvName: resolvedTokenEnv,
            allowAutoScout: allowAutoScout,
            scoutQueryPath: scoutQueryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        _ = try saveManifest(manifest, markdown: effectiveMD, backupExistingMarkdown: true)
        reload()
        return manifest
    }

    func installOrUpdateCLI(
        id: String? = nil,
        name: String,
        version: String = "1.0.0",
        executablePath: String,
        allowedPrefixes: [String],
        envVars: [String: String],
        markdown: String
    ) throws -> SkillManifest {
        let exe = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else { throw SkillServiceError.executableNotFound(exe) }
        let skillID = sanitizeID(id ?? name)
        let effectiveMD = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "# \(name)\n\nCLI Executable: `\(exe)`\nAllowed subcommand prefixes: \(allowedPrefixes.joined(separator: ", "))\n"
            : markdown
        let sortedKeys = envVars.keys.sorted()
        for key in sortedKeys {
            if let value = envVars[key], !value.isEmpty {
                setSecretValue(value, skillID: skillID, key: key)
            }
        }
        let manifest = SkillManifest(
            id: skillID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            version: version,
            mode: .cli,
            enabled: true,
            summary: Self.extractSummary(from: effectiveMD, fallback: "CLI Skill (\(URL(fileURLWithPath: exe).lastPathComponent))"),
            contentHash: SkillSecurityPolicy.sha256Hex(utf8String: effectiveMD),
            installedAt: Date(),
            executablePath: exe,
            allowedCommandPrefixes: allowedPrefixes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            envKeys: sortedKeys
        )
        _ = try saveManifest(manifest, markdown: effectiveMD, backupExistingMarkdown: true)
        reload()
        return manifest
    }

    // MARK: - ChatsHub 4-Step Bootstrapper

    /// Runs steps 1–3 of the ChatsHub-compatible verification protocol without touching disk:
    /// 1) GET /health (no Token, no redirects), verify service/baseUrl/skill.name/skill.version.
    /// 2) GET <statusPath> and GET <skillPath> WITH Keychain/supplied Bearer Token (no redirects).
    /// 3) Verify metadata consistency & UTF-8 SHA-256 against /health.contentHash.
    func inspectBootstrap(
        hint: ParsedSkillBootstrapHint,
        tokenOverride: String? = nil,
        allowAutoScout: Bool = false
    ) async throws -> SkillBootstrapPreview {
        guard let base = SkillSecurityPolicy.normalizedBaseURL(hint.baseURL) else {
            throw SkillServiceError.invalidURL(hint.baseURL)
        }
        var log: [String] = []
        let skillID = sanitizeID(hint.skillName)
        let savedToken = secretValue(skillID: skillID, key: hint.tokenEnvName)
        let effectiveToken = (tokenOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? tokenOverride!.trimmingCharacters(in: .whitespacesAndNewlines)
            : savedToken

        // Step 1: GET /health WITHOUT token and WITHOUT following redirects.
        let healthURL = base.appendingPathComponent("health")
        let (healthData, healthResp) = try await performRequest(url: healthURL, method: "GET", bearerToken: nil, body: nil)
        guard healthResp.statusCode == 200 else {
            throw SkillServiceError.httpStatus(healthResp.statusCode, "/health check failed")
        }
        let healthJSON = (try? JSONSerialization.jsonObject(with: healthData) as? [String: Any]) ?? [:]
        let healthOK = (healthJSON["ok"] as? Bool) ?? true
        guard healthOK else {
            throw SkillServiceError.bootstrapMismatch("/health returned ok=false")
        }
        let healthService = (healthJSON["service"] as? String) ?? ""
        let healthBaseURL = (healthJSON["baseUrl"] as? String) ?? (healthJSON["baseURL"] as? String) ?? ""
        let skillObj = healthJSON["skill"] as? [String: Any]
        let healthSkillName = (skillObj?["name"] as? String) ?? (healthJSON["skillName"] as? String) ?? ""
        let healthSkillVersion = (skillObj?["version"] as? String) ?? (healthJSON["skillVersion"] as? String) ?? ""
        let healthContentHash = ((skillObj?["contentHash"] as? String)
            ?? (healthJSON["contentHash"] as? String) ?? "").lowercased()

        if !hint.serviceName.isEmpty && !healthService.isEmpty
            && healthService.caseInsensitiveCompare(hint.serviceName) != .orderedSame {
            throw SkillServiceError.bootstrapMismatch("service mismatch: expected '\(hint.serviceName)', got '\(healthService)'")
        }
        if !healthBaseURL.isEmpty {
            guard let reported = SkillSecurityPolicy.normalizedBaseURL(healthBaseURL),
                  reported.scheme?.lowercased() == base.scheme?.lowercased(),
                  reported.host?.lowercased() == base.host?.lowercased(),
                  SkillSecurityPolicy.effectivePort(for: reported) == SkillSecurityPolicy.effectivePort(for: base)
            else {
                throw SkillServiceError.bootstrapMismatch("baseUrl mismatch: expected \(base.absoluteString), got \(healthBaseURL)")
            }
        }
        if !healthSkillName.isEmpty && hint.skillName != "custom-skill" && healthSkillName != hint.skillName {
            throw SkillServiceError.bootstrapMismatch("skill.name mismatch: expected '\(hint.skillName)', got '\(healthSkillName)'")
        }
        if !hint.version.isEmpty && !healthSkillVersion.isEmpty && healthSkillVersion != hint.version {
            throw SkillServiceError.bootstrapMismatch("skill.version mismatch: expected '\(hint.version)', got '\(healthSkillVersion)'")
        }
        log.append("1/4 /health OK (service=\(healthService.isEmpty ? "ok" : healthService), skill=\(healthSkillName.isEmpty ? hint.skillName : healthSkillName) \(healthSkillVersion))")

        // Step 2: GET status & GET skill document WITH Bearer Token (strictly origin-bound, no redirects).
        guard let statusURL = SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: base.absoluteString,
            pathOrQuery: hint.statusPath,
            allowedPrefixes: []
        ) else {
            throw SkillServiceError.invalidURL(hint.statusPath)
        }
        let (statusData, statusResp) = try await performRequest(url: statusURL, method: "GET", bearerToken: effectiveToken, body: nil)
        if statusResp.statusCode == 401 || statusResp.statusCode == 403 {
            throw SkillServiceError.httpStatus(statusResp.statusCode, "鉴权失败（请在 Token 输入框填写 \(hint.tokenEnvName)）")
        }
        guard (200..<300).contains(statusResp.statusCode) else {
            throw SkillServiceError.httpStatus(statusResp.statusCode, "\(hint.statusPath) returned HTTP \(statusResp.statusCode)")
        }
        let statusSummary = Self.summarizeStatusPayload(statusData)
        log.append("2/4 \(hint.statusPath) HTTP \(statusResp.statusCode) (\(statusSummary))")

        guard let skillDocURL = SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: base.absoluteString,
            pathOrQuery: hint.skillPath,
            allowedPrefixes: []
        ) else {
            throw SkillServiceError.invalidURL(hint.skillPath)
        }
        let (skillData, skillResp) = try await performRequest(url: skillDocURL, method: "GET", bearerToken: effectiveToken, body: nil)
        if skillResp.statusCode == 401 || skillResp.statusCode == 403 {
            throw SkillServiceError.httpStatus(skillResp.statusCode, "\(hint.skillPath) 鉴权失败")
        }
        guard (200..<300).contains(skillResp.statusCode) else {
            throw SkillServiceError.httpStatus(skillResp.statusCode, "\(hint.skillPath) failed")
        }

        // Parse either JSON `{ name, version, baseUrl, contentHash, markdown }` or raw markdown text.
        var markdown = ""
        var respName = healthSkillName.isEmpty ? hint.skillName : healthSkillName
        var respVersion = healthSkillVersion.isEmpty ? hint.version : healthSkillVersion
        var respBaseURL = healthBaseURL.isEmpty ? base.absoluteString : healthBaseURL
        var respContentHash = ""

        if let obj = try? JSONSerialization.jsonObject(with: skillData) as? [String: Any] {
            if let md = obj["markdown"] as? String {
                markdown = md
            } else if let content = obj["content"] as? String {
                markdown = content
            }
            if let n = obj["name"] as? String, !n.isEmpty { respName = n }
            if let v = obj["version"] as? String, !v.isEmpty { respVersion = v }
            if let b = (obj["baseUrl"] as? String) ?? (obj["baseURL"] as? String), !b.isEmpty {
                respBaseURL = b
            }
            if let h = obj["contentHash"] as? String, !h.isEmpty {
                respContentHash = h.lowercased()
            }
        } else {
            markdown = String(data: skillData, encoding: .utf8) ?? ""
        }

        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillServiceError.missingContent("Skill endpoint returned empty markdown")
        }

        // Step 3: Verify name, version, baseUrl, and UTF-8 SHA-256 contentHash.
        if respName != hint.skillName && hint.skillName != "custom-skill" {
            throw SkillServiceError.bootstrapMismatch("Skill response name mismatch: \(respName)")
        }
        if !hint.version.isEmpty && !respVersion.isEmpty && respVersion != hint.version {
            throw SkillServiceError.bootstrapMismatch("Skill response version mismatch: \(respVersion)")
        }
        if let reported = SkillSecurityPolicy.normalizedBaseURL(respBaseURL),
           reported.host?.lowercased() != base.host?.lowercased()
            || SkillSecurityPolicy.effectivePort(for: reported) != SkillSecurityPolicy.effectivePort(for: base) {
            throw SkillServiceError.bootstrapMismatch("Skill response baseUrl mismatch: \(respBaseURL)")
        }

        let computed = SkillSecurityPolicy.sha256Hex(utf8String: markdown)
        let expectedHash = healthContentHash.isEmpty ? respContentHash : healthContentHash
        let hashMatched: Bool
        if expectedHash.isEmpty {
            hashMatched = true
        } else if !respContentHash.isEmpty && !healthContentHash.isEmpty && respContentHash != healthContentHash {
            throw SkillServiceError.hashMismatch(expected: healthContentHash, actual: respContentHash)
        } else {
            hashMatched = (computed == expectedHash)
            if !hashMatched {
                throw SkillServiceError.hashMismatch(expected: expectedHash, actual: computed)
            }
        }
        log.append("3/4 SHA-256 verified (\(computed.prefix(16))…, \(markdown.count) chars)")

        let summary = Self.extractSummary(
            from: markdown,
            fallback: "\(healthService.isEmpty ? respName : healthService) Reader v\(respVersion)"
        )
        let manifest = SkillManifest(
            id: skillID,
            name: respName,
            version: respVersion.isEmpty ? "1.0.0" : respVersion,
            mode: .http,
            enabled: true,
            summary: summary,
            contentHash: computed,
            installedAt: Date(),
            serviceName: healthService.isEmpty ? hint.serviceName : healthService,
            baseURL: base.absoluteString,
            statusPath: hint.statusPath,
            skillPath: hint.skillPath,
            allowedPathPrefixes: [hint.apiPrefix],
            tokenEnvName: hint.tokenEnvName,
            allowAutoScout: allowAutoScout
        )

        return SkillBootstrapPreview(
            hint: hint,
            healthService: healthService,
            healthBaseURL: base.absoluteString,
            healthSkillName: respName,
            healthSkillVersion: respVersion,
            healthContentHash: expectedHash,
            statusHTTPCode: statusResp.statusCode,
            authorizedSourcesSummary: statusSummary,
            skillMarkdown: markdown,
            computedSHA256: computed,
            hashMatched: hashMatched,
            checksPassed: true,
            verificationLog: log,
            manifest: manifest
        )
    }

    /// Step 4: Persist verified SKILL.md (with backup of previous version), manifest,
    /// and store token in Keychain (only if non-empty; preserves existing Keychain secret otherwise).
    func commitBootstrapInstall(
        preview: SkillBootstrapPreview,
        tokenOverride: String?
    ) throws -> SkillInstallReport {
        if let rawToken = tokenOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty {
            setSecretValue(rawToken, skillID: preview.manifest.id, key: preview.manifest.tokenEnvName)
        }
        var manifestToSave = preview.manifest
        if manifestToSave.scoutQueryPath.isEmpty,
           let existing = skills.first(where: { $0.id == manifestToSave.id }),
           !existing.scoutQueryPath.isEmpty {
            manifestToSave.scoutQueryPath = existing.scoutQueryPath
        }
        let backupName = try saveManifest(
            manifestToSave,
            markdown: preview.skillMarkdown,
            backupExistingMarkdown: true
        )
        reload()
        return SkillInstallReport(
            skillID: preview.manifest.id,
            name: preview.manifest.name,
            version: preview.manifest.version,
            statusHTTPCode: preview.statusHTTPCode,
            authorizedSourcesSummary: preview.authorizedSourcesSummary,
            backupFileName: backupName,
            installDirectoryPath: skillDirectory(id: preview.manifest.id).path
        )
    }

    /// Re-verifies an already installed HTTP skill against its bound `/health` and `statusPath`
    /// using only its stored Keychain token.
    func verifyInstalledSkill(id: String) async throws -> SkillBootstrapPreview {
        guard let manifest = skills.first(where: { $0.id == id }) else {
            throw SkillServiceError.notFound(id)
        }
        guard manifest.mode == .http else {
            throw SkillServiceError.invalidMode("Verify health is only supported for HTTP skills")
        }
        let prefix = manifest.allowedPathPrefixes.first ?? "/api/v2"
        let hint = ParsedSkillBootstrapHint(
            baseURL: manifest.baseURL,
            serviceName: manifest.serviceName,
            skillName: manifest.name,
            version: manifest.version,
            apiPrefix: prefix,
            statusPath: manifest.statusPath.isEmpty ? "\(prefix)/status" : manifest.statusPath,
            skillPath: manifest.skillPath.isEmpty ? "\(prefix)/skill/\(manifest.name)" : manifest.skillPath,
            tokenEnvName: manifest.tokenEnvName
        )
        return try await inspectBootstrap(hint: hint, tokenOverride: nil, allowAutoScout: manifest.allowAutoScout)
    }

    // MARK: - Bound Skill Execution (for AgentRuntime)

    /// Zero-LLM-overhead read-only GET query used by `ProactiveScoutTentacle` when
    /// an HTTP skill declares `scoutQueryPath` (e.g. `/api/v2/messages?q={query}`).
    func searchHTTP(skill: SkillManifest, query: String, limit: Int) async -> SourceSearchOutcome<SourceHit> {
        guard skill.enabled, skill.mode == .http else { return .empty }
        guard let targetURL = SkillSecurityPolicy.resolveScoutQueryURL(
            baseURL: skill.baseURL,
            template: skill.scoutQueryPath,
            allowedPrefixes: skill.allowedPathPrefixes,
            query: query
        ) else {
            return .failed(.invalidResponse)
        }
        do {
            let (data, response) = try await performBoundHTTPRequest(
                manifest: skill,
                url: targetURL,
                method: "GET",
                jsonBody: nil
            )
            guard (200..<300).contains(response.statusCode) else {
                return .failed(.http(response.statusCode))
            }
            let parsed = SkillScoutHitParser.parse(data: data, fallbackTitle: skill.name, limit: limit)
            guard !parsed.isEmpty else { return .empty }
            return .hits(parsed.map {
                SourceHit(sourceName: skill.name, title: $0.title, snippet: $0.snippet, url: $0.url)
            })
        } catch {
            return .failed(.network(error.localizedDescription))
        }
    }

    func executeHTTPData(skillID: String, pathOrQuery: String) async throws -> (Data, HTTPURLResponse) {
        guard let manifest = skills.first(where: { $0.id == skillID || $0.name == skillID }) else {
            throw SkillServiceError.notFound(skillID)
        }
        guard manifest.enabled else { throw SkillServiceError.disabled(skillID) }
        guard manifest.mode == .http else {
            throw SkillServiceError.invalidMode("\(manifest.name) is not an HTTP skill")
        }
        guard let targetURL = SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: manifest.baseURL,
            pathOrQuery: pathOrQuery,
            allowedPrefixes: manifest.allowedPathPrefixes
        ) else {
            throw SkillServiceError.invalidURL(pathOrQuery)
        }
        return try await performBoundHTTPRequest(manifest: manifest, url: targetURL, method: "GET", jsonBody: nil)
    }

    func executeHTTP(
        skillID: String,
        method: String = "GET",
        pathOrQuery: String,
        jsonBody: String? = nil
    ) async throws -> String {
        guard let manifest = skills.first(where: { $0.id == skillID || $0.name == skillID }) else {
            throw SkillServiceError.notFound(skillID)
        }
        guard manifest.enabled else { throw SkillServiceError.disabled(skillID) }
        guard manifest.mode == .http else {
            throw SkillServiceError.invalidMode("\(manifest.name) is not an HTTP skill")
        }
        guard let targetURL = SkillSecurityPolicy.resolveBoundHTTPURL(
            baseURL: manifest.baseURL,
            pathOrQuery: pathOrQuery,
            allowedPrefixes: manifest.allowedPathPrefixes
        ) else {
            throw SkillServiceError.invalidURL(pathOrQuery)
        }
        let cleanMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard cleanMethod == "GET" || cleanMethod == "POST" else {
            throw SkillServiceError.invalidMode("Only GET and POST are permitted for HTTP skills")
        }
        let (data, response) = try await performBoundHTTPRequest(
            manifest: manifest,
            url: targetURL,
            method: cleanMethod,
            jsonBody: jsonBody
        )
        let text = String(data: data, encoding: .utf8) ?? "<binary \(data.count) bytes>"
        guard (200..<300).contains(response.statusCode) else {
            throw SkillServiceError.httpStatus(response.statusCode, SkillSecurityPolicy.truncatedOutput(text, limit: 600))
        }
        return SkillSecurityPolicy.truncatedOutput(text)
    }

    private func performBoundHTTPRequest(
        manifest: SkillManifest,
        url: URL,
        method: String,
        jsonBody: String?
    ) async throws -> (Data, HTTPURLResponse) {
        let token = manifest.tokenEnvName.isEmpty
            ? "" : secretValue(skillID: manifest.id, key: manifest.tokenEnvName)
        let bodyData = (method == "POST" && jsonBody != nil) ? jsonBody?.data(using: .utf8) : nil
        return try await performRequest(
            url: url,
            method: method,
            bearerToken: token.isEmpty ? nil : token,
            body: bodyData
        )
    }

    func executeCLI(skillID: String, args: [String]) async throws -> String {
        guard let manifest = skills.first(where: { $0.id == skillID || $0.name == skillID }) else {
            throw SkillServiceError.notFound(skillID)
        }
        guard manifest.enabled else { throw SkillServiceError.disabled(skillID) }
        guard manifest.mode == .cli else {
            throw SkillServiceError.invalidMode("\(manifest.name) is not a CLI skill")
        }
        guard SkillSecurityPolicy.isCLIArgsAllowed(args: args, allowedPrefixes: manifest.allowedCommandPrefixes) else {
            throw SkillServiceError.disallowedCommand(args)
        }
        let exePath = manifest.executablePath
        guard FileManager.default.isExecutableFile(atPath: exePath) else {
            throw SkillServiceError.executableNotFound(exePath)
        }
        var extraEnv: [String: String] = [:]
        for key in manifest.envKeys {
            let val = secretValue(skillID: manifest.id, key: key)
            if !val.isEmpty { extraEnv[key] = val }
        }
        return try await Self.runBoundedProcess(
            executablePath: exePath,
            arguments: args,
            extraEnvironment: extraEnv,
            timeoutSeconds: 15
        )
    }

    // MARK: - Helpers

    @discardableResult
    private func saveManifest(
        _ manifest: SkillManifest,
        markdown: String?,
        backupExistingMarkdown: Bool = false
    ) throws -> String? {
        let fm = FileManager.default
        let dir = skillDirectory(id: manifest.id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var backupName: String?
        if let markdown {
            let mdURL = dir.appendingPathComponent("SKILL.md")
            if backupExistingMarkdown && fm.fileExists(atPath: mdURL.path) {
                let ts = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                let candidate = "SKILL.md.\(ts).bak"
                let backupURL = dir.appendingPathComponent(candidate)
                try? fm.copyItem(at: mdURL, to: backupURL)
                backupName = candidate
            }
            try Data(markdown.utf8).write(to: mdURL, options: .atomic)
        }
        let manifestData = try RecordingStore.encoder().encode(manifest)
        try manifestData.write(to: dir.appendingPathComponent("resona-skill.json"), options: .atomic)
        return backupName
    }

    private func performRequest(
        url: URL,
        method: String,
        bearerToken: String?,
        body: Data?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        if let bearerToken, !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await redirectBlockedSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SkillServiceError.httpStatus(0, "Invalid HTTP response")
        }
        return (data, http)
    }

    private func keychainAccount(skillID: String, key: String) -> String {
        "resona.skill.\(sanitizeID(skillID)).secret.\(key)"
    }

    private func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "skill" : s
    }

    private static func extractSummary(from markdown: String, fallback: String) -> String {
        let lines = markdown.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("```") && !$0.hasPrefix("---") }
        if let first = lines.first, first.count >= 6 {
            return String(first.prefix(120))
        }
        return fallback
    }

    private static func summarizeStatusPayload(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "status reachable"
        }
        if let sources = obj["sources"] as? [[String: Any]] {
            let names = sources.compactMap { $0["name"] as? String ?? $0["id"] as? String }
            if !names.isEmpty {
                return "\(names.count) sources: \(names.joined(separator: ", "))"
            }
            return "\(sources.count) sources"
        }
        if let authorized = obj["authorizedSources"] as? [String] {
            return "\(authorized.count) authorized: \(authorized.joined(separator: ", "))"
        }
        if let count = obj["sourceCount"] as? Int {
            return "\(count) sources"
        }
        return "authenticated"
    }

    nonisolated static func runBoundedProcess(
        executablePath: String,
        arguments: [String],
        extraEnvironment: [String: String],
        timeoutSeconds: Double,
        workingDirectory: URL? = nil,
        environmentOverride: [String: String]? = nil,
        onTimeout: (@Sendable () -> Error)? = nil
    ) async throws -> String {
        final class ProcessBox: @unchecked Sendable {
            let lock = NSLock()
            var process: Process?
        }
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.arguments = arguments
                    if let workingDirectory {
                        process.currentDirectoryURL = workingDirectory
                    }
                    if let environmentOverride {
                        process.environment = environmentOverride
                    } else {
                        var env = ProcessInfo.processInfo.environment
                        for (k, v) in extraEnvironment { env[k] = v }
                        process.environment = env
                    }

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    process.standardInput = FileHandle.nullDevice

                    box.lock.lock()
                    box.process = process
                    box.lock.unlock()

                    let stateLock = NSLock()
                    var resumed = false
                    var stdoutData = Data()
                    var stderrData = Data()
                    func finish(_ result: Result<String, Error>) {
                        stateLock.lock()
                        defer { stateLock.unlock() }
                        guard !resumed else { return }
                        resumed = true
                        continuation.resume(with: result)
                    }

                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                    timer.schedule(deadline: .now() + max(1, timeoutSeconds))
                    timer.setEventHandler {
                        if process.isRunning { process.terminate() }
                        finish(.failure(onTimeout?() ?? SkillServiceError.processTimeout))
                    }
                    timer.resume()

                    do {
                        try process.run()
                        // Drain both pipes concurrently before waitUntilExit() to prevent >64KB buffer deadlock.
                        let ioGroup = DispatchGroup()
                        ioGroup.enter()
                        DispatchQueue.global(qos: .utility).async {
                            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                            ioGroup.leave()
                        }
                        ioGroup.enter()
                        DispatchQueue.global(qos: .utility).async {
                            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                            ioGroup.leave()
                        }
                        process.waitUntilExit()
                        ioGroup.wait()
                        timer.cancel()

                        if Task.isCancelled {
                            finish(.failure(CancellationError()))
                            return
                        }
                        let outText = String(data: stdoutData, encoding: .utf8) ?? ""
                        let errText = String(data: stderrData, encoding: .utf8) ?? ""
                        if process.terminationStatus == 0 {
                            let combined = outText.isEmpty ? errText : outText
                            finish(.success(SkillSecurityPolicy.truncatedOutput(combined)))
                        } else {
                            let msg = errText.isEmpty ? outText : errText
                            finish(.failure(SkillServiceError.httpStatus(Int(process.terminationStatus), SkillSecurityPolicy.truncatedOutput(msg, limit: 600))))
                        }
                    } catch {
                        timer.cancel()
                        finish(.failure(error))
                    }
                }
            }
        } onCancel: {
            box.lock.lock()
            let proc = box.process
            box.lock.unlock()
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }
}
