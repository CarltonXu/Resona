import SwiftUI

/// Connectors & Intelligent Agent Hub page:
/// - Execution Hub mode (#1 Built-in Skills/MCP vs #2 External Local Agent)
/// - Installed Skills (ChatsHub-compatible prompt bootstrapper & allowlisted CLIs)
/// - MCP Servers (stdio / Streamable HTTP)
/// - Credential-bearing legacy connectors (Local History, Notion, Feishu, Custom HTTP)
struct SettingsConnectorsPage: View {
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    var body: some View {
        SettingsConnectorsContent(
            settings: settings,
            skillService: intelligence.agentHub.skillService,
            mcpService: intelligence.agentHub.mcpService,
            externalRunner: intelligence.agentHub.externalRunner,
            highlightID: highlightID,
            scrollRequest: scrollRequest,
            onScrollConsumed: onScrollConsumed,
            navigate: navigate
        )
    }
}

private struct SettingsConnectorsContent: View {
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var skillService: SkillService
    @ObservedObject var mcpService: MCPClientService
    @ObservedObject var externalRunner: ExternalAgentRunner
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    @State private var showSkillInstaller = false
    @State private var inspectedSkillID: String?
    @State private var showMCPAddSheet = false
    @State private var editingMCPServer: MCPServerConfig?
    @State private var externalTestMessage: String?
    @State private var externalTestOK: Bool?
    @State private var testingExternal = false

    private var l: L10n { settings.l10n }

