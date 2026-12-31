import AVFoundation
import Foundation

/// Offline re-transcription over a recording's saved audio track(s) (`.system` / `.mic`).
/// Preserves existing recording metadata, insights, Q&A, and minutes while refreshing
/// `segments.json` and voiceprint embeddings using the currently configured ASR engine,
/// model family, and glossary rules.
extension SessionStore {
    func retranscribeRecording(
        _ recording: Recording,
        overrides: ASRRunOverrides = ASRRunOverrides()
    ) {
        guard state == .idle, !isImportingMedia else {
            onError?(settings.l10n.t("retranscribe.busy"))
            return
        }
        setup.refreshEngineReady()
        guard setup.engineReady else {
            onError?(settings.l10n.t("error.engineNotReady"))
            return
        }
        let directory = store.directory(for: recording)
        let trackURLs: [(Track, URL)] = Track.allCases.compactMap { track in
            RecordingStore.audioFileURL(for: track, in: directory).map { (track, $0) }
        }
        guard !trackURLs.isEmpty else {
            onError?(settings.l10n.t("playback.noAudio"))
            return
        }

        onError?(nil)
        pendingImportQueue.removeAll()
        importQueueCount = 0
        activeOperationRecordingID = recording.id
        isImportingMedia = true
        importProgress = 0
        importMediaTitle = recording.title
        importStatusText = settings.l10n.t("retranscribe.preparing")

        importTask = Task { @MainActor [weak self] in
            await self?.performReTranscribe(
                recording: recording,
                directory: directory,
                trackURLs: trackURLs,
                overrides: overrides
            )
        }
    }

