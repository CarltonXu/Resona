import Foundation

// Setup / onboarding domain core (platform layer, blueprint §2.7/§5.3,
// slice 2 — same template as the Update sample slice).
//
// Pure logic only — no AppKit/SwiftUI — so the characterization tests in
// Tests/CoreTests can compile it standalone. The slice inventory:
//
// - State: onboarding step/visibility, permission status, install
//   progress/status/log, engine readiness — all owned solely by
//   `SetupStore` (SetupService.swift). Persisted preferences (model
//   paths, `hasCompletedOnboarding`, …) stay in `AppSettings`.
// - Commands: `runEngineSetup()`, `runWhisperSetup()`,
//   `runVoiceprintSetup()`, `cancelEngineSetup()`,
//   `chooseLocalModelDirectory()`, `refreshEngineReady()`,
//   `refreshPermissions()`, permission requests, `finishOnboarding()`,
//   `openEngineSetup()` — all on `SetupStore`.
// - Events: `@Published` fields observed directly by OnboardingView,
//   SettingsView and the status surfaces; the composition root
//   (`AppState`) only holds the store and reads readiness/permission
//   facts when orchestrating a session. No objectWillChange forwarding.

/// One installable job. Only one may run at a time (they share the
/// progress/status/log surface and the engine directory).
enum SetupJob: Equatable {
    case engine
    case whisper
    case voiceprint
    case wakeWord
    case sherpaTTS(String)
}

/// Install lifecycle. The store mirrors this into its published
/// progress fields; transitions are guarded here so a second job can
/// never start over a running one and a stale completion cannot
/// resurrect a cancelled job.
enum SetupPhase: Equatable {
    case idle
    case running(SetupJob)
    case succeeded(SetupJob)
    case cancelled
    /// `integrity` distinguishes a checksum failure (explained to the
    /// user in their language) from any other install error.
    case failed(integrity: Bool)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    /// Start `job` unless one is already running. Returns whether the
    /// transition happened.
    mutating func begin(_ job: SetupJob) -> Bool {
        guard !isRunning else { return false }
        self = .running(job)
        return true
    }

    mutating func succeed(_ job: SetupJob) -> Bool {
        guard self == .running(job) else { return false }
        self = .succeeded(job)
        return true
    }

    mutating func cancel() -> Bool {
        guard isRunning else { return false }
        self = .cancelled
        return true
    }

    mutating func fail(_ job: SetupJob, integrity: Bool) -> Bool {
        guard self == .running(job) else { return false }
        self = .failed(integrity: integrity)
        return true
    }
}

/// A downloadable engine asset with its pinned integrity material.
///
/// Trust boundary (P1-9, second half): upstream sherpa-onnx publishes
/// no checksum files for these release assets, so the SHA-256 and byte
/// size below were measured from the official GitHub release URLs and
/// pinned here (trust-on-first-use, like a package-manager lockfile).
/// Every download — direct or via the gh-proxy mirror — must match
/// both before it is extracted, loaded, or dlopen'ed; a mismatch (or a
/// truncated/oversized body) aborts the install, deletes the file, and
/// is explained to the user. Bumping an asset version means updating
/// its pin in the same commit.
struct SetupAsset: Equatable {
    let id: String
    let urlString: String
    let sha256: String
    let sizeBytes: Int64

    /// The URL actually fetched: the optional mirror only rewrites
    /// github.com URLs, anything else is fetched as-is (and still
    /// verified against the pin afterwards).
    func resolvedURLString(useMirror: Bool) -> String {
        guard useMirror, urlString.hasPrefix("https://github.com/") else {
            return urlString
        }
        return "https://gh-proxy.com/\(urlString)"
    }
}

enum SetupAssets {
    static let nativeLibrary = SetupAsset(
        id: "nativeLibrary",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-universal2-shared-lib.tar.bz2",
        sha256: "d8d86685fdc42ee5b335d7bf1192b17d07a40bb53171d4dd9422b121befabce5",
        sizeBytes: 20_618_611
    )
    static let senseVoice = SetupAsset(
        id: "senseVoice",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2",
        sha256: "f6b2a72ebcb1ac7a764d4cfccd886e6bcb2a95c4657c2199d0ba95ed4b9ea71a",
        sizeBytes: 1_047_870_769
    )
    static let sileroVAD = SetupAsset(
        id: "sileroVAD",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx",
        sha256: "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6",
        sizeBytes: 643_854
    )
    static let whisperSmall = SetupAsset(
        id: "whisperSmall",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-small.tar.bz2",
        sha256: "486a46afbb7ba798507190ffe02fea2dd726049af212e774537efac6afb210a6",
        sizeBytes: 639_387_718
    )
    static let voiceprint = SetupAsset(
        id: "voiceprint",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx",
        sha256: "53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b",
        sizeBytes: 28_281_165
    )

