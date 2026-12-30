import AppKit
import AVFoundation
import Foundation

/// Setup / onboarding store (platform layer, blueprint §2.7/§5.3 slice 2).
///
/// Sole owner of onboarding + engine-install state: wizard step and
/// visibility, permission status, download progress/status/log, engine
/// readiness. Views observe this store directly; `AppState` (the
/// composition root) only holds it and reads readiness/permission facts
/// when orchestrating a session. Pure decisions (state machine, asset
/// pins, verification, readiness, wizard flow) live in `SetupCore.swift`.
///
/// Downloads are fail-closed (P1-9): every asset is verified against
/// its pinned SHA-256 + size in `SetupAssets` before it is moved into
/// place, extracted, or loaded — mirror downloads included. A mismatch
/// deletes the file, aborts the install, and is explained to the user.
@MainActor
final class SetupStore: ObservableObject {
    // MARK: - Onboarding wizard
    @Published var onboardingStep: Int = 0 {
        didSet {
            let clamped = SetupOnboardingFlow.clampedStep(onboardingStep)
            if clamped != onboardingStep { onboardingStep = clamped }
        }
    }
    @Published var showOnboarding: Bool = false

    // MARK: - Permissions
    @Published var micPermissionGranted: Bool = false
    @Published var micPermissionDenied: Bool = false
    @Published var hasMicrophoneDevice: Bool = true
    @Published var micDeviceName: String = ""
    @Published var systemAudioAuthorized: Bool = false
    @Published var systemAudioCheckError: String?

    // MARK: - Install progress
    @Published private(set) var phase: SetupPhase = .idle
    @Published var setupProgress: Double = 0
    @Published var setupStatus: String = ""
    @Published var setupDetail: String = ""
    @Published var setupUseMirror: Bool = false
    @Published var setupLog: String = ""

    // MARK: - Engine readiness
    @Published var engineReady: Bool = false
    @Published var currentEngineLabel: String = ""

    var setupRunning: Bool { phase.isRunning }

    /// Composition-root hook: fired when mic permission is (re)granted
    /// so AppState can clear its session-level mic error.
    var onMicPermissionGranted: (() -> Void)?

    private let settings: AppSettings
    private var setupTask: Task<Void, Never>?
    private var pythonSherpaCache: [String: Bool] = [:]
    private var probingPythonPaths: Set<String> = []
    /// Bumped on every start/cancel so a superseded job's late
    /// completions, progress and log callbacks cannot clobber the
    /// current job's state.
    private var jobGeneration = 0

    init(settings: AppSettings) {
        self.settings = settings
        // Same gate as before the slice: completed onboarding (the
        // persisted flag) never re-shows the wizard on launch.
        showOnboarding = !settings.hasCompletedOnboarding
        systemAudioAuthorized = UserDefaults.standard.bool(forKey: Self.systemAudioPreflightKey)
    }

    private static let systemAudioPreflightKey = "systemAudioAuthorizedVerified"

