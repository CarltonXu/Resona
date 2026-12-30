import AppKit
import SwiftUI

/// Sheet for installing Skills via pasted setup prompt (ChatsHub 4-step verification),
/// manual origin-bound HTTP Skill, or allowlisted local CLI Skill.
struct SkillInstallSheet: View {
    @ObservedObject var skillService: SkillService
    let l: L10n
    @Environment(\.dismiss) private var dismiss

    enum InstallMode: Int, CaseIterable {
        case promptBootstrap
        case manualHTTP
        case manualCLI
    }

    @State private var installMode: InstallMode = .promptBootstrap

    // Prompt bootstrapper states
    @State private var promptText: String = ""
    @State private var parsedHint: ParsedSkillBootstrapHint?
    @State private var bootstrapToken: String = ""
    @State private var allowAutoScoutBootstrap: Bool = false
    @State private var isCheckingBootstrap = false
    @State private var preview: SkillBootstrapPreview?
    @State private var installReport: SkillInstallReport?
    @State private var sheetError: String?

    // Manual HTTP states
    @State private var httpName: String = ""
    @State private var httpVersion: String = "1.0.0"
    @State private var httpService: String = ""
    @State private var httpBaseURL: String = "http://127.0.0.1:"
    @State private var httpAllowedPrefixes: String = "/api/v2"
    @State private var httpTokenEnvName: String = "API_TOKEN"
    @State private var httpToken: String = ""
    @State private var httpAllowAutoScout: Bool = false
    @State private var httpScoutQueryPath: String = ""
    @State private var httpMarkdown: String = ""

