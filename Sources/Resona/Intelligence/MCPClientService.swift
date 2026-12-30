import Foundation

struct MCPToolInfo: Identifiable, Equatable, Sendable {
    var id: String { "\(serverID)::\(name)" }
    let serverID: String
    let serverName: String
    let name: String
    let description: String
    let inputSchema: [String: AnySendable]
}

enum MCPClientError: LocalizedError {
    case serverNotFound(String)
    case serverDisabled(String)
    case invalidEndpoint(String)
    case transportError(String)
    case timeout(String)
    case rpcError(Int, String)

    var errorDescription: String? {
        switch self {
        case .serverNotFound(let id): return "MCP server not found: \(id)"
        case .serverDisabled(let id): return "MCP server is disabled: \(id)"
        case .invalidEndpoint(let url): return "Invalid MCP endpoint: \(url)"
        case .transportError(let msg): return "MCP transport error: \(msg)"
        case .timeout(let method): return "MCP timeout waiting for \(method)"
        case .rpcError(let code, let msg): return "MCP JSON-RPC error \(code): \(msg)"
        }
    }
}

/// Manages local stdio & remote Streamable HTTP MCP servers (`agent/mcp-servers.json`),
/// Keychain secrets, JSON-RPC 2.0 session handshakes, `tools/list` discovery, and `tools/call`.
@MainActor
final class MCPClientService: ObservableObject {
    @Published private(set) var servers: [MCPServerConfig] = []
    @Published private(set) var toolsByServer: [String: [MCPToolInfo]] = [:]
    @Published private(set) var statusByServer: [String: String] = [:]

    private let configDirProvider: () -> URL
    private var stdioSessions: [String: MCPStdioSession] = [:]
    private var httpSessionIDs: [String: String] = [:]
    private(set) var lastFailureAtByServer: [String: Date] = [:]
    private let httpSession: URLSession

    init(configDirProvider: @escaping () -> URL = { DataStoragePaths.agentConfigURL() }) {
        self.configDirProvider = configDirProvider
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        self.httpSession = URLSession(
            configuration: config,
            delegate: NoRedirectURLSessionDelegate.shared,
            delegateQueue: nil
        )
        reload()
    }

    private var configFileURL: URL {
        configDirProvider().appendingPathComponent("mcp-servers.json")
    }

    func reload() {
        guard let data = try? Data(contentsOf: configFileURL),
              let decoded = try? RecordingStore.decoder().decode([MCPServerConfig].self, from: data)
        else {
            servers = []
            return
        }
        servers = decoded
        lastFailureAtByServer.removeAll()
    }

