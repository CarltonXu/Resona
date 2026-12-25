import Foundation

enum ExternalAgentError: LocalizedError {
    case binaryNotFound(String)
    case invalidGatewayURL(String)
    case timeout(Double)
    case failed(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let name):
            return "External agent CLI not found: \(name)"
        case .invalidGatewayURL(let url):
            return "Invalid external agent HTTP gateway URL: \(url)"
        case .timeout(let secs):
            return "External agent timed out after \(Int(secs))s"
        case .failed(let code, let detail):
            return "External agent exited (\(code)): \(detail)"
        case .emptyResponse:
            return "External agent returned an empty response"
        }
    }
}

/// Manages delegation to user-installed external local Agents (#2):
/// Claude Code CLI, OpenAI Codex CLI, Custom CLI template, or Local HTTP Agent Gateway.
@MainActor
final class ExternalAgentRunner: ObservableObject {
    @Published var config: ExternalAgentConfig {
        didSet { saveConfig() }
    }
    @Published var gatewayBearerToken: String = "" {
        didSet { AppKeychain.save(gatewayBearerToken, account: Self.gatewayTokenAccount) }
    }
    @Published var detectedBinaries: [ExternalAgentPreset: String] = [:]

    private static let gatewayTokenAccount = "resona.externalAgent.bearer"
    private let configDirProvider: () -> URL

    init(configDirProvider: @escaping () -> URL = { DataStoragePaths.agentConfigURL() }) {
        self.configDirProvider = configDirProvider
        let fileURL = configDirProvider().appendingPathComponent("external-agent.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? RecordingStore.decoder().decode(ExternalAgentConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = ExternalAgentConfig()
        }
        self.gatewayBearerToken = AppKeychain.load(account: Self.gatewayTokenAccount)
        refreshDetectedBinaries()
    }

    private var configFileURL: URL {
        configDirProvider().appendingPathComponent("external-agent.json")
    }