    // Manual CLI states
    @State private var cliName: String = "feishu-cli"
    @State private var cliVersion: String = "1.0.0"
    @State private var cliExecutable: String = "/opt/homebrew/bin/feishu-cli"
    @State private var cliAllowedPrefixes: String = "msg list, msg search, doc search, calendar list"
    @State private var cliEnvKey: String = ""
    @State private var cliEnvVal: String = ""
    @State private var cliMarkdown: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(l.t("agent.addSkill"))
                    .font(Theme.TypeScale.docH1)
                Spacer()
                Button(l.t("agent.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Picker("", selection: $installMode) {
                Text(l.t("agent.tabPrompt")).tag(InstallMode.promptBootstrap)
                Text(l.t("agent.tabHTTP")).tag(InstallMode.manualHTTP)
                Text(l.t("agent.tabCLI")).tag(InstallMode.manualCLI)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let sheetError {
                Text(sheetError)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(Theme.recordRed)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.recordRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch installMode {
                    case .promptBootstrap:
                        promptBootstrapBody
                    case .manualHTTP:
                        manualHTTPBody
                    case .manualCLI:
                        manualCLIBody
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(20)
        .frame(width: 640, height: 600)
    }

    // MARK: - Tab 1: Paste Prompt Auto-Bootstrapper

    @ViewBuilder
    private var promptBootstrapBody: some View {
        Text(l.isChinese
             ? "粘贴外部服务（如 ChatsHub、内部 Agent Wiki 等）给出的安装提示词。Resona 将在本地解析参数，严格执行无重定向 /health 校验 → 带 Token 查 /status 与 Skill 文档 → UTF-8 SHA-256 比对 → 备份旧版后确认安装。"
             : "Paste installation instructions from another service (e.g. ChatsHub). Resona parses connection facts locally and enforces no-redirect /health → Bearer /status & SKILL.md → UTF-8 SHA-256 verification before installing.")
            .font(Theme.TypeScale.toolbarActionRegular)
            .foregroundStyle(.secondary)

        TextEditor(text: $promptText)
            .font(Theme.TypeScale.toolbarCode)
            .frame(height: 126)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.18), lineWidth: 1))

        HStack(spacing: 10) {
            Button(l.t("agent.parsePrompt")) {
                sheetError = nil
                preview = nil
                installReport = nil
                if let hint = SkillPromptInstallParser.parse(promptText) {
                    parsedHint = hint
                } else {
                    parsedHint = nil
                    sheetError = l.isChinese ? "未在粘贴文本中识别出有效的 HTTP Base URL" : "Could not detect a valid HTTP Base URL in text"
                }
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let hint = parsedHint {
                Text("\(hint.skillName) \(hint.version.isEmpty ? "" : "v\(hint.version)") · \(hint.baseURL)")
                    .font(Theme.TypeScale.toolbarCode)
                    .foregroundStyle(Theme.accent)
            }
            Spacer()
        }

        if let hint = parsedHint {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                HStack(spacing: 16) {
                    labeledPill("service", hint.serviceName.isEmpty ? "—" : hint.serviceName)
                    labeledPill("baseUrl", hint.baseURL)
                    labeledPill("skill", "\(hint.skillName) \(hint.version)")
                    labeledPill("tokenEnv", hint.tokenEnvName)
                }

                SettingsSecretField(
                    title: hint.tokenEnvName,
                    text: $bootstrapToken,
                    prompt: l.t("agent.tokenPlaceholder"),
                    labelWidth: 170
                )

                Toggle(l.t("agent.autoScoutAllow"), isOn: $allowAutoScoutBootstrap)
                    .font(Theme.TypeScale.toolbarActionRegular)

                HStack {
                    Button {
                        runBootstrapInspection(hint: hint)
                    } label: {
                        HStack(spacing: 6) {
                            if isCheckingBootstrap { ProgressView().controlSize(.small) }
                            Text(l.t("agent.verifyFourStep"))
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(isCheckingBootstrap)

                    if let preview, preview.checksPassed {
                        Button(l.t("agent.confirmInstall")) {
                            do {
                                installReport = try skillService.commitBootstrapInstall(
                                    preview: preview,
                                    tokenOverride: bootstrapToken
                                )
                                sheetError = nil
                            } catch {
                                sheetError = error.localizedDescription
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                    }
                }
            }
            .padding(12)
            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
        }

        if let preview {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(preview.verificationLog, id: \.self) { line in
                    Label(line, systemImage: "checkmark.circle.fill")
                        .font(Theme.TypeScale.toolbarCode)
                        .foregroundStyle(.green)
                }
                Text("SKILL.md Preview (\(preview.skillMarkdown.count) chars · SHA256 \(preview.computedSHA256.prefix(12))…)")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                ScrollView {
                    Text(preview.skillMarkdown)
                        .font(Theme.TypeScale.metaCode)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 110)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        }

        if let report = installReport {
            VStack(alignment: .leading, spacing: 4) {
                Label(
                    l.isChinese
                        ? "安装完成：\(report.name) v\(report.version)（HTTP \(report.statusHTTPCode) · \(report.authorizedSourcesSummary)）"
                        : "Installed \(report.name) v\(report.version) (HTTP \(report.statusHTTPCode) · \(report.authorizedSourcesSummary))",
                    systemImage: "checkmark.seal.fill"
                )
                .font(Theme.TypeScale.toolbarActionSemibold)
                .foregroundStyle(.green)
                if let backup = report.backupFileName {
                    Text(l.isChinese ? "已备份旧版 SKILL.md → \(backup)" : "Backed up prior SKILL.md → \(backup)")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                }
                Text(report.installDirectoryPath)
                    .font(Theme.TypeScale.metaCode)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Tab 2: Manual HTTP Skill

    @ViewBuilder
    private var manualHTTPBody: some View {
        SettingsInputField(title: "Skill Name", text: $httpName, prompt: "chatshub-reader")
        SettingsInputField(title: "Version", text: $httpVersion, prompt: "1.0.0")
        SettingsInputField(title: "Service ID", text: $httpService, prompt: "chatshub")
        SettingsInputField(title: "Base URL", text: $httpBaseURL, prompt: "http://127.0.0.1:6132", monospaced: true)
        SettingsInputField(title: "Allowed Prefixes", text: $httpAllowedPrefixes, prompt: "/api/v2", monospaced: true)
        SettingsInputField(title: "Token Env Name", text: $httpTokenEnvName, prompt: "CHATSHUB_API_TOKEN", monospaced: true)
        SettingsSecretField(title: "Bearer Token", text: $httpToken, prompt: l.t("agent.tokenPlaceholder"))
        Toggle(l.t("agent.autoScoutAllow"), isOn: $httpAllowAutoScout)
            .font(Theme.TypeScale.uiControl)
        if httpAllowAutoScout {
            SettingsInputField(
                title: l.t("agent.scoutQueryPath"),
                text: $httpScoutQueryPath,
                prompt: "/api/v2/messages?q={query}",
                monospaced: true
            )
            Text(l.t("agent.scoutQueryHint"))
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.secondary)
        }

        Text("SKILL.md")
            .font(Theme.TypeScale.toolbarActionSemibold)
            .foregroundStyle(.secondary)
        TextEditor(text: $httpMarkdown)
            .font(Theme.TypeScale.toolbarCode)
            .frame(height: 110)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

        HStack {
            Spacer()
            Button(l.t("agent.save")) {
                do {
                    let prefixes = httpAllowedPrefixes.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    _ = try skillService.installOrUpdateManualHTTP(
                        name: httpName,
                        version: httpVersion,
                        serviceName: httpService,
                        baseURL: httpBaseURL,
                        allowedPrefixes: prefixes,
                        tokenEnvName: httpTokenEnvName,
                        token: httpToken,
                        markdown: httpMarkdown,
                        allowAutoScout: httpAllowAutoScout,
                        scoutQueryPath: httpScoutQueryPath
                    )
                    dismiss()
                } catch {
                    sheetError = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(httpName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    // MARK: - Tab 3: CLI Allowlist Skill

    @ViewBuilder
    private var manualCLIBody: some View {
        SettingsInputField(title: "Skill Name", text: $cliName, prompt: "feishu-cli")
        SettingsInputField(title: "Version", text: $cliVersion, prompt: "1.0.0")
        SettingsPathField(
            title: l.t("agent.executablePath"),
            path: $cliExecutable,
            placeholder: "/opt/homebrew/bin/feishu-cli",
            chooseFiles: true,
            chooseDirectories: false,
            chooseButtonTitle: l.t("agent.choose")
        )
        SettingsInputField(
            title: "Subcommand Allowlist",
            text: $cliAllowedPrefixes,
            prompt: "msg list, msg search, doc search",
            monospaced: true
        )
        SettingsInputField(title: "Optional Secret Env", text: $cliEnvKey, prompt: "FEISHU_USER_TOKEN", monospaced: true)
        if !cliEnvKey.trimmingCharacters(in: .whitespaces).isEmpty {
            SettingsSecretField(title: "Secret Value", text: $cliEnvVal, prompt: l.t("agent.tokenPlaceholder"))
        }
        Text("SKILL.md (usage hints for Agent)")
            .font(Theme.TypeScale.toolbarActionSemibold)
            .foregroundStyle(.secondary)
        TextEditor(text: $cliMarkdown)
            .font(Theme.TypeScale.toolbarCode)
            .frame(height: 110)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

        HStack {
            Spacer()
            Button(l.t("agent.save")) {
                do {
                    let prefixes = cliAllowedPrefixes.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    var envMap: [String: String] = [:]
                    let cleanKey = cliEnvKey.trimmingCharacters(in: .whitespaces)
                    if !cleanKey.isEmpty { envMap[cleanKey] = cliEnvVal }
                    _ = try skillService.installOrUpdateCLI(
                        name: cliName,
                        version: cliVersion,
                        executablePath: cliExecutable,
                        allowedPrefixes: prefixes,
                        envVars: envMap,
                        markdown: cliMarkdown
                    )
                    dismiss()
                } catch {
                    sheetError = error.localizedDescription
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(cliName.trimmingCharacters(in: .whitespaces).isEmpty || cliExecutable.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func runBootstrapInspection(hint: ParsedSkillBootstrapHint) {
        isCheckingBootstrap = true
        sheetError = nil
        preview = nil
        Task {
            defer { isCheckingBootstrap = false }
            do {
                preview = try await skillService.inspectBootstrap(
                    hint: hint,
                    tokenOverride: bootstrapToken,
                    allowAutoScout: allowAutoScoutBootstrap
                )
            } catch {
                sheetError = error.localizedDescription
            }
        }
    }

    private func labeledPill(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k)
                .font(Theme.TypeScale.metaCaption)
                .foregroundStyle(.secondary)
            Text(v)
                .font(Theme.TypeScale.toolbarCode)
                .lineLimit(1)
        }
    }
}

/// Inspects an installed Skill's SKILL.md, edits Keychain token/env secrets, or runs online re-verification.
struct SkillDetailSheet: View {
    @ObservedObject var skillService: SkillService
    let skillID: String
    let l: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var tokenInput: String = ""
    @State private var allowAutoScoutInput: Bool = false
    @State private var scoutQueryPathInput: String = ""
    @State private var statusMessage: String?
    @State private var isSuccess: Bool?

    var body: some View {
        let loaded = skillService.loadSkillMarkdown(idOrName: skillID)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if let m = loaded?.manifest {
                    Text("\(m.name) v\(m.version)")
                        .font(Theme.TypeScale.docH1)
                    Text(m.mode == .http ? "HTTP" : "CLI")
                        .font(Theme.TypeScale.metaCaptionSemibold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Theme.accentTint, in: Capsule())
                        .foregroundStyle(Theme.accent)
                }
                Spacer()
                Button(l.t("agent.close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let m = loaded?.manifest {
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.mode == .http ? "Base URL: \(m.baseURL)" : "Executable: \(m.executablePath)")
                        .font(Theme.TypeScale.toolbarCode)
                    if !m.contentHash.isEmpty {
                        Text("SHA-256: \(m.contentHash)")
                            .font(Theme.TypeScale.metaCode)
                            .foregroundStyle(.secondary)
                    }
                    if !m.tokenEnvName.isEmpty {
                        SettingsSecretField(
                            title: m.tokenEnvName,
                            text: $tokenInput,
                            prompt: "Keychain Token"
                        )
                    }
                    if m.mode == .http {
                        Toggle(l.t("agent.autoScoutAllow"), isOn: $allowAutoScoutInput)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .onChange(of: allowAutoScoutInput) { _, newValue in
                                skillService.setAllowAutoScout(newValue, for: m.id)
                            }
                        if allowAutoScoutInput {
                            SettingsInputField(
                                title: l.t("agent.scoutQueryPath"),
                                text: $scoutQueryPathInput,
                                prompt: "/api/v2/messages?q={query}",
                                monospaced: true
                            )
                            Text(l.t("agent.scoutQueryHint"))
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8))

                HStack(spacing: 10) {
                    if !m.tokenEnvName.isEmpty || m.mode == .http {
                        Button(l.t("agent.save")) {
                            if !m.tokenEnvName.isEmpty {
                                skillService.setSecretValue(tokenInput, skillID: m.id, key: m.tokenEnvName)
                            }
                            if m.mode == .http {
                                skillService.setAllowAutoScout(allowAutoScoutInput, for: m.id)
                                skillService.setScoutQueryPath(scoutQueryPathInput, for: m.id)
                            }
                            statusMessage = l.isChinese ? "已保存 Skill 设置与钥匙串凭证" : "Saved Skill settings & Keychain secret"
                            isSuccess = true
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                    if m.mode == .http {
                        Button(l.t("agent.verifyHealth")) {
                            Task {
                                do {
                                    let p = try await skillService.verifyInstalledSkill(id: m.id)
                                    statusMessage = "HTTP \(p.statusHTTPCode) · \(p.authorizedSourcesSummary) · SHA256 OK"
                                    isSuccess = true
                                } catch {
                                    statusMessage = error.localizedDescription
                                    isSuccess = false
                                }
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                    Button("Finder") {
                        NSWorkspace.shared.open(skillService.skillDirectory(id: m.id))
                    }
                    .buttonStyle(SoftButtonStyle())
                    Spacer()
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(isSuccess == true ? .green : Theme.recordRed)
            }

            ScrollView {
                if let md = loaded?.markdown {
                    RichMarkdownView(markdown: md, style: .compact())
                        .padding(12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        }
        .padding(20)
        .frame(width: 620, height: 540)
        .onAppear {
            if let m = loaded?.manifest {
                if !m.tokenEnvName.isEmpty {
                    tokenInput = skillService.secretValue(skillID: m.id, key: m.tokenEnvName)
                }
                allowAutoScoutInput = m.allowAutoScout
                scoutQueryPathInput = m.scoutQueryPath
            }
        }
    }
}

private struct MCPEnvEntry: Identifiable {
    let id = UUID()
    var key: String
    var value: String
}

/// Editor sheet for adding or updating an MCP server (`stdio` or `Streamable HTTP`).
struct MCPServerEditorSheet: View {
    @ObservedObject var mcpService: MCPClientService
    let existing: MCPServerConfig?
    let l: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var transport: MCPTransportKind = .stdio
    @State private var command: String = "/opt/homebrew/bin/npx"
    @State private var argsText: String = "-y,@modelcontextprotocol/server-filesystem,/path"
    @State private var endpointURL: String = "http://127.0.0.1:8000/mcp"
    @State private var bearerToken: String = ""
    @State private var envEntries: [MCPEnvEntry] = []
    @State private var isTesting = false
    @State private var testStatus: String?
    @State private var testOK: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(existing == nil ? l.t("agent.addMCP") : existing!.name)
                    .font(Theme.TypeScale.docH1)
                Spacer()
                Button(l.t("agent.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            SettingsInputField(title: "Server Name", text: $name, prompt: "local-docs")
            SettingsControlRow(title: "Transport") {
                Picker("", selection: $transport) {
                    Text("stdio (Local Command)").tag(MCPTransportKind.stdio)
                    Text("Streamable HTTP / SSE").tag(MCPTransportKind.http)
                }
                .labelsHidden()
                .frame(width: 240)
            }

            if transport == .stdio {
                SettingsPathField(
                    title: "Command",
                    path: $command,
                    placeholder: "/opt/homebrew/bin/npx",
                    chooseFiles: true,
                    chooseDirectories: false,
                    chooseButtonTitle: l.t("agent.choose")
                )
                SettingsInputField(title: "Args (comma-sep)", text: $argsText, prompt: "-y, package-name", monospaced: true)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Secret Env Vars")
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            envEntries.append(MCPEnvEntry(key: "", value: ""))
                        } label: {
                            Label("Add Env", systemImage: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                        .font(Theme.TypeScale.toolbarAction)
                    }
                    ForEach($envEntries) { $entry in
                        HStack(spacing: 8) {
                            TextField("KEY", text: $entry.key)
                                .textFieldStyle(.roundedBorder)
                                .font(Theme.TypeScale.toolbarCode)
                                .frame(width: 170)
                            SecureField(l.t("agent.tokenPlaceholder"), text: $entry.value)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                envEntries.removeAll { $0.id == entry.id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                SettingsInputField(title: "MCP Endpoint", text: $endpointURL, prompt: "http://127.0.0.1:8000/mcp", monospaced: true)
                SettingsSecretField(title: "Bearer Token", text: $bearerToken, prompt: l.t("agent.tokenPlaceholder"))
            }

            if let testStatus {
                Text(testStatus)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(testOK == true ? .green : Theme.recordRed)
            }

            Spacer()

            HStack {
                Button {
                    saveAndTest()
                } label: {
                    HStack(spacing: 6) {
                        if isTesting { ProgressView().controlSize(.small) }
                        Text(l.t("agent.refreshTools"))
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(isTesting || name.trimmingCharacters(in: .whitespaces).isEmpty)

                Spacer()

                Button(l.t("agent.save")) {
                    _ = persistServer()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 460)
        .onAppear {
            if let existing {
                name = existing.name
                transport = existing.transport
                command = existing.command
                argsText = existing.args.joined(separator: ", ")
                endpointURL = existing.endpointURL
                bearerToken = mcpService.bearerSecret(serverID: existing.id)
                envEntries = existing.envKeys.map {
                    MCPEnvEntry(key: $0, value: mcpService.envSecret(serverID: existing.id, key: $0))
                }
            }
        }
    }

    @discardableResult
    private func persistServer() -> MCPServerConfig {
        let parsedArgs = argsText.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        var envMap: [String: String] = [:]
        for entry in envEntries {
            let cleanKey = entry.key.trimmingCharacters(in: .whitespaces)
            guard !cleanKey.isEmpty else { continue }
            envMap[cleanKey] = entry.value
        }
        return mcpService.upsertServer(
            id: existing?.id,
            name: name,
            transport: transport,
            enabled: existing?.enabled ?? true,
            command: command,
            args: parsedArgs,
            endpointURL: endpointURL,
            envVars: envMap,
            bearerToken: bearerToken
        )
    }

    private func saveAndTest() {
        let cfg = persistServer()
        isTesting = true
        testStatus = nil
        Task {
            defer { isTesting = false }
            do {
                let tools = try await mcpService.refreshTools(for: cfg.id)
                let names = tools.prefix(5).map(\.name).joined(separator: ", ")
                testOK = true
                testStatus = tools.isEmpty
                    ? "Connected (0 tools exposed)"
                    : "Connected · \(tools.count) tools (\(names))"
            } catch {
                testOK = false
                testStatus = error.localizedDescription
            }
        }
    }
}
