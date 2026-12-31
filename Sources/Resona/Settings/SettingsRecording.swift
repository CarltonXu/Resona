import SwiftUI

/// Recording & Transcription page: capture sources, memo hot key,
/// ASR engine setup, voiceprints, and advanced paths.
struct SettingsRecordingPage: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var voiceprints: VoiceprintStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var setup: SetupStore
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void
    let navigate: SettingsNavigate

    @State private var advancedExpanded = false
    @State private var editingProfile: SpeakerProfile?
    @State private var confirmDeleteProfile: SpeakerProfile?
    @State private var localJump: SettingsScrollRequest?
    @State private var localJumpNonce = 0
    @State private var localHighlightID: String?
    @State private var availableMicDevices: [AudioInputDeviceInfo] = []
    @State private var showGlossaryEditor = false
    @State private var voiceprintQuery = ""

    private var l: L10n { settings.l10n }
    private var activeHighlightID: String? { highlightID ?? localHighlightID }

    private static let advancedIDs = [
        "recording.pythonPath", "recording.modelDir",
        "recording.vadModelPath", "recording.workerPath",
    ]

    var body: some View {
        VStack(spacing: 0) {
            SettingsAnchorBar(items: [
                .init(title: l.t("settings.captureSources"),
                      anchorID: "section.recording.sources"),
                .init(title: l.t("settings.memoSection"),
                      anchorID: "section.recording.memo"),
                .init(title: l.t("settings.engine"),
                      anchorID: "section.recording.engine"),
                .init(title: l.t("voiceprint.section"),
                      anchorID: "section.recording.voiceprint"),
                .init(title: l.t("settings.advanced"),
                      anchorID: "section.recording.advanced"),
            ]) { anchorID in
                if anchorID == "section.recording.advanced" {
                    advancedExpanded = true
                }
                localJumpNonce += 1
                let nonce = -localJumpNonce
                localHighlightID = anchorID
                localJump = SettingsScrollRequest(
                    page: "recording",
                    targetID: anchorID,
                    nonce: nonce
                )
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    if localJumpNonce == -nonce {
                        localHighlightID = nil
                    }
                }
            }
            Divider()
            canvas
        }
        .onAppear { expandAdvancedIfTargeted() }
        .onChange(of: highlightID) { expandAdvancedIfTargeted() }
    }

    private func expandAdvancedIfTargeted() {
        if let highlightID, Self.advancedIDs.contains(highlightID) {
            advancedExpanded = true
        }
    }

    private var canvas: some View {
        SettingsPageCanvas(
            scrollRequest: localJump ?? scrollRequest,
            page: "recording",
            onScrollConsumed: { nonce in
                if nonce < 0 {
                    if localJump?.nonce == nonce { localJump = nil }
                } else {
                    onScrollConsumed(nonce)
                }
            }
        ) {
            SettingsPageHeader(
                icon: "waveform",
                tint: Theme.accent,
                title: l.t("settings.recording"),
                subtitle: l.t("recording.pageSubtitle"),
                statusText: setup.engineReady
                    ? l.t("settings.engineReady")
                    : l.t("settings.engineMissing"),
                statusColor: setup.engineReady ? .green : .orange
            )

            SettingsCard {
                SettingsControlRow(title: l.t("settings.captureSystem")) {
                    Toggle("", isOn: $settings.captureSystem)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.captureSystem", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.captureMic")) {
                    Toggle("", isOn: $settings.captureMic)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.captureMic", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.micDevice")) {
                    HStack(spacing: 8) {
                        Picker("", selection: $settings.preferredMicUID) {
                            Text(l.t("settings.micDefault")).tag("")
                            ForEach(availableMicDevices) { dev in
                                Text(dev.isDefault ? "\(dev.name) (\(l.t("settings.micDefaultTag")))" : dev.name)
                                    .tag(dev.uid)
                            }
                            if !settings.preferredMicUID.isEmpty,
                               !availableMicDevices.contains(where: { $0.uid == settings.preferredMicUID }) {
                                Text(settings.preferredMicUID).tag(settings.preferredMicUID)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220, alignment: .trailing)

                        Button {
                            availableMicDevices = AudioDeviceCatalog.inputDevices()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(Theme.TypeScale.toolbarActionRegular)
                        }
                        .buttonStyle(SoftButtonStyle())
                        .controlSize(.small)
                    }
                }
                .settingsAnchor("recording.micDevice", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.saveAudioFiles")) {
                    Toggle("", isOn: $settings.saveAudioFiles)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.saveAudioFiles", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.silenceAlert")) {
                    Toggle("", isOn: $settings.silenceAlertEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.silenceAlert", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.meetingAlert")) {
                    Toggle("", isOn: $settings.meetingAlertEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.meetingAlert", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.autoStopMeeting")) {
                    Toggle("", isOn: $settings.autoStopWhenMeetingEnds)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.autoStopMeeting", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.osNotifications")) {
                    Toggle("", isOn: $settings.osNotificationsEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.osNotifications", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.compliancePrompt")) {
                    Toggle("", isOn: $settings.recordingCompliancePromptEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.compliancePrompt", highlightID: highlightID)

                Text(l.t("settings.captureHint"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.captureSources"),
                    badge: .local, l: l,
                    anchorID: "section.recording.sources",
                    highlightID: activeHighlightID)
            }

            SettingsCard {
                SettingsControlRow(title: l.t("settings.memoHotKey")) {
                    Toggle("", isOn: $settings.memoHotKeyEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.memoHotKeyEnabled", highlightID: highlightID)

                SettingsRowDivider()

                SettingsHotKeyRecorderRow(
                    title: l.t("hotkey.label"),
                    tokens: settings.memoHotKeyTokens,
                    isRecording: appState.isRecordingHotKey,
                    recordLabel: l.t("hotkey.record"),
                    recordingLabel: l.t("hotkey.recording"),
                    resetLabel: l.t("hotkey.reset"),
                    onToggleRecord: { appState.toggleHotKeyRecording() },
                    onReset: { settings.resetMemoHotKey() }
                )
                .settingsAnchor("recording.memoHotKeyRecord", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("hotkey.mode")) {
                    Picker("", selection: $settings.memoHotKeyMode) {
                        Text(l.t("hotkey.modeToggle")).tag("toggle")
                        Text(l.t("hotkey.modeHold")).tag("hold")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                .settingsAnchor("recording.memoHotKeyMode", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("memo.autoPaste")) {
                    Toggle("", isOn: $settings.memoAutoPasteEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.memoAutoPaste", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("memo.autoPolish")) {
                    Toggle("", isOn: $settings.memoAutoPolishEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .disabled(!settings.memoAutoPasteEnabled)
                .settingsAnchor("recording.memoAutoPolish", highlightID: highlightID)

                Text(l.t("settings.memoHotKeyHint"))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.memoSection"),
                    badge: .local, l: l,
                    anchorID: "section.recording.memo",
                    highlightID: activeHighlightID)
            }

            SettingsCard {
                HStack {
                    if setup.engineReady {
                        Label(l.t("settings.engineReady"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(l.t("settings.engineMissing"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                }
                .settingsAnchor("recording.engineStatus", highlightID: highlightID)

                if setup.setupRunning || setup.setupProgress > 0 {
                    ProgressView(value: setup.setupProgress)
                    Text(setup.setupStatus)
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    if setup.setupRunning {
                        ProgressView().controlSize(.small)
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
                        .buttonStyle(SoftButtonStyle())
                    }
                    Spacer()
                }
                .settingsAnchor("recording.engineInstall", highlightID: highlightID)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("setup.mirror")) {
                    Toggle("", isOn: $setup.setupUseMirror)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .disabled(setup.setupRunning)
                .settingsAnchor("recording.setupMirror", highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.engineStatus"),
                    badge: .conditional, l: l)
            }

            SettingsCard {
                SettingsControlRow(title: l.t("settings.asrModelFamily")) {
                    Picker("", selection: $settings.asrModelFamily) {
                        Text(l.t("settings.modelSenseVoice")).tag("sensevoice")
                        Text(l.t("settings.modelWhisper")).tag("whisper")
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240, alignment: .trailing)
                    .onChange(of: settings.asrModelFamily) { _, _ in
                        setup.refreshEngineReady()
                    }
                }
                .settingsAnchor("recording.asrModelFamily", highlightID: highlightID)

                if settings.asrModelFamily == "whisper" {
                    SettingsRowDivider()
                    SettingsControlRow(title: l.t("settings.asrLanguageHint")) {
                        Picker("", selection: $settings.asrLanguageHint) {
                            Text(l.t("settings.asrLangAuto")).tag("auto")
                            Text("中文").tag("zh")
                            Text("English").tag("en")
                            Text("Español").tag("es")
                            Text("ภาษาไทย").tag("th")
                            Text("日本語").tag("ja")
                            Text("한국어").tag("ko")
                            Text("Français").tag("fr")
                            Text("Deutsch").tag("de")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 200, alignment: .trailing)
                    }
                    .settingsAnchor("recording.asrLanguageHint", highlightID: highlightID)

                    SettingsRowDivider()

                    HStack {
                        if setup.setupRunning {
                            Button(l.t("setup.cancel")) {
                                setup.cancelEngineSetup()
                            }
                            .buttonStyle(SoftButtonStyle(destructive: true))
                        } else if setup.isWhisperInstalled {
                            Label(l.t("settings.whisperInstalled"), systemImage: "checkmark.circle.fill")
                                .font(Theme.TypeScale.uiControl)
                                .foregroundStyle(.green)
                        } else {
                            Button(l.t("settings.whisperDownload")) {
                                setup.runWhisperSetup()
                            }
                            .buttonStyle(SoftButtonStyle())
                        }
                        Spacer()
                    }
                    .settingsAnchor("recording.whisperDownload", highlightID: highlightID)

                    SettingsPathField(
                        title: l.t("settings.whisperModelDir"),
                        path: $settings.whisperModelDir,
                        placeholder: "~/Library/Application Support/Resona/models/sherpa-onnx-whisper-small",
                        chooseFiles: false,
                        chooseDirectories: true,
                        chooseButtonTitle: l.t("action.choose")
                    )
                    .onChange(of: settings.whisperModelDir) { _, _ in
                        setup.refreshEngineReady()
                    }
                }

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.enginePicker")) {
                    Picker("", selection: $settings.asrEngineMode) {
                        Text(l.t("settings.engineAuto")).tag("auto")
                        Text(l.t("settings.engineNative")).tag("native")
                        Text(l.t("settings.enginePython")).tag("python")
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220, alignment: .trailing)
                }
                .settingsAnchor("recording.asrEngineMode", highlightID: highlightID)

                Text(l.tf("settings.engineCurrent", setup.currentEngineLabel))
                    .font(Theme.TypeScale.toolbarActionRegular)
                    .foregroundStyle(.secondary)

                SettingsRowDivider()

                SettingsControlRow(title: l.t("settings.asrGlossary")) {
                    Button(l.t("settings.asrGlossaryManage")) {
                        showGlossaryEditor = true
                    }
                    .buttonStyle(SoftButtonStyle())
                }
                .settingsAnchor("recording.asrGlossary", highlightID: highlightID)
                Text(l.t("settings.asrGlossaryHint"))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.engine"),
                    badge: .conditional, l: l,
                    anchorID: "section.recording.engine",
                    highlightID: activeHighlightID,
                    fallbackHighlightIDs: [
                        "recording.asrLanguageHint",
                        "recording.whisperDownload"])
            }

            SettingsCard {
                SettingsControlRow(title: l.t("voiceprint.enable")) {
                    Toggle("", isOn: $settings.voiceprintEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .settingsAnchor("recording.voiceprintEnabled", highlightID: highlightID)

                if settings.asrEngineMode == "python" {
                    Label(l.t("voiceprint.pythonUnsupported"),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.orange)
                }

                SettingsRowDivider()

                HStack {
                    if setup.setupRunning {
                        Button(l.t("setup.cancel")) {
                            setup.cancelEngineSetup()
                        }
                        .buttonStyle(SoftButtonStyle(destructive: true))
                    } else if setup.isVoiceprintModelInstalled {
                        Label(l.t("voiceprint.installed"), systemImage: "checkmark.circle.fill")
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.green)
                    } else {
                        Button(l.t("voiceprint.download")) {
                            setup.runVoiceprintSetup()
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                    Spacer()
                }
                .settingsAnchor("recording.voiceprintDownload", highlightID: highlightID)

                if !voiceprints.profiles.isEmpty {
                    SettingsRowDivider()

                    DisclosureGroup(
                        l.tf("voiceprint.profiles", voiceprints.profiles.count)
                    ) {
                        let query = voiceprintQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        let filteredProfiles = query.isEmpty
                            ? voiceprints.profiles
                            : voiceprints.profiles.filter {
                                $0.name.localizedCaseInsensitiveContains(query)
                                    || $0.role.localizedCaseInsensitiveContains(query)
                                    || $0.relationship.localizedCaseInsensitiveContains(query)
                            }
                        VStack(alignment: .leading, spacing: 8) {
                            if voiceprints.profiles.count > 4 {
                                TextField(l.t("voiceprint.profileSearchPlaceholder"), text: $voiceprintQuery)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                            }
                            ForEach(filteredProfiles) { profile in
                                HStack(spacing: 10) {
                                    Text(SpeakerAvatarFormatter.badgeText(
                                        speakerName: profile.name,
                                        speakerID: profile.id,
                                        track: .system,
                                        isChinese: l.isChinese
                                    ))
                                    .font(Theme.TypeScale.microBadgeBold)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 26, height: 26)
                                    .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(profile.name)
                                                .font(Theme.TypeScale.listTitleSemibold)
                                            Text(l.tf("voiceprint.sampleCount", max(profile.sampleCount, profile.samples?.count ?? 0)))
                                                .font(Theme.TypeScale.metaMono)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Theme.subtleFill, in: Capsule())
                                        }
                                        if !profile.role.isEmpty || !profile.relationship.isEmpty {
                                            Text([profile.role, profile.relationship]
                                                .filter { !$0.isEmpty }
                                                .joined(separator: " · "))
                                                .font(Theme.TypeScale.toolbarActionRegular)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button {
                                        editingProfile = profile
                                    } label: {
                                        Image(systemName: "pencil").font(Theme.TypeScale.toolbarActionRegular)
                                    }
                                    .buttonStyle(.plain)
                                    .help(l.t("voiceprint.editProfile"))

                                    let mergeTargets = voiceprints.profiles.filter { $0.id != profile.id }
                                    if !mergeTargets.isEmpty {
                                        Menu {
                                            ForEach(mergeTargets) { target in
                                                Button(target.name) {
                                                    appState.mergeVoiceprintProfiles(
                                                        sourceID: profile.id,
                                                        targetID: target.id
                                                    )
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "arrow.triangle.merge").font(Theme.TypeScale.toolbarActionRegular)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                        .help(l.t("voiceprint.mergeInto"))
                                    }

                                    Button(role: .destructive) {
                                        confirmDeleteProfile = profile
                                    } label: {
                                        Image(systemName: "trash").font(Theme.TypeScale.toolbarActionRegular)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .settingsAnchor("recording.voiceprintProfiles", highlightID: highlightID)

                    HStack(spacing: 10) {
                        Button {
                            appState.scanLibraryForVoiceprints()
                        } label: {
                            HStack(spacing: 6) {
                                if appState.isScanningVoiceprintLibrary {
                                    ProgressView().controlSize(.small)
                                }
                                Text(l.t("voiceprint.scanLibrary"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(appState.isScanningVoiceprintLibrary)

                        if appState.canUndoVoiceprintMerge {
                            Button(l.t("voiceprint.undoMerge")) {
                                appState.undoLastVoiceprintMerge()
                            }
                            .buttonStyle(SoftButtonStyle())
                        }

                        if let scan = appState.voiceprintScanResult {
                            if scan.matchedSegmentCount > 0 {
                                Text(l.tf("voiceprint.scanFound",
                                          scan.matchedRecordingCount,
                                          scan.matchedSegmentCount))
                                    .font(Theme.TypeScale.toolbarActionRegular)
                                    .foregroundStyle(Theme.accent)
                                Button(l.t("voiceprint.scanApply")) {
                                    appState.applyVoiceprintLibraryScan()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.accent)
                                .controlSize(.small)
                                Button(l.t("action.cancel")) {
                                    appState.dismissVoiceprintScanResult()
                                }
                                .controlSize(.small)
                            } else {
                                Text(l.t("voiceprint.scanNone"))
                                    .font(Theme.TypeScale.toolbarActionRegular)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                }
                if let notice = appState.voiceprintLibraryNotice {
                    Text(notice)
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("voiceprint.section"),
                    badge: .conditional, l: l,
                    anchorID: "section.recording.voiceprint",
                    highlightID: activeHighlightID,
                    fallbackHighlightIDs: ["recording.voiceprintProfiles"])
            }

            SettingsCard {
                DisclosureGroup(isExpanded: $advancedExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsRowDivider()
                        SettingsPathField(
                            title: l.t("settings.pythonPath"),
                            path: $settings.pythonPath,
                            placeholder: "/usr/bin/python3",
                            chooseFiles: true,
                            chooseDirectories: false,
                            chooseButtonTitle: l.t("action.choose")
                        )
                        .settingsAnchor("recording.pythonPath", highlightID: highlightID)

                        SettingsRowDivider()

                        SettingsPathField(
                            title: l.t("settings.modelDir"),
                            path: $settings.modelDir,
                            placeholder: "~/Library/Application Support/Resona/models",
                            chooseFiles: false,
                            chooseDirectories: true,
                            chooseButtonTitle: l.t("action.choose")
                        )
                        .settingsAnchor("recording.modelDir", highlightID: highlightID)

                        SettingsRowDivider()

                        SettingsPathField(
                            title: l.t("settings.vadPath"),
                            path: $settings.vadModelPath,
                            placeholder: "silero_vad.onnx",
                            chooseFiles: true,
                            chooseDirectories: false,
                            chooseButtonTitle: l.t("action.choose")
                        )
                        .settingsAnchor("recording.vadModelPath", highlightID: highlightID)

                        SettingsRowDivider()

                        SettingsPathField(
                            title: l.t("settings.workerPath"),
                            path: $settings.workerPath,
                            placeholder: "asr/worker.py",
                            chooseFiles: true,
                            chooseDirectories: false,
                            chooseButtonTitle: l.t("action.choose")
                        )
                        .settingsAnchor("recording.workerPath", highlightID: highlightID)
                    }
                    .padding(.top, 8)
                } label: {
                    Text(l.t("settings.advancedPaths"))
                        .font(Theme.TypeScale.uiControlMedium)
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.advanced"),
                    badge: .local, l: l,
                    anchorID: "section.recording.advanced",
                    highlightID: activeHighlightID,
                    fallbackHighlightIDs: Self.advancedIDs)
            }
        }
        .onAppear {
            setup.refreshEngineReady()
            availableMicDevices = AudioDeviceCatalog.inputDevices()
        }
        .confirmationDialog(
            l.t("voiceprint.deleteConfirmTitle"),
            isPresented: Binding(
                get: { confirmDeleteProfile != nil },
                set: { if !$0 { confirmDeleteProfile = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let profile = confirmDeleteProfile {
                Button(l.t("action.delete"), role: .destructive) {
                    appState.deleteVoiceprintProfile(
                        id: profile.id,
                        clearCurrentSelection: true
                    )
                    confirmDeleteProfile = nil
                }
            }
            Button(l.t("action.cancel"), role: .cancel) {
                confirmDeleteProfile = nil
            }
        } message: {
            Text(l.t("voiceprint.deleteConfirmBody"))
        }
        .sheet(item: $editingProfile) { profile in
            VoiceprintProfileEditSheet(profile: profile, l: l) { name, role, relationship, notes in
                appState.updateVoiceprintProfile(
                    id: profile.id,
                    name: name,
                    role: role,
                    relationship: relationship,
                    notes: notes
                )
            }
        }
        .sheet(isPresented: $showGlossaryEditor) {
            ASRGlossaryEditorSheet(l: l)
        }
    }
}

private struct ASRGlossaryEditorSheet: View {
    let l: L10n
    @Environment(\.dismiss) private var dismiss
    @State private var userPairs: [(wrong: String, right: String)] = []
    @State private var bundledPairs: [(wrong: String, right: String)] = []
    @State private var newWrong = ""
    @State private var newRight = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.t("settings.asrGlossary"))
                        .font(Theme.TypeScale.pageTitle)
                    Text(l.t("settings.asrGlossaryHint"))
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(l.t("action.close")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
            }

            HStack(spacing: 8) {
                TextField(l.t("glossary.wrongPlaceholder"), text: $newWrong)
                    .textFieldStyle(.roundedBorder)
                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                TextField(l.t("glossary.rightPlaceholder"), text: $newRight)
                    .textFieldStyle(.roundedBorder)
                Button(l.t("glossary.add")) {
                    let w = newWrong.trimmingCharacters(in: .whitespacesAndNewlines)
                    let r = newRight.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !w.isEmpty, !r.isEmpty, w != r else { return }
                    userPairs.removeAll { $0.wrong == w }
                    userPairs.append((wrong: w, right: r))
                    ASRGlossary.saveUserRules(userPairs)
                    newWrong = ""
                    newRight = ""
                }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(newWrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || newRight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if userPairs.isEmpty {
                        Text(l.t("glossary.empty"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(Array(userPairs.enumerated()), id: \.offset) { idx, item in
                            HStack(spacing: 8) {
                                Text(item.wrong)
                                    .font(Theme.TypeScale.uiControlMono)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right")
                                    .font(Theme.TypeScale.metaCaption)
                                    .foregroundStyle(.tertiary)
                                Text(item.right)
                                    .font(Theme.TypeScale.uiControlSemibold)
                                Spacer()
                                Button {
                                    userPairs.remove(at: idx)
                                    ASRGlossary.saveUserRules(userPairs)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(Theme.TypeScale.toolbarActionRegular)
                                        .foregroundStyle(Theme.recordRed)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }

                    if !bundledPairs.isEmpty {
                        DisclosureGroup(l.tf("glossary.bundledCount", bundledPairs.count)) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(bundledPairs.prefix(80).enumerated()), id: \.offset) { _, item in
                                    HStack(spacing: 6) {
                                        Text(item.wrong)
                                            .font(Theme.TypeScale.metaCode)
                                            .foregroundStyle(.secondary)
                                        Text("→")
                                            .font(Theme.TypeScale.metaCaption)
                                            .foregroundStyle(.tertiary)
                                        Text(item.right)
                                            .font(Theme.TypeScale.metaCaptionMedium)
                                    }
                                }
                            }
                            .padding(.top, 6)
                        }
                        .font(Theme.TypeScale.toolbarAction)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(22)
        .frame(width: 520, height: 460)
        .onAppear {
            userPairs = ASRGlossary.loadUserRules()
            bundledPairs = ASRGlossary.loadBundledRules()
        }
    }
}

private struct VoiceprintProfileEditSheet: View {
    let profile: SpeakerProfile
    let l: L10n
    let onSave: (String, String, String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var relationship: String = ""
    @State private var notes: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.t("voiceprint.editProfile"))
                .font(Theme.TypeScale.pageTitle)
            Label(
                l.tf(
                    "voiceprint.profileSamplesInfo",
                    max(profile.sampleCount, profile.samples?.count ?? 0),
                    profile.updatedAt.formatted(date: .abbreviated, time: .shortened)
                ),
                systemImage: "waveform.badge.magnifyingglass"
            )
            .font(Theme.TypeScale.metaCaption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            SettingsInputField(title: l.t("voiceprint.name"), text: $name, labelWidth: 96)
            SettingsInputField(title: l.t("voiceprint.role"), text: $role, labelWidth: 96)
            SettingsInputField(title: l.t("voiceprint.relationship"), text: $relationship, labelWidth: 96)
            SettingsInputField(title: l.t("voiceprint.notes"), text: $notes, labelWidth: 96)
            HStack {
                Spacer()
                Button(l.t("action.cancel")) { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                Button(l.t("action.save")) {
                    onSave(name, role, relationship, notes)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            name = profile.name
            role = profile.role
            relationship = profile.relationship
            notes = profile.notes
        }
    }
}
