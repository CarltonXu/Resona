import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Media-import session (blueprint §2.1): imports external audio or
/// video files, extracts/stores `system.m4a`, feeds 16 kHz mono
/// PCM16 chunks into the active `ASREngine` with backpressure, and
/// persists the resulting transcript for full playback & AI
/// features. Owned by SessionStore — an import is a session with
/// no live capture, recorded with kind `.imported` (it used to
/// masquerade as `.meeting`; old records keep their stored kind).
/// Library/intelligence side effects go through the composition
/// root hooks on SessionStore.
extension SessionStore {
    nonisolated static let ffmpegOnlyExtensions: Set<String> = [
        "mkv", "webm", "wma", "ogg", "opus"
    ]

    nonisolated static let supportedImportExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "flac", "caf", "aiff", "aif",
        "mp4", "mov", "m4v",
        "mkv", "webm", "wma", "ogg", "opus"
    ]

    static var supportedImportContentTypes: [UTType] {
        var types: [UTType] = [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .mpeg4Audio, .aiff]
        for ext in ffmpegOnlyExtensions {
            if let ut = UTType(filenameExtension: ext) {
                types.append(ut)
            }
        }
        return types
    }

    nonisolated static func ffmpegExecutableURL() -> URL? {
        for candidate in [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
        ] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for dir in paths {
            let p = (dir as NSString).appendingPathComponent("ffmpeg")
            if FileManager.default.isExecutableFile(atPath: p) {
                return URL(fileURLWithPath: p)
            }
        }
        return nil
    }

    func chooseAndImportMedia() {
        guard state == .idle else { return }
        setup.refreshEngineReady()
        guard setup.engineReady else {
            onError?(settings.l10n.t("error.engineNotReady"))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Self.supportedImportContentTypes
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        enqueueMediaImports(panel.urls)
    }

    func handleDroppedMediaProviders(_ providers: [NSItemProvider]) -> Bool {
        guard state == .idle else { return false }
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }

        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                let ext = url.pathExtension.lowercased()
                guard Self.supportedImportExtensions.contains(ext) else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let expanded = Self.expandDroppedMediaURLs(urls)
            guard !expanded.isEmpty else {
                self.onError?(self.settings.l10n.t("import.unsupportedFormat"))
                return
            }
            self.enqueueMediaImports(expanded)
        }
        return true
    }

    private static func expandDroppedMediaURLs(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let children = (try? fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where supportedImportExtensions.contains(child.pathExtension.lowercased()) {
                    results.append(child)
                }
            } else if supportedImportExtensions.contains(url.pathExtension.lowercased()) {
                results.append(url)
            }
        }
        return results
    }

    func importMedia(from sourceURL: URL) {
        enqueueMediaImports([sourceURL])
    }

    func enqueueMediaImports(_ urls: [URL]) {
        guard state == .idle else { return }
        let expanded = Self.expandDroppedMediaURLs(urls)
        guard !expanded.isEmpty else {
            onError?(settings.l10n.t("import.unsupportedFormat"))
            return
        }
        setup.refreshEngineReady()
        guard setup.engineReady else {
            onError?(settings.l10n.t("error.engineNotReady"))
            return
        }

        if isImportingMedia {
            pendingImportQueue.append(contentsOf: expanded)
            importQueueCount = pendingImportQueue.count
            return
        }

        batchImportFailures.removeAll()
        let first = expanded[0]
        if expanded.count > 1 {
            pendingImportQueue.append(contentsOf: expanded.dropFirst())
        }
        importQueueCount = pendingImportQueue.count
        startSingleMediaImport(from: first)
    }

    private func startSingleMediaImport(from sourceURL: URL) {
        if batchImportFailures.isEmpty {
            onError?(nil)
        }
        isImportingMedia = true
        importProgress = 0
        importMediaTitle = sourceURL.deletingPathExtension().lastPathComponent
        importStatusText = settings.l10n.t("import.preparing")

        importTask = Task { @MainActor in
            await performMediaImport(from: sourceURL)
        }
    }

    func cancelMediaImport() {
        pendingImportQueue.removeAll()
        batchImportFailures.removeAll()
        importQueueCount = 0
        importTask?.cancel()
        importTask = nil
    }

    private func performMediaImport(from sourceURL: URL) async {
        let fm = FileManager.default
        let rawTitle = sourceURL.deletingPathExtension().lastPathComponent
        let title = rawTitle.isEmpty ? "Imported Media" : rawTitle

        var createdDir: URL?
        var createdRecording: Recording?
        var engine: ASREngine?
        var acceptsSegments = true
        var tempTranscodedURL: URL?
        var collectedEmbeddings: [UUID: [Float]] = [:]
        var collectedSegments: [Segment] = []
        let voiceprintOn = settings.voiceprintEnabled
        let isChinese = settings.l10n.isChinese
        defer {
            if let tempTranscodedURL {
                try? fm.removeItem(at: tempTranscodedURL)
            }
            activeOperationRecordingID = nil
        }

        do {
            let ext = sourceURL.pathExtension.lowercased()
            let readableURL: URL
            if Self.ffmpegOnlyExtensions.contains(ext) {
                guard let ffmpeg = Self.ffmpegExecutableURL() else {
                    throw CaptureError.message(settings.l10n.tf("import.ffmpegRequired", ext))
                }
                let scratch = fm.temporaryDirectory
                    .appendingPathComponent("resona-import-\(UUID().uuidString).m4a")
                let procHolder = CancelableProcessHolder()
                try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        let proc = Process()
                        proc.executableURL = ffmpeg
                        proc.arguments = [
                            "-y", "-i", sourceURL.path,
                            "-vn", "-ac", "2", "-ar", "48000",
                            "-c:a", "aac", "-b:a", "128k",
                            scratch.path
                        ]
                        let errPipe = Pipe()
                        proc.standardError = errPipe
                        proc.standardOutput = Pipe()
                        try proc.run()
                        procHolder.set(proc)
                        proc.waitUntilExit()
                        procHolder.set(nil)
                        try Task.checkCancellation()
                        guard proc.terminationStatus == 0 else {
                            throw CaptureError.message("FFmpeg failed converting .\(ext) media")
                        }
                    }.value
                } onCancel: {
                    procHolder.cancel()
                }
                tempTranscodedURL = scratch
                readableURL = scratch
            } else {
                readableURL = sourceURL
            }

            let asset = AVURLAsset(url: readableURL)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                throw CaptureError.message(settings.l10n.t("import.noAudioTrack"))
            }
            let durationTime = try await asset.load(.duration)
            let totalDuration = max(CMTimeGetSeconds(durationTime), 0)
            guard totalDuration >= 0.2 else {
                throw CaptureError.message(settings.l10n.t("import.tooShort"))
            }
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let saveAudioToDisk = settings.saveAudioFiles
            let isPureM4A = readableURL.pathExtension.lowercased() == "m4a" && videoTracks.isEmpty

            let (recording, directory) = try store.create(kind: .imported, title: title)
            createdRecording = recording
            createdDir = directory
            activeOperationRecordingID = recording.id

            let systemM4AURL = directory.appendingPathComponent("system.m4a")
            if saveAudioToDisk && isPureM4A {
                try fm.copyItem(at: readableURL, to: systemM4AURL)
            }

            let asr = try ASREngineFactory.make(settings: settings, batchMode: true)
            engine = asr

            let importTracker = SessionSpeakerTracker.offlineSystemCalibration()
            // acceptsSegments closes once import saves/cancels: late
            // callbacks after a drain timeout must not mutate UI state
            // that no longer matches what was persisted.
            let callbackGate = CallbackDrainGate()
            asr.onFlushComplete = {
                callbackGate.markFlushComplete()
            }
            asr.onSegment = { [weak self] segment in
                var split = voiceprintOn
                    ? TranscriptSplitter.splitAtSpeakerChanges(
                        TranscriptSplitter.splitSentences(from: segment), source: segment)
                    : TranscriptSplitter.splitSentences(from: segment)
                callbackGate.enter()
                Task { @MainActor in
                    defer { callbackGate.leave() }
                    guard let self, acceptsSegments else { return }
                    if voiceprintOn {
                        SpeakerTimeline.attribute(
                            source: segment,
                            sentences: &split,
                            embeddings: &collectedEmbeddings,
                            tracker: importTracker,
                            profiles: self.voiceprints.profiles,
                            isChinese: isChinese
                        )
                    }
                    Self.transientCleanedSegments(&split)
                    collectedSegments.append(contentsOf: split)
                    self.onImportSegments?(recording.id, collectedSegments)
                }
            }
            asr.onError = { [weak self] message in
                Task { @MainActor in
                    guard let self, acceptsSegments, self.isImportingMedia else { return }
                    self.onError?(message)
                }
            }
            try asr.start(settings: settings)

            onImportRecordingCreated?(recording)

            let durationLabel = Self.formatMediaTime(totalDuration)
            importStatusText = "0% · 00:00 / \(durationLabel)"
            let onProgress: @MainActor @Sendable (Double, String) -> Void = { [weak self] pct, text in
                self?.importProgress = pct
                self?.importStatusText = text
            }

            try await Task.detached(priority: .userInitiated) {
                let reader = try AVAssetReader(asset: asset)
                let outputSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: false,
                    AVLinearPCMIsBigEndianKey: false,
                ]
                let trackOutput: AVAssetReaderOutput
                if audioTracks.count > 1 {
                    let mix = AVAssetReaderAudioMixOutput(
                        audioTracks: audioTracks,
                        audioSettings: outputSettings
                    )
                    mix.alwaysCopiesSampleData = false
                    trackOutput = mix
                } else {
                    let single = AVAssetReaderTrackOutput(
                        track: audioTracks[0],
                        outputSettings: outputSettings
                    )
                    single.alwaysCopiesSampleData = false
                    trackOutput = single
                }
                guard reader.canAdd(trackOutput) else {
                    throw CaptureError.message("Cannot configure audio reader output")
                }
                reader.add(trackOutput)
                guard reader.startReading() else {
                    throw reader.error ?? CaptureError.message("Failed to start reading media")
                }

                let converter = PCM16Converter(alignToVADFrames: true)
                var systemASRFeeder = OfflineSystemASRFeeder()
                var writer: M4AAudioWriter?
                var lastReportAt = Date.distantPast
                var processedFramesSinceYield: AVAudioFrameCount = 0

                while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                    try Task.checkCancellation()

                    if let pcmBuffer = Self.pcmBuffer(from: sampleBuffer) {
                        if saveAudioToDisk && !isPureM4A {
                            if writer == nil {
                                writer = try M4AAudioWriter(
                                    outputURL: systemM4AURL,
                                    inputFormat: pcmBuffer.format,
                                    bitRate: pcmBuffer.format.channelCount > 1 ? 96_000 : 64_000
                                )
                            }
                            try writer?.write(pcmBuffer)
                        }
                        if let pcm16 = converter.convert(pcmBuffer) {
                            for chunk in systemASRFeeder.process(pcm16) {
                                asr.feed(track: .system, pcm16: chunk)
                            }
                        }
                        processedFramesSinceYield += pcmBuffer.frameLength
                        if processedFramesSinceYield >= 48000 * 3 {
                            processedFramesSinceYield = 0
                            // Apply backpressure so progress reflects real ASR
                            // completion and cancellation stays responsive.
                            asr.waitUntilIdle()
                            await Task.yield()
                        }
                    }

                    let now = Date()
                    if now.timeIntervalSince(lastReportAt) >= 0.2 {
                        lastReportAt = now
                        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                        let clampedPTS = min(max(pts.isFinite ? pts : 0, 0), totalDuration)
                        let pct = min(max(clampedPTS / totalDuration, 0), 1)
                        let curLabel = Self.formatMediaTime(clampedPTS)
                        let statusText = "\(Int(pct * 100))% · \(curLabel) / \(durationLabel)"
                        await onProgress(pct, statusText)
                    }
                }

                if let remainder = converter.flushRemainder() {
                    for chunk in systemASRFeeder.process(remainder) {
                        asr.feed(track: .system, pcm16: chunk)
                    }
                }
                for chunk in systemASRFeeder.flush() {
                    asr.feed(track: .system, pcm16: chunk)
                }
                try Task.checkCancellation()
                asr.waitUntilIdle()

                if reader.status == .failed {
                    throw reader.error ?? CaptureError.message("Media decoding failed")
                }
                writer = nil
            }.value

            try Task.checkCancellation()

            // Drain timeout races engine stop itself, as in live stop.
            let waitStart = Date()
            Task.detached(priority: .userInitiated) {
                asr.stop()
            }
            engine = nil
            do {
                while !SessionLifecycle.shouldFinishFinalizing(
                    flushCompleted: callbackGate.snapshot.flushCompleted,
                    inFlight: callbackGate.snapshot.inFlight,
                    elapsed: Date().timeIntervalSince(waitStart),
                    timeout: 15.0
                ) {
                    try await Task.sleep(for: .milliseconds(20))
                }
            } catch {
                acceptsSegments = false
                throw error
            }
            acceptsSegments = false
            try Task.checkCancellation()

            if voiceprintOn, !collectedSegments.isEmpty {
                collectedSegments = await Self.refinedSegments(
                    collectedSegments,
                    embeddings: collectedEmbeddings,
                    profiles: voiceprints.profiles,
                    isChinese: isChinese
                )
                try Task.checkCancellation()
            }
            var finished = recording
            finished.endedAt = recording.startedAt.addingTimeInterval(totalDuration)
            try store.save(recording: finished, segments: collectedSegments, in: directory)
            let embeddingsSaved = voiceprints.saveRecordingEmbeddings(collectedEmbeddings, in: directory)
            if !embeddingsSaved {
                onError?(settings.l10n.t("voiceprint.saveEvidenceFailed"))
            }

            onImportFinished?(finished, collectedSegments, directory)

            isImportingMedia = false
            importProgress = 1
            importStatusText = ""
            importTask = nil
            if !pendingImportQueue.isEmpty && state == .idle {
                let nextURL = pendingImportQueue.removeFirst()
                importQueueCount = pendingImportQueue.count
                startSingleMediaImport(from: nextURL)
            } else if !batchImportFailures.isEmpty {
                let summary = batchImportFailures.joined(separator: "; ")
                batchImportFailures.removeAll()
                onError?(summary)
            }
        } catch is CancellationError {
            pendingImportQueue.removeAll()
            batchImportFailures.removeAll()
            importQueueCount = 0
            acceptsSegments = false
            if let engine {
                // Fire-and-forget: a hung engine stop must not block
                // cleanup or wedge isImportingMedia.
                Task.detached(priority: .utility) { engine.stop() }
            }
            if let createdDir {
                try? fm.removeItem(at: createdDir)
            }
            onImportAborted?(createdRecording?.id)
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
        } catch {
            acceptsSegments = false
            if let engine {
                Task.detached(priority: .utility) { engine.stop() }
            }
            // If partial transcript segments already arrived before decode failure, preserve them cleanly.
            if let rec = createdRecording, let dir = createdDir, !collectedSegments.isEmpty {
                if !Task.isCancelled, voiceprintOn {
                    collectedSegments = await Self.refinedSegments(
                        collectedSegments,
                        embeddings: collectedEmbeddings,
                        profiles: voiceprints.profiles,
                        isChinese: isChinese
                    )
                }
                if !Task.isCancelled {
                    var partial = rec
                    let span = collectedSegments.map(\.end).max() ?? 1
                    partial.endedAt = rec.startedAt.addingTimeInterval(max(1, span))
                    try? store.save(recording: partial, segments: collectedSegments, in: dir)
                    if !voiceprints.saveRecordingEmbeddings(collectedEmbeddings, in: dir) {
                        onError?(settings.l10n.t("voiceprint.saveEvidenceFailed"))
                    }
                    onImportFinished?(partial, collectedSegments, dir)
                }
            } else {
                if let createdDir {
                    try? fm.removeItem(at: createdDir)
                }
                onImportAborted?(createdRecording?.id)
            }
            batchImportFailures.append("\(sourceURL.lastPathComponent): \(error.localizedDescription)")
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
            if !pendingImportQueue.isEmpty && state == .idle {
                let nextURL = pendingImportQueue.removeFirst()
                importQueueCount = pendingImportQueue.count
                onError?(batchImportFailures.joined(separator: "; "))
                startSingleMediaImport(from: nextURL)
            } else {
                importQueueCount = 0
                let summary = batchImportFailures.joined(separator: "; ")
                batchImportFailures.removeAll()
                onError?(summary)
            }
        }
    }

    nonisolated static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
        else { return nil }
        var desc = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &desc) else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frameCount)
              )
        else { return nil }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        return status == noErr ? pcmBuffer : nil
    }

    nonisolated static func formatMediaTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

private final class CancelableProcessHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    func set(_ proc: Process?) {
        lock.lock()
        process = proc
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}
