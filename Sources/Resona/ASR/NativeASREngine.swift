import CSherpa
import Foundation

/// Native ASR engine: sherpa-onnx C API via the CSherpa shim
/// (dlopen'ed dylibs, no Python). Capture callbacks feed PCM16 on
/// arbitrary queues; all shim calls are serialized on one queue and
/// segments are delivered from there (AppState hops to the main actor).
final class NativeASREngine: ASREngine {
    var onSegment: ((Segment) -> Void)?
    var onPartial: ((Segment) -> Void)?
    var onError: ((String) -> Void)?
    var onFlushComplete: (() -> Void)?
    let displayName = "sherpa-onnx"

    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "resona.asr.native")
    private var compiledGlossary = FuzzyGlossaryMatcher.compile([])
    private var glossaryObserver: NSObjectProtocol?
    private let enableVoiceprint: Bool

    private let batchMode: Bool
    private let overrides: ASRRunOverrides

    init(
        enableVoiceprint: Bool = true,
        batchMode: Bool = false,
        overrides: ASRRunOverrides = ASRRunOverrides()
    ) {
        self.enableVoiceprint = enableVoiceprint
        self.batchMode = batchMode
        self.overrides = overrides
    }

    func start(settings: AppSettings) throws {
        guard let libDir = NativeASRLibrary.directory else {
            throw CaptureError.message(settings.l10n.t("engine.libMissing"))
        }
        guard !settings.vadModelPath.isEmpty,
              FileManager.default.fileExists(atPath: settings.vadModelPath) else {
            throw CaptureError.message(settings.l10n.t("engine.setupFirst"))
        }
        compiledGlossary = FuzzyGlossaryMatcher.compile(ASRGlossary.load())
        if let glossaryObserver {
            NotificationCenter.default.removeObserver(glossaryObserver)
        }
        glossaryObserver = NotificationCenter.default.addObserver(
            forName: .resonaGlossaryDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let next = FuzzyGlossaryMatcher.compile(ASRGlossary.load())
            self.queue.async {
                self.compiledGlossary = next
            }
        }

        let effectiveFamily = overrides.modelFamily ?? settings.asrModelFamily
        let effectiveLang = overrides.languageHint ?? settings.asrLanguageHint
        let cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let threads = Int32(effectiveFamily == "whisper" ? min(6, max(2, cores / 2)) : min(4, max(2, cores / 2)))
        var err = [CChar](repeating: 0, count: 512)
        let created: OpaquePointer?

        if effectiveFamily == "whisper",
           !settings.whisperModelDir.isEmpty,
           let files = SetupStore.whisperModelFiles(in: URL(fileURLWithPath: settings.whisperModelDir)) {
            let lang = effectiveLang == "auto" ? "" : effectiveLang
            created = libDir.withCString { lib in
                files.encoder.withCString { enc in
                    files.decoder.withCString { dec in
                        files.tokens.withCString { tok in
                            settings.vadModelPath.withCString { vadPtr in
                                lang.withCString { langPtr in
                                    resona_asr_create_whisper(
                                        lib, enc, dec, tok, vadPtr, langPtr,
                                        threads, &err, Int32(err.count)
                                    )
                                }
                            }
                        }
                    }
                }
            }
        } else {
            guard !settings.modelDir.isEmpty else {
                throw CaptureError.message(settings.l10n.t("engine.setupFirst"))
            }
            let fm = FileManager.default
            let int8 = settings.modelDir + "/model.int8.onnx"
            let model = fm.fileExists(atPath: int8)
                ? int8 : settings.modelDir + "/model.onnx"
            let tokens = settings.modelDir + "/tokens.txt"
            for path in [model, tokens, settings.vadModelPath]
            where !fm.fileExists(atPath: path) {
                throw CaptureError.message(settings.l10n.tf("engine.modelMissing", path))
            }
            created = libDir.withCString { lib in
                model.withCString { modelPtr in
                    tokens.withCString { tokensPtr in
                        settings.vadModelPath.withCString { vadPtr in
                            resona_asr_create(lib, modelPtr, tokensPtr, vadPtr,
                                              threads, &err, Int32(err.count))
                        }
                    }
                }
            }
        }
        guard let created else {
            throw CaptureError.message(
                "原生 ASR 初始化失败：\(String(cString: err))")
        }
        if batchMode {
            resona_asr_set_batch_mode(created, 1)
        }
        if enableVoiceprint && settings.voiceprintEnabled {
            guard !settings.speakerModelPath.isEmpty,
                  FileManager.default.fileExists(atPath: settings.speakerModelPath)
            else {
                onError?(settings.l10n.t("voiceprint.modelMissing"))
                handle = created
                return
            }
            let speakerModelReady = settings.speakerModelPath.withCString { spkPtr in
                resona_asr_set_speaker_model(created, spkPtr, 1) == 1
            }
            if !speakerModelReady {
                onError?(settings.l10n.t("voiceprint.initFailed"))
            }
        }
        handle = created
    }

    func feed(track: Track, pcm16: Data) {
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            pcm16.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                resona_asr_feed(handle, Int32(track.frameID),
                                samples.baseAddress,
                                Int32(samples.count))
            }
            self.drain(track: track)
        }
    }

    func waitUntilIdle() {
        queue.sync {}
    }

    func stop() {
        if let glossaryObserver {
            NotificationCenter.default.removeObserver(glossaryObserver)
            self.glossaryObserver = nil
        }
        queue.sync {
            if let handle {
                for track in Track.allCases {
                    resona_asr_flush(handle, Int32(track.frameID))
                    drain(track: track)
                }
                resona_asr_destroy(handle)
                self.handle = nil
            }
        }
        // Every tail segment has been emitted synchronously above.
        onFlushComplete?()
    }

    private func drain(track: Track) {
        guard let handle else { return }
        var segment = ResonaSegment()
        while resona_asr_poll(handle, Int32(track.frameID), &segment) == 1 {
            let rawText = segment.text.map { String(cString: $0) } ?? ""
            let language = segment.lang.map { String(cString: $0) } ?? ""
            let isPartial = segment.is_partial != 0
            let start = Double(segment.start_sample) / 16000.0
            let end = Double(segment.start_sample
                             + Int64(segment.num_samples)) / 16000.0
            var embedding: [Float]? = nil
            if let embPtr = segment.embedding, segment.embedding_dim > 0 {
                embedding = Array(UnsafeBufferPointer(start: embPtr, count: Int(segment.embedding_dim)))
            }
            var speakerWindows: [SpeakerWindow] = []
            if let windows = segment.speaker_windows,
               segment.speaker_window_count > 0 {
                let finalStart = start
                let finalEnd = end
                for index in 0..<Int(segment.speaker_window_count) {
                    let window = windows[index]
                    guard let windowEmbedding = window.embedding,
                          window.embedding_dim > 0 else { continue }
                    let windowStart = Double(window.start_sample) / 16000.0
                    let windowEnd = Double(window.start_sample + Int64(window.num_samples)) / 16000.0
                    guard windowEnd > finalStart, windowStart < finalEnd else { continue }
                    speakerWindows.append(SpeakerWindow(
                        track: track,
                        start: windowStart,
                        end: windowEnd,
                        embedding: Array(UnsafeBufferPointer(
                            start: windowEmbedding,
                            count: Int(window.embedding_dim)
                        ))
                    ))
                }
            }
            resona_asr_free_segment(&segment)
            let trimmed = WhisperHallucinationFilter.clean(
                CrossTrackEchoFilter.toSimplified(
                    rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
            guard !Self.isHallucination(trimmed, duration: end - start) else { continue }
            let decoded = Segment(
                track: track,
                start: (start * 1000).rounded() / 1000,
                end: (end * 1000).rounded() / 1000,
                language: language,
                rawText: trimmed,
                text: FuzzyGlossaryMatcher.apply(compiledGlossary, to: trimmed),
                isPartial: isPartial,
                tempEmbedding: embedding,
                speakerWindows: speakerWindows
            )
            if decoded.isPartial {
                onPartial?(decoded)
            } else {
                onSegment?(decoded)
            }
        }
    }

    private static let shortHallucinations: Set<String> = [
        "she", "he", "the", "a", "i", "uh", "um", "oh", "ah", "you", "it", "yeah"
    ]

    private static func isHallucination(_ text: String, duration: Double) -> Bool {
        let stripped = text
            .components(separatedBy: CharacterSet.punctuationCharacters
                .union(.symbols)
                .union(.whitespacesAndNewlines))
            .joined()
        if stripped.isEmpty { return true }
        if duration < 0.45 && shortHallucinations.contains(stripped.lowercased()) {
            return true
        }
        return false
    }
}
