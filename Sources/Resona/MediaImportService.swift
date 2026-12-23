import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

/// Imports external audio or video files, extracts/stores `system.m4a`,
/// feeds 16 kHz mono PCM16 chunks into the active `ASREngine` with backpressure,
/// and persists the resulting transcript for full playback & AI features.
extension AppState {
    nonisolated static let supportedImportExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "flac", "caf", "aiff", "aif",
        "mp4", "mov", "m4v"
    ]

    static var supportedImportContentTypes: [UTType] {
        [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .mpeg4Audio, .aiff]
    }

    func chooseAndImportMedia() {
        guard !isActive, !isImportingMedia else { return }
        refreshEngineReady()
        guard engineReady else {
            lastError = settings.l10n.t("error.engineNotReady")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = Self.supportedImportContentTypes
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importMedia(from: url)
    }

    func handleDroppedMediaProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !isActive, !isImportingMedia else { return false }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil)
                    else { return }
                    let ext = url.pathExtension.lowercased()
                    guard Self.supportedImportExtensions.contains(ext) else { return }
                    Task { @MainActor in
                        self?.importMedia(from: url)
                    }
                }
                return true
            }
        }
        return false
    }

    func importMedia(from sourceURL: URL) {
        guard !isActive, !isImportingMedia else { return }
        refreshEngineReady()
        guard engineReady else {
            lastError = settings.l10n.t("error.engineNotReady")
            return
        }

        lastError = nil
        isImportingMedia = true
        importProgress = 0
        importMediaTitle = sourceURL.deletingPathExtension().lastPathComponent
        importStatusText = settings.l10n.t("import.preparing")

        importTask = Task { @MainActor in
            await performMediaImport(from: sourceURL)
        }
    }

    func cancelMediaImport() {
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

        do {
            let asset = AVURLAsset(url: sourceURL)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard let audioTrack = audioTracks.first else {
                throw CaptureError.message(settings.l10n.t("import.noAudioTrack"))
            }
            let durationTime = try await asset.load(.duration)
            let totalDuration = max(CMTimeGetSeconds(durationTime), 0)
            guard totalDuration >= 0.2 else {
                throw CaptureError.message(settings.l10n.t("import.tooShort"))
            }
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let isPureM4A = sourceURL.pathExtension.lowercased() == "m4a" && videoTracks.isEmpty

            let (recording, directory) = try store.create(kind: .meeting, title: title)
            createdRecording = recording
            createdDir = directory

            let systemM4AURL = directory.appendingPathComponent("system.m4a")
            if isPureM4A {
                try fm.copyItem(at: sourceURL, to: systemM4AURL)
            }

            let asr = try ASREngineFactory.make(settings: settings)
            engine = asr

            let importTracker = SessionSpeakerTracker()
            var collectedEmbeddings: [UUID: [Float]] = [:]
            let voiceprintOn = settings.voiceprintEnabled
            let isChinese = settings.l10n.isChinese
            var collectedSegments: [Segment] = []
            asr.onSegment = { [weak self] segment in
                var split = TranscriptSplitter.splitSentences(from: segment)
                Task { @MainActor in
                    guard let self else { return }
                    if voiceprintOn {
                        var shared: (id: String?, name: String?, role: String?)?
                        for idx in split.indices {
                            if split[idx].tempEmbedding != nil {
                                importTracker.resolve(
                                    segment: &split[idx],
                                    store: self.voiceprints,
                                    isChinese: isChinese
                                )
                                if let emb = split[idx].tempEmbedding {
                                    collectedEmbeddings[split[idx].id] = emb
                                    split[idx].tempEmbedding = nil
                                }
                                shared = (split[idx].speakerID, split[idx].speakerName, split[idx].speakerRole)
                            } else if let s = shared {
                                split[idx].speakerID = s.id
                                split[idx].speakerName = s.name
                                split[idx].speakerRole = s.role
                            }
                        }
                    }
                    collectedSegments.append(contentsOf: split)
                    if self.selectedRecordingID == recording.id {
                        self.selectedSegments = collectedSegments
                    }
                }
            }
            asr.onError = { [weak self] message in
                Task { @MainActor in
                    self?.lastError = message
                }
            }
            try asr.start(settings: settings)

            refreshLibrary()
            selectRecording(id: recording.id)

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
                let trackOutput = AVAssetReaderTrackOutput(
                    track: audioTrack,
                    outputSettings: outputSettings
                )
                trackOutput.alwaysCopiesSampleData = false
                guard reader.canAdd(trackOutput) else {
                    throw CaptureError.message("Cannot configure audio reader output")
                }
                reader.add(trackOutput)
                guard reader.startReading() else {
                    throw reader.error ?? CaptureError.message("Failed to start reading media")
                }

                let converter = PCM16Converter()
                var writer: M4AAudioWriter?
                var lastReportAt = Date.distantPast
                var processedFramesSinceYield: AVAudioFrameCount = 0

                while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                    try Task.checkCancellation()

                    if let pcmBuffer = Self.pcmBuffer(from: sampleBuffer) {
                        if !isPureM4A {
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
                            asr.feed(track: .system, pcm16: pcm16)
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

                if reader.status == .failed {
                    throw reader.error ?? CaptureError.message("Media decoding failed")
                }
                writer = nil
            }.value

            try Task.checkCancellation()

            await Task.detached(priority: .userInitiated) {
                asr.stop()
            }.value
            engine = nil
            // Allow final flushed segments delivered via main queue to settle.
            try? await Task.sleep(for: .milliseconds(150))

            var finished = recording
            finished.endedAt = recording.startedAt.addingTimeInterval(totalDuration)
            try store.save(recording: finished, segments: collectedSegments, in: directory)
            voiceprints.saveRecordingEmbeddings(collectedEmbeddings, in: directory)

            refreshLibrary()
            selectRecording(id: finished.id)
            runPostImportAutomation(for: finished, segments: collectedSegments, in: directory)

            isImportingMedia = false
            importProgress = 1
            importStatusText = ""
            importTask = nil
        } catch is CancellationError {
            if let engine {
                await Task.detached(priority: .utility) { engine.stop() }.value
            }
            if let createdDir {
                try? fm.removeItem(at: createdDir)
            }
            if let createdRecording, selectedRecordingID == createdRecording.id {
                selectRecording(id: nil)
            }
            refreshLibrary()
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
        } catch {
            if let engine {
                await Task.detached(priority: .utility) { engine.stop() }.value
            }
            if let createdDir {
                try? fm.removeItem(at: createdDir)
            }
            if let createdRecording, selectedRecordingID == createdRecording.id {
                selectRecording(id: nil)
            }
            refreshLibrary()
            lastError = "\(error)"
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
        }
    }

    private func runPostImportAutomation(
        for recording: Recording,
        segments: [Segment],
        in directory: URL
    ) {
        guard !segments.isEmpty, insightConfigured else { return }
        let client = LLMClient(settings: settings)
        let service = InsightService(client: client)
        let wantSummary = settings.autoSummaryOnStop
        let wantMinutes = settings.autoMinutesOnStop

        guard wantSummary || wantMinutes else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var current = recording
            if wantSummary,
               let result = try? await service.summarizeTitleAndDescription(
                   recording: current, segments: segments
               ),
               let summary = result.summary, !summary.isEmpty {
                current.summary = summary
                try? self.store.save(recording: current, segments: segments, in: directory)
                self.refreshLibrary()
            }
            if wantMinutes,
               let md = try? await service.generateMinutesMarkdown(
                   recording: current, segments: segments, existingMarkdown: "", isFinal: true
               ),
               !md.isEmpty {
                try? self.store.saveMinutesMarkdown(md, in: directory)
                if self.selectedRecordingID == current.id {
                    self.selectedMinutesMarkdown = md
                }
            }
        }
    }

    nonisolated private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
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

    nonisolated private static func formatMediaTime(_ seconds: Double) -> String {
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