    /// Wake-word (KWS) model: sherpa-onnx Zipformer trained on
    /// WenetSpeech, mobile/int8 variant (~15 MB archive). Pin
    /// measured from the official kws-models release asset
    /// 2026-12-25, same trust-on-first-use rule as above.
    static let wakeWord = SetupAsset(
        id: "wakeWord",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01-mobile.tar.bz2",
        sha256: "b812a043aef628a6915f89cb9a94e55f8e87e89ff904b516f822d7e0a3e6de2b",
        sizeBytes: 15_292_881
    )

    /// Curated offline TTS VITS models verified against `sherpa-onnx v2.0.4`
    /// (`libsherpa-onnx-c-api.dylib`, lexicon-based without GPL espeak-ng).
    static let ttsMeloZhEn = SetupAsset(
        id: "ttsMeloZhEn",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-melo-tts-zh_en.tar.bz2",
        sha256: "826530766943389dad1512371db97997f51676922039268178105d79b5db8217",
        sizeBytes: 167_218_472
    )
    static let ttsFanchenC = SetupAsset(
        id: "ttsFanchenC",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-zh-hf-fanchen-C.tar.bz2",
        sha256: "523aae3e6cf1bef3c05e2b0105d1ee15d53987a3bb559f78ba84fb7c4f990bd6",
        sizeBytes: 119_326_431
    )
    static let ttsAishell3 = SetupAsset(
        id: "ttsAishell3",
        urlString: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-icefall-zh-aishell3.tar.bz2",
        sha256: "ab468db3a3308cdd861495e0db2f25d79418a0c00639f74944c7cdf5dd8c6ec1",
        sizeBytes: 31_559_701
    )

    static let all: [SetupAsset] = [
        nativeLibrary, senseVoice, sileroVAD, whisperSmall, voiceprint,
        wakeWord, ttsMeloZhEn, ttsFanchenC, ttsAishell3,
    ]
}

/// Curated one-click offline Sherpa VITS packages compatible with v2.0.4.
enum SherpaTTSPreset: String, CaseIterable, Identifiable, Equatable {
    case meloZhEn
    case fanchenC
    case aishell3

    var id: String { rawValue }

    var asset: SetupAsset {
        switch self {
        case .meloZhEn: return SetupAssets.ttsMeloZhEn
        case .fanchenC: return SetupAssets.ttsFanchenC
        case .aishell3: return SetupAssets.ttsAishell3
        }
    }

    var folderName: String {
        switch self {
        case .meloZhEn: return "vits-melo-tts-zh_en"
        case .fanchenC: return "vits-zh-hf-fanchen-C"
        case .aishell3: return "vits-icefall-zh-aishell3"
        }
    }

    var speakerCount: Int {
        switch self {
        case .meloZhEn: return 1
        case .fanchenC: return 187
        case .aishell3: return 174
        }
    }

    var titleKey: String {
        switch self {
        case .meloZhEn: return "voice.ttsSherpaPreset.melo"
        case .fanchenC: return "voice.ttsSherpaPreset.fanchen"
        case .aishell3: return "voice.ttsSherpaPreset.aishell3"
        }
    }

    var descKey: String {
        switch self {
        case .meloZhEn: return "voice.ttsSherpaPreset.meloDesc"
        case .fanchenC: return "voice.ttsSherpaPreset.fanchenDesc"
        case .aishell3: return "voice.ttsSherpaPreset.aishell3Desc"
        }
    }

    var sizeLabel: String {
        switch self {
        case .meloZhEn: return "159 MB"
        case .fanchenC: return "114 MB"
        case .aishell3: return "30 MB"
        }
    }
}

/// Integrity verdict for a downloaded asset file. Anything but `.ok`
/// is fail-closed: the caller deletes the file and aborts.
enum SetupAssetVerdict: Equatable {
    case ok
    case sizeMismatch(actual: Int64)
    case hashMismatch
    case unreadable
}

