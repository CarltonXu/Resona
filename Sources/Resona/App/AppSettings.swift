import AppKit
import Carbon
import Foundation
import Security

/// User settings. Non-secret values live in UserDefaults; the translation
/// API key lives in the macOS Keychain and is never written to disk in plain
/// text or logged.
final class AppSettings: ObservableObject {
    @Published var translationBaseURL: String {
        didSet { UserDefaults.standard.set(translationBaseURL, forKey: "translationBaseURL") }
    }
    @Published var translationModel: String {
        didSet { UserDefaults.standard.set(translationModel, forKey: "translationModel") }
    }
    /// Optional fast/lightweight model for high-frequency tasks (live translation,
    /// reply sprout, proactive scout, tool selection). Empty reuses `translationModel`.
    @Published var translationFastModel: String {
        didSet { UserDefaults.standard.set(translationFastModel, forKey: "translationFastModel") }
    }
    /// Reasoning effort for OpenAI `/v1/responses` models ("low" | "medium" | "off").
    @Published var responsesReasoningEffort: String {
        didSet { UserDefaults.standard.set(responsesReasoningEffort, forKey: "responsesReasoningEffort") }
    }
    @Published var pythonPath: String {
        didSet { UserDefaults.standard.set(pythonPath, forKey: "pythonPath") }
    }
    @Published var modelDir: String {
        didSet { UserDefaults.standard.set(modelDir, forKey: "modelDir") }
    }
    @Published var vadModelPath: String {
        didSet { UserDefaults.standard.set(vadModelPath, forKey: "vadModelPath") }
    }
    @Published var workerPath: String {
        didSet { UserDefaults.standard.set(workerPath, forKey: "workerPath") }
    }
    /// User-configurable root directory for recordings, digests, voiceprints
    /// and user glossary. Empty string means `~/Library/Application Support/Resona`.
    @Published var dataDirectoryPath: String {
        didSet { UserDefaults.standard.set(dataDirectoryPath, forKey: "dataDirectoryPath") }
    }
    @Published var showOverlay: Bool {
        didSet { UserDefaults.standard.set(showOverlay, forKey: "showOverlay") }
    }
    @Published var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding") }
    }
    @Published var translationProvider: String {
        didSet { UserDefaults.standard.set(translationProvider, forKey: "translationProvider") }
    }
    /// API protocol: "openai" (chat/completions) | "anthropic" (messages).
    @Published var translationAPIProtocol: String {
        didSet { UserDefaults.standard.set(translationAPIProtocol, forKey: "translationAPIProtocol") }
    }

    // MARK: - Capture / subtitles / floating bar preferences
    @Published var captureSystem: Bool {
        didSet { UserDefaults.standard.set(captureSystem, forKey: "captureSystem") }
    }
    @Published var captureMic: Bool {
        didSet { UserDefaults.standard.set(captureMic, forKey: "captureMic") }
    }
    @Published var showFloatingBar: Bool {
        didSet { UserDefaults.standard.set(showFloatingBar, forKey: "showFloatingBar") }
    }
    @Published var showOriginal: Bool {
        didSet { UserDefaults.standard.set(showOriginal, forKey: "showOriginal") }
    }
    @Published var showTranslation: Bool {
        didSet { UserDefaults.standard.set(showTranslation, forKey: "showTranslation") }
    }
    @Published var subtitleFontSize: Double {
        didSet { UserDefaults.standard.set(subtitleFontSize, forKey: "subtitleFontSize") }
    }
    @Published var overlayOpacity: Double {
        didSet { UserDefaults.standard.set(overlayOpacity, forKey: "overlayOpacity") }
    }
    @Published var autoScroll: Bool {
        didSet { UserDefaults.standard.set(autoScroll, forKey: "autoScroll") }
    }
    /// Global hot key toggling voice memo capture (default Option+Space).
    @Published var memoHotKeyEnabled: Bool {
        didSet { UserDefaults.standard.set(memoHotKeyEnabled, forKey: "memoHotKeyEnabled") }
    }
    @Published var memoHotKeyCode: UInt32 {
        didSet { UserDefaults.standard.set(Int(memoHotKeyCode), forKey: "memoHotKeyCode") }
    }
    @Published var memoHotKeyModifiers: UInt32 {
        didSet { UserDefaults.standard.set(Int(memoHotKeyModifiers), forKey: "memoHotKeyModifiers") }
    }
    /// Global memo hotkey mode: "toggle" | "hold" (Push-to-Talk).
    @Published var memoHotKeyMode: String {
        didSet { UserDefaults.standard.set(memoHotKeyMode, forKey: "memoHotKeyMode") }
    }
    /// Global hot key summoning / snapping the desktop pet to the frontmost window (default Control+Option+T).
    @Published var petSummonHotKeyEnabled: Bool {
        didSet { UserDefaults.standard.set(petSummonHotKeyEnabled, forKey: "petSummonHotKeyEnabled") }
    }
    @Published var petSummonHotKeyCode: UInt32 {
        didSet { UserDefaults.standard.set(Int(petSummonHotKeyCode), forKey: "petSummonHotKeyCode") }
    }
    @Published var petSummonHotKeyModifiers: UInt32 {
        didSet { UserDefaults.standard.set(Int(petSummonHotKeyModifiers), forKey: "petSummonHotKeyModifiers") }
    }
    /// Copy + auto-paste finished memo transcript at the active cursor when Accessibility permits.
    @Published var memoAutoPasteEnabled: Bool {
        didSet { UserDefaults.standard.set(memoAutoPasteEnabled, forKey: "memoAutoPasteEnabled") }
    }
    /// Lightly clean filler words from memo transcript via configured LLM before auto-paste.
    @Published var memoAutoPolishEnabled: Bool {
        didSet { UserDefaults.standard.set(memoAutoPolishEnabled, forKey: "memoAutoPolishEnabled") }
    }
    /// Alert when an active recording stays completely silent for 5+ minutes.
    @Published var silenceAlertEnabled: Bool {
        didSet { UserDefaults.standard.set(silenceAlertEnabled, forKey: "silenceAlertEnabled") }
    }
    /// Smart Minutes template preset: "default" | "weekly" | "customer" | "interview" | "memoDigest" | "custom:<id>".
    @Published var minutesTemplate: String {
        didSet { UserDefaults.standard.set(minutesTemplate, forKey: "minutesTemplate") }
    }
    /// Preferred output language for Smart Minutes & digests ("auto", "zh-Hans", "en", "ja", "ko", "fr", "de", "es").
    @Published var summaryLanguage: String {
        didSet { UserDefaults.standard.set(summaryLanguage, forKey: "summaryLanguage") }
    }
    /// Side-by-side Transcript + Smart Minutes split layout on wide desktop windows.
    @Published var minutesSplitLayout: Bool {
        didSet { UserDefaults.standard.set(minutesSplitLayout, forKey: "minutesSplitLayout") }
    }
    /// Explicit CoreAudio microphone UID override; empty follows system default input.
    @Published var preferredMicUID: String {
        didSet { UserDefaults.standard.set(preferredMicUID, forKey: "preferredMicUID") }
    }
    /// Persist captured audio `.m4a` tracks on disk (false = transcript-only privacy mode).
    @Published var saveAudioFiles: Bool {
        didSet { UserDefaults.standard.set(saveAudioFiles, forKey: "saveAudioFiles") }
    }
    /// Native macOS notifications (`UNUserNotificationCenter`) when window is backgrounded.
    @Published var osNotificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(osNotificationsEnabled, forKey: "osNotificationsEnabled") }
    }
    /// Show gentle participant-notification compliance reminder toast on meeting start.
    @Published var recordingCompliancePromptEnabled: Bool {
        didSet { UserDefaults.standard.set(recordingCompliancePromptEnabled, forKey: "recordingCompliancePromptEnabled") }
    }
    /// Days to keep raw audio files before cleaning audio (0 = keep forever; transcripts/minutes always kept).
    @Published var audioRetentionDays: Int {
        didSet { UserDefaults.standard.set(audioRetentionDays, forKey: "audioRetentionDays") }
    }
    /// Prompt gently (notification, never auto-record) when a meeting app plays audio while idle.
    @Published var meetingAlertEnabled: Bool {
        didSet { UserDefaults.standard.set(meetingAlertEnabled, forKey: "meetingAlertEnabled") }
    }
    /// Automatically stop a live `.meeting` recording once the detected meeting app ends/exits and audio stays silent.
    @Published var autoStopWhenMeetingEnds: Bool {
        didSet { UserDefaults.standard.set(autoStopWhenMeetingEnds, forKey: "autoStopWhenMeetingEnds") }
    }
    /// ASR engine selection: "auto" | "native" | "python".
    @Published var asrEngineMode: String {
        didSet { UserDefaults.standard.set(asrEngineMode, forKey: "asrEngineMode") }
    }
    /// UI language: "system" | "zh" | "en".
    @Published var languageMode: String {
        didSet { UserDefaults.standard.set(languageMode, forKey: "languageMode") }
    }
    /// Appearance: "system" | "light" | "dark".
    @Published var appearanceMode: String {
        didSet {
            UserDefaults.standard.set(appearanceMode, forKey: "appearanceMode")
            applyAppearance()
        }
    }
    @Published var overlayEdgeSnap: Bool {
        didSet { UserDefaults.standard.set(overlayEdgeSnap, forKey: "overlayEdgeSnap") }
    }
    @Published var autoTitleOnStop: Bool {
        didSet { UserDefaults.standard.set(autoTitleOnStop, forKey: "autoTitleOnStop") }
    }
    @Published var autoSummaryOnStop: Bool {
        didSet { UserDefaults.standard.set(autoSummaryOnStop, forKey: "autoSummaryOnStop") }
    }
    @Published var autoMinutesOnStop: Bool {
        didSet { UserDefaults.standard.set(autoMinutesOnStop, forKey: "autoMinutesOnStop") }
    }
    @Published var autoProofreadOnStop: Bool {
        didSet { UserDefaults.standard.set(autoProofreadOnStop, forKey: "autoProofreadOnStop") }
    }
    @Published var proofreadCustomTerms: String {
        didSet { UserDefaults.standard.set(proofreadCustomTerms, forKey: "proofreadCustomTerms") }
    }
    @Published var autoCheckUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: "autoCheckUpdates") }
    }
    @Published var skippedUpdateVersion: String {
        didSet { UserDefaults.standard.set(skippedUpdateVersion, forKey: "skippedUpdateVersion") }
    }
    /// ASR model family: "sensevoice" (zh/en/ja/ko/yue) | "whisper" (99 langs).
    @Published var asrModelFamily: String {
        didSet { UserDefaults.standard.set(asrModelFamily, forKey: "asrModelFamily") }
    }
    @Published var whisperModelDir: String {
        didSet { UserDefaults.standard.set(whisperModelDir, forKey: "whisperModelDir") }
    }
    /// Optional ASR language hint ("auto" = auto-detect).
    @Published var asrLanguageHint: String {
        didSet { UserDefaults.standard.set(asrLanguageHint, forKey: "asrLanguageHint") }
    }
    /// Global default: whether new meetings start with live translation enabled.
    @Published var autoTranslateMeeting: Bool {
        didSet { UserDefaults.standard.set(autoTranslateMeeting, forKey: "autoTranslateMeeting") }
    }
    /// Translation target language ("auto" = en<->zh / others->zh, or "zh", "en", "ja", "ko", "es", "th", "fr", "de").
    @Published var translationTargetLanguage: String {
        didSet { UserDefaults.standard.set(translationTargetLanguage, forKey: "translationTargetLanguage") }
    }
    @Published var overlayWidth: Double {
        didSet { UserDefaults.standard.set(overlayWidth, forKey: "overlayWidth") }
    }
    @Published var overlayMaxHeight: Double {
        didSet { UserDefaults.standard.set(overlayMaxHeight, forKey: "overlayMaxHeight") }
    }
    @Published var overlaySplitLeftWidth: Double {
        didSet { UserDefaults.standard.set(overlaySplitLeftWidth, forKey: "overlaySplitLeftWidth") }
    }
    @Published var showOctopusPet: Bool {
        didSet { UserDefaults.standard.set(showOctopusPet, forKey: "showOctopusPet") }
    }
    @Published var petAutoPeek: Bool {
        didSet { UserDefaults.standard.set(petAutoPeek, forKey: "petAutoPeek") }
    }
    @Published var petFollowActiveScreen: Bool {
        didSet { UserDefaults.standard.set(petFollowActiveScreen, forKey: "petFollowActiveScreen") }
    }
    /// Desktop-pet activity: "quiet" (reacts only) | "lively" (also crawls
    /// and perches on its own). New key; absent means lively.
    @Published var petActivityLevel: String {
        didSet { UserDefaults.standard.set(petActivityLevel, forKey: "petActivityLevel") }
    }
    @Published var speakerModelPath: String {
        didSet { UserDefaults.standard.set(speakerModelPath, forKey: "speakerModelPath") }
    }
    @Published var voiceprintEnabled: Bool {
        didSet { UserDefaults.standard.set(voiceprintEnabled, forKey: "voiceprintEnabled") }
    }
    /// Continuous watching while attached: throttled local OCR
    /// of the attached window only. Default on — attaching is
    /// the explicit opt-in, pause/detach stops it instantly,
    /// and without Screen Recording permission it degrades to
    /// listen-only. See PerceptionStore.
    @Published var continuousWatchingEnabled: Bool {
        didSet { UserDefaults.standard.set(continuousWatchingEnabled, forKey: "continuousWatchingEnabled") }
    }
    /// Whether OCR screen text may join LLM context (minutes /
    /// insight / QA / Scout / Copilot), same boundary class as
    /// the Scout toggle. Off = screen text stays local (still
    /// shown in the minutes' screen-text section on-device).
    @Published var screenTextToLLMEnabled: Bool {
        didSet { UserDefaults.standard.set(screenTextToLLMEnabled, forKey: "screenTextToLLMEnabled") }
    }
    /// Reply sprout while attached to a chat window: when a new
    /// message looks unanswered, draft a suggested reply in the
    /// background and bubble it (copy-only, never typed/sent).
    /// Default on but restrained (stability debounce + cooldown
    /// + dismiss snooze in ReplySproutPolicy); still bounded by
    /// the screenTextToLLMEnabled master gate above.
    @Published var replySproutEnabled: Bool {
        didSet { UserDefaults.standard.set(replySproutEnabled, forKey: "replySproutEnabled") }
    }
    /// Pet wardrobe choice: "occasions" (follow the festivals,
    /// default) | "corgi" | "santa" | "whale" | "none".
    /// Migrated once from the old petHatStyle key, which is left
    /// untouched in defaults for rollback.
    @Published var petOutfitChoice: String {
        didSet { UserDefaults.standard.set(petOutfitChoice, forKey: "petOutfitChoice") }
    }
    /// Owner birthday for the wardrobe cake hat; 0 = unset.
    @Published var petBirthdayMonth: Int {
        didSet { UserDefaults.standard.set(petBirthdayMonth, forKey: "petBirthdayMonth") }
    }
    @Published var petBirthdayDay: Int {
        didSet { UserDefaults.standard.set(petBirthdayDay, forKey: "petBirthdayDay") }
    }
    // MARK: - Pet voice (name / wake word / spoken replies)
    /// The pet's name; also its wake phrase (said twice).
    /// Empty means the localized default （小鸣 / Xiaoming) —
    /// see PetNamePolicy. Renaming rebuilds the wake spotter.
    @Published var petName: String {
        didSet { UserDefaults.standard.set(petName, forKey: "petName") }
    }
    /// Wake-word listening. Default ON (Carlton approved the
    /// full voice set 2026-12-25) and explicitly switchable
    /// in settings + the pet menu; while on, the mic feeds
    /// only the local keyword spotter — audio is never stored
    /// or uploaded. See PetVoiceStore.
    @Published var petWakeEnabled: Bool {
        didSet { UserDefaults.standard.set(petWakeEnabled, forKey: "petWakeEnabled") }
    }
    /// Spoken replies (system TTS). Default on; never speaks
    /// into a live recording (SpeechPolicy).
    @Published var petSpeechEnabled: Bool {
        didSet { UserDefaults.standard.set(petSpeechEnabled, forKey: "petSpeechEnabled") }
    }
    /// Installed wake-word (KWS) model directory, set by
    /// SetupStore after the pinned download / local import.
    @Published var wakeModelDir: String {
        didSet { UserDefaults.standard.set(wakeModelDir, forKey: "wakeModelDir") }
    }
    /// Spoken-reply provider: "system" | "mimo" | "openai" | "elevenlabs" | "qwen" | "minimax" | "sherpa"
    /// (TTSProvider). Failures fall back to system voice.
    @Published var ttsProvider: String {
        didSet { UserDefaults.standard.set(ttsProvider, forKey: "ttsProvider") }
    }
    /// Reuse the LLM base URL + key for the OpenAI-compatible
    /// TTS endpoint instead of the dedicated fields below.
    @Published var ttsReuseLLMConfig: Bool {
        didSet { UserDefaults.standard.set(ttsReuseLLMConfig, forKey: "ttsReuseLLMConfig") }
    }
    @Published var ttsBaseURL: String {
        didSet { UserDefaults.standard.set(ttsBaseURL, forKey: "ttsBaseURL") }
    }
    @Published var ttsModel: String {
        didSet { UserDefaults.standard.set(ttsModel, forKey: "ttsModel") }
    }
    @Published var ttsVoice: String {
        didSet { UserDefaults.standard.set(ttsVoice, forKey: "ttsVoice") }
    }
    /// Optional style/tone instruction for MiMo TTS (`mimo-v2.5-tts`) or `gpt-4o-mini-tts`.
    @Published var ttsStyleInstruction: String {
        didSet { UserDefaults.standard.set(ttsStyleInstruction, forKey: "ttsStyleInstruction") }
    }
    /// Speaking speed multiplier for remote TTS providers that support speed (0.5...2.0).
    @Published var ttsSpeed: Double {
        didSet { UserDefaults.standard.set(ttsSpeed, forKey: "ttsSpeed") }
    }
    /// Optional MiniMax Group ID.
    @Published var ttsGroupID: String {
        didSet { UserDefaults.standard.set(ttsGroupID, forKey: "ttsGroupID") }
    }
    /// Local sherpa-onnx VITS model folder (model .onnx +
    /// tokens.txt [+ lexicon.txt]); empty = not configured.
    @Published var ttsSherpaModelDir: String {
        didSet { UserDefaults.standard.set(ttsSherpaModelDir, forKey: "ttsSherpaModelDir") }
    }
    /// Selected speaker ID (`sid`) inside multi-speaker local Sherpa VITS packages.
    @Published var ttsSherpaSpeakerID: Int {
        didSet { UserDefaults.standard.set(ttsSherpaSpeakerID, forKey: "ttsSherpaSpeakerID") }
    }
    /// Real-time continuous voice interruption policy: "auto" | "wakeOnly".
    @Published var voiceBargeInMode: String {
        didSet { UserDefaults.standard.set(voiceBargeInMode, forKey: "voiceBargeInMode") }
    }
    /// Dedicated TTS API key; Keychain only, never defaults.
    @Published var ttsAPIKeyInput: String = "" {
        didSet { saveSecret(ttsAPIKeyInput, account: "tts-api-key") }
    }
    @Published var proactiveScoutEnabled: Bool {
        didSet { UserDefaults.standard.set(proactiveScoutEnabled, forKey: "proactiveScoutEnabled") }
    }
    @Published var historySourceEnabled: Bool {
        didSet { UserDefaults.standard.set(historySourceEnabled, forKey: "historySourceEnabled") }
    }
    @Published var notionEnabled: Bool {
        didSet { UserDefaults.standard.set(notionEnabled, forKey: "notionEnabled") }
    }
    @Published var feishuEnabled: Bool {
        didSet { UserDefaults.standard.set(feishuEnabled, forKey: "feishuEnabled") }
    }
    @Published var feishuAppID: String {
        didSet { UserDefaults.standard.set(feishuAppID, forKey: "feishuAppID") }
    }
    @Published var customConnectorEnabled: Bool {
        didSet { UserDefaults.standard.set(customConnectorEnabled, forKey: "customConnectorEnabled") }
    }
    @Published var customConnectorName: String {
        didSet { UserDefaults.standard.set(customConnectorName, forKey: "customConnectorName") }
    }
    @Published var customConnectorURL: String {
        didSet { UserDefaults.standard.set(customConnectorURL, forKey: "customConnectorURL") }
    }
    /// Agent execution backend for Copilot / Ask Pet: "builtIn" | "externalAgent".
    @Published var agentExecutionMode: String {
        didSet { UserDefaults.standard.set(agentExecutionMode, forKey: "agentExecutionMode") }
    }
    @Published var notionToken: String = "" {
        didSet { saveSecret(notionToken, account: "notion-token") }
    }
    @Published var feishuAppSecret: String = "" {
        didSet { saveSecret(feishuAppSecret, account: "feishu-app-secret") }
    }
    @Published var customConnectorToken: String = "" {
        didSet { saveSecret(customConnectorToken, account: "custom-connector-token") }
    }

    var l10n: L10n { L10n(mode: languageMode) }

    /// Editable API key field; persisted to Keychain on every change.
    /// (Kept here instead of State property wrapper in the view: this CLT install lacks the
    /// SwiftUI macro plugin, so State property wrapper does not compile.)
    @Published var apiKeyInput: String = "" {
        didSet { saveSecret(apiKeyInput, account: "translation-api-key") }
    }

    init() {
        let defaults = UserDefaults.standard
        let env = ProcessInfo.processInfo.environment
        translationBaseURL = defaults.string(forKey: "translationBaseURL")
            ?? env["RESONA_TRANSLATE_BASE_URL"] ?? ""
        translationModel = defaults.string(forKey: "translationModel")
            ?? env["RESONA_TRANSLATE_MODEL"] ?? ""
        translationFastModel = defaults.string(forKey: "translationFastModel")
            ?? env["RESONA_TRANSLATE_FAST_MODEL"] ?? ""
        responsesReasoningEffort = defaults.string(forKey: "responsesReasoningEffort") ?? "low"
        // Dev-launch env (scripts/run_dev.sh) overrides stored values for the
        // current process only without overwriting UserDefaults, so Finder/DMG
        // launches never get stuck on stale development paths.
        pythonPath = env["RESONA_PYTHON"]
            ?? defaults.string(forKey: "pythonPath") ?? ""
        modelDir = env["RESONA_MODEL_DIR"]
            ?? defaults.string(forKey: "modelDir") ?? ""
        vadModelPath = env["RESONA_VAD_MODEL"]
            ?? defaults.string(forKey: "vadModelPath") ?? ""
        workerPath = env["RESONA_WORKER"]
            ?? defaults.string(forKey: "workerPath") ?? ""
        dataDirectoryPath = defaults.string(forKey: "dataDirectoryPath") ?? ""
        showOverlay = defaults.object(forKey: "showOverlay") as? Bool ?? true
        hasCompletedOnboarding = defaults.object(forKey: "hasCompletedOnboarding") as? Bool ?? false
        translationProvider = defaults.string(forKey: "translationProvider") ?? "none"
        translationAPIProtocol = defaults.string(forKey: "translationAPIProtocol") ?? "openai"
        captureSystem = defaults.object(forKey: "captureSystem") as? Bool ?? true
        captureMic = defaults.object(forKey: "captureMic") as? Bool ?? true
        showFloatingBar = defaults.object(forKey: "showFloatingBar") as? Bool ?? true
        showOriginal = defaults.object(forKey: "showOriginal") as? Bool ?? true
        showTranslation = defaults.object(forKey: "showTranslation") as? Bool ?? true
        subtitleFontSize = defaults.object(forKey: "subtitleFontSize") as? Double ?? 18
        overlayOpacity = defaults.object(forKey: "overlayOpacity") as? Double ?? 0.72
        autoScroll = defaults.object(forKey: "autoScroll") as? Bool ?? true
        memoHotKeyEnabled = defaults.object(forKey: "memoHotKeyEnabled") as? Bool ?? true
        memoHotKeyCode = defaults.object(forKey: "memoHotKeyCode") != nil
            ? UInt32(defaults.integer(forKey: "memoHotKeyCode"))
            : UInt32(kVK_Space)
        memoHotKeyModifiers = defaults.object(forKey: "memoHotKeyModifiers") != nil
            ? UInt32(defaults.integer(forKey: "memoHotKeyModifiers"))
            : UInt32(optionKey)
        memoHotKeyMode = defaults.string(forKey: "memoHotKeyMode") ?? "toggle"
        petSummonHotKeyEnabled = defaults.object(forKey: "petSummonHotKeyEnabled") as? Bool ?? true
        petSummonHotKeyCode = defaults.object(forKey: "petSummonHotKeyCode") != nil
            ? UInt32(defaults.integer(forKey: "petSummonHotKeyCode"))
            : UInt32(kVK_ANSI_T)
        petSummonHotKeyModifiers = defaults.object(forKey: "petSummonHotKeyModifiers") != nil
            ? UInt32(defaults.integer(forKey: "petSummonHotKeyModifiers"))
            : UInt32(controlKey | optionKey)
        memoAutoPasteEnabled = defaults.object(forKey: "memoAutoPasteEnabled") as? Bool ?? false
        memoAutoPolishEnabled = defaults.object(forKey: "memoAutoPolishEnabled") as? Bool ?? false
        silenceAlertEnabled = defaults.object(forKey: "silenceAlertEnabled") as? Bool ?? true
        minutesTemplate = defaults.string(forKey: "minutesTemplate") ?? "default"
        summaryLanguage = defaults.string(forKey: "summaryLanguage") ?? "auto"
        minutesSplitLayout = defaults.object(forKey: "minutesSplitLayout") as? Bool ?? false
        preferredMicUID = defaults.string(forKey: "preferredMicUID") ?? ""
        saveAudioFiles = defaults.object(forKey: "saveAudioFiles") as? Bool ?? true
        osNotificationsEnabled = defaults.object(forKey: "osNotificationsEnabled") as? Bool ?? true
        recordingCompliancePromptEnabled = defaults.object(forKey: "recordingCompliancePromptEnabled") as? Bool ?? false
        audioRetentionDays = defaults.object(forKey: "audioRetentionDays") != nil
            ? defaults.integer(forKey: "audioRetentionDays")
            : 0
        meetingAlertEnabled = defaults.object(forKey: "meetingAlertEnabled") as? Bool ?? true
        autoStopWhenMeetingEnds = defaults.object(forKey: "autoStopWhenMeetingEnds") as? Bool ?? false
        asrEngineMode = defaults.string(forKey: "asrEngineMode") ?? "auto"
        languageMode = defaults.string(forKey: "languageMode") ?? "system"
        appearanceMode = defaults.string(forKey: "appearanceMode") ?? "system"
        overlayEdgeSnap = defaults.object(forKey: "overlayEdgeSnap") as? Bool ?? true
        autoTitleOnStop = defaults.object(forKey: "autoTitleOnStop") as? Bool ?? true
        autoSummaryOnStop = defaults.object(forKey: "autoSummaryOnStop") as? Bool ?? true
        autoMinutesOnStop = defaults.object(forKey: "autoMinutesOnStop") as? Bool ?? true
        autoProofreadOnStop = defaults.object(forKey: "autoProofreadOnStop") as? Bool ?? false
        proofreadCustomTerms = defaults.string(forKey: "proofreadCustomTerms") ?? ""
        autoCheckUpdates = defaults.object(forKey: "autoCheckUpdates") as? Bool ?? true
        skippedUpdateVersion = defaults.string(forKey: "skippedUpdateVersion") ?? ""
        asrModelFamily = defaults.string(forKey: "asrModelFamily") ?? "sensevoice"
        whisperModelDir = defaults.string(forKey: "whisperModelDir") ?? ""
        asrLanguageHint = defaults.string(forKey: "asrLanguageHint") ?? "auto"
        autoTranslateMeeting = defaults.object(forKey: "autoTranslateMeeting") as? Bool ?? true
        translationTargetLanguage = defaults.string(forKey: "translationTargetLanguage") ?? "auto"
        overlayWidth = defaults.object(forKey: "overlayWidth") as? Double ?? 720
        overlayMaxHeight = defaults.object(forKey: "overlayMaxHeight") as? Double ?? 240
        overlaySplitLeftWidth = defaults.object(forKey: "overlaySplitLeftWidth") as? Double ?? 380
        showOctopusPet = defaults.object(forKey: "showOctopusPet") as? Bool ?? true
        petAutoPeek = defaults.object(forKey: "petAutoPeek") as? Bool ?? false
        petFollowActiveScreen = defaults.object(forKey: "petFollowActiveScreen") as? Bool ?? true
        petActivityLevel = defaults.string(forKey: "petActivityLevel") ?? "lively"
        speakerModelPath = defaults.string(forKey: "speakerModelPath") ?? ""
        voiceprintEnabled = defaults.object(forKey: "voiceprintEnabled") as? Bool ?? true
        continuousWatchingEnabled = defaults.object(forKey: "continuousWatchingEnabled") as? Bool ?? true
        screenTextToLLMEnabled = defaults.object(forKey: "screenTextToLLMEnabled") as? Bool ?? true
        replySproutEnabled = defaults.object(forKey: "replySproutEnabled") as? Bool ?? true
        // Normalized through from(): a stored festival outfit
        // (selectable before 2026-12-24) falls back to
        // occasions, so the settings picker always matches.
        petOutfitChoice = PetOutfitChoice.from(
            rawValue: defaults.string(forKey: "petOutfitChoice")
                ?? PetOutfitChoice.migrated(
                    fromHatStyle: defaults.string(
                        forKey: "petHatStyle"))?.rawValue).rawValue
        petBirthdayMonth = defaults.integer(forKey: "petBirthdayMonth")
        petBirthdayDay = defaults.integer(forKey: "petBirthdayDay")
        petName = defaults.string(forKey: "petName") ?? ""
        petWakeEnabled = defaults.object(forKey: "petWakeEnabled") as? Bool ?? true
        petSpeechEnabled = defaults.object(forKey: "petSpeechEnabled") as? Bool ?? true
        wakeModelDir = defaults.string(forKey: "wakeModelDir") ?? ""
        ttsProvider = defaults.string(forKey: "ttsProvider") ?? "system"
        ttsReuseLLMConfig = defaults.object(forKey: "ttsReuseLLMConfig") as? Bool ?? true
        ttsBaseURL = defaults.string(forKey: "ttsBaseURL") ?? ""
        ttsModel = defaults.string(forKey: "ttsModel") ?? ""
        ttsVoice = defaults.string(forKey: "ttsVoice") ?? ""
        ttsStyleInstruction = defaults.string(forKey: "ttsStyleInstruction") ?? ""
        ttsSpeed = defaults.object(forKey: "ttsSpeed") as? Double ?? 1.0
        ttsGroupID = defaults.string(forKey: "ttsGroupID") ?? ""
        ttsSherpaModelDir = defaults.string(forKey: "ttsSherpaModelDir") ?? ""
        ttsSherpaSpeakerID = defaults.object(forKey: "ttsSherpaSpeakerID") != nil
            ? defaults.integer(forKey: "ttsSherpaSpeakerID")
            : 0
        voiceBargeInMode = defaults.string(forKey: "voiceBargeInMode") ?? VoiceBargeInMode.auto.rawValue
        proactiveScoutEnabled = defaults.object(forKey: "proactiveScoutEnabled") as? Bool ?? true
        historySourceEnabled = defaults.object(forKey: "historySourceEnabled") as? Bool ?? true
        notionEnabled = defaults.object(forKey: "notionEnabled") as? Bool ?? false
        feishuEnabled = defaults.object(forKey: "feishuEnabled") as? Bool ?? false
        feishuAppID = defaults.string(forKey: "feishuAppID") ?? ""
        customConnectorEnabled = defaults.object(forKey: "customConnectorEnabled") as? Bool ?? false
        // Renamed from the old "MCP / Agent" default: the custom
        // connector is a plain HTTP endpoint, not MCP. Preference
        // key unchanged; only the untouched default label migrates.
        let storedConnectorName = defaults.string(forKey: "customConnectorName")
        customConnectorName = (storedConnectorName == nil || storedConnectorName == "MCP / Agent")
            ? "自定义 HTTP 接口" : storedConnectorName!
        customConnectorURL = defaults.string(forKey: "customConnectorURL") ?? ""
        agentExecutionMode = defaults.string(forKey: "agentExecutionMode") ?? AgentExecutionMode.builtIn.rawValue
        notionToken = loadSecret(account: "notion-token")
        feishuAppSecret = loadSecret(account: "feishu-app-secret")
        customConnectorToken = loadSecret(account: "custom-connector-token")
        apiKeyInput = loadSecret(account: "translation-api-key")
        ttsAPIKeyInput = loadSecret(account: "tts-api-key")
    }

    /// Apply appearance directly to NSApp so switching back to "system"
    /// immediately resets windows instead of sticking on light/dark.
    func applyAppearance() {
        DispatchQueue.main.async { [appearanceMode] in
            switch AppearanceMode(rawValue: appearanceMode) ?? .system {
            case .system:
                NSApp?.appearance = nil
            case .light:
                NSApp?.appearance = NSAppearance(named: .aqua)
            case .dark:
                NSApp?.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    private static let presetDefaults: [String: String] = [
        "qwen": "qwen-plus",
        "deepseek": "deepseek-chat",
        "openai": "gpt-4o-mini",
        "anthropic": "claude-3-5-sonnet-latest",
        "ollama": "qwen2.5:7b",
    ]

    /// Apply a translation provider preset (base URL, protocol, default model).
    func applyTranslationPreset(_ provider: String) {
        let wasDefault = Self.presetDefaults.values.contains(translationModel)
        translationProvider = provider
        switch provider {
        case "qwen":
            translationAPIProtocol = "openai"
            translationBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
            if translationModel.isEmpty || wasDefault { translationModel = "qwen-plus" }
        case "deepseek":
            translationAPIProtocol = "openai"
            translationBaseURL = "https://api.deepseek.com/v1"
            if translationModel.isEmpty || wasDefault { translationModel = "deepseek-chat" }
        case "openai":
            translationAPIProtocol = "openai"
            translationBaseURL = "https://api.openai.com/v1"
            if translationModel.isEmpty || wasDefault { translationModel = "gpt-4o-mini" }
        case "anthropic":
            translationAPIProtocol = "anthropic"
            translationBaseURL = "https://api.anthropic.com/v1"
            if translationModel.isEmpty || wasDefault {
                translationModel = "claude-3-5-sonnet-latest"
            }
        case "ollama":
            translationAPIProtocol = "openai"
            translationBaseURL = "http://localhost:11434/v1"
            if translationModel.isEmpty || wasDefault { translationModel = "qwen2.5:7b" }
        case "none":
            translationBaseURL = ""
        default:
            break
        }
    }

    private static let ttsDefaultModels: Set<String> = [
        "tts-1", "mimo-v2.5-tts", "eleven_multilingual_v2", "qwen-tts", "speech-02-hd"
    ]
    private static let ttsDefaultVoices: Set<String> = [
        "alloy", "冰糖", "21m00Tcm4TlvDq8ikWAM", "Cherry", "female-tianmei"
    ]

    /// Apply provider defaults when switching TTS providers without clobbering
    /// user-customized model/voice values.
    func applyTTSPreset(_ provider: String) {
        ttsProvider = provider
        let shouldResetModel = ttsModel.isEmpty || Self.ttsDefaultModels.contains(ttsModel)
        let shouldResetVoice = ttsVoice.isEmpty || Self.ttsDefaultVoices.contains(ttsVoice)
        switch provider {
        case "mimo":
            ttsReuseLLMConfig = false
            ttsBaseURL = "https://api.xiaomimimo.com/v1"
            if shouldResetModel { ttsModel = "mimo-v2.5-tts" }
            if shouldResetVoice { ttsVoice = "冰糖" }
        case "openai":
            ttsBaseURL = ttsBaseURL.isEmpty || ttsBaseURL.contains("xiaomimimo")
                || ttsBaseURL.contains("elevenlabs") || ttsBaseURL.contains("dashscope")
                || ttsBaseURL.contains("minimaxi")
                ? "https://api.openai.com/v1" : ttsBaseURL
            if shouldResetModel { ttsModel = "tts-1" }
            if shouldResetVoice { ttsVoice = "alloy" }
        case "elevenlabs":
            ttsReuseLLMConfig = false
            ttsBaseURL = "https://api.elevenlabs.io/v1"
            if shouldResetModel { ttsModel = "eleven_multilingual_v2" }
            if shouldResetVoice { ttsVoice = "21m00Tcm4TlvDq8ikWAM" }
        case "qwen":
            ttsReuseLLMConfig = false
            ttsBaseURL = "https://dashscope.aliyuncs.com/api/v1"
            if shouldResetModel { ttsModel = "qwen-tts" }
            if shouldResetVoice { ttsVoice = "Cherry" }
        case "minimax":
            ttsReuseLLMConfig = false
            ttsBaseURL = "https://api.minimaxi.com/v1"
            if shouldResetModel { ttsModel = "speech-02-hd" }
            if shouldResetVoice { ttsVoice = "female-tianmei" }
        default:
            break
        }
    }

    func resetMemoHotKey() {
        memoHotKeyCode = UInt32(kVK_Space)
        memoHotKeyModifiers = UInt32(optionKey)
    }

    func resetPetSummonHotKey() {
        petSummonHotKeyCode = UInt32(kVK_ANSI_T)
        petSummonHotKeyModifiers = UInt32(controlKey | optionKey)
    }

    var memoHotKeyTokens: [String] {
        Self.hotKeyTokens(keyCode: memoHotKeyCode, modifiers: memoHotKeyModifiers)
    }

    var petSummonHotKeyTokens: [String] {
        Self.hotKeyTokens(keyCode: petSummonHotKeyCode, modifiers: petSummonHotKeyModifiers)
    }

    static func hotKeyTokens(keyCode: UInt32, modifiers: UInt32) -> [String] {
        var tokens: [String] = []
        if modifiers & UInt32(controlKey) != 0 { tokens.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { tokens.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { tokens.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { tokens.append("⌘") }
        tokens.append(keyName(for: keyCode))
        return tokens
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    private static func keyName(for code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        default: return "Key\(code)"
        }
    }

    var translationConfigured: Bool {
        !translationBaseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !translationModel.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Keychain

    private let keychainService = "com.carlton.resona"

    var apiKey: String {
        if !apiKeyInput.isEmpty { return apiKeyInput }
        return ProcessInfo.processInfo.environment["RESONA_TRANSLATE_API_KEY"] ?? ""
    }

    private func loadSecret(account: String) -> String {
        AppKeychain.load(account: account)
    }

    private func saveSecret(_ value: String, account: String) {
        AppKeychain.save(value, account: account)
    }
}

/// Shared Keychain accessor for Resona secrets (LLM keys, connector tokens,
/// Skills bearer tokens / CLI secrets, MCP server auth, external gateway token).
enum AppKeychain {
    static let service = "com.carlton.resona"

    static func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8)
        else { return "" }
        return value
    }

    static func save(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var attributes = query
        attributes[kSecValueData as String] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
