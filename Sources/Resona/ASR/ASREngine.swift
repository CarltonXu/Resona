import Foundation

/// Speech recognition engine abstraction. AppState depends only on this
/// protocol; the native sherpa-onnx engine and the Python sidecar are
/// interchangeable implementations with identical segment semantics
/// (Silero VAD segmentation + SenseVoice, ASR glossary applied).
protocol ASREngine: AnyObject {
    var onSegment: ((Segment) -> Void)? { get set }
    /// Streaming preview of the current utterance (isPartial == true).
    var onPartial: ((Segment) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    /// Called once after `stop()` has flushed every tail segment through
    /// `onSegment` (native: synchronously during stop; Python: when the
    /// worker emits `done` after stdin EOF). Stop-finalization waits for
    /// this — with a timeout — before persisting, so the last utterance
    /// is neither lost nor attributed to the next session.
    var onFlushComplete: (() -> Void)? { get set }
    /// Human-readable engine name for the settings UI.
    var displayName: String { get }
    func start(settings: AppSettings) throws
    func feed(track: Track, pcm16: Data)
    /// Block until previously queued audio chunks have been processed (used for
    /// backpressure during offline media import).
    func waitUntilIdle()
    /// Flush tails and release resources. Final segments may still
    /// arrive via onSegment shortly after this returns (Python engine).
    func stop()
}

extension ASREngine {
    func waitUntilIdle() {}
}

/// Where the native sherpa-onnx dylibs live, in priority order:
/// dev override env, app bundle Frameworks, Application Support
/// (setup download), repo Vendor/ (fetch_native_asr.sh, dev runs).
enum NativeASRLibrary {
    static var directory: String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let env = ProcessInfo.processInfo.environment["RESONA_NATIVE_LIB_DIR"] {
            candidates.append(env)
        }
        if let frameworks = Bundle.main.privateFrameworksPath {
            candidates.append(frameworks)
        }
        if let support = fm.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask).first {
            candidates.append(
                support.appendingPathComponent("Resona/engine/native/lib").path)
        }
        candidates.append(
            fm.currentDirectoryPath + "/Vendor/sherpa-onnx/lib")
        return candidates.first {
            fm.fileExists(atPath: $0 + "/libsherpa-onnx-c-api.dylib")
                && fm.fileExists(atPath: $0 + "/libonnxruntime.dylib")
        }
    }

    static var isAvailable: Bool { directory != nil }
}

/// Engine selection: native when its library is present, Python sidecar
/// otherwise; the user can force either in settings.
struct ASRRunOverrides: Equatable {
    var modelFamily: String? = nil
    var languageHint: String? = nil
}

enum ASREngineFactory {
    static func make(
        settings: AppSettings,
        enableVoiceprint: Bool = true,
        batchMode: Bool = false,
        overrides: ASRRunOverrides = ASRRunOverrides()
    ) throws -> ASREngine {
        let effectiveFamily = overrides.modelFamily ?? settings.asrModelFamily
        if effectiveFamily == "whisper" && !NativeASRLibrary.isAvailable {
            throw CaptureError.message(settings.l10n.t("error.whisperRequiresNative"))
        }
        switch settings.asrEngineMode {
        case "native":
            guard NativeASRLibrary.isAvailable else {
                throw CaptureError.message(settings.l10n.t("engine.libMissing"))
            }
            return NativeASREngine(
                enableVoiceprint: enableVoiceprint,
                batchMode: batchMode,
                overrides: overrides
            )
        case "python":
            return ASRSidecar(batchMode: batchMode)
        default:  // auto
            return NativeASRLibrary.isAvailable
                ? NativeASREngine(
                    enableVoiceprint: enableVoiceprint,
                    batchMode: batchMode,
                    overrides: overrides
                )
                : ASRSidecar(batchMode: batchMode)
        }
    }

    static func currentLabel(settings: AppSettings) -> String {
        switch settings.asrEngineMode {
        case "native":
            return NativeASRLibrary.isAvailable
                ? settings.l10n.t("engine.native")
                : settings.l10n.t("engine.nativeMissing")
        case "python":
            return "Python sidecar"
        default:
            return NativeASRLibrary.isAvailable
                ? settings.l10n.t("engine.autoNative")
                : settings.l10n.t("engine.autoPython")
        }
    }
}

extension Notification.Name {
    static let resonaGlossaryDidChange = Notification.Name("ResonaASRGlossaryDidChange")
}

/// ASR correction glossary (tab-separated), shared by both engines.
/// Loads the bundled glossary plus user-taught corrections in
/// `~/Library/Application Support/Resona/glossary-asr.tsv`.
enum ASRGlossary {
    static var userGlossaryURL: URL {
        DataStoragePaths.userGlossaryURL()
    }

    static func parse(_ content: String) -> [(String, String)] {
        content.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !line.hasPrefix("#") else { return nil }
            let wrong = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !right.isEmpty else { return nil }
            return (wrong, right)
        }
    }

    static func loadBundledRules() -> [(wrong: String, right: String)] {
        let bundlePath = (Bundle.main.resourcePath ?? "") + "/asr/glossary-asr.tsv"
        guard let content = try? String(contentsOfFile: bundlePath, encoding: .utf8) else {
            return []
        }
        return parse(content).map { (wrong: $0.0, right: $0.1) }
    }

    static func loadUserRules() -> [(wrong: String, right: String)] {
        guard let userContent = try? String(contentsOf: userGlossaryURL, encoding: .utf8) else {
            return []
        }
        return parse(userContent).map { (wrong: $0.0, right: $0.1) }
    }

    static func load() -> [(String, String)] {
        var merged: [(String, String)] = loadBundledRules().map { ($0.wrong, $0.right) }
        for pair in loadUserRules() {
            merged.removeAll { $0.0 == pair.wrong }
            merged.append((pair.wrong, pair.right))
        }
        return merged
    }

    static func saveUserRules(_ pairs: [(wrong: String, right: String)]) {
        let url = userGlossaryURL
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var deduped: [(String, String)] = []
        for pair in pairs {
            let cleanWrong = pair.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanRight = pair.right.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanWrong.isEmpty, !cleanRight.isEmpty, cleanWrong != cleanRight else { continue }
            deduped.removeAll { $0.0 == cleanWrong }
            deduped.append((cleanWrong, cleanRight))
        }
        let body = deduped.map { "\($0.0)\t\($0.1)" }.joined(separator: "\n")
            + (deduped.isEmpty ? "" : "\n")
        try? body.write(to: url, atomically: true, encoding: .utf8)
        NotificationCenter.default.post(name: .resonaGlossaryDidChange, object: nil)
    }

    static func addUserRule(wrong: String, right: String) {
        let cleanWrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRight = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWrong.isEmpty, !cleanRight.isEmpty, cleanWrong != cleanRight else { return }

        var pairs = loadUserRules()
        if pairs.contains(where: { $0.wrong == cleanWrong && $0.right == cleanRight }) {
            return
        }
        pairs.append((wrong: cleanWrong, right: cleanRight))
        saveUserRules(pairs)
    }

    static func apply(_ pairs: [(String, String)], to text: String) -> String {
        FuzzyGlossaryMatcher.apply(pairs, to: text)
    }
}