    func saveServers() {
        let dir = configDirProvider()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? RecordingStore.encoder().encode(servers) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    // MARK: - Keychain secrets

    func envSecret(serverID: String, key: String) -> String {
        AppKeychain.load(account: "resona.mcp.\(serverID).env.\(key)")
    }

    func setEnvSecret(_ value: String, serverID: String, key: String) {
        AppKeychain.save(value, account: "resona.mcp.\(serverID).env.\(key)")
    }

    func bearerSecret(serverID: String) -> String {
        AppKeychain.load(account: "resona.mcp.\(serverID).bearer")
    }

    func setBearerSecret(_ value: String, serverID: String) {
        AppKeychain.save(value, account: "resona.mcp.\(serverID).bearer")
    }

    // MARK: - CRUD

    func upsertServer(
        id: String? = nil,
        name: String,
        transport: MCPTransportKind,
        enabled: Bool = true,
        command: String = "",
        args: [String] = [],
        endpointURL: String = "",
        envVars: [String: String] = [:],
        bearerToken: String = ""
    ) -> MCPServerConfig {
        let serverID = sanitizeID(id ?? name)
        closeSession(for: serverID)

        let existing = servers.first(where: { $0.id == serverID })
        var cleanedEnv: [String: String] = [:]
        for (rawKey, rawVal) in envVars {
            let cleanKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanKey.isEmpty else { continue }
            cleanedEnv[cleanKey] = rawVal
        }
        let sortedEnvKeys = cleanedEnv.filter { !$0.value.isEmpty }.keys.sorted()
        let activeEnvKeySet = Set(sortedEnvKeys)
        for oldKey in existing?.envKeys ?? [] where !activeEnvKeySet.contains(oldKey) {
            AppKeychain.delete(account: "resona.mcp.\(serverID).env.\(oldKey)")
        }
        for key in sortedEnvKeys {
            if let value = cleanedEnv[key] {
                setEnvSecret(value, serverID: serverID, key: key)
            }
        }
        let trimmedBearer = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBearer.isEmpty {
            AppKeychain.delete(account: "resona.mcp.\(serverID).bearer")
        } else {
            setBearerSecret(trimmedBearer, serverID: serverID)
        }
        let hasBearer = !bearerSecret(serverID: serverID).isEmpty

        let config = MCPServerConfig(
            id: serverID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            transport: transport,
            enabled: enabled,
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            args: args.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            endpointURL: endpointURL.trimmingCharacters(in: .whitespacesAndNewlines),
            envKeys: sortedEnvKeys,
            hasBearerToken: hasBearer
        )
        if let idx = servers.firstIndex(where: { $0.id == serverID }) {
            servers[idx] = config
        } else {
            servers.append(config)
        }
        toolsByServer[serverID] = nil
        statusByServer[serverID] = nil
        lastFailureAtByServer[serverID] = nil
        saveServers()
        return config
    }

    func setEnabled(_ enabled: Bool, for serverID: String) {
        guard let idx = servers.firstIndex(where: { $0.id == serverID }) else { return }
        servers[idx].enabled = enabled
        lastFailureAtByServer[serverID] = nil
        if !enabled {
            closeSession(for: serverID)
            toolsByServer[serverID] = nil
            statusByServer[serverID] = nil
        }
        saveServers()
    }

    func deleteServer(id: String) {
        closeSession(for: id)
        if let server = servers.first(where: { $0.id == id }) {
            for k in server.envKeys {
                AppKeychain.delete(account: "resona.mcp.\(id).env.\(k)")
            }
        }
        AppKeychain.delete(account: "resona.mcp.\(id).bearer")
        servers.removeAll { $0.id == id }
        toolsByServer[id] = nil
        statusByServer[id] = nil
        lastFailureAtByServer[id] = nil
        saveServers()
    }

    func closeAllSessions() {
        for id in Array(stdioSessions.keys) {
            closeSession(for: id)
        }
    }

    private func closeSession(for serverID: String) {
        stdioSessions[serverID]?.close()
        stdioSessions[serverID] = nil
        httpSessionIDs[serverID] = nil
    }

    // MARK: - Discovery & Invocation

    var allEnabledTools: [MCPToolInfo] {
        let enabledIDs = Set(servers.filter(\.enabled).map(\.id))
        return toolsByServer
            .filter { enabledIDs.contains($0.key) }
            .flatMap(\.value)
            .sorted { $0.id < $1.id }
    }

    func shouldAttemptDiscovery(for serverID: String, now: Date = Date()) -> Bool {
        guard toolsByServer[serverID] == nil else { return false }
        guard let lastFailure = lastFailureAtByServer[serverID] else { return true }
        return now.timeIntervalSince(lastFailure) >= 60
    }

    /// Initializes the MCP server, fetches `tools/list`, caches them in memory, and returns the count.
    @discardableResult
    func refreshTools(for serverID: String) async throws -> [MCPToolInfo] {
        guard let server = servers.first(where: { $0.id == serverID }) else {
            throw MCPClientError.serverNotFound(serverID)
        }
        let result: [String: Any]
        do {
            result = try await sendRPC(server: server, method: "tools/list", params: [:])
        } catch {
            lastFailureAtByServer[server.id] = Date()
            statusByServer[server.id] = error.localizedDescription
            throw error
        }
        let rawTools = (result["tools"] as? [[String: Any]]) ?? []
        let parsed = rawTools.compactMap { entry -> MCPToolInfo? in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            let desc = (entry["description"] as? String) ?? ""
            var schema: [String: AnySendable] = [:]
            if let inputSchema = entry["inputSchema"] as? [String: Any],
               case let .object(wrapped) = AnySendable.from(jsonObject: inputSchema) {
                schema = wrapped
            } else {
                schema = [
                    "type": .string("object"),
                    "properties": .object([:]),
                ]
            }
            return MCPToolInfo(
                serverID: server.id,
                serverName: server.name,
                name: name,
                description: desc,
                inputSchema: schema
            )
        }
        lastFailureAtByServer[server.id] = nil
        toolsByServer[server.id] = parsed
        statusByServer[server.id] = "OK · \(parsed.count) tools"
        return parsed
    }

    func refreshAllEnabledTools() async {
        let enabledIDs = servers.filter(\.enabled).map(\.id)
        guard !enabledIDs.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for id in enabledIDs {
                group.addTask { @MainActor [weak self] in
                    _ = try? await self?.refreshTools(for: id)
                }
            }
        }
    }