    private func saveConfig() {
        let dir = configDirProvider()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? RecordingStore.encoder().encode(config) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    func refreshDetectedBinaries() {
        var found: [ExternalAgentPreset: String] = [:]
        if let claude = Self.resolveExecutablePath("claude") {
            found[.claudeCode] = claude
        }
        if let codex = Self.resolveExecutablePath("codex") {
            found[.codex] = codex
        }
        detectedBinaries = found
    }

    /// Searches standard macOS binary locations and PATH without running a shell.
    nonisolated static func resolveExecutablePath(_ nameOrPath: String) -> String? {
        let trimmed = nameOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fm = FileManager.default
        if trimmed.contains("/") {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
            "/bin",
        ])
        for dir in candidates {
            let path = URL(fileURLWithPath: dir).appendingPathComponent(trimmed).path
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// Runs the configured external agent read-only for the user's question + current context.
    func ask(
        question: String,
        transcriptExcerpt: String,
        screenContext: String,
        history: [(question: String, answer: String)],
        installedSkillsSummary: String,
        isChinese: Bool,
        onStatus: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        let prompt = buildPrompt(
            question: question,
            transcriptExcerpt: transcriptExcerpt,
            screenContext: screenContext,
            history: history,
            installedSkillsSummary: installedSkillsSummary,
            isChinese: isChinese
        )
        switch config.preset {
        case .claudeCode:
            let exe = resolvedCLIPath(defaultBinary: "claude")
            guard let exe else { throw ExternalAgentError.binaryNotFound("claude") }
            onStatus?(isChinese ? "正在委托本地 Claude Code…" : "Delegating to local Claude Code…")
            return try await runExternalCLI(
                executablePath: exe,
                arguments: ["-p", prompt, "--output-format", "text", "--permission-mode", "plan"],
                timeoutSeconds: config.timeoutSeconds
            )
        case .codex:
            let exe = resolvedCLIPath(defaultBinary: "codex")
            guard let exe else { throw ExternalAgentError.binaryNotFound("codex") }
            onStatus?(isChinese ? "正在委托本地 Codex CLI…" : "Delegating to local Codex CLI…")
            return try await runExternalCLI(
                executablePath: exe,
                arguments: ["exec", "--sandbox", "read-only", prompt],
                timeoutSeconds: config.timeoutSeconds
            )
        case .customCLI:
            let exe = Self.resolveExecutablePath(config.executablePath)
            guard let exe else { throw ExternalAgentError.binaryNotFound(config.executablePath) }
            onStatus?(isChinese ? "正在调用本地自定义 Agent…" : "Running local custom Agent…")
            let args = ExternalAgentCommandPolicy.resolvedArgs(template: config.customArgsTemplate, prompt: prompt)
            return try await runExternalCLI(
                executablePath: exe,
                arguments: args,
                timeoutSeconds: config.timeoutSeconds
            )
        case .httpGateway:
            onStatus?(isChinese ? "正在请求本地 Agent 网关…" : "Querying local Agent gateway…")
            return try await runHTTPGateway(prompt: prompt, isChinese: isChinese)
        }
    }

    func testAvailability(isChinese: Bool) async -> (ok: Bool, message: String) {
        refreshDetectedBinaries()
        switch config.preset {
        case .claudeCode:
            guard let exe = resolvedCLIPath(defaultBinary: "claude") else {
                return (false, isChinese ? "未找到 claude 命令（请填写路径或安装 Claude Code CLI）" : "claude CLI not found")
            }
            do {
                let ver = try await runExternalCLI(executablePath: exe, arguments: ["--version"], timeoutSeconds: 8)
                return (true, "\(URL(fileURLWithPath: exe).lastPathComponent): \(ver.trimmingCharacters(in: .whitespacesAndNewlines))")
            } catch {
                return (false, error.localizedDescription)
            }
        case .codex:
            guard let exe = resolvedCLIPath(defaultBinary: "codex") else {
                return (false, isChinese ? "未找到 codex 命令（请填写路径或安装 Codex CLI）" : "codex CLI not found")
            }
            do {
                let ver = try await runExternalCLI(executablePath: exe, arguments: ["--version"], timeoutSeconds: 8)
                return (true, "\(URL(fileURLWithPath: exe).lastPathComponent): \(ver.trimmingCharacters(in: .whitespacesAndNewlines))")
            } catch {
                return (false, error.localizedDescription)
            }
        case .customCLI:
            if let exe = Self.resolveExecutablePath(config.executablePath) {
                return (true, isChinese ? "可执行文件就绪：\(exe)" : "Executable found: \(exe)")
            }
            return (false, isChinese ? "找不到可执行文件：\(config.executablePath)" : "Executable not found: \(config.executablePath)")
        case .httpGateway:
            guard let url = URL(string: config.gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.scheme != nil, url.host != nil else {
                return (false, isChinese ? "网关地址无效" : "Invalid gateway URL")
            }
            do {
                let reply = try await runHTTPGateway(
                    prompt: isChinese ? "仅回复 OK" : "Reply OK only",
                    isChinese: isChinese
                )
                return (true, reply.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                return (false, error.localizedDescription)
            }
        }
    }

    // MARK: - Private helpers

    private func resolvedCLIPath(defaultBinary: String) -> String? {
        if !config.executablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let explicit = Self.resolveExecutablePath(config.executablePath) {
            return explicit
        }
        return Self.resolveExecutablePath(defaultBinary)
    }

    private func buildPrompt(
        question: String,
        transcriptExcerpt: String,
        screenContext: String,
        history: [(question: String, answer: String)],
        installedSkillsSummary: String,
        isChinese: Bool
    ) -> String {
        var blocks: [String] = []
        blocks.append(isChinese
            ? "你是用户的本地桌面助手，正在协作回答一个关于当前会议或屏幕窗口的问题。请只读分析、直接给出清晰、重点突出的回答。"
            : "You are the user's local assistant answering a question about the current meeting or screen context. Provide a concise, focused answer.")
        if !installedSkillsSummary.isEmpty {
            blocks.append(installedSkillsSummary)
        }
        if !screenContext.isEmpty {
            blocks.append((isChinese ? "当前屏幕/窗口上下文：\n" : "Current screen/window context:\n")
                + String(screenContext.prefix(3_000)))
        }
        if !transcriptExcerpt.isEmpty {
            blocks.append((isChinese ? "近期录音转写摘录：\n" : "Recent transcript excerpt:\n")
                + String(transcriptExcerpt.prefix(4_000)))
        }
        if !history.isEmpty {
            let histText = history.suffix(4).map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            blocks.append((isChinese ? "近期对话上下文：\n" : "Recent conversation:\n") + histText)
        }
        blocks.append((isChinese ? "用户问题：" : "Question: ") + question)
        return blocks.joined(separator: "\n\n")
    }

    private func runExternalCLI(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double
    ) async throws -> String {
        let workDir = resolvedWorkingDirectory()
        let timeout = max(5, timeoutSeconds)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments
                process.currentDirectoryURL = workDir

                var env = ProcessInfo.processInfo.environment
                let extraPath = "/opt/homebrew/bin:/usr/local/bin:\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin"
                env["PATH"] = "\(extraPath):\(env["PATH"] ?? "/usr/bin:/bin")"
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                // Close stdin immediately so headless CLIs never hang waiting for EOF.
                process.standardInput = FileHandle.nullDevice

                let lock = NSLock()
                var finished = false
                func resumeOnce(_ result: Result<String, Error>) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !finished else { return }
                    finished = true
                    continuation.resume(with: result)
                }

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler {
                    if process.isRunning { process.terminate() }
                    resumeOnce(.failure(ExternalAgentError.timeout(timeout)))
                }
                timer.resume()

                do {
                    try process.run()
                    process.waitUntilExit()
                    timer.cancel()
                    let out = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let err = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    if process.terminationStatus == 0 {
                        let cleaned = out.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else {
                            resumeOnce(.failure(ExternalAgentError.emptyResponse))
                            return
                        }
                        resumeOnce(.success(SkillSecurityPolicy.truncatedOutput(cleaned)))
                    } else {
                        let detail = (err.isEmpty ? out : err).trimmingCharacters(in: .whitespacesAndNewlines)
                        resumeOnce(.failure(ExternalAgentError.failed(Int(process.terminationStatus), SkillSecurityPolicy.truncatedOutput(detail, limit: 600))))
                    }
                } catch {
                    timer.cancel()
                    resumeOnce(.failure(error))
                }
            }
        }
    }

    private func runHTTPGateway(prompt: String, isChinese: Bool) async throws -> String {
        let rawURL = config.gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawURL), url.scheme != nil, url.host != nil else {
            throw ExternalAgentError.invalidGatewayURL(rawURL)
        }
        let body: [String: Any] = [
            "model": config.gatewayModel.isEmpty ? "default" : config.gatewayModel,
            "messages": [
                [
                    "role": "system",
                    "content": isChinese
                        ? "你是连接在 Resona 桌面助手后面的本地智能网关。"
                        : "You are a local intelligent gateway connected to Resona.",
                ],
                ["role": "user", "content": prompt],
            ],
            "stream": false,
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(10, config.timeoutSeconds)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !gatewayBearerToken.isEmpty {
            request.setValue("Bearer \(gatewayBearerToken)", forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirectURLSessionDelegate.shared, delegateQueue: nil)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ExternalAgentError.failed(0, "Non-HTTP response")
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        guard (200..<300).contains(http.statusCode) else {
            throw ExternalAgentError.failed(http.statusCode, SkillSecurityPolicy.truncatedOutput(raw, limit: 400))
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any],
           let content = msg["content"] as? String,
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return SkillSecurityPolicy.truncatedOutput(content)
        }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExternalAgentError.emptyResponse
        }
        return SkillSecurityPolicy.truncatedOutput(raw)
    }

    private func resolvedWorkingDirectory() -> URL {
        let custom = config.readOnlyWorkingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            let expanded = NSString(string: custom).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("resona-agent-sandbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        return sandbox
    }
}