    private func performReTranscribe(
        recording: Recording,
        directory: URL,
        trackURLs: [(Track, URL)],
        overrides: ASRRunOverrides
    ) async {
        defer { activeOperationRecordingID = nil }
        var engine: ASREngine?
        var acceptsSegments = true

        do {
            let asr = try ASREngineFactory.make(
                settings: settings,
                batchMode: true,
                overrides: overrides
            )
            engine = asr

            var trackAssets: [(track: Track, asset: AVURLAsset, audioTrack: AVAssetTrack, duration: Double)] = []
            var totalDuration: Double = 0
            for (track, url) in trackURLs {
                let asset = AVURLAsset(url: url)
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                guard let audioTrack = audioTracks.first else { continue }
                let durTime = try await asset.load(.duration)
                let dur = max(CMTimeGetSeconds(durTime), 0)
                if dur >= 0.2 {
                    trackAssets.append((track, asset, audioTrack, dur))
                    totalDuration += dur
                }
            }
            guard !trackAssets.isEmpty, totalDuration > 0 else {
                throw CaptureError.message(settings.l10n.t("import.noAudioTrack"))
            }

            let isChinese = settings.l10n.isChinese
            let voiceprintOn = settings.voiceprintEnabled
            let reTracker = SessionSpeakerTracker.offlineSystemCalibration()
            var collectedSegments: [Segment] = []
            var collectedEmbeddings: [UUID: [Float]] = [:]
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
                            tracker: reTracker,
                            profiles: self.voiceprints.profiles,
                            isChinese: isChinese
                        )
                    }
                    Self.transientCleanedSegments(&split)
                    collectedSegments.append(contentsOf: split)
                }
            }
            asr.onError = { [weak self] message in
                Task { @MainActor in
                    guard let self, acceptsSegments, self.isImportingMedia else { return }
                    self.onError?(message)
                }
            }
            try asr.start(settings: settings)

            let onProgress: @MainActor @Sendable (Double, String) -> Void = { [weak self] pct, text in
                self?.importProgress = pct
                self?.importStatusText = text
            }

            var accumulatedDuration: Double = 0
            let totalLabel = Self.formatMediaTime(totalDuration)
            for item in trackAssets {
                let track = item.track
                let asset = item.asset
                let audioTrack = item.audioTrack
                let trackDur = item.duration
                let baseAccumulated = accumulatedDuration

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

                    let converter = PCM16Converter(alignToVADFrames: true)
                    var systemASRFeeder = OfflineSystemASRFeeder()
                    var lastReportAt = Date.distantPast
                    var processedFramesSinceYield: AVAudioFrameCount = 0

                    while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                        try Task.checkCancellation()
                        if let pcmBuffer = Self.pcmBuffer(from: sampleBuffer) {
                            if let pcm16 = converter.convert(pcmBuffer) {
                                if track == .system {
                                    for chunk in systemASRFeeder.process(pcm16) {
                                        asr.feed(track: track, pcm16: chunk)
                                    }
                                } else {
                                    asr.feed(track: track, pcm16: pcm16)
                                }
                            }
                            processedFramesSinceYield += pcmBuffer.frameLength
                            if processedFramesSinceYield >= 48000 * 3 {
                                processedFramesSinceYield = 0
                                asr.waitUntilIdle()
                                await Task.yield()
                            }
                        }

                        let now = Date()
                        if now.timeIntervalSince(lastReportAt) >= 0.2 {
                            lastReportAt = now
                            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                            let clampedPTS = min(max(pts.isFinite ? pts : 0, 0), trackDur)
                            let overall = min(baseAccumulated + clampedPTS, totalDuration)
                            let pct = min(max(overall / totalDuration, 0), 1)
                            let curLabel = Self.formatMediaTime(overall)
                            await onProgress(pct, "\(Int(pct * 100))% · \(curLabel) / \(totalLabel)")
                        }
                    }

                    if let remainder = converter.flushRemainder() {
                        if track == .system {
                            for chunk in systemASRFeeder.process(remainder) {
                                asr.feed(track: track, pcm16: chunk)
                            }
                        } else {
                            asr.feed(track: track, pcm16: remainder)
                        }
                    }
                    if track == .system {
                        for chunk in systemASRFeeder.flush() {
                            asr.feed(track: track, pcm16: chunk)
                        }
                        try Task.checkCancellation()
                        asr.waitUntilIdle()
                    }

                    if reader.status == .failed {
                        throw reader.error ?? CaptureError.message("Media decoding failed")
                    }
                }.value

                accumulatedDuration += trackDur
            }

            try Task.checkCancellation()

            let waitStart = Date()
            Task.detached(priority: .userInitiated) {
                asr.stop()
            }
            engine = nil
            while !SessionLifecycle.shouldFinishFinalizing(
                flushCompleted: callbackGate.snapshot.flushCompleted,
                inFlight: callbackGate.snapshot.inFlight,
                elapsed: Date().timeIntervalSince(waitStart),
                timeout: 4.0
            ) {
                try await Task.sleep(for: .milliseconds(20))
            }
            acceptsSegments = false
            try Task.checkCancellation()

            collectedSegments.sort { $0.start < $1.start }

            // Remove speaker echo on mic track if both system & mic exist.
            let hasSystem = collectedSegments.contains { $0.track == .system }
            let hasMic = collectedSegments.contains { $0.track == .mic }
            if hasSystem && hasMic {
                let sysSegs = collectedSegments.filter { $0.track == .system }
                let beforeEchoFilter = collectedSegments
                collectedSegments = collectedSegments.filter { seg in
                    guard seg.track == .mic else { return true }
                    return !CrossTrackEchoFilter.isEcho(mic: seg, reference: sysSegs)
                }
                for removed in beforeEchoFilter where !collectedSegments.contains(where: { $0.id == removed.id }) {
                    collectedEmbeddings[removed.id] = nil
                }
            }

            if voiceprintOn, !collectedSegments.isEmpty {
                collectedSegments = await Self.refinedSegments(
                    collectedSegments,
                    embeddings: collectedEmbeddings,
                    profiles: voiceprints.profiles,
                    isChinese: isChinese
                )
                try Task.checkCancellation()
            }
            let latestLockedSegments = store.loadSegments(in: directory).filter(\.speakerLocked)
            Self.restoreLockedSpeakerTags(from: latestLockedSegments, onto: &collectedSegments)

            let latestRecording = store.loadRecording(in: directory) ?? recording
            try store.save(recording: latestRecording, segments: collectedSegments, in: directory)
            let embeddingsSaved = voiceprints.saveRecordingEmbeddings(collectedEmbeddings, in: directory)
            if !embeddingsSaved {
                onError?(settings.l10n.t("voiceprint.saveEvidenceFailed"))
            }

            onReTranscribeFinished?(latestRecording, collectedSegments, directory)
            isImportingMedia = false
            importProgress = 1
            importStatusText = ""
            importTask = nil
        } catch is CancellationError {
            acceptsSegments = false
            if let engine {
                Task.detached(priority: .utility) { engine.stop() }
            }
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
        } catch {
            acceptsSegments = false
            if let engine {
                Task.detached(priority: .utility) { engine.stop() }
            }
            onError?("\(error)")
            isImportingMedia = false
            importProgress = 0
            importStatusText = ""
            importTask = nil
        }
    }

    private static func restoreLockedSpeakerTags(
        from lockedSegments: [Segment], onto segments: inout [Segment]
    ) {
        for locked in lockedSegments {
            let candidates = segments.indices.filter { index in
                let candidate = segments[index]
                guard candidate.track == locked.track else { return false }
                let overlap = max(0, min(candidate.end, locked.end) - max(candidate.start, locked.start))
                let candidateDuration = max(candidate.end - candidate.start, 0.001)
                guard overlap / candidateDuration > 0.5 else { return false }
                let conflictingLock = lockedSegments.contains { other in
                    guard other.id != locked.id,
                          other.track == candidate.track,
                          other.speakerID != locked.speakerID else { return false }
                    let otherOverlap = max(0, min(candidate.end, other.end) - max(candidate.start, other.start))
                    return otherOverlap / candidateDuration > 0.5
                }
                return !conflictingLock
            }
            for index in candidates {
                if segments[index].speakerLocked,
                   segments[index].speakerID != locked.speakerID {
                    continue
                }
                segments[index].speakerID = locked.speakerID
                segments[index].speakerName = locked.speakerName
                segments[index].speakerRole = locked.speakerRole
                segments[index].speakerLocked = true
            }
        }
    }
}
