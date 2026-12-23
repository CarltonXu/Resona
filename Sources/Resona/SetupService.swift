import AppKit
import Foundation

/// One-click engine setup for first launch:
/// downloads the native sherpa-onnx library (unless bundled with the
/// app) plus the SenseVoice + Silero VAD models into Application
/// Support, with real-time byte/speed progress, optional mirror
/// acceleration, cancellation, and local model import.
extension AppState {
    var engineRoot: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        return support.appendingPathComponent("Resona/engine", isDirectory: true)
    }

    func runEngineSetup() {
        guard !setupRunning else { return }
        setupRunning = true
        setupProgress = 0
        setupDetail = ""
        setupLog = ""
        setupTask = Task { @MainActor in
            do {
                try await performEngineSetup()
                setupStatus = settings.l10n.t("setup.ready")
                setupDetail = ""
                setupProgress = 1
                refreshEngineReady()
            } catch is CancellationError {
                setupStatus = settings.l10n.t("setup.cancelled")
                setupDetail = ""
            } catch {
                setupStatus = settings.l10n.tf("setup.failed", "\(error)")
                setupDetail = ""
                appendSetupLog("ERROR: \(error)")
            }
            setupRunning = false
            setupTask = nil
        }
    }

    func runWhisperSetup() {
        guard !setupRunning else { return }
        setupRunning = true
        setupProgress = 0
        setupDetail = ""
        setupLog = ""
        setupTask = Task { @MainActor in
            do {
                try await performWhisperSetup()
                setupStatus = settings.l10n.t("setup.whisperReady")
                setupDetail = ""
                setupProgress = 1
                settings.asrModelFamily = "whisper"
                refreshEngineReady()
            } catch is CancellationError {
                setupStatus = settings.l10n.t("setup.cancelled")
                setupDetail = ""
            } catch {
                setupStatus = settings.l10n.tf("setup.failed", "\(error)")
                setupDetail = ""
                appendSetupLog("ERROR: \(error)")
            }
            setupRunning = false
            setupTask = nil
        }
    }

    func runVoiceprintSetup() {
        guard !setupRunning else { return }
        setupRunning = true
        setupProgress = 0
        setupDetail = ""
        setupLog = ""
        setupTask = Task { @MainActor in
            do {
                try await performVoiceprintSetup()
                setupStatus = settings.l10n.t("setup.voiceprintReady")
                setupDetail = ""
                setupProgress = 1
                settings.voiceprintEnabled = true
                refreshEngineReady()
            } catch is CancellationError {
                setupStatus = settings.l10n.t("setup.cancelled")
                setupDetail = ""
            } catch {
                setupStatus = settings.l10n.tf("setup.failed", "\(error)")
                setupDetail = ""
                appendSetupLog("ERROR: \(error)")
            }
            setupRunning = false
            setupTask = nil
        }
    }

    func cancelEngineSetup() {
        setupTask?.cancel()
        setupTask = nil
    }

    /// Allow users who already downloaded models (e.g. via browser/mirror)
    /// to pick the SenseVoice model folder directly.
    func chooseLocalModelDirectory() {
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
        let fm = FileManager.default
        let parentVad = dir.deletingLastPathComponent().appendingPathComponent("silero_vad.onnx")
        let insideVad = dir.appendingPathComponent("silero_vad.onnx")
        if fm.fileExists(atPath: insideVad.path) {
            settings.vadModelPath = insideVad.path
        } else if fm.fileExists(atPath: parentVad.path) {
            settings.vadModelPath = parentVad.path
        }
        refreshEngineReady()
        if engineReady {
            setupStatus = settings.l10n.t("setup.ready")
            setupProgress = 1
        }
    }

    static func isValidSenseVoiceDir(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let hasModel = fm.fileExists(atPath: dir.appendingPathComponent("model.int8.onnx").path)
            || fm.fileExists(atPath: dir.appendingPathComponent("model.onnx").path)
        let hasTokens = fm.fileExists(atPath: dir.appendingPathComponent("tokens.txt").path)
        return hasModel && hasTokens
    }

    nonisolated static func whisperModelFiles(in dir: URL) -> (encoder: String, decoder: String, tokens: String)? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        let names = items.map { $0.lastPathComponent }
        let encoder = names.first(where: { $0.hasSuffix("-encoder.int8.onnx") || $0 == "encoder.int8.onnx" })
            ?? names.first(where: { $0.hasSuffix("-encoder.onnx") || $0 == "encoder.onnx" })
        let decoder = names.first(where: { $0.hasSuffix("-decoder.int8.onnx") || $0 == "decoder.int8.onnx" })
            ?? names.first(where: { $0.hasSuffix("-decoder.onnx") || $0 == "decoder.onnx" })
        let tokens = names.first(where: { $0.hasSuffix("-tokens.txt") || $0 == "tokens.txt" })
        guard let encoder, let decoder, let tokens else { return nil }
        return (
            dir.appendingPathComponent(encoder).path,
            dir.appendingPathComponent(decoder).path,
            dir.appendingPathComponent(tokens).path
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
            if let validVad = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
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
            if let validSpk = spkCandidates.first(where: { fm.fileExists(atPath: $0.path) }) {
                settings.speakerModelPath = validSpk.path
            }
        }
    }

    private func resolvedURL(_ raw: String) -> String {
        guard setupUseMirror else { return raw }
        return "https://gh-proxy.com/\(raw)"
    }

    private func appendSetupLog(_ line: String) {
        setupLog += line + "\n"
        if setupLog.count > 12000 {
            setupLog = String(setupLog.suffix(12000))
        }
    }

    private func performVoiceprintSetup() async throws {
        let fm = FileManager.default
        let modelsDir = engineRoot.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let target = modelsDir.appendingPathComponent(
            "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
        )
        if !fm.fileExists(atPath: target.path) {
            setupStatus = settings.l10n.t("setup.downloadingVoiceprint")
            setupProgress = 0.08
            try await download(
                from: resolvedURL("https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"),
                to: target,
                progressRange: 0.08...0.98
            )
        }
        guard fm.fileExists(atPath: target.path) else {
            throw CaptureError.message("Voiceprint model missing after download")
        }
        settings.speakerModelPath = target.path
    }

    private func performWhisperSetup() async throws {
        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        let whisperDir = modelsDir.appendingPathComponent("sherpa-onnx-whisper-small", isDirectory: true)
        if Self.whisperModelFiles(in: whisperDir) == nil {
            setupStatus = settings.l10n.t("setup.downloadingWhisper")
            setupProgress = 0.08
            let archive = modelsDir.appendingPathComponent("whisper-small.tar.bz2")
            try await download(
                from: resolvedURL("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-small.tar.bz2"),
                to: archive,
                progressRange: 0.08...0.90
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            try await runCommand("/usr/bin/tar", ["-xjf", archive.path, "-C", modelsDir.path])
            try? fm.removeItem(at: archive)
        }
        guard Self.whisperModelFiles(in: whisperDir) != nil else {
            throw CaptureError.message("Whisper model files incomplete after extraction")
        }
        settings.whisperModelDir = whisperDir.path
    }

    private func performEngineSetup() async throws {
        let fm = FileManager.default
        let root = engineRoot
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        // 1. Native sherpa-onnx library (universal2: arm64 + x86_64).
        let nativeLibDir = root.appendingPathComponent("native/lib", isDirectory: true)
        if !NativeASRLibrary.isAvailable {
            setupStatus = settings.l10n.t("setup.downloadingLib")
            setupProgress = 0.05
            try fm.createDirectory(at: nativeLibDir, withIntermediateDirectories: true)
            let archive = root.appendingPathComponent("sherpa-onnx-native.tar.bz2")
            try await download(
                from: resolvedURL("https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-universal2-shared-lib.tar.bz2"),
                to: archive,
                progressRange: 0.05...0.25
            )
            try await runCommand("/usr/bin/tar", [
                "-xjf", archive.path, "-C", root.appendingPathComponent("native").path,
                "--strip-components", "1",
            ])
            try? fm.removeItem(at: archive)
            guard NativeASRLibrary.isAvailable else {
                throw CaptureError.message(settings.l10n.t("setup.libUnavailable"))
            }
            appendSetupLog("Native library: \(nativeLibDir.path)")
        } else {
            appendSetupLog("Native library already available")
        }

        try Task.checkCancellation()

        // 2. Download models.
        let senseVoiceDir = modelsDir.appendingPathComponent(
            "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17", isDirectory: true
        )
        if !fm.fileExists(atPath: senseVoiceDir.appendingPathComponent("model.int8.onnx").path) {
            setupStatus = settings.l10n.t("setup.downloadingModel")
            let archive = modelsDir.appendingPathComponent("sense-voice.tar.bz2")
            try await download(
                from: resolvedURL("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2"),
                to: archive,
                progressRange: 0.3...0.85
            )
            setupStatus = settings.l10n.t("setup.extracting")
            setupDetail = ""
            setupProgress = 0.88
            try await runCommand("/usr/bin/tar", ["-xjf", archive.path, "-C", modelsDir.path])
            try? fm.removeItem(at: archive)
            try? fm.removeItem(at: senseVoiceDir.appendingPathComponent("model.onnx"))
        }

        try Task.checkCancellation()

        let vadPath = modelsDir.appendingPathComponent("silero_vad.onnx")
        if !fm.fileExists(atPath: vadPath.path) {
            setupStatus = settings.l10n.t("setup.downloadingVad")
            try await download(
                from: resolvedURL("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx"),
                to: vadPath,
                progressRange: 0.9...0.96
            )
        }

        // 3. Persist model paths.
        setupStatus = settings.l10n.t("setup.finishing")
        setupProgress = 0.98
        settings.modelDir = senseVoiceDir.path
        settings.vadModelPath = vadPath.path
        appendSetupLog("Engine ready: \(root.path)")
    }

    private func runCommand(_ executable: String, _ arguments: [String]) async throws {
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
                for line in text.split(separator: "\n") {
                    self?.appendSetupLog(String(line))
                }
            }
        }
        try process.run()
        await withCheckedContinuation { continuation in
            process.terminationHandler = { _ in continuation.resume() }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        guard process.terminationStatus == 0 else {
            throw CaptureError.message(
                "\(URL(fileURLWithPath: executable).lastPathComponent) 退出码 \(process.terminationStatus)，详见安装日志"
            )
        }
    }

    private func download(
        from urlString: String,
        to destination: URL,
        progressRange: ClosedRange<Double>
    ) async throws {
        guard let url = URL(string: urlString) else {
            throw CaptureError.message(settings.l10n.t("setup.badURL"))
        }
        appendSetupLog("Downloading \(url.absoluteString)…")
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
                self?.setupProgress = progressRange.lowerBound
                    + fraction * (progressRange.upperBound - progressRange.lowerBound)
                self?.setupDetail = detail
            }
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let (tempURL, response) = try await session.download(from: url)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw CaptureError.message(settings.l10n.tf("setup.downloadHTTP", http.statusCode))
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }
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
