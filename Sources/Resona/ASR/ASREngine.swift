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
enum ASREngineFactory {
    static func make(settings: AppSettings) throws -> ASREngine {
        switch settings.asrEngineMode {
        case "native":
            guard NativeASRLibrary.isAvailable else {
                throw CaptureError.message(settings.l10n.t("engine.libMissing"))
            }
            return NativeASREngine()
        case "python":
            return ASRSidecar()
        default:  // auto
            return NativeASRLibrary.isAvailable
                ? NativeASREngine() : ASRSidecar()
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

/// ASR correction glossary (tab-separated), shared by both engines.
/// The Python worker applies it in-process; the native engine applies
/// it here so segment text is identical either way.
enum ASRGlossary {
    static func load() -> [(String, String)] {
        let path = (Bundle.main.resourcePath ?? "") + "/asr/glossary-asr.tsv"
        guard let content = try? String(contentsOfFile: path, encoding: .utf8)
        else { return [] }
        return content.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !line.hasPrefix("#") else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    static func apply(_ pairs: [(String, String)], to text: String) -> String {
        pairs.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