    private var customBadge: SettingsPrivacyKind {
        let url = settings.customConnectorURL
            .trimmingCharacters(in: .whitespaces)
        if url.isEmpty { return .conditional }
        return SettingsEndpoint.isLocal(url) ? .local : .network
    }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "connectors",
            onScrollConsumed: onScrollConsumed
        ) {
            SettingsPageHeader(
                icon: "puzzlepiece.extension.fill",
                tint: Theme.accent,
                title: l.t("settings.connectors"),
                subtitle: l.t("settings.connectorsSubtitle"),
                statusText: l.tf("settings.externalConnectorSummary",
                                 settings.activeExternalConnectorCount),
                statusColor: settings.activeExternalConnectorCount > 0 ? .green : .secondary
            )

            SettingsCard {
                SettingsStatusJumpRow(
                    title: l.t("settings.scoutTitle"),
                    status: settings.proactiveScoutEnabled
                        ? l.t("settings.statusOn")
                        : l.t("settings.statusOff"),
                    badge: .conditional, l: l
                ) {
                    navigate("ai", "ai.scout")
                }
            }

            // MARK: - 1. Agent Execution Mode (#1 vs #2)
            SettingsCard {
                SettingsControlRow(
                    title: l.t("agent.modeTitle"),
                    subtitle: settings.agentExecutionMode == AgentExecutionMode.externalAgent.rawValue
                        ? l.t("agent.modeHintExternal")
                        : l.t("agent.modeHintBuiltIn")
                ) {
                    Picker("", selection: $settings.agentExecutionMode) {
                        Text(l.t("agent.modeBuiltIn")).tag(AgentExecutionMode.builtIn.rawValue)
                        Text(l.t("agent.modeExternal")).tag(AgentExecutionMode.externalAgent.rawValue)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 290)
                }
                .settingsAnchor("connectors.agentMode", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("agent.modeSection"),
                    badge: .conditional, l: l
                )
            }

            // MARK: - 2. External Local Agent Config (#2)
            SettingsCard {
                externalAgentSectionBody
                    .settingsAnchor("connectors.externalAgent", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("agent.externalSection"),
                    badge: .conditional, l: l
                )
            }

            // MARK: - 3. Skills Extensions (#1)
            SettingsCard {
                skillsSectionBody
                    .settingsAnchor("connectors.skills", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("agent.skillsSection"),
                    badge: .conditional, l: l
                )
            }

            // MARK: - 4. MCP Servers (#1)
            SettingsCard {
                mcpSectionBody
                    .settingsAnchor("connectors.mcp", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("agent.mcpSection"),
                    badge: .conditional, l: l
                )
            }

            // MARK: - 5. Legacy Connectors (History, Notion, Feishu, Custom HTTP)
            SettingsCard {
                SettingsControlRow(title: l.t("connectors.historySource")) {
                    Toggle("", isOn: $settings.historySourceEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("connectors.historySource", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.localSourceSection"),
                    badge: .local, l: l)
            }

            SettingsCard {
                SettingsControlRow(title: l.t("connectors.notionEnable")) {
                    Toggle("", isOn: $settings.notionEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("connectors.notionEnabled", highlightID: highlightID)

                SettingsRowDivider()

                SettingsSecretField(
                    title: l.t("connectors.notionToken"),
                    text: $settings.notionToken,
                    prompt: "secret_..."
                )
                .settingsAnchor("connectors.notionToken", highlightID: highlightID)

                SettingsRowDivider()

                HStack(spacing: 10) {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "notion")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(settings.notionToken.isEmpty)
                    if let res = intelligence.connectorTestResults["notion"] {
                        let ok = res.ok
                        Text(res.message)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                    Spacer()
                }
                .settingsAnchor("connectors.notionTest", highlightID: highlightID)

                Text(l.t("connectors.notionHint"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("connectors.notionSection"),
                    badge: .network, l: l)
            }

            SettingsCard {
                SettingsControlRow(title: l.t("connectors.feishuEnable")) {
                    Toggle("", isOn: $settings.feishuEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("connectors.feishuEnabled", highlightID: highlightID)

                SettingsRowDivider()

                SettingsInputField(
                    title: l.t("connectors.feishuAppID"),
                    text: $settings.feishuAppID,
                    prompt: "cli_...",
                    monospaced: true
                )
                .settingsAnchor("connectors.feishuAppID", highlightID: highlightID)

                SettingsRowDivider()

                SettingsSecretField(
                    title: l.t("connectors.feishuAppSecret"),
                    text: $settings.feishuAppSecret,
                    prompt: "••••••••"
                )
                .settingsAnchor("connectors.feishuAppSecret", highlightID: highlightID)

                SettingsRowDivider()

                HStack(spacing: 10) {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "feishu")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(settings.feishuAppID.isEmpty || settings.feishuAppSecret.isEmpty)
                    if let res = intelligence.connectorTestResults["feishu"] {
                        let ok = res.ok
                        Text(res.message)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                    Spacer()
                }
                .settingsAnchor("connectors.feishuTest", highlightID: highlightID)

                Text(l.t("connectors.feishuHint"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("connectors.feishuSection"),
                    badge: .network, l: l)
            }

            SettingsCard {
                SettingsControlRow(title: l.t("connectors.customEnable")) {
                    Toggle("", isOn: $settings.customConnectorEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("connectors.customEnabled", highlightID: highlightID)

                SettingsRowDivider()

                SettingsInputField(
                    title: l.t("connectors.customName"),
                    text: $settings.customConnectorName,
                    prompt: "Wiki Search"
                )
                .settingsAnchor("connectors.customName", highlightID: highlightID)

                SettingsRowDivider()

                SettingsInputField(
                    title: l.t("connectors.customURL"),
                    text: $settings.customConnectorURL,
                    prompt: "http://127.0.0.1:8787/search",
                    monospaced: true
                )
                .settingsAnchor("connectors.customURL", highlightID: highlightID)

                SettingsRowDivider()

                SettingsSecretField(
                    title: l.t("connectors.customToken"),
                    text: $settings.customConnectorToken,
                    prompt: "Bearer token (optional)"
                )
                .settingsAnchor("connectors.customToken", highlightID: highlightID)

                Text(l.t("connectors.customHint"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)

                SettingsRowDivider()

                HStack(spacing: 10) {
                    Button(l.t("connectors.test")) {
                        intelligence.testConnector(id: "custom-http")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(settings.customConnectorURL.isEmpty)
                    if let res = intelligence.connectorTestResults["custom-http"] {
                        let ok = res.ok
                        Text(res.message)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(ok ? .green : Theme.recordRed)
                    }
                    Spacer()
                }
                .settingsAnchor("connectors.customTest", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("connectors.customSection"),
                    badge: customBadge, l: l)
            }
        }
        .sheet(isPresented: $showSkillInstaller) {
            SkillInstallSheet(skillService: skillService, l: l)
        }
        .sheet(isPresented: Binding(
            get: { inspectedSkillID != nil },
            set: { if !$0 { inspectedSkillID = nil } }
        )) {
            if let id = inspectedSkillID {
                SkillDetailSheet(skillService: skillService, skillID: id, l: l)
            }
        }
        .sheet(isPresented: $showMCPAddSheet) {
            MCPServerEditorSheet(mcpService: mcpService, existing: nil, l: l)
        }
        .sheet(item: $editingMCPServer) { server in
            MCPServerEditorSheet(mcpService: mcpService, existing: server, l: l)
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var externalAgentSectionBody: some View {
        SettingsControlRow(title: l.t("agent.preset")) {
            Picker("", selection: $externalRunner.config.preset) {
                Text(l.t("agent.presetClaude")).tag(ExternalAgentPreset.claudeCode)
                Text(l.t("agent.presetCodex")).tag(ExternalAgentPreset.codex)
                Text(l.t("agent.presetGateway")).tag(ExternalAgentPreset.httpGateway)
                Text(l.t("agent.presetCustomCLI")).tag(ExternalAgentPreset.customCLI)
            }
            .labelsHidden()
            .frame(width: 240)
        }

        if externalRunner.config.preset == .claudeCode || externalRunner.config.preset == .codex {
            let detected = externalRunner.detectedBinaries[externalRunner.config.preset]
            HStack(spacing: 8) {
                Circle()
                    .fill(detected != nil ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(detected.map { l.tf("agent.detected", $0) } ?? l.t("agent.notDetected"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
                Spacer()
                if let detected, externalRunner.config.executablePath != detected {
                    Button(l.t("agent.useDetected")) {
                        externalRunner.config.executablePath = detected
                    }
                    .buttonStyle(SoftButtonStyle())
                    .controlSize(.small)
                }
            }
            SettingsPathField(
                title: l.t("agent.executablePath"),
                path: $externalRunner.config.executablePath,
                placeholder: detected ?? (externalRunner.config.preset == .claudeCode ? "/opt/homebrew/bin/claude" : "/opt/homebrew/bin/codex"),
                chooseFiles: true,
                chooseDirectories: false,
                chooseButtonTitle: l.t("agent.choose")
            )
        } else if externalRunner.config.preset == .customCLI {
            SettingsPathField(
                title: l.t("agent.executablePath"),
                path: $externalRunner.config.executablePath,
                placeholder: "/usr/local/bin/my-agent",
                chooseFiles: true,
                chooseDirectories: false,
                chooseButtonTitle: l.t("agent.choose")
            )
            SettingsInputField(
                title: l.t("agent.customArgs"),
                text: Binding(
                    get: { externalRunner.config.customArgsTemplate.joined(separator: ", ") },
                    set: { raw in
                        let parsed = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        externalRunner.config.customArgsTemplate = parsed.isEmpty ? ["{prompt}"] : parsed
                    }
                ),
                prompt: "--ask, {prompt}",
                monospaced: true
            )
        } else {
            SettingsInputField(
                title: l.t("agent.gatewayURL"),
                text: $externalRunner.config.gatewayURL,
                prompt: "http://127.0.0.1:8080/v1/chat/completions",
                monospaced: true
            )
            SettingsInputField(
                title: l.t("agent.gatewayModel"),
                text: $externalRunner.config.gatewayModel,
                prompt: "default",
                monospaced: true
            )
            SettingsSecretField(
                title: l.t("agent.gatewayToken"),
                text: $externalRunner.gatewayBearerToken,
                prompt: "Bearer token (optional)"
            )
        }

        SettingsRowDivider()

        HStack(spacing: 10) {
            Button {
                testingExternal = true
                externalTestMessage = nil
                Task {
                    defer { testingExternal = false }
                    let res = await externalRunner.testAvailability(isChinese: l.isChinese)
                    externalTestOK = res.ok
                    externalTestMessage = res.message
                }
            } label: {
                HStack(spacing: 6) {
                    if testingExternal { ProgressView().controlSize(.small) }
                    Text(l.t("agent.testExternal"))
                }
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(testingExternal)

            if let externalTestMessage {
                Text(externalTestMessage)
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(externalTestOK == true ? .green : Theme.recordRed)
                    .lineLimit(2)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var skillsSectionBody: some View {
        HStack {
            Text(l.t("agent.skillsTitle"))
                .font(Theme.TypeScale.listTitleSemibold)
            Spacer()
            Button {
                showSkillInstaller = true
            } label: {
                Label(l.t("agent.addSkill"), systemImage: "plus")
            }
            .buttonStyle(SoftButtonStyle())
            .controlSize(.small)
        }

        if skillService.skills.isEmpty {
            Text(l.t("agent.skillsEmpty"))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(skillService.skills) { skill in
                SettingsRowDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(skill.name)
                            .font(Theme.TypeScale.listTitleSemibold)
                        Text("v\(skill.version)")
                            .font(Theme.TypeScale.metaCode)
                            .foregroundStyle(.secondary)
                        Text(skill.mode == .http ? "HTTP" : "CLI")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accentTint, in: Capsule())
                            .foregroundStyle(Theme.accent)
                        if skill.mode == .http && skill.allowAutoScout {
                            Text(l.t("agent.autoScoutBadge"))
                                .font(Theme.TypeScale.metaCaptionMedium)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                                .foregroundStyle(.green)
                        }
                        Spacer()
                        Button(l.t("agent.inspectSkill")) {
                            inspectedSkillID = skill.id
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)

                        Toggle("", isOn: Binding(
                            get: { skill.enabled },
                            set: { skillService.setEnabled($0, for: skill.id) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Button {
                            skillService.deleteSkill(id: skill.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(skill.mode == .http ? skill.baseURL : skill.executablePath)
                        .font(Theme.TypeScale.metaCode)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private var mcpSectionBody: some View {
        HStack {
            Text(l.t("agent.mcpTitle"))
                .font(Theme.TypeScale.listTitleSemibold)
            Spacer()
            Button {
                showMCPAddSheet = true
            } label: {
                Label(l.t("agent.addMCP"), systemImage: "plus")
            }
            .buttonStyle(SoftButtonStyle())
            .controlSize(.small)
        }

        if mcpService.servers.isEmpty {
            Text(l.t("agent.mcpEmpty"))
                .font(Theme.TypeScale.toolbarActionRegular)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(mcpService.servers) { server in
                let tools = mcpService.toolsByServer[server.id] ?? []
                let status = mcpService.statusByServer[server.id]
                SettingsRowDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(server.name)
                            .font(Theme.TypeScale.listTitleSemibold)
                        Text(server.transport == .stdio ? "stdio" : "HTTP")
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accentTint, in: Capsule())
                            .foregroundStyle(Theme.accent)
                        if !tools.isEmpty {
                            Text(l.tf("agent.toolsCount", tools.count))
                                .font(Theme.TypeScale.metaCaption)
                                .foregroundStyle(.green)
                        }
                        Spacer()
                        Button(l.t("agent.refreshTools")) {
                            Task {
                                _ = try? await mcpService.refreshTools(for: server.id)
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)

                        Button {
                            editingMCPServer = server
                        } label: {
                            Image(systemName: "pencil")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)

                        Toggle("", isOn: Binding(
                            get: { server.enabled },
                            set: { mcpService.setEnabled($0, for: server.id) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Button {
                            mcpService.deleteServer(id: server.id)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(server.transport == .stdio
                         ? "\(server.command) \(server.args.joined(separator: " "))"
                         : server.endpointURL)
                        .font(Theme.TypeScale.metaCode)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let status {
                        Text(status)
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(status.hasPrefix("OK") ? .green : .orange)
                            .lineLimit(2)
                    }
                }
            }
        }
    }
}