    func callTool(serverID: String, toolName: String, arguments: [String: Any]) async throws -> String {
        guard let server = servers.first(where: { $0.id == serverID }) else {
            throw MCPClientError.serverNotFound(serverID)
        }
        guard server.enabled else { throw MCPClientError.serverDisabled(serverID) }
        let result = try await sendRPC(
            server: server,
            method: "tools/call",
            params: [
                "name": toolName,
                "arguments": arguments,
            ]
        )
        let isError = (result["isError"] as? Bool) ?? false
        let contentParts = (result["content"] as? [[String: Any]]) ?? []
        var lines: [String] = []
        for item in contentParts {
            if let text = item["text"] as? String {
                lines.append(text)
            } else if let serialized = try? JSONSerialization.data(withJSONObject: item),
                      let s = String(data: serialized, encoding: .utf8) {
                lines.append(s)
            }
        }
        let output = lines.isEmpty
            ? ((try? String(data: JSONSerialization.data(withJSONObject: result), encoding: .utf8)) ?? "{}")
            : lines.joined(separator: "\n")
        if isError {
            throw MCPClientError.rpcError(-1, SkillSecurityPolicy.truncatedOutput(output, limit: 600))
        }
        return SkillSecurityPolicy.truncatedOutput(output)
    }

    // MARK: - Transport Dispatch

    private func sendRPC(server: MCPServerConfig, method: String, params: [String: Any]) async throws -> [String: Any] {
        switch server.transport {
        case .stdio:
            let session = try await ensureStdioSession(for: server)
            return try await session.request(method: method, params: params)
        case .http:
            return try await sendHTTPRPC(server: server, method: method, params: params)
        }
    }

    private func ensureStdioSession(for server: MCPServerConfig) async throws -> MCPStdioSession {
        if let existing = stdioSessions[server.id], existing.isRunning {
            return existing
        }
        var env: [String: String] = [:]
        for k in server.envKeys {
            let v = envSecret(serverID: server.id, key: k)
            if !v.isEmpty { env[k] = v }
        }
        let resolvedCmd = ExternalAgentRunner.resolveExecutablePath(server.command) ?? server.command
        guard FileManager.default.isExecutableFile(atPath: resolvedCmd) else {
            throw MCPClientError.transportError("Command not found or not executable: \(server.command)")
        }
        let session = try MCPStdioSession(command: resolvedCmd, arguments: server.args, extraEnv: env)
        stdioSessions[server.id] = session
        do {
            _ = try await session.request(
                method: "initialize",
                params: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": [String: Any](),
                    "clientInfo": ["name": "Resona", "version": "1.0"],
                ]
            )
            try session.sendNotification(method: "notifications/initialized", params: [:])
            return session
        } catch {
            stdioSessions[server.id]?.close()
            stdioSessions[server.id] = nil
            statusByServer[server.id] = error.localizedDescription
            throw error
        }
    }

    private func sendHTTPRPC(server: MCPServerConfig, method: String, params: [String: Any]) async throws -> [String: Any] {
        guard let url = SkillSecurityPolicy.normalizedBaseURL(server.endpointURL).flatMap({ _ in URL(string: server.endpointURL) }) else {
            throw MCPClientError.invalidEndpoint(server.endpointURL)
        }
        let bearer = bearerSecret(serverID: server.id)

        // Ensure initialized if no session ID recorded yet (best-effort; stateless servers may ignore).
        if httpSessionIDs[server.id] == nil && method != "initialize" {
            if let (_, initResp) = try? await performHTTPRPC(
                url: url,
                bearer: bearer,
                sessionID: nil,
                id: 0,
                method: "initialize",
                params: [
                    "protocolVersion": "2024-11-05",
                    "capabilities": [String: Any](),
                    "clientInfo": ["name": "Resona", "version": "1.0"],
                ]
            ), let sid = initResp.value(forHTTPHeaderField: "Mcp-Session-Id") {
                httpSessionIDs[server.id] = sid
            }
        }

        let (payload, httpResp) = try await performHTTPRPC(
            url: url,
            bearer: bearer,
            sessionID: httpSessionIDs[server.id],
            id: Int.random(in: 1...999_999),
            method: method,
            params: params
        )
        if let sid = httpResp.value(forHTTPHeaderField: "Mcp-Session-Id") {
            httpSessionIDs[server.id] = sid
        }
        if let err = payload["error"] as? [String: Any] {
            let code = (err["code"] as? Int) ?? -1
            let msg = (err["message"] as? String) ?? "Unknown MCP error"
            throw MCPClientError.rpcError(code, msg)
        }
        return (payload["result"] as? [String: Any]) ?? [:]
    }

    private func performHTTPRPC(
        url: URL,
        bearer: String,
        sessionID: String?,
        id: Int,
        method: String,
        params: [String: Any]
    ) async throws -> ([String: Any], HTTPURLResponse) {
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if !bearer.isEmpty {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let sessionID, !sessionID.isEmpty {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        let (data, response) = try await httpSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPClientError.transportError("Non-HTTP response")
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        guard (200..<300).contains(http.statusCode) else {
            throw MCPClientError.transportError("HTTP \(http.statusCode): \(SkillSecurityPolicy.truncatedOutput(text, limit: 300))")
        }
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return (direct, http)
        }
        // Streamable HTTP SSE fallback (`data: {...}`).
        for line in text.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonText = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if let d = jsonText.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               obj["result"] != nil || obj["error"] != nil {
                return (obj, http)
            }
        }
        throw MCPClientError.transportError("Could not parse JSON-RPC response")
    }

    private func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "mcp" : s
    }
}