enum SetupAssetVerifier {
    /// Size is checked before hashing so a truncated or padded body is
    /// rejected without reading a gigabyte through the hasher.
    static func verify(fileAt url: URL, asset: SetupAsset) -> SetupAssetVerdict {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size]
            as? NSNumber
        guard let size else { return .unreadable }
        guard size.int64Value == asset.sizeBytes else {
            return .sizeMismatch(actual: size.int64Value)
        }
        do {
            let matches = try UpdateChecksum.verifyFile(at: url, expectedHex: asset.sha256)
            return matches ? .ok : .hashMismatch
        } catch {
            return .unreadable
        }
    }
}

/// Local model import sanity. A folder the user picked themselves is
/// explicit trust — no pinned hash applies (variants differ) — but a
/// truncated or placeholder file must not be accepted as a model.
enum SetupModelValidation {
    /// SenseVoice int8 is ~230 MB; anything under 1 MB is not a model.
    static let minimumModelBytes: Int64 = 1_000_000
    /// silero_vad.onnx is ~644 KB; a user-supplied copy under 100 KB
    /// is truncated or not the VAD model.
    static let minimumVADBytes: Int64 = 100_000

    static func isPlausibleVADFile(sizeBytes: Int64) -> Bool {
        sizeBytes >= minimumVADBytes
    }

    /// `fileSizes` maps file name → byte size for the picked folder.
    static func isValidSenseVoiceDir(fileSizes: [String: Int64]) -> Bool {
        let model = max(fileSizes["model.int8.onnx"] ?? 0, fileSizes["model.onnx"] ?? 0)
        let tokens = fileSizes["tokens.txt"] ?? 0
        return model >= minimumModelBytes && tokens > 0
    }

    /// Pick encoder/decoder/tokens file names out of a Whisper model
    /// folder listing (int8 preferred, matching the old behaviour).
    static func whisperModelFileNames(
        in names: [String]
    ) -> (encoder: String, decoder: String, tokens: String)? {
        let encoder = names.first(where: { $0.hasSuffix("-encoder.int8.onnx") || $0 == "encoder.int8.onnx" })
            ?? names.first(where: { $0.hasSuffix("-encoder.onnx") || $0 == "encoder.onnx" })
        let decoder = names.first(where: { $0.hasSuffix("-decoder.int8.onnx") || $0 == "decoder.int8.onnx" })
            ?? names.first(where: { $0.hasSuffix("-decoder.onnx") || $0 == "decoder.onnx" })
        let tokens = names.first(where: { $0.hasSuffix("-tokens.txt") || $0 == "tokens.txt" })
        guard let encoder, let decoder, let tokens else { return nil }
        return (encoder, decoder, tokens)
    }
}

/// Completion marker proving an extracted directory came from a
/// verified archive. Written after extraction + sanity checks; an
/// install/repair run that finds a directory without a matching
/// marker re-downloads instead of trusting pre-pin or interrupted
/// extractions. (Readiness reporting stays sanity-based so existing
/// installs keep working until the user runs install/repair.)
enum SetupInstallMarker {
    static func fileName(for asset: SetupAsset) -> String {
        ".resona-verified-\(asset.id)"
    }

    static func contents(for asset: SetupAsset) -> String {
        asset.sha256
    }

    static func isValid(contents: String?, for asset: SetupAsset) -> Bool {
        contents?.trimmingCharacters(in: .whitespacesAndNewlines) == asset.sha256
    }
}

/// Whether the recognition engine can run, from already-probed facts.
/// The store probes the filesystem; the decision itself is pure.
enum SetupReadiness {
    static func isEngineReady(
        modelFamily: String,
        vadReady: Bool,
        senseVoiceReady: Bool,
        whisperReady: Bool,
        nativeLibraryAvailable: Bool,
        pythonAvailable: Bool
    ) -> Bool {
        let isWhisper = modelFamily == "whisper"
        let modelsReady = vadReady && (isWhisper ? whisperReady : senseVoiceReady)
        // Whisper models run exclusively on the native sherpa-onnx engine;
        // Python worker supports SenseVoice only.
        let runtimeReady = isWhisper
            ? nativeLibraryAvailable
            : (nativeLibraryAvailable || pythonAvailable)
        return modelsReady && runtimeReady
    }
}

/// Onboarding wizard flow: seven steps, the engine step (4) blocks
/// advancing until the engine is ready.
enum SetupOnboardingFlow {
    static let stepCount = 7
    static let engineStep = 4
    static let aiStep = 5

    static func clampedStep(_ step: Int) -> Int {
        min(max(step, 0), stepCount - 1)
    }

    static func canAdvance(from step: Int, engineReady: Bool) -> Bool {
        if step >= stepCount - 1 { return false }
        if step == engineStep && !engineReady { return false }
        return true
    }
}
