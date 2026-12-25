import SwiftUI

/// Dedicated full-window first-launch setup wizard:
/// welcome → language/appearance → data storage → permissions →
/// engine download → LLM service (optional) → done with hot key.
struct OnboardingView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var intelligence: IntelligenceStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore

    @State private var pendingDataDirURL: URL?
    @State private var pendingDataStats: (count: Int, bytes: Int64) = (0, 0)
    @State private var showDataDirSwitchAlert = false

    private var l: L10n { settings.l10n }

    private var steps: [(title: String, icon: String)] {
        [
            (l.t("onboard.welcome"), "sparkles"),
            (l.t("onboard.preferences"), "paintbrush.fill"),
            (l.t("onboard.storage"), "externaldrive.fill"),
            (l.t("onboard.permissions"), "lock.shield.fill"),
            (l.t("onboard.engine"), "cpu.fill"),
            (l.t("onboard.ai"), "brain.head.profile"),
            (l.t("onboard.done"), "checkmark.seal.fill"),
        ]
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    content
                        .frame(maxWidth: 660, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 34)
                }
                Divider()
                footer
                    .padding(.horizontal, 36)
                    .padding(.vertical, 16)
                    .background(Theme.surface.opacity(0.75))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.window)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { setup.refreshPermissions() }
        .confirmationDialog(
            l.t("storage.switchConfirmTitle"),
            isPresented: $showDataDirSwitchAlert,
            titleVisibility: .visible
        ) {
            if let target = pendingDataDirURL {
                Button(l.t("storage.migrateAndSwitch")) {
                    appState.applyDataDirectoryChange(to: target.path, mode: .migrateAndSwitch)
                    pendingDataDirURL = nil
                }
                Button(l.t("storage.switchOnly")) {
                    appState.applyDataDirectoryChange(to: target.path, mode: .switchOnly)
                    pendingDataDirURL = nil
                }
            }
            Button(l.t("action.cancel"), role: .cancel) {
                pendingDataDirURL = nil
            }
        } message: {
            Text(l.tf(
                "storage.switchConfirmBody",
                pendingDataStats.count,
                RecordingStore.formatBytes(pendingDataStats.bytes)
            ))
        }
    }

    // MARK: - Left Connected Stepper Rail

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 40, height: 40)
                        .shadow(color: Theme.accent.opacity(0.32), radius: 8, y: 3)
                    ResonanceWave(level: 0.62, active: true, color: .white)
                        .frame(width: 26, height: 16)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Resona")
                        .font(.title3.weight(.bold))
                    Text(l.t("app.tagline"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    let isCurrent = index == setup.onboardingStep
                    let isDone = index < setup.onboardingStep
                    let isLast = index == steps.count - 1

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(isDone ? Theme.accent
                                                 : (isCurrent ? Theme.accentTint : Theme.subtleFill))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle()
                                            .stroke(isCurrent ? Theme.accent : Color.clear,
                                                    lineWidth: 1.5)
                                    )
                                if isDone {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                } else {
                                    Image(systemName: step.icon)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isCurrent ? Theme.accent : .secondary)
                                }
                            }
                            Text(step.title)
                                .font(.system(size: 14, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? Color.primary
                                                 : (isDone ? Color.primary.opacity(0.85) : Color.secondary))
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            isCurrent ? Theme.accentTint : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )

                        if !isLast {
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(isDone ? Theme.accent : Theme.hairline)
                                    .frame(width: 2, height: 20)
                                    .padding(.leading, 24)
                                Spacer()
                            }
                        }
                    }
                }
            }

            Spacer()

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 1)
                Text(l.t("onboard.privacy"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(12)
            .background(Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(24)
        .frame(width: 256)
        .frame(maxHeight: .infinity)
        .background(Theme.surface)
    }

    // MARK: - Step Content

    @ViewBuilder
    private var content: some View {
        switch setup.onboardingStep {
        case 0: welcomeStep
        case 1: preferencesStep
        case 2: storageStep
        case 3: permissionStep
        case 4: engineStep
        case 5: aiStep
        default: doneStep
        }
    }

    // MARK: Step 0 - Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Theme.accentGradient)
                        .frame(width: 68, height: 68)
                        .shadow(color: Theme.accent.opacity(0.32), radius: 14, y: 5)
                    ResonanceWave(level: 0.68, active: true, color: .white)
                        .frame(width: 46, height: 28)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(l.t("onboard.welcomeTitle"))
                        .font(.system(size: 30, weight: .bold))
                    Text(l.t("onboard.welcomeSubtitle"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }

            Text(l.t("onboard.welcomeBody"))
                .font(.system(size: 15))
                .lineSpacing(5)
                .foregroundStyle(.secondary)

            VStack(spacing: 14) {
                featureRow("waveform", Theme.accent,
                           l.t("onboard.featureDual"),
                           l.t("onboard.featureDualBody"))
                Divider().opacity(0.5)
                featureRow("captions.bubble.fill", Theme.accentSecondary,
                           l.t("onboard.featureOverlay"),
                           l.t("onboard.featureOverlayBody"))
                Divider().opacity(0.5)
                featureRow("lock.shield.fill", Theme.memoAccent,
                           l.t("onboard.featureLocal"),
                           l.t("onboard.featureLocalBody"))
            }
            .padding(20)
            .cardStyle()

            HStack(spacing: 12) {
                sceneChip("video.fill", Theme.accent,
                          l.t("onboard.sceneMeeting"), l.t("onboard.sceneMeetingDesc"))
                sceneChip("bolt.fill", Theme.memoAccent,
                          l.t("onboard.sceneMemo"), l.t("onboard.sceneMemoDesc"))
                sceneChip("sparkles", Theme.accentSecondary,
                          l.t("onboard.sceneInsight"), l.t("onboard.sceneInsightDesc"))
            }
        }
    }

    // MARK: Step 1 - Language & Appearance

    private var preferencesStep: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l.t("onboard.prefTitle"))
                    .font(.system(size: 28, weight: .bold))
                Text(l.t("onboard.prefBody"))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(l.t("settings.language"))
                        .font(.headline)
                    HStack(spacing: 12) {
                        languageCard("system", l.t("settings.languageSystem"), badge: "Auto")
                        languageCard("zh", "简体中文", badge: "中")
                        languageCard("en", "English", badge: "EN")
                    }
                }

                Divider().opacity(0.6)

                VStack(alignment: .leading, spacing: 12) {
                    Text(l.t("settings.appearance"))
                        .font(.headline)
                    HStack(spacing: 14) {
                        appearancePreviewCard("system", l.t("settings.appearanceSystem"))
                        appearancePreviewCard("light", l.t("settings.appearanceLight"))
                        appearancePreviewCard("dark", l.t("settings.appearanceDark"))
                    }
                }
            }
            .padding(22)
            .cardStyle()
        }
    }

    // MARK: Step 2 - Data Storage

    private var storageStep: some View {
        let isDefault = appState.currentDataDirectoryURL.standardizedFileURL
            == DataStoragePaths.defaultRootURL.standardizedFileURL
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l.t("storage.onboardingTitle"))
                    .font(.system(size: 28, weight: .bold))
                Text(l.t("storage.onboardingBody"))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label(l.t("storage.currentLocation"), systemImage: "externaldrive.fill")
                        .font(.headline)
                    Spacer()
                    Text(isDefault ? l.t("storage.defaultTag") : l.t("storage.customTag"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isDefault ? .secondary : Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            isDefault ? Theme.subtleFill : Theme.accentTint,
                            in: Capsule()
                        )
                }

                HStack(spacing: 10) {
                    Text(appState.currentDataDirectoryURL.path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.18), lineWidth: 1)
                        )

                    Button(l.t("storage.changeLocation")) {
                        chooseOnboardingDataDirectory()
                    }
                    .buttonStyle(SoftButtonStyle())

                    if !isDefault {
                        Button(l.t("storage.resetDefault")) {
                            requestOnboardingDirectorySwitch(to: DataStoragePaths.defaultRootURL)
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 8) {
                    Label(l.t("storage.scopeNote"), systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Label(l.t("storage.onboardingHint"), systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                }
            }
            .padding(22)
            .cardStyle()
        }
    }

    private func chooseOnboardingDataDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = appState.currentDataDirectoryURL
        panel.prompt = l.t("storage.choosePrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        requestOnboardingDirectorySwitch(to: url)
    }

    private func requestOnboardingDirectorySwitch(to targetURL: URL) {
        let currentStd = appState.currentDataDirectoryURL.standardizedFileURL
        let targetStd = targetURL.standardizedFileURL
        guard currentStd != targetStd else { return }

        let stats = appState.inspectCurrentDataDirectory()
        if stats.recordingCount == 0 {
            appState.applyDataDirectoryChange(to: targetStd.path, mode: .switchOnly)
        } else {
            pendingDataStats = (stats.recordingCount, stats.totalBytes)
            pendingDataDirURL = targetStd
            showDataDirSwitchAlert = true
        }
    }

    // MARK: Step 2 - Permissions

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l.t("onboard.permTitle"))
                    .font(.system(size: 28, weight: .bold))
                Text(l.t("onboard.permNote"))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }

            // Microphone card (with hardware detection)
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((!setup.hasMicrophoneDevice ? Color.orange
                               : (setup.micPermissionGranted ? Color.green : Theme.accent))
                              .opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: !setup.hasMicrophoneDevice
                          ? "mic.slash.fill"
                          : (setup.micPermissionGranted ? "mic.fill" : "mic"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(!setup.hasMicrophoneDevice ? .orange
                                         : (setup.micPermissionGranted ? .green : Theme.accent))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(!setup.hasMicrophoneDevice
                         ? l.t("onboard.micMissing")
                         : l.t("onboard.permMic"))
                        .font(.headline)
                    Text(!setup.hasMicrophoneDevice
                         ? l.t("onboard.micMissingBody")
                         : (setup.micPermissionGranted && !setup.micDeviceName.isEmpty
                            ? l.tf("onboard.micGranted", setup.micDeviceName)
                            : l.t("onboard.permMicBody")))
                        .font(.callout)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if setup.hasMicrophoneDevice {
                    if setup.micPermissionGranted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                    } else {
                        Button(l.t("onboard.grant")) {
                            setup.requestMicPermission()
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                    }
                } else {
                    Button {
                        setup.refreshPermissions()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(SoftButtonStyle())
                }
            }
            .padding(20)
            .cardStyle()

            // System Audio Recording card (pre-authorization probe)
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((setup.systemAudioAuthorized ? Color.green : Theme.accent)
                              .opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(setup.systemAudioAuthorized ? .green : Theme.accent)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(l.t("onboard.permSystem"))
                        .font(.headline)
                    Text(setup.systemAudioAuthorized
                         ? l.t("onboard.permSystemGranted")
                         : l.t("onboard.permSystemBody"))
                        .font(.callout)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                    if let err = setup.systemAudioCheckError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(Theme.recordRed)
                    }
                }
                Spacer()
                if setup.systemAudioAuthorized {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                } else {
                    VStack(alignment: .trailing, spacing: 8) {
                        Button(l.t("onboard.permSystemTrigger")) {
                            setup.requestSystemAudioPermission()
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                        Button(l.t("onboard.permOpenSettings")) {
                            setup.openSystemAudioPrivacySettings()
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }
            }
            .padding(20)
            .cardStyle()
        }
    }

    // MARK: Step 3 - Recognition Engine (Mandatory)

    private var engineStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l.t("onboard.engineTitle"))
                    .font(.system(size: 28, weight: .bold))
                Text(l.t("onboard.engineBody"))
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill((setup.engineReady ? Color.green : Theme.accent).opacity(0.14))
                            .frame(width: 42, height: 42)
                        Image(systemName: setup.engineReady ? "checkmark.circle.fill" : "cpu.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(setup.engineReady ? .green : Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(setup.engineReady
                             ? l.t("settings.engineReady")
                             : l.t("settings.engine"))
                            .font(.headline)
                        Text(setup.currentEngineLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if setup.setupRunning {
                        Button(l.t("setup.cancel")) {
                            setup.cancelEngineSetup()
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                    } else {
                        Button(setup.engineReady
                               ? l.t("settings.engineRepair")
                               : l.t("settings.engineInstall")) {
                            setup.runEngineSetup()
                        }
                        .buttonStyle(PrimaryPillButtonStyle())
                    }
                }

                Toggle(l.t("setup.mirror"), isOn: $setup.setupUseMirror)
                    .font(.callout)
                    .disabled(setup.setupRunning)

                if setup.setupRunning || setup.setupProgress > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: setup.setupProgress)
                            .tint(Theme.accent)
                        HStack {
                            Text(setup.setupStatus)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !setup.setupDetail.isEmpty {
                                Text(setup.setupDetail)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !setup.setupLog.isEmpty {
                    ScrollView {
                        Text(setup.setupLog)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 110)
                    .padding(10)
                    .background(Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                Divider().opacity(0.5)

                HStack {
                    Button(l.t("setup.importLocal")) {
                        setup.chooseLocalModelDirectory()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(setup.setupRunning)
                    Spacer()
                    if !setup.engineReady {
                        Text(l.t("onboard.engineRequired"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(20)
            .cardStyle()
        }
    }

    // MARK: Step 4 - LLM Service (Master-Detail + Connection Test)

    private var aiProviders: [(id: String, title: String, model: String, hint: String)] {
        [
            ("qwen", l.t("settings.providerQwen"), "qwen-plus", l.t("onboard.providerQwenHint")),
            ("deepseek", l.t("settings.providerDeepSeek"), "deepseek-chat", l.t("onboard.providerDeepSeekHint")),
            ("openai", "OpenAI", "gpt-4o-mini", l.t("onboard.providerOpenAIHint")),
            ("anthropic", l.t("settings.providerAnthropic"), "claude-3-5-sonnet", l.t("onboard.providerAnthropicHint")),
            ("ollama", l.t("settings.providerOllama"), "qwen2.5:7b", l.t("onboard.providerOllamaHint")),
            ("custom", l.t("settings.providerCustom"), "OpenAI / Anthropic", l.t("onboard.providerCustomHint")),
            ("none", l.t("onboard.providerNone"), "", l.t("onboard.providerNoneHint")),
        ]
    }

    private var aiStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l.t("onboard.aiTitle"))
                    .font(.system(size: 28, weight: .bold))
                Text(l.t("onboard.aiBody"))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 0) {
                // Left: provider list with real brand icons
                VStack(spacing: 4) {
                    ForEach(aiProviders, id: \.id) { item in
                        let selected = settings.translationProvider == item.id
                        Button {
                            intelligence.aiTestSuccess = nil
                            intelligence.aiTestMessage = ""
                            settings.applyTranslationPreset(item.id)
                        } label: {
                            HStack(spacing: 10) {
                                ProviderLogo(provider: item.id, size: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.callout.weight(selected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !item.model.isEmpty {
                                        Text(item.model)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Theme.accentTint : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(selected ? Theme.accentBorder : Color.clear, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .frame(width: 236)

                Divider()

                // Right: inline configuration + live connection test
                aiDetailPanel
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .cardStyle()
        }
    }

    @ViewBuilder
    private var aiDetailPanel: some View {
        let active = aiProviders.first { $0.id == settings.translationProvider } ?? aiProviders[0]
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ProviderLogo(provider: active.id, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(active.title)
                        .font(.title3.weight(.bold))
                    Text(active.hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider().opacity(0.6)

            if settings.translationProvider == "none" {
                VStack(alignment: .leading, spacing: 8) {
                    Text(l.t("onboard.providerNoneHint"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(l.t("insight.notConfigured"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if settings.translationProvider == "custom" {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(l.t("settings.apiProtocol"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $settings.translationAPIProtocol) {
                                Text("OpenAI").tag("openai")
                                Text("Anthropic").tag("anthropic")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(l.t("settings.baseURL"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("https://api.openai.com/v1",
                                  text: $settings.translationBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(l.t("settings.model"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("model", text: $settings.translationModel)
                            .textFieldStyle(.roundedBorder)
                    }

                    if settings.translationProvider != "ollama" {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(l.t("settings.apiKey"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            SecureField("sk-...", text: $settings.apiKeyInput)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            intelligence.testAIConnection()
                        } label: {
                            Label(intelligence.aiTestRunning
                                  ? l.t("ai.testing")
                                  : l.t("ai.testButton"),
                                  systemImage: "bolt.horizontal.circle.fill")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(intelligence.aiTestRunning || !settings.translationConfigured)

                        if intelligence.aiTestRunning {
                            ProgressView().controlSize(.small)
                        } else if let ok = intelligence.aiTestSuccess {
                            Label(intelligence.aiTestMessage,
                                  systemImage: ok ? "checkmark.circle.fill"
                                                  : "xmark.circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ok ? .green : Theme.recordRed)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Step 5 - Done & Hot Key

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            ZStack {
                Circle()
                    .fill(Theme.accentTint)
                    .frame(width: 72, height: 72)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Theme.accentGradient)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(l.t("onboard.doneTitle"))
                    .font(.system(size: 30, weight: .bold))
                Text(l.t("onboard.doneBody"))
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(l.t("hotkey.label"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    HStack(spacing: 5) {
                        ForEach(settings.memoHotKeyTokens, id: \.self) { token in
                            keyCap(token)
                        }
                    }
                    Spacer()
                    Button(appState.isRecordingHotKey
                           ? l.t("hotkey.recording")
                           : l.t("hotkey.record")) {
                        appState.toggleHotKeyRecording()
                    }
                    .buttonStyle(SoftButtonStyle())
                    Button(l.t("hotkey.reset")) {
                        settings.resetMemoHotKey()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .cardStyle()

            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
                Text(l.t("onboard.donePrivacyNote"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if setup.onboardingStep > 0 {
                Button(l.t("onboard.back")) { setup.onboardingStep -= 1 }
                    .buttonStyle(SoftButtonStyle())
            }
            Spacer()
            if setup.onboardingStep == SetupOnboardingFlow.aiStep {
                Button(l.t("onboard.skip")) {
                    settings.applyTranslationPreset("none")
                    setup.onboardingStep += 1
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.trailing, 12)
            }
            if setup.onboardingStep < steps.count - 1 {
                let blockEngine = !SetupOnboardingFlow.canAdvance(
                    from: setup.onboardingStep, engineReady: setup.engineReady)
                Button(l.t("onboard.next")) { setup.onboardingStep += 1 }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .disabled(blockEngine)
                    .opacity(blockEngine ? 0.45 : 1.0)
                    .keyboardShortcut(.return, modifiers: [])
            } else {
                Button(l.t("onboard.start")) { setup.finishOnboarding() }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
    }

    // MARK: - Subcomponents

    private func featureRow(_ icon: String, _ color: Color,
                            _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(color.opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: icon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func sceneChip(_ icon: String, _ color: Color,
                           _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.callout.weight(.semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.subtleFill,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func languageCard(_ mode: String, _ title: String,
                              badge: String) -> some View {
        let selected = settings.languageMode == mode
        return Button {
            settings.languageMode = mode
        } label: {
            HStack(spacing: 10) {
                Text(badge)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(selected ? .white : Theme.accent)
                    .frame(width: 28, height: 28)
                    .background(selected ? Theme.accent : Theme.accentTint,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title)
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(12)
            .background(
                selected ? Theme.accentTint : Theme.subtleFill,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(selected ? Theme.accentBorder : Theme.hairline, lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
    }

    private func appearancePreviewCard(_ mode: String, _ title: String) -> some View {
        let selected = settings.appearanceMode == mode
        return Button {
            settings.appearanceMode = mode
        } label: {
            VStack(spacing: 10) {
                ZStack {
                    if mode == "system" {
                        HStack(spacing: 0) {
                            Color.white.opacity(0.95)
                            Color(red: 0.12, green: 0.12, blue: 0.15)
                        }
                    } else if mode == "light" {
                        Color.white.opacity(0.95)
                    } else {
                        Color(red: 0.12, green: 0.12, blue: 0.15)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red.opacity(0.75)).frame(width: 5, height: 5)
                            Circle().fill(Color.orange.opacity(0.75)).frame(width: 5, height: 5)
                            Circle().fill(Color.green.opacity(0.75)).frame(width: 5, height: 5)
                        }
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Theme.accent.opacity(0.7))
                            .frame(width: 44, height: 6)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.gray.opacity(0.35))
                            .frame(width: 68, height: 5)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

                Text(title)
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(
                selected ? Theme.accentTint : Theme.subtleFill,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Theme.accentBorder : Theme.hairline, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func providerCard(_ id: String, _ title: String, _ model: String,
                              _ detail: String, icon: String, color: Color) -> some View {
        let selected = settings.translationProvider == id
        return Button {
            settings.applyTranslationPreset(id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(color.opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: icon)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(color)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if !model.isEmpty {
                            Text(model)
                                .font(.caption2.monospaced())
                                .foregroundStyle(color)
                        }
                    }
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.4))
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(
                selected ? Theme.accentTint : Theme.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Theme.accentBorder : Theme.hairline, lineWidth: 1.4)
            )
        }
        .buttonStyle(.plain)
    }

    private func keyCap(_ text: String) -> some View {
        Text(text)
            .font(.callout.monospaced().weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.subtleFill,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
    }
}