/// Manages one newline-delimited JSON-RPC 2.0 `stdio` child process.
private final class MCPStdioSession: @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var nextID: Int = 1
    private var pending: [Int: (continuation: CheckedContinuation<[String: Any], Error>, timer: DispatchWorkItem)] = [:]
    private var buffer = Data()
    private var stderrTail = Data()
    private var closed = false

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !closed && process.isRunning
    }

    init(command: String, arguments: [String], extraEnv: [String: String]) throws {
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin"
        let currentPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(extraPath):\(currentPath)"
        for (k, v) in extraEnv { env[k] = v }
        process.environment = env

        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                self.handleEOF()
            } else {
                self.consumeStdoutChunk(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else { return }
            self.appendStderr(chunk)
        }
        process.terminationHandler = { [weak self] _ in
            self?.handleEOF()
        }
        try process.run()
    }

    private func appendStderr(_ chunk: Data) {
        lock.lock()
        stderrTail.append(chunk)
        if stderrTail.count > 1600 {
            stderrTail = Data(stderrTail.suffix(1600))
        }
        lock.unlock()
    }

    func sendNotification(method: String, params: [String: Any]) throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method,
            "params": params,
        ]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        try writeStdin(data)
    }

    func request(method: String, params: [String: Any], timeoutSeconds: Double = 20) async throws -> [String: Any] {
        let reqID: Int = lock.withLock {
            let id = nextID
            nextID += 1
            return id
        }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": reqID,
            "method": method,
            "params": params,
        ]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)

        return try await withCheckedThrowingContinuation { continuation in
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let entry = self.pending.removeValue(forKey: reqID)
                self.lock.unlock()
                entry?.continuation.resume(throwing: MCPClientError.timeout(method))
            }
            lock.lock()
            if closed {
                lock.unlock()
                work.cancel()
                continuation.resume(throwing: MCPClientError.transportError("Session closed"))
                return
            }
            pending[reqID] = (continuation, work)
            lock.unlock()

            do {
                try writeStdin(data)
            } catch {
                lock.lock()
                let entry = pending.removeValue(forKey: reqID)
                lock.unlock()
                entry?.timer.cancel()
                entry?.continuation.resume(throwing: error)
                return
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
        }
    }

    func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        let leftover = pending
        pending.removeAll()
        lock.unlock()

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        for (_, entry) in leftover {
            entry.timer.cancel()
            entry.continuation.resume(throwing: MCPClientError.transportError("Session closed"))
        }
    }

    private func writeStdin(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        try stdinPipe.fileHandleForWriting.write(contentsOf: data)
    }

    private func consumeStdoutChunk(_ chunk: Data) {
        lock.lock()
        buffer.append(chunk)
        var lines: [Data] = []
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: 0..<newlineIndex)
            buffer.removeSubrange(0...newlineIndex)
            if !lineData.isEmpty { lines.append(lineData) }
        }
        lock.unlock()

        for line in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let rawID = obj["id"] as? Int
            else { continue }
            lock.lock()
            let entry = pending.removeValue(forKey: rawID)
            lock.unlock()
            guard let entry else { continue }
            entry.timer.cancel()
            if let err = obj["error"] as? [String: Any] {
                let code = (err["code"] as? Int) ?? -1
                let msg = (err["message"] as? String) ?? "Unknown MCP error"
                entry.continuation.resume(throwing: MCPClientError.rpcError(code, msg))
            } else {
                entry.continuation.resume(returning: (obj["result"] as? [String: Any]) ?? [:])
            }
        }
    }

    private func handleEOF() {
        lock.lock()
        let wasClosed = closed
        closed = true
        let leftover = pending
        pending.removeAll()
        let errSnippet = String(data: stderrTail, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lock.unlock()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        guard !wasClosed else { return }
        let msg = errSnippet.isEmpty
            ? "MCP stdio process exited"
            : "MCP stdio process exited: \(String(errSnippet.suffix(360)))"
        for (_, entry) in leftover {
            entry.timer.cancel()
            entry.continuation.resume(throwing: MCPClientError.transportError(msg))
        }
    }
}
