import Foundation

/// Settings search index: one entry per inventoried setting
/// item, generated from the same inventory as
/// docs/settings-ia-mapping.md (93 items) so the two cannot
/// drift. `scripts/check_settings_ia.py` verifies index <->
/// mapping <-> on-page anchors. Matching is a plain title
/// substring test against both the zh and en titles — no
/// synonym curation (design v2, question 10).
struct SettingsSearchEntry: Identifiable, Equatable {
    /// Stable item id; also the on-page anchor id.
    let id: String
    /// Canonical page id (see SettingsTab.canonical).
    let page: String
    let sectionKey: String
    let titleKey: String
    /// Anchor to scroll to when the row itself is only
    /// conditionally present (its section header); nil
    /// means scroll to the row anchor `id` itself.
    let scrollID: String?
}

enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = [
        .init(id: "general.language", page: "general", sectionKey: "settings.interfaceSection", titleKey: "settings.language", scrollID: nil),
        .init(id: "general.appearance", page: "general", sectionKey: "settings.interfaceSection", titleKey: "settings.appearance", scrollID: nil),
        .init(id: "general.autoScroll", page: "general", sectionKey: "settings.reading", titleKey: "settings.autoScroll", scrollID: nil),
        .init(id: "general.rerunOnboarding", page: "general", sectionKey: "settings.maintenance", titleKey: "settings.rerunOnboarding", scrollID: nil),
        .init(id: "general.exportDiagnostics", page: "general", sectionKey: "settings.maintenance", titleKey: "general.exportDiagnostics", scrollID: nil),
        .init(id: "general.version", page: "general", sectionKey: "settings.versionSection", titleKey: "settings.version", scrollID: nil),
        .init(id: "general.autoCheckUpdates", page: "general", sectionKey: "settings.versionSection", titleKey: "update.autoCheck", scrollID: nil),
        .init(id: "general.checkNow", page: "general", sectionKey: "settings.versionSection", titleKey: "update.checkNow", scrollID: nil),
        .init(id: "general.downloadUpdate", page: "general", sectionKey: "settings.versionSection", titleKey: "update.downloadAndUpdate", scrollID: "section.general.version"),
        .init(id: "general.repoLink", page: "general", sectionKey: "about.openSource", titleKey: "about.repository", scrollID: nil),
        .init(id: "general.releasesLink", page: "general", sectionKey: "about.openSource", titleKey: "about.releases", scrollID: nil),
        .init(id: "general.issuesLink", page: "general", sectionKey: "about.openSource", titleKey: "about.issues", scrollID: nil),
        .init(id: "general.license", page: "general", sectionKey: "about.openSource", titleKey: "about.license", scrollID: nil),
        .init(id: "recording.captureSystem", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.captureSystem", scrollID: nil),
        .init(id: "recording.captureMic", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.captureMic", scrollID: nil),
        .init(id: "recording.micDevice", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.micDevice", scrollID: nil),
        .init(id: "recording.saveAudioFiles", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.saveAudioFiles", scrollID: nil),
        .init(id: "recording.silenceAlert", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.silenceAlert", scrollID: nil),
        .init(id: "recording.meetingAlert", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.meetingAlert", scrollID: nil),
        .init(id: "recording.autoStopMeeting", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.autoStopMeeting", scrollID: nil),
        .init(id: "recording.osNotifications", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.osNotifications", scrollID: nil),
        .init(id: "recording.compliancePrompt", page: "recording", sectionKey: "settings.captureSources", titleKey: "settings.compliancePrompt", scrollID: nil),
        .init(id: "recording.memoHotKeyEnabled", page: "recording", sectionKey: "settings.memoSection", titleKey: "settings.memoHotKey", scrollID: nil),
        .init(id: "recording.memoHotKeyRecord", page: "recording", sectionKey: "settings.memoSection", titleKey: "hotkey.label", scrollID: nil),
        .init(id: "recording.memoHotKeyMode", page: "recording", sectionKey: "settings.memoSection", titleKey: "hotkey.mode", scrollID: nil),
        .init(id: "recording.memoAutoPaste", page: "recording", sectionKey: "settings.memoSection", titleKey: "memo.autoPaste", scrollID: nil),
        .init(id: "recording.memoAutoPolish", page: "recording", sectionKey: "settings.memoSection", titleKey: "memo.autoPolish", scrollID: nil),
        .init(id: "recording.engineStatus", page: "recording", sectionKey: "settings.engineStatus", titleKey: "settings.engineStatus", scrollID: nil),
        .init(id: "recording.engineInstall", page: "recording", sectionKey: "settings.engineStatus", titleKey: "settings.engineInstall", scrollID: nil),
        .init(id: "recording.setupMirror", page: "recording", sectionKey: "settings.engineStatus", titleKey: "setup.mirror", scrollID: nil),
        .init(id: "recording.asrModelFamily", page: "recording", sectionKey: "settings.engine", titleKey: "settings.asrModelFamily", scrollID: nil),
        .init(id: "recording.asrLanguageHint", page: "recording", sectionKey: "settings.engine", titleKey: "settings.asrLanguageHint", scrollID: "section.recording.engine"),
        .init(id: "recording.whisperDownload", page: "recording", sectionKey: "settings.engine", titleKey: "settings.whisperDownload", scrollID: "section.recording.engine"),
        .init(id: "recording.asrEngineMode", page: "recording", sectionKey: "settings.engine", titleKey: "settings.enginePicker", scrollID: nil),
        .init(id: "recording.asrGlossary", page: "recording", sectionKey: "settings.engine", titleKey: "settings.asrGlossary", scrollID: nil),
        .init(id: "recording.voiceprintEnabled", page: "recording", sectionKey: "voiceprint.section", titleKey: "voiceprint.enable", scrollID: nil),
        .init(id: "recording.voiceprintDownload", page: "recording", sectionKey: "voiceprint.section", titleKey: "voiceprint.download", scrollID: nil),
        .init(id: "recording.voiceprintProfiles", page: "recording", sectionKey: "voiceprint.section", titleKey: "voiceprint.profiles", scrollID: "section.recording.voiceprint"),
        .init(id: "recording.pythonPath", page: "recording", sectionKey: "settings.advanced", titleKey: "settings.pythonPath", scrollID: "section.recording.advanced"),
        .init(id: "recording.modelDir", page: "recording", sectionKey: "settings.advanced", titleKey: "settings.modelDir", scrollID: "section.recording.advanced"),
        .init(id: "recording.vadModelPath", page: "recording", sectionKey: "settings.advanced", titleKey: "settings.vadPath", scrollID: "section.recording.advanced"),
        .init(id: "recording.workerPath", page: "recording", sectionKey: "settings.advanced", titleKey: "settings.workerPath", scrollID: "section.recording.advanced"),
        .init(id: "overlay.showOverlay", page: "overlay", sectionKey: "settings.panel", titleKey: "settings.showOverlay", scrollID: nil),
        .init(id: "overlay.showFloatingBar", page: "overlay", sectionKey: "settings.panel", titleKey: "settings.showFloatingBar", scrollID: nil),
        .init(id: "overlay.showOriginal", page: "overlay", sectionKey: "settings.panel", titleKey: "settings.showOriginal", scrollID: nil),
        .init(id: "overlay.showTranslation", page: "overlay", sectionKey: "settings.panel", titleKey: "settings.showTranslation", scrollID: nil),
        .init(id: "overlay.edgeSnap", page: "overlay", sectionKey: "settings.panel", titleKey: "settings.edgeSnap", scrollID: nil),
        .init(id: "overlay.fontSize", page: "overlay", sectionKey: "settings.style", titleKey: "settings.fontSize", scrollID: nil),
        .init(id: "overlay.opacity", page: "overlay", sectionKey: "settings.style", titleKey: "settings.opacity", scrollID: nil),
        .init(id: "overlay.width", page: "overlay", sectionKey: "settings.style", titleKey: "settings.overlayWidth", scrollID: nil),
        .init(id: "overlay.height", page: "overlay", sectionKey: "settings.style", titleKey: "settings.overlayHeight", scrollID: nil),
        .init(id: "overlay.preview", page: "overlay", sectionKey: "settings.preview", titleKey: "settings.preview", scrollID: nil),
        .init(id: "ai.provider", page: "ai", sectionKey: "settings.llmSection", titleKey: "settings.translationService", scrollID: nil),
        .init(id: "ai.apiProtocol", page: "ai", sectionKey: "settings.llmSection", titleKey: "settings.apiProtocol", scrollID: "section.ai.llm"),
        .init(id: "ai.baseURL", page: "ai", sectionKey: "settings.interface", titleKey: "settings.baseURL", scrollID: nil),
        .init(id: "ai.model", page: "ai", sectionKey: "settings.interface", titleKey: "settings.model", scrollID: nil),
        .init(id: "ai.fastModel", page: "ai", sectionKey: "settings.interface", titleKey: "settings.fastModel", scrollID: nil),
        .init(id: "ai.reasoningEffort", page: "ai", sectionKey: "settings.interface", titleKey: "settings.reasoningEffort", scrollID: "section.ai.llm"),
        .init(id: "ai.apiKey", page: "ai", sectionKey: "settings.interface", titleKey: "settings.apiKey", scrollID: nil),
        .init(id: "ai.test", page: "ai", sectionKey: "settings.interface", titleKey: "ai.testButton", scrollID: nil),
        .init(id: "ai.autoTranslate", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.autoTranslateMeeting", scrollID: nil),
        .init(id: "ai.targetLanguage", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.targetLanguage", scrollID: nil),
        .init(id: "ai.autoTitle", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.autoTitle", scrollID: nil),
        .init(id: "ai.autoSummary", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.autoSummary", scrollID: nil),
        .init(id: "ai.autoMinutes", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.autoMinutes", scrollID: nil),
        .init(id: "ai.autoProofread", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.autoProofread", scrollID: nil),
        .init(id: "ai.summaryLanguage", page: "ai", sectionKey: "settings.aiAutomation", titleKey: "settings.summaryLanguage", scrollID: nil),
        .init(id: "ai.scout", page: "ai", sectionKey: "settings.scoutSection", titleKey: "connectors.proactiveScout", scrollID: nil),
        .init(id: "ai.replySprout", page: "ai", sectionKey: "settings.scoutSection", titleKey: "settings.replySprout", scrollID: nil),
        .init(id: "connectors.agentMode", page: "connectors", sectionKey: "agent.modeSection", titleKey: "agent.modeTitle", scrollID: nil),
        .init(id: "connectors.externalAgent", page: "connectors", sectionKey: "agent.externalSection", titleKey: "agent.externalTitle", scrollID: nil),
        .init(id: "connectors.skills", page: "connectors", sectionKey: "agent.skillsSection", titleKey: "agent.skillsTitle", scrollID: nil),
        .init(id: "connectors.mcp", page: "connectors", sectionKey: "agent.mcpSection", titleKey: "agent.mcpTitle", scrollID: nil),
        .init(id: "connectors.historySource", page: "connectors", sectionKey: "settings.localSourceSection", titleKey: "connectors.historySource", scrollID: nil),
        .init(id: "connectors.notionEnabled", page: "connectors", sectionKey: "connectors.notionSection", titleKey: "connectors.notionEnable", scrollID: nil),
        .init(id: "connectors.notionToken", page: "connectors", sectionKey: "connectors.notionSection", titleKey: "connectors.notionToken", scrollID: nil),
        .init(id: "connectors.notionTest", page: "connectors", sectionKey: "connectors.notionSection", titleKey: "connectors.test", scrollID: nil),
        .init(id: "connectors.feishuEnabled", page: "connectors", sectionKey: "connectors.feishuSection", titleKey: "connectors.feishuEnable", scrollID: nil),
        .init(id: "connectors.feishuAppID", page: "connectors", sectionKey: "connectors.feishuSection", titleKey: "connectors.feishuAppID", scrollID: nil),
        .init(id: "connectors.feishuAppSecret", page: "connectors", sectionKey: "connectors.feishuSection", titleKey: "connectors.feishuAppSecret", scrollID: nil),
        .init(id: "connectors.feishuTest", page: "connectors", sectionKey: "connectors.feishuSection", titleKey: "connectors.test", scrollID: nil),
        .init(id: "connectors.customEnabled", page: "connectors", sectionKey: "connectors.customSection", titleKey: "connectors.customEnable", scrollID: nil),
        .init(id: "connectors.customName", page: "connectors", sectionKey: "connectors.customSection", titleKey: "connectors.customName", scrollID: nil),
        .init(id: "connectors.customURL", page: "connectors", sectionKey: "connectors.customSection", titleKey: "connectors.customURL", scrollID: nil),
        .init(id: "connectors.customToken", page: "connectors", sectionKey: "connectors.customSection", titleKey: "connectors.customToken", scrollID: nil),
        .init(id: "connectors.customTest", page: "connectors", sectionKey: "connectors.customSection", titleKey: "connectors.test", scrollID: nil),
        .init(id: "pet.show", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.show", scrollID: nil),
        .init(id: "pet.summonHotKeyEnabled", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.summonHotKey", scrollID: nil),
        .init(id: "pet.summonHotKeyRecord", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.summonHotKeyLabel", scrollID: nil),
        .init(id: "pet.activity", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.activity", scrollID: nil),
        .init(id: "pet.autoPeek", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.autoPeek", scrollID: nil),
        .init(id: "pet.followActiveScreen", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.followActiveScreen", scrollID: nil),
        .init(id: "pet.outfit", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.outfit", scrollID: nil),
        .init(id: "pet.birthdayMonth", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.birthdayMonth", scrollID: nil),
        .init(id: "pet.birthdayDay", page: "pet", sectionKey: "settings.petAppearance", titleKey: "pet.birthdayDay", scrollID: nil),
        .init(id: "pet.name", page: "pet", sectionKey: "voice.section", titleKey: "voice.name", scrollID: nil),
        .init(id: "pet.wakeEnabled", page: "pet", sectionKey: "voice.section", titleKey: "voice.wakeToggle", scrollID: nil),
        .init(id: "pet.wakeTest", page: "pet", sectionKey: "voice.section", titleKey: "voice.wakeTest", scrollID: nil),
        .init(id: "pet.wakeDownload", page: "pet", sectionKey: "voice.section", titleKey: "voice.downloadModel", scrollID: "section.pet.voice"),
        .init(id: "pet.wakeImport", page: "pet", sectionKey: "voice.section", titleKey: "voice.importModel", scrollID: "section.pet.voice"),
        .init(id: "pet.setupMirror", page: "pet", sectionKey: "voice.section", titleKey: "setup.mirror", scrollID: "section.pet.voice"),
        .init(id: "pet.openEngineSetup", page: "pet", sectionKey: "voice.section", titleKey: "voice.openEngineSetup", scrollID: "section.pet.voice"),
        .init(id: "pet.speechEnabled", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.speechToggle", scrollID: nil),
        .init(id: "pet.bargeInMode", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.bargeInMode", scrollID: nil),
        .init(id: "pet.ttsProvider", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsProvider", scrollID: nil),
        .init(id: "pet.ttsReuseLLM", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsReuseLLM", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsBaseURL", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsBaseURL", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsAPIKey", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsAPIKey", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsGroupID", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsGroupID", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsModel", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsModel", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsVoice", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsVoice", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsStyle", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsStyleInstruction", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsSpeed", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsSpeed", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsSherpaDir", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsSherpaDir", scrollID: "section.pet.speech"),
        .init(id: "pet.ttsSherpaSpeakerID", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.ttsSherpaSpeakerID", scrollID: "section.pet.speech"),
        .init(id: "pet.talk", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.talk", scrollID: nil),
        .init(id: "pet.testSpeech", page: "pet", sectionKey: "settings.petSpeech", titleKey: "voice.testSpeech", scrollID: nil),
        .init(id: "pet.continuousWatching", page: "pet", sectionKey: "settings.petPerception", titleKey: "settings.continuousWatching", scrollID: nil),
        .init(id: "pet.screenTextToLLM", page: "pet", sectionKey: "settings.petPerception", titleKey: "settings.screenTextToLLM", scrollID: nil),
        .init(id: "storage.dataPath", page: "storage", sectionKey: "settings.data", titleKey: "storage.currentLocation", scrollID: nil),
        .init(id: "storage.changePath", page: "storage", sectionKey: "settings.data", titleKey: "storage.changeLocation", scrollID: nil),
        .init(id: "storage.openDataFolder", page: "storage", sectionKey: "settings.data", titleKey: "settings.openDataFolder", scrollID: nil),
        .init(id: "storage.backupExport", page: "storage", sectionKey: "settings.data", titleKey: "storage.backupExport", scrollID: nil),
        .init(id: "storage.backupImport", page: "storage", sectionKey: "settings.data", titleKey: "storage.backupImport", scrollID: nil),
        .init(id: "storage.audioRetention", page: "storage", sectionKey: "storage.retentionSection", titleKey: "storage.audioRetention", scrollID: nil),
        .init(id: "storage.storageUsed", page: "storage", sectionKey: "storage.summarySection", titleKey: "settings.storageUsedLabel", scrollID: nil),
        .init(id: "privacy.storageUsed", page: "privacy", sectionKey: "settings.data", titleKey: "settings.storageUsed", scrollID: nil),
        .init(id: "privacy.dataPath", page: "privacy", sectionKey: "settings.data", titleKey: "settings.dataPath", scrollID: nil),
        .init(id: "privacy.openDataFolder", page: "privacy", sectionKey: "settings.data", titleKey: "settings.openDataFolder", scrollID: nil),
    ]

    /// Keys whose %@ really is the pet name. Every other
    /// %@ (version, library size) must not be filled with
    /// the pet name, and %d (profile count) must not be
    /// blanked out.
    private static let petNameKeys: Set<String> = [
        "voice.section", "voice.wakeToggle",
        "voice.wakeTest", "voice.talk",
    ]

    /// Display text: pet name only where it belongs, an
    /// explicit placeholder explanation elsewhere.
    static func displayTitle(_ entry: SettingsSearchEntry,
                             l: L10n, petName: String) -> String {
        displayText(key: entry.titleKey, l: l,
                    petName: petName)
    }

    static func displaySection(_ entry: SettingsSearchEntry,
                               l: L10n, petName: String) -> String {
        displayText(key: entry.sectionKey, l: l,
                    petName: petName)
    }

    private static func displayText(key: String, l: L10n,
                                    petName: String) -> String {
        let raw = (l.isChinese ? L10n.zh[key] : L10n.en[key])
            ?? L10n.zh[key] ?? key
        return resolved(raw, key: key, l: l, petName: petName,
                        forDisplay: true)
    }

    private static func resolved(_ raw: String, key: String,
                                 l: L10n, petName: String,
                                 forDisplay: Bool) -> String {
        var text = raw
        if petNameKeys.contains(key) {
            text = text.replacingOccurrences(of: "%@",
                                             with: petName)
        } else {
            // Display explains the placeholder; matching
            // drops it so placeholder words (or the pet
            // name) never produce false hits.
            text = text.replacingOccurrences(
                of: "%@",
                with: forDisplay
                    ? l.t("settings.searchValuePlaceholder") : "")
        }
        text = text.replacingOccurrences(
            of: "%d",
            with: forDisplay
                ? l.t("settings.searchCountPlaceholder") : "")
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Match text for one key in both languages.
    private static func matchTexts(key: String, l: L10n,
                                   petName: String) -> [String] {
        [L10n.zh[key], L10n.en[key]].compactMap { raw in
            raw.map {
                resolved($0, key: key, l: l, petName: petName,
                         forDisplay: false).lowercased()
            }
        }
    }

    /// A hit on the item title, its section (group) name or
    /// its page name, in either language — searching 高级 or
    /// 隐私 lands on the whole group, not nothing.
    static func matches(query: String, l: L10n,
                        petName: String) -> [SettingsSearchEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !q.isEmpty else { return [] }
        return entries.filter { entry in
            let keys = [entry.titleKey, entry.sectionKey,
                        SettingsTab.titleKey(entry.page)]
            return keys.contains { key in
                matchTexts(key: key, l: l, petName: petName)
                    .contains { $0.contains(q) }
            }
        }
    }
}
