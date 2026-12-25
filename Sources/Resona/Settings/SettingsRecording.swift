import SwiftUI

/// Recording & Transcription page: the old Capture page plus
/// the old Engine page plus the memo hot key (a recording
/// feature, not General — design v2, question 8). One
/// pipeline: what is captured, how it is recognised, who is
/// speaking. Subtitle presentation stays on its own page.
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

    private var l: L10n { settings.l10n }

    private static let advancedIDs = [
        "recording.pythonPath", "recording.modelDir",
        "recording.vadModelPath", "recording.workerPath",
    ]

    var body: some View {
        ScrollViewReader { proxy in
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
                ]) { proxy.scrollTo($0, anchor: .top) }
                Divider()
                form
                    .modifier(SettingsScrollModifier(
                        proxy: proxy, request: scrollRequest,
                        page: "recording",
                        onConsumed: onScrollConsumed))
            }
        }
        .onAppear { expandAdvancedIfTargeted() }
        .onChange(of: highlightID) { expandAdvancedIfTargeted() }
    }

    private func expandAdvancedIfTargeted() {
        if let highlightID,
           Self.advancedIDs.contains(highlightID) {
            advancedExpanded = true
        }
    }

    private var form: some View {
        Form {
            Section {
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
            }
            Section {
                Toggle(l.t("settings.captureSystem"),
                       isOn: $settings.captureSystem)
                    .settingsAnchor("recording.captureSystem",
                                    highlightID: highlightID)
                Toggle(l.t("settings.captureMic"),
                       isOn: $settings.captureMic)
                    .settingsAnchor("recording.captureMic",
                                    highlightID: highlightID)
                Text(l.t("settings.captureHint"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.captureSources"),
                    badge: .local, l: l,
                    anchorID: "section.recording.sources",
                    highlightID: highlightID)
            }
            Section {
                Toggle(l.t("settings.memoHotKey"),
                       isOn: $settings.memoHotKeyEnabled)
                    .settingsAnchor("recording.memoHotKeyEnabled",
                                    highlightID: highlightID)
                HStack {
                    Text(l.t("hotkey.label"))
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(settings.memoHotKeyTokens,
                                id: \.self) { token in
                            Text(token)
                                .font(.caption.monospaced()
                                    .weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Theme.subtleFill,
                                    in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    Button(appState.isRecordingHotKey
                           ? l.t("hotkey.recording")
                           : l.t("hotkey.record")) {
                        appState.toggleHotKeyRecording()
                    }
                    .controlSize(.small)
                    Button(l.t("hotkey.reset")) {
                        settings.resetMemoHotKey()
                    }
                    .controlSize(.small)
                }
                .settingsAnchor("recording.memoHotKeyRecord",
                                highlightID: highlightID)
                Text(l.t("settings.memoHotKeyHint"))
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.memoSection"),
                    badge: .local, l: l,
                    anchorID: "section.recording.memo",
                    highlightID: highlightID)
            }
            Section {
                Group {
                    if setup.engineReady {
                        Label(l.t("settings.engineReady"),
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(l.t("settings.engineMissing"),
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .settingsAnchor("recording.engineStatus",
                                highlightID: highlightID)
                if setup.setupRunning || setup.setupProgress > 0 {
                    ProgressView(value: setup.setupProgress)
                    Text(setup.setupStatus)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button(setup.engineReady
                       ? l.t("settings.engineRepair")
                       : l.t("settings.engineInstall")) {
                    setup.runEngineSetup()
                }
                .disabled(setup.setupRunning)
                .settingsAnchor("recording.engineInstall",
                                highlightID: highlightID)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.engineStatus"),
                    badge: .conditional, l: l)
            }
            Section {
                Picker(l.t("settings.asrModelFamily"),
                       selection: $settings.asrModelFamily) {
                    Text(l.t("settings.modelSenseVoice"))
                        .tag("sensevoice")
                    Text(l.t("settings.modelWhisper")).tag("whisper")
                }
                .onChange(of: settings.asrModelFamily) { _, _ in
                    setup.refreshEngineReady()
                }
                .settingsAnchor("recording.asrModelFamily",
                                highlightID: highlightID)
                if settings.asrModelFamily == "whisper" {
                    Picker(l.t("settings.asrLanguageHint"),
                           selection: $settings.asrLanguageHint) {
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
                    .settingsAnchor("recording.asrLanguageHint",
                                    highlightID: highlightID)
                    HStack {
                        if setup.isWhisperInstalled {
                            Label(l.t("settings.whisperInstalled"),
                                  systemImage: "checkmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(.green)
                        } else {
                            Button(l.t("settings.whisperDownload")) {
                                setup.runWhisperSetup()
                            }
                            .disabled(setup.setupRunning)
                        }
                        Spacer()
                    }
                    .settingsAnchor("recording.whisperDownload",
                                    highlightID: highlightID)
                }
                Picker(l.t("settings.enginePicker"),
                       selection: $settings.asrEngineMode) {
                    Text(l.t("settings.engineAuto")).tag("auto")
                    Text(l.t("settings.engineNative")).tag("native")
                    Text(l.t("settings.enginePython")).tag("python")
                }
                .settingsAnchor("recording.asrEngineMode",
                                highlightID: highlightID)
                Text(l.tf("settings.engineCurrent",
                          setup.currentEngineLabel))
                    .font(.callout).foregroundStyle(.secondary)
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.engine"),
                    badge: .conditional, l: l,
                    anchorID: "section.recording.engine",
                    highlightID: highlightID,
                    fallbackHighlightIDs: [
                        "recording.asrLanguageHint",
                        "recording.whisperDownload"])
            }
            Section {
                Toggle(l.t("voiceprint.enable"),
                       isOn: $settings.voiceprintEnabled)
                    .settingsAnchor("recording.voiceprintEnabled",
                                    highlightID: highlightID)
                if settings.asrEngineMode == "python" {
                    Label(l.t("voiceprint.pythonUnsupported"),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    if setup.isVoiceprintModelInstalled {
                        Label(l.t("voiceprint.installed"),
                              systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        Button(l.t("voiceprint.download")) {
                            setup.runVoiceprintSetup()
                        }
                        .disabled(setup.setupRunning)
                    }
                    Spacer()
                }
                .settingsAnchor("recording.voiceprintDownload",
                                highlightID: highlightID)
                if !voiceprints.profiles.isEmpty {
                    DisclosureGroup(
                        l.tf("voiceprint.profiles",
                             voiceprints.profiles.count)) {
                        ForEach(voiceprints.profiles) { profile in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(profile.name)
                                            .font(.callout.weight(.semibold))
                                        Text(l.tf("voiceprint.sampleCount", profile.sampleCount))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Theme.subtleFill, in: Capsule())
                                    }
                                    if !profile.role.isEmpty
                                        || !profile.relationship.isEmpty {
                                        Text([profile.role,
                                              profile.relationship]
                                            .filter { !$0.isEmpty }
                                            .joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    editingProfile = profile
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.caption)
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
                                        Image(systemName: "arrow.triangle.merge")
                                            .font(.caption)
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .help(l.t("voiceprint.mergeInto"))
                                }

                                Button(role: .destructive) {
                                    appState.deleteVoiceprintProfile(
                                        id: profile.id,
                                        clearCurrentSelection: true
                                    )
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .settingsAnchor("recording.voiceprintProfiles",
                                    highlightID: highlightID)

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
                        .disabled(appState.isScanningVoiceprintLibrary)

                        if let scan = appState.voiceprintScanResult {
                            if scan.matchedSegmentCount > 0 {
                                Text(l.tf("voiceprint.scanFound",
                                          scan.matchedRecordingCount,
                                          scan.matchedSegmentCount))
                                    .font(.caption)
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
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("voiceprint.section"),
                    badge: .conditional, l: l,
                    anchorID: "section.recording.voiceprint",
                    highlightID: highlightID,
                    fallbackHighlightIDs: ["recording.voiceprintProfiles"])
            }
            Section {
                DisclosureGroup(isExpanded: $advancedExpanded) {
                    SettingsPathField(
                        title: l.t("settings.pythonPath"),
                        path: $settings.pythonPath,
                        placeholder: "/usr/bin/python3",
                        chooseFiles: true,
                        chooseDirectories: false,
                        chooseButtonTitle: l.t("action.choose")
                    )
                    .settingsAnchor("recording.pythonPath",
                                    highlightID: highlightID)
                    SettingsPathField(
                        title: l.t("settings.modelDir"),
                        path: $settings.modelDir,
                        placeholder: "~/Library/Application Support/Resona/models",
                        chooseFiles: false,
                        chooseDirectories: true,
                        chooseButtonTitle: l.t("action.choose")
                    )
                    .settingsAnchor("recording.modelDir",
                                    highlightID: highlightID)
                    SettingsPathField(
                        title: l.t("settings.vadPath"),
                        path: $settings.vadModelPath,
                        placeholder: "silero_vad.onnx",
                        chooseFiles: true,
                        chooseDirectories: false,
                        chooseButtonTitle: l.t("action.choose")
                    )
                    .settingsAnchor("recording.vadModelPath",
                                    highlightID: highlightID)
                    SettingsPathField(
                        title: l.t("settings.workerPath"),
                        path: $settings.workerPath,
                        placeholder: "asr/worker.py",
                        chooseFiles: true,
                        chooseDirectories: false,
                        chooseButtonTitle: l.t("action.choose")
                    )
                    .settingsAnchor("recording.workerPath",
                                    highlightID: highlightID)
                } label: {
                    Text(l.t("settings.advancedPaths"))
                }
            } header: {
                SettingsSectionHeader(
                    title: l.t("settings.advanced"),
                    badge: .local, l: l,
                    anchorID: "section.recording.advanced",
                    highlightID: highlightID,
                    fallbackHighlightIDs: Self.advancedIDs)
            }
        }
        .formStyle(.grouped)
        .onAppear { setup.refreshEngineReady() }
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
                .font(.title3.weight(.bold))
            TextField(l.t("voiceprint.name"), text: $name)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.role"), text: $role)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.relationship"), text: $relationship)
                .textFieldStyle(.roundedBorder)
            TextField(l.t("voiceprint.notes"), text: $notes)
                .textFieldStyle(.roundedBorder)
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
        .padding(20)
        .frame(width: 400)
        .onAppear {
            name = profile.name
            role = profile.role
            relationship = profile.relationship
            notes = profile.notes
        }
    }
}