    var engineRoot: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        return support.appendingPathComponent("Resona/engine", isDirectory: true)
    }

    // MARK: - Onboarding commands

    func openEngineSetup() {
        onboardingStep = SetupOnboardingFlow.engineStep
        showOnboarding = true
    }

    func rerunOnboarding() {
        onboardingStep = 0
        showOnboarding = true
    }

    func finishOnboarding() {
        settings.hasCompletedOnboarding = true
        showOnboarding = false
        onboardingStep = 0
    }

    // MARK: - Permissions

    func refreshPermissions() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let hasCoreAudioInput = MicrophoneRecorder.hasValidDefaultInputDevice()
        hasMicrophoneDevice = hasCoreAudioInput && !discovery.devices.isEmpty
        micDeviceName = hasMicrophoneDevice ? (discovery.devices.first?.localizedName ?? "") : ""
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        micPermissionGranted = hasMicrophoneDevice && status == .authorized
        micPermissionDenied = hasMicrophoneDevice && (status == .denied || status == .restricted)
        if micPermissionGranted {
            onMicPermissionGranted?()
        }
    }

    func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestMicPermission() {
        refreshPermissions()
        guard hasMicrophoneDevice else { return }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                self?.refreshPermissions()
                self?.micPermissionGranted = granted
            }
        }
    }

    /// Briefly initializes a silent SystemTapRecorder to trigger macOS's
    /// System Audio Recording TCC prompt during onboarding.
    func requestSystemAudioPermission() {
        systemAudioCheckError = nil
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("resona-perm-probe.m4a")
        let probe = SystemTapRecorder { _, _ in }
        do {
            try probe.start(outputURL: tmpURL)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                probe.stop()
                try? FileManager.default.removeItem(at: tmpURL)
                self.systemAudioAuthorized = true
                UserDefaults.standard.set(true, forKey: Self.systemAudioPreflightKey)
            }
        } catch {
            probe.stop()
            try? FileManager.default.removeItem(at: tmpURL)
            systemAudioAuthorized = false
            UserDefaults.standard.set(false, forKey: Self.systemAudioPreflightKey)
            systemAudioCheckError = "\(error)"
        }
    }

    func openSystemAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Engine readiness

    func refreshEngineReady() {
        autoRecoverEnginePaths()
        let fm = FileManager.default
        let vadReady = !settings.vadModelPath.isEmpty
            && fm.fileExists(atPath: settings.vadModelPath)
        let senseVoiceReady = !settings.modelDir.isEmpty
            && Self.isValidSenseVoiceDir(URL(fileURLWithPath: settings.modelDir))
        let whisperReady = !settings.whisperModelDir.isEmpty
            && Self.whisperModelFiles(in: URL(fileURLWithPath: settings.whisperModelDir)) != nil
        let pythonPath = settings.pythonPath
        let pythonFileExists = !pythonPath.isEmpty && fm.fileExists(atPath: pythonPath)
        let pythonAvailable: Bool
        if pythonFileExists {
            if let cached = pythonSherpaCache[pythonPath] {
                pythonAvailable = cached
            } else {
                pythonAvailable = true
                if !probingPythonPaths.contains(pythonPath) {
                    probingPythonPaths.insert(pythonPath)
                    Task.detached(priority: .utility) { [pythonPath] in
                        let proc = Process()
                        proc.executableURL = URL(fileURLWithPath: pythonPath)
                        proc.arguments = ["-c", "import sherpa_onnx"]
                        proc.standardOutput = Pipe()
                        proc.standardError = Pipe()
                        let ok = (try? proc.run()) != nil && {
                            proc.waitUntilExit()
                            return proc.terminationStatus == 0
                        }()
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.probingPythonPaths.remove(pythonPath)
                            self.pythonSherpaCache[pythonPath] = ok
                            self.refreshEngineReady()
                        }
                    }
                }
            }
        } else {
            pythonAvailable = false
        }
        engineReady = SetupReadiness.isEngineReady(
            modelFamily: settings.asrModelFamily,
            vadReady: vadReady,
            senseVoiceReady: senseVoiceReady,
            whisperReady: whisperReady,
            nativeLibraryAvailable: NativeASRLibrary.isAvailable,
            pythonAvailable: pythonAvailable
        )
        currentEngineLabel = ASREngineFactory.currentLabel(settings: settings)
    }

    var isVoiceprintModelInstalled: Bool {
        guard !settings.speakerModelPath.isEmpty,
              FileManager.default.fileExists(atPath: settings.speakerModelPath)
        else { return false }
        // Same marker rule as Whisper: a pre-pin or damaged managed
        // copy shows the download/repair button instead of "installed".
        let dir = URL(fileURLWithPath: settings.speakerModelPath).deletingLastPathComponent()
        return hasValidMarker(in: dir, asset: SetupAssets.voiceprint)
    }

    var isWhisperInstalled: Bool {
        guard !settings.whisperModelDir.isEmpty else { return false }
        let dir = URL(fileURLWithPath: settings.whisperModelDir)
        return Self.whisperModelFiles(in: dir) != nil
            && hasValidMarker(in: dir, asset: SetupAssets.whisperSmall)
    }

    /// Installed wake-word model directory: the recorded path
    /// when it still holds a complete KWS file set, else the
    /// managed download location when that is complete (and
    /// carries the verified marker). Nil = not installed; the
    /// voice store then triggers the pinned download.
    var wakeModelDirectory: String? {
        let fm = FileManager.default
        func complete(_ dir: URL) -> Bool {
            let names = (try? fm.contentsOfDirectory(
                atPath: dir.path)) ?? []
            return WakeModelFiles.pick(names: names) != nil
        }
        if !settings.wakeModelDir.isEmpty {
            let recorded = URL(fileURLWithPath: settings.wakeModelDir)
            if complete(recorded) { return recorded.path }
        }
        let managed = engineRoot
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(
                "sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01-mobile",
                isDirectory: true)
        if complete(managed),
           hasValidMarker(in: managed, asset: SetupAssets.wakeWord) {
            return managed.path
        }
        return nil
    }

    var isWakeModelInstalled: Bool { wakeModelDirectory != nil }

    static func isValidSenseVoiceDir(_ dir: URL) -> Bool {
        let fm = FileManager.default
        var sizes: [String: Int64] = [:]
        for name in ["model.int8.onnx", "model.onnx", "tokens.txt"] {
            let path = dir.appendingPathComponent(name).path
            if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber {
                sizes[name] = size.int64Value
            }
        }
        return SetupModelValidation.isValidSenseVoiceDir(fileSizes: sizes)
    }

    nonisolated static func whisperModelFiles(in dir: URL) -> (encoder: String, decoder: String, tokens: String)? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        guard let names = SetupModelValidation.whisperModelFileNames(
            in: items.map { $0.lastPathComponent }
        ) else { return nil }
        return (
            dir.appendingPathComponent(names.encoder).path,
            dir.appendingPathComponent(names.decoder).path,
            dir.appendingPathComponent(names.tokens).path
        )
    }

    /// Recover from stale or deleted model paths (e.g. leftover dev env paths)
    /// by clearing broken values and falling back to Application Support.
    func autoRecoverEnginePaths() {
        let fm = FileManager.default
        let modelsSubdir = engineRoot.appendingPathComponent("models", isDirectory: true)
        if !settings.modelDir.isEmpty {
            let current = URL(fileURLWithPath: settings.modelDir)
            if !Self.isValidSenseVoiceDir(current) {
                settings.modelDir = ""
            }
        }
        if settings.modelDir.isEmpty {
            let candidates = [
                modelsSubdir.appendingPathComponent("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"),
                engineRoot.appendingPathComponent("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"),
            ]
            if let found = candidates.first(where: { Self.isValidSenseVoiceDir($0) }) {
                settings.modelDir = found.path
            } else if let children = try? fm.contentsOfDirectory(
                at: modelsSubdir, includingPropertiesForKeys: [.isDirectoryKey]
            ), let found = children.first(where: { Self.isValidSenseVoiceDir($0) }) {
                settings.modelDir = found.path
            }
        }

        if !settings.whisperModelDir.isEmpty {
            let current = URL(fileURLWithPath: settings.whisperModelDir)
            if Self.whisperModelFiles(in: current) == nil {
                settings.whisperModelDir = ""
            }
        }
        if settings.whisperModelDir.isEmpty {
            let whisperCandidates = [
                modelsSubdir.appendingPathComponent("sherpa-onnx-whisper-small"),
                modelsSubdir.appendingPathComponent("sherpa-onnx-whisper-base"),
            ]
            if let found = whisperCandidates.first(where: { Self.whisperModelFiles(in: $0) != nil }) {
                settings.whisperModelDir = found.path
            } else if let children = try? fm.contentsOfDirectory(
                at: modelsSubdir, includingPropertiesForKeys: [.isDirectoryKey]
            ), let found = children.first(where: { Self.whisperModelFiles(in: $0) != nil }) {
                settings.whisperModelDir = found.path
            }
        }

        if !settings.vadModelPath.isEmpty && !fm.fileExists(atPath: settings.vadModelPath) {
            settings.vadModelPath = ""
        }
        if settings.vadModelPath.isEmpty {
            var candidates = [engineRoot.appendingPathComponent("silero_vad.onnx")]
            if !settings.modelDir.isEmpty {
                let modelURL = URL(fileURLWithPath: settings.modelDir)
                candidates.append(modelURL.appendingPathComponent("silero_vad.onnx"))
                candidates.append(modelURL.deletingLastPathComponent().appendingPathComponent("silero_vad.onnx"))
            }
            if let validVad = candidates.first(where: { isAdoptableVAD($0) }) {
                settings.vadModelPath = validVad.path
            }
        }

        if !settings.pythonPath.isEmpty && !fm.fileExists(atPath: settings.pythonPath) {
            settings.pythonPath = ""
        }

        if !settings.speakerModelPath.isEmpty && !fm.fileExists(atPath: settings.speakerModelPath) {
            settings.speakerModelPath = ""
        }
        if settings.speakerModelPath.isEmpty {
            let spkCandidates = [
                modelsSubdir.appendingPathComponent("3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"),
                modelsSubdir.appendingPathComponent("3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx"),
            ]
            if let validSpk = spkCandidates.first(where: {
                SetupAssetVerifier.verify(fileAt: $0, asset: SetupAssets.voiceprint) == .ok
            }) {
                writeMarker(in: modelsSubdir, asset: SetupAssets.voiceprint)
                settings.speakerModelPath = validSpk.path
            }
        }
    }

    // MARK: - Install commands

    func runEngineSetup() {
        run(.engine, readyKey: "setup.ready") { try await self.performEngineSetup() }
    }

    func runWhisperSetup() {
        run(.whisper, readyKey: "setup.whisperReady") {
            try await self.performWhisperSetup()
            self.settings.asrModelFamily = "whisper"
        }
    }

    func runVoiceprintSetup() {
        run(.voiceprint, readyKey: "setup.voiceprintReady") {
            try await self.performVoiceprintSetup()
            self.settings.voiceprintEnabled = true
        }
    }

    func runWakeWordSetup() {
        run(.wakeWord, readyKey: "setup.wakeReady") {
            try await self.performWakeWordSetup()
        }
    }

    func sherpaTTSDirectory(for preset: SherpaTTSPreset) -> URL {
        engineRoot
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(preset.folderName, isDirectory: true)
    }

    func isSherpaTTSInstalled(_ preset: SherpaTTSPreset) -> Bool {
        let dir = sherpaTTSDirectory(for: preset)
        guard SherpaTTSEngine.modelFiles(in: dir.path) != nil else { return false }
        return hasValidMarker(in: dir, asset: preset.asset)
    }

    func selectSherpaTTSPreset(_ preset: SherpaTTSPreset) {
        let dir = sherpaTTSDirectory(for: preset)
        guard SherpaTTSEngine.modelFiles(in: dir.path) != nil else { return }
        settings.ttsSherpaModelDir = dir.path
        settings.ttsSherpaSpeakerID = 0
    }

    func runSherpaTTSSetup(preset: SherpaTTSPreset) {
        run(.sherpaTTS(preset.rawValue), readyKey: "setup.sherpaTTSReady") {
            try await self.performSherpaTTSSetup(preset: preset)
        }
    }

    /// Local import for the wake model, same explicit-trust
    /// rule as the SenseVoice folder picker: no pinned hash,
    /// but the KWS file set must be complete.
    func chooseLocalWakeModelDirectory() {
        guard !setupRunning else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: dir.path)) ?? []
        guard WakeModelFiles.pick(names: names) != nil else {
            setupStatus = settings.l10n.t("setup.invalidWakeDir")
            return
        }
        settings.wakeModelDir = dir.path
        setupStatus = settings.l10n.t("setup.wakeReady")
        setupProgress = 1
    }

    func cancelEngineSetup() {
        jobGeneration += 1
        if phase.cancel() {
            setupStatus = settings.l10n.t("setup.cancelled")
            setupDetail = ""
        }
        setupTask?.cancel()
        setupTask = nil
    }

    private func run(
        _ job: SetupJob,
        readyKey: String,
        perform: @escaping () async throws -> Void
    ) {
        guard phase.begin(job) else { return }
        jobGeneration += 1
        let generation = jobGeneration
        setupProgress = 0
        setupDetail = ""
        setupLog = ""
        setupTask = Task { @MainActor in
            do {
                try await perform()
                try Task.checkCancellation()
                guard generation == jobGeneration else { return }
                if phase.succeed(job) {
                    setupStatus = settings.l10n.t(readyKey)
                    setupDetail = ""
                    setupProgress = 1
                }
                refreshEngineReady()
            } catch {
                guard generation == jobGeneration else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    if phase.cancel() {
                        setupStatus = settings.l10n.t("setup.cancelled")
                        setupDetail = ""
                    }
                } else if let installError = error as? SetupInstallError,
                          installError == .integrityCheckFailed {
                    if phase.fail(job, integrity: true) {
                        setupStatus = settings.l10n.t("setup.integrityFailed")
                        setupDetail = ""
                    }
                    appendSetupLog("ERROR: integrity check failed; download discarded")
                } else {
                    if phase.fail(job, integrity: false) {
                        setupStatus = settings.l10n.tf("setup.failed", "\(error)")
                        setupDetail = ""
                    }
                    appendSetupLog("ERROR: \(error)")
                }
            }
            if generation == jobGeneration {
                setupTask = nil
            }
        }
    }

    /// Allow users who already downloaded models (e.g. via browser/mirror)
    /// to pick the SenseVoice model folder directly. A user-picked folder
    /// is explicit trust (no pinned hash — variants differ), but it must
    /// pass the format/size sanity check in `SetupModelValidation`.
    func chooseLocalModelDirectory() {
        guard !setupRunning else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        guard Self.isValidSenseVoiceDir(dir) else {
            setupStatus = settings.l10n.t("setup.invalidModelDir")
            return
        }
        settings.modelDir = dir.path
        let parentVad = dir.deletingLastPathComponent().appendingPathComponent("silero_vad.onnx")
        let insideVad = dir.appendingPathComponent("silero_vad.onnx")
        if isAdoptableVAD(insideVad) {
            settings.vadModelPath = insideVad.path
        } else if isAdoptableVAD(parentVad) {
            settings.vadModelPath = parentVad.path
        }
        refreshEngineReady()
        if engineReady {
            setupStatus = settings.l10n.t("setup.ready")
            setupProgress = 1
        }
    }

    // MARK: - Install steps

    private func performVoiceprintSetup() async throws {
        let fm = FileManager.default
        let modelsDir = engineRoot.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let target = modelsDir.appendingPathComponent(
            "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
        )
        if !isVerifiedManagedFile(target, asset: SetupAssets.voiceprint) {
            setupStatus = settings.l10n.t("setup.downloadingVoiceprint")
            setupProgress = 0.08
            try await download(
                asset: SetupAssets.voiceprint,
                to: target,
                progressRange: 0.08...0.98
            )
        }
        guard fm.fileExists(atPath: target.path) else {
            throw CaptureError.message("Voiceprint model missing after download")
        }
        writeMarker(in: modelsDir, asset: SetupAssets.voiceprint)
        try Task.checkCancellation()
        settings.speakerModelPath = target.path
    }

    private func performWakeWordSetup() async throws {
        let fm = FileManager.default
        let modelsDir = engineRoot.appendingPathComponent(
            "models", isDirectory: true)
        try fm.createDirectory(
            at: modelsDir, withIntermediateDirectories: true)
        let wakeDir = modelsDir.appendingPathComponent(
            "sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01-mobile",
            isDirectory: true)
        let names = (try? fm.contentsOfDirectory(
            atPath: wakeDir.path)) ?? []
        if WakeModelFiles.pick(names: names) == nil
            || !hasValidMarker(in: wakeDir,
                               asset: SetupAssets.wakeWord) {
            setupStatus = settings.l10n.t("setup.downloadingWake")
            setupProgress = 0.08
            let archive = modelsDir.appendingPathComponent(
                "kws-wenetspeech.tar.bz2")
            try await download(
                asset: SetupAssets.wakeWord,
                to: archive,
                progressRange: 0.08...0.90
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            try await runCommand(
                "/usr/bin/tar",
                ["-xjf", archive.path, "-C", modelsDir.path])
            try? fm.removeItem(at: archive)
            // The fp32 encoder (~11 MB) is never used; the
            // int8 pair is the mobile set. Drop it like the
            // SenseVoice fp32 model above.
            try? fm.removeItem(at: wakeDir.appendingPathComponent(
                "encoder-epoch-12-avg-2-chunk-16-left-64.onnx"))
            let extracted = (try? fm.contentsOfDirectory(
                atPath: wakeDir.path)) ?? []
            guard WakeModelFiles.pick(names: extracted) != nil
            else {
                throw CaptureError.message(
                    "Wake model files incomplete after extraction")
            }
            writeMarker(in: wakeDir, asset: SetupAssets.wakeWord)
        }
        try Task.checkCancellation()
        settings.wakeModelDir = wakeDir.path
    }

    private func performSherpaTTSSetup(preset: SherpaTTSPreset) async throws {
        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        // Ensure native sherpa-onnx dylibs exist if user never downloaded Native ASR.
        let nativeLibDir = root.appendingPathComponent("native/lib", isDirectory: true)
        let managedLibUnverified = NativeASRLibrary.directory == nativeLibDir.path
            && !hasValidMarker(in: root.appendingPathComponent("native"),
                               asset: SetupAssets.nativeLibrary)
        if !NativeASRLibrary.isAvailable || managedLibUnverified {
            setupStatus = settings.l10n.t("setup.downloadingLib")
            setupProgress = 0.04
            try fm.createDirectory(at: nativeLibDir, withIntermediateDirectories: true)
            let libArchive = root.appendingPathComponent("sherpa-onnx-native.tar.bz2")
            try await download(
                asset: SetupAssets.nativeLibrary,
                to: libArchive,
                progressRange: 0.04...0.22
            )
            setupStatus = settings.l10n.t("setup.extracting")
            try await runCommand("/usr/bin/tar", [
                "-xjf", libArchive.path, "-C", root.appendingPathComponent("native").path,
                "--strip-components", "1",
            ])
            try? fm.removeItem(at: libArchive)
            guard NativeASRLibrary.isAvailable else {
                throw CaptureError.message(settings.l10n.t("setup.libUnavailable"))
            }
            writeMarker(in: root.appendingPathComponent("native"),
                        asset: SetupAssets.nativeLibrary)
        }

        try Task.checkCancellation()

        let targetDir = sherpaTTSDirectory(for: preset)
        if SherpaTTSEngine.modelFiles(in: targetDir.path) == nil
            || !hasValidMarker(in: targetDir, asset: preset.asset) {
            setupStatus = settings.l10n.tf("setup.downloadingSherpaTTS", preset.folderName)
            let archive = modelsDir.appendingPathComponent("\(preset.folderName).tar.bz2")
            try await download(
                asset: preset.asset,
                to: archive,
                progressRange: 0.24...0.88
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            setupProgress = 0.90
            try await runCommand(
                "/usr/bin/tar",
                ["-xjf", archive.path, "-C", modelsDir.path]
            )
            try? fm.removeItem(at: archive)
            guard SherpaTTSEngine.modelFiles(in: targetDir.path) != nil else {
                throw CaptureError.message("Sherpa TTS files incomplete after extraction")
            }
            writeMarker(in: targetDir, asset: preset.asset)
        }

        try Task.checkCancellation()
        settings.ttsSherpaModelDir = targetDir.path
        settings.ttsSherpaSpeakerID = 0
        appendSetupLog("Sherpa TTS ready: \(targetDir.path)")
    }

    private func ensureNativeLibraryAndVAD(
        nativeRange: ClosedRange<Double>,
        vadRange: ClosedRange<Double>
    ) async throws {
        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        let nativeLibDir = root.appendingPathComponent("native/lib", isDirectory: true)
        let managedLibUnverified = NativeASRLibrary.directory == nativeLibDir.path
            && !hasValidMarker(in: root.appendingPathComponent("native"),
                               asset: SetupAssets.nativeLibrary)
        if !NativeASRLibrary.isAvailable || managedLibUnverified {
            setupStatus = settings.l10n.t("setup.downloadingLib")
            setupProgress = nativeRange.lowerBound
            try fm.createDirectory(at: nativeLibDir, withIntermediateDirectories: true)
            let archive = root.appendingPathComponent("sherpa-onnx-native.tar.bz2")
            try await download(
                asset: SetupAssets.nativeLibrary,
                to: archive,
                progressRange: nativeRange
            )
            try await runCommand("/usr/bin/tar", [
                "-xjf", archive.path, "-C", root.appendingPathComponent("native").path,
                "--strip-components", "1",
            ])
            try? fm.removeItem(at: archive)
            guard NativeASRLibrary.isAvailable else {
                throw CaptureError.message(settings.l10n.t("setup.libUnavailable"))
            }
            writeMarker(in: root.appendingPathComponent("native"),
                        asset: SetupAssets.nativeLibrary)
            appendSetupLog("Native library: \(nativeLibDir.path)")
        } else {
            appendSetupLog("Native library already available")
        }

        try Task.checkCancellation()

        let vadPath = modelsDir.appendingPathComponent("silero_vad.onnx")
        if !isVerifiedManagedFile(vadPath, asset: SetupAssets.sileroVAD) {
            setupStatus = settings.l10n.t("setup.downloadingVad")
            try await download(
                asset: SetupAssets.sileroVAD,
                to: vadPath,
                progressRange: vadRange
            )
        }
        settings.vadModelPath = vadPath.path
    }

    private func performWhisperSetup() async throws {
        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        try await ensureNativeLibraryAndVAD(nativeRange: 0.05...0.22, vadRange: 0.22...0.28)
        try Task.checkCancellation()

        let whisperDir = modelsDir.appendingPathComponent("sherpa-onnx-whisper-small", isDirectory: true)
        if Self.whisperModelFiles(in: whisperDir) == nil
            || !hasValidMarker(in: whisperDir, asset: SetupAssets.whisperSmall) {
            setupStatus = settings.l10n.t("setup.downloadingWhisper")
            setupProgress = 0.30
            let archive = modelsDir.appendingPathComponent("whisper-small.tar.bz2")
            try await download(
                asset: SetupAssets.whisperSmall,
                to: archive,
                progressRange: 0.30...0.92
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            try await runCommand("/usr/bin/tar", ["-xjf", archive.path, "-C", modelsDir.path])
            try? fm.removeItem(at: archive)
            guard Self.whisperModelFiles(in: whisperDir) != nil else {
                throw CaptureError.message("Whisper model files incomplete after extraction")
            }
            writeMarker(in: whisperDir, asset: SetupAssets.whisperSmall)
        }
        try Task.checkCancellation()
        settings.whisperModelDir = whisperDir.path
    }

    private func performEngineSetup() async throws {
        if settings.asrModelFamily == "whisper" {
            try await performWhisperSetup()
            setupStatus = settings.l10n.t("setup.finishing")
            setupProgress = 0.98
            appendSetupLog("Whisper engine ready: \(engineRoot.path)")
            return
        }

        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        // 1. Native sherpa-onnx library & Silero VAD.
        try await ensureNativeLibraryAndVAD(nativeRange: 0.05...0.25, vadRange: 0.90...0.96)
        try Task.checkCancellation()

        // 2. Download SenseVoice model.
        let senseVoiceDir = modelsDir.appendingPathComponent(
            "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17", isDirectory: true
        )
        if !Self.isValidSenseVoiceDir(senseVoiceDir)
            || !hasValidMarker(in: senseVoiceDir, asset: SetupAssets.senseVoice) {
            setupStatus = settings.l10n.t("setup.downloadingModel")
            let archive = modelsDir.appendingPathComponent("sense-voice.tar.bz2")
            try await download(
                asset: SetupAssets.senseVoice,
                to: archive,
                progressRange: 0.3...0.85
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            setupProgress = 0.88
            try await runCommand("/usr/bin/tar", ["-xjf", archive.path, "-C", modelsDir.path])
            try? fm.removeItem(at: archive)
            try? fm.removeItem(at: senseVoiceDir.appendingPathComponent("model.onnx"))
            guard Self.isValidSenseVoiceDir(senseVoiceDir) else {
                throw CaptureError.message("SenseVoice model files incomplete after extraction")
            }
            writeMarker(in: senseVoiceDir, asset: SetupAssets.senseVoice)
        }

        try Task.checkCancellation()

        // 3. Persist model paths.
        setupStatus = settings.l10n.t("setup.finishing")
        setupProgress = 0.98
        settings.modelDir = senseVoiceDir.path
        appendSetupLog("Engine ready: \(root.path)")
    }

    /// A file already sitting in the managed engine directory is only
    /// reused if it still matches its pin. A mismatch is NOT deleted
    /// here: `download` verifies the replacement before swapping it
    /// in, so a failed re-download leaves the old file in place.
    private func isVerifiedManagedFile(_ url: URL, asset: SetupAsset) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let verdict = SetupAssetVerifier.verify(fileAt: url, asset: asset)
        if verdict == .ok { return true }
        appendSetupLog("Existing \(asset.id) failed verification (\(verdict)); re-downloading")
        return false
    }

    private func hasValidMarker(in dir: URL, asset: SetupAsset) -> Bool {
        let marker = dir.appendingPathComponent(SetupInstallMarker.fileName(for: asset))
        let contents = try? String(contentsOf: marker, encoding: .utf8)
        return SetupInstallMarker.isValid(contents: contents, for: asset)
    }

    private func writeMarker(in dir: URL, asset: SetupAsset) {
        let marker = dir.appendingPathComponent(SetupInstallMarker.fileName(for: asset))
        do {
            try SetupInstallMarker.contents(for: asset)
                .write(to: marker, atomically: true, encoding: .utf8)
        } catch {
            appendSetupLog("Warning: could not write verified marker for \(asset.id): \(error)")
        }
    }

    /// VAD adoption: the managed copy must match its pin; a copy next
    /// to a user-picked model folder is explicit trust but must pass
    /// the size sanity check.
    private func isAdoptableVAD(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        else { return false }
        let managed = url.deletingLastPathComponent().path
            == engineRoot.appendingPathComponent("models").path
            || url.deletingLastPathComponent().path == engineRoot.path
        if managed {
            return SetupAssetVerifier.verify(fileAt: url, asset: SetupAssets.sileroVAD) == .ok
        }
        return SetupModelValidation.isPlausibleVADFile(sizeBytes: size.int64Value)
    }

    private func appendSetupLog(_ line: String) {
        setupLog += line + "\n"
        if setupLog.count > 12000 {
            setupLog = String(setupLog.suffix(12000))
        }
    }

    private func runCommand(_ executable: String, _ arguments: [String]) async throws {
        let generation = jobGeneration
        appendSetupLog("$ \(executable) \(arguments.joined(separator: " "))")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty,
                  let text = String(data: data, encoding: .utf8)
            else { return }
            Task { @MainActor in
                guard let self, generation == self.jobGeneration else { return }
                for line in text.split(separator: "\n") {
                    self.appendSetupLog(String(line))
                }
            }
        }
        try process.run()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { _ in continuation.resume() }
            }
        } onCancel: {
            process.terminate()
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            throw CaptureError.message(
                "\(URL(fileURLWithPath: executable).lastPathComponent) 退出码 \(process.terminationStatus)，详见安装日志"
            )
        }
    }

    /// Download `asset` and verify it against its pin before moving it
    /// into place. Verification failure deletes the downloaded bytes and
    /// throws `.integrityCheckFailed` — nothing unverified is ever
    /// extracted, loaded, or dlopen'ed.
    private func download(
        asset: SetupAsset,
        to destination: URL,
        progressRange: ClosedRange<Double>
    ) async throws {
        let urlString = asset.resolvedURLString(useMirror: setupUseMirror)
        guard let url = URL(string: urlString) else {
            throw CaptureError.message(settings.l10n.t("setup.badURL"))
        }
        appendSetupLog("Downloading \(url.absoluteString)…")
        let generation = jobGeneration
        let startedAt = Date()
        let delegate = DownloadProgressDelegate { [weak self] fraction, written, total in
            let elapsed = max(Date().timeIntervalSince(startedAt), 0.2)
            let speedMB = Double(written) / 1_048_576.0 / elapsed
            let writtenMB = Double(written) / 1_048_576.0
            let totalText = total > 0
                ? String(format: "%.0f MB", Double(total) / 1_048_576.0)
                : "?"
            let detail = String(format: "%.1f MB / %@ · %.2f MB/s", writtenMB, totalText, speedMB)
            Task { @MainActor in
                guard let self, generation == self.jobGeneration else { return }
                self.setupProgress = progressRange.lowerBound
                    + fraction * (progressRange.upperBound - progressRange.lowerBound)
                self.setupDetail = detail
            }
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tempURL, response) = try await session.download(from: url)
        do {
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw CaptureError.message(settings.l10n.tf("setup.downloadHTTP", http.statusCode))
            }
            setupStatus = settings.l10n.t("setup.verifying")
            setupDetail = ""
            // Hashing up to ~1 GB must not freeze the UI.
            let verdict = await Task.detached(priority: .userInitiated) {
                SetupAssetVerifier.verify(fileAt: tempURL, asset: asset)
            }.value
            try Task.checkCancellation()
            guard verdict == .ok else {
                appendSetupLog("Integrity check failed for \(asset.id): \(verdict)")
                throw SetupInstallError.integrityCheckFailed
            }
            appendSetupLog("Verified \(asset.id) sha256 \(asset.sha256.prefix(12))…")
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }
}

enum SetupInstallError: Error, Equatable {
    case integrityCheckFailed
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double, Int64, Int64) -> Void

    init(onProgress: @escaping (Double, Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        onProgress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}
}
