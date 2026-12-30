import AppKit
import Combine
import Foundation

enum VideoWatchPhase: Equatable {
    case idle
    case watching
    case analyzing
    case completed(String)
    case failed(String)
}

/// Orchestrates attached-browser Video Watch Mode:
/// 1. Forces system-audio-only capture (no mic echo even over speakers).
/// 2. Optionally starts playback if the attached browser is silent.
/// 3. Captures diff-gated keyframes, runs Vision OCR + optional multimodal captioning.
/// 4. Detects post-video silence with a cancellable countdown.
/// 5. Generates an audio-visual fusion Markdown report and delivers a summary to Pet Chat.
@MainActor
final class VideoWatchCoordinator: ObservableObject {
    @Published private(set) var phase: VideoWatchPhase = .idle
    @Published private(set) var keyframesCount: Int = 0
    @Published private(set) var latestVisualNote: String?
    @Published private(set) var pageURL: String?
    @Published private(set) var targetWindowTitle: String = ""
    @Published private(set) var targetAppName: String = ""
    @Published private(set) var silenceCountdownSeconds: Int?
    @Published private(set) var statusMessage: String?
    private(set) var lastCompletedRecordingID: String?
    private(set) var lastCompletedContextKey: String?

    var isActive: Bool { phase == .watching || phase == .analyzing }

    private let settings: AppSettings
    private let session: SessionStore
    private let perception: PerceptionStore
    private let intelligence: IntelligenceStore
    private let library: LibraryStore
    private let store: RecordingStore

    private var watchTask: Task<Void, Never>?
    private var keyframeTasks: [Task<Void, Never>] = []
    private var activeWindowID: UInt32?
    private var startedRecordingID: String?
    private var activeContextKey: String = ""
    private var lastFrameSignature: [UInt8] = []
    private var lastCaptureOffset: Double?
    private var collectedKeyframes: [VideoKeyframeNote] = []
    private var visionSupported = true
    private var lastAudioActiveAt: Date?
    private var countdownDismissed = false
    private var silenceStreakSeconds = 0

    init(
        settings: AppSettings,
        session: SessionStore,
        perception: PerceptionStore,
        intelligence: IntelligenceStore,
        library: LibraryStore,
        store: RecordingStore
    ) {
        self.settings = settings
        self.session = session
        self.perception = perception
        self.intelligence = intelligence
        self.library = library
        self.store = store
    }

    func toggleVideoWatch() {
        if phase == .watching {
            Task { await stopAndAnalyze() }
        } else if phase != .analyzing {
            startVideoWatch(autoPlayIfSilent: true)
        }
    }

    func dismissCountdown() {
        countdownDismissed = true
        silenceCountdownSeconds = nil
        silenceStreakSeconds = 0
        lastAudioActiveAt = Date()
    }

    @discardableResult
    func startVideoWatch(autoPlayIfSilent: Bool = true) -> Bool {
        let l = settings.l10n
        guard !isActive else { return false }
        guard let attached = perception.attached,
              let windowID = perception.attachedWindowIDValue
        else {
            perception.showNotice(l.t("videoWatch.needAttach"))
            return false
        }
        guard !session.isImportingMedia,
              session.state == .idle || SessionPolicy.isError(session.state)
        else {
            perception.showNotice(l.t("videoWatch.sessionBusy"))
            return false
        }
        session.setup.refreshPermissions()
        session.setup.refreshEngineReady()
        guard session.setup.engineReady else {
            perception.showNotice(l.t("error.engineNotReady"))
            return false
        }

        if !perception.screenCaptureAuthorized {
            _ = perception.service.requestScreenCapture()
            perception.updatePermissionState()
        }

        let contextKey = "\(attached.appName)#\(windowID)"
        activeWindowID = windowID
        activeContextKey = contextKey
        targetAppName = attached.appName
        targetWindowTitle = attached.windowTitle
        pageURL = nil
        keyframesCount = 0
        latestVisualNote = nil
        lastFrameSignature = []
        lastCaptureOffset = nil
        collectedKeyframes = []
        visionSupported = true
        lastAudioActiveAt = Date()
        countdownDismissed = false
        silenceCountdownSeconds = nil
        silenceStreakSeconds = 0

        phase = .watching
        statusMessage = l.t("videoWatch.statusWatching")

        let initialTitle = attached.windowTitle.isEmpty
            ? "\(attached.appName) 视频分析"
            : attached.windowTitle
        guard session.start(
            kind: .meeting,
            trackOverride: CaptureTrackPlan(system: true, mic: false),
            customTitle: initialTitle,
            suppressAutoPostProcessing: true
        ) else {
            phase = .idle
            statusMessage = nil
            return false
        }
        startedRecordingID = session.currentRecording?.id

        let pid = perception.attachedPID
        let windowFrame = perception.attachedWindowFrame
        let bundleID = attached.bundleID
        let appName = attached.appName

        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            guard let self else { return }

            if let tab = await BrowserWatchService.readActiveTabInfo(
                bundleID: bundleID,
                appName: appName
            ) {
                guard self.phase == .watching else { return }
                if !tab.url.isEmpty { self.pageURL = tab.url }
                if !tab.title.isEmpty { self.targetWindowTitle = tab.title }
            }

            if autoPlayIfSilent,
               BrowserWatchTargetPolicy.isPlayableBrowser(bundleID: bundleID, appName: appName),
               let pid {
                try? await Task.sleep(for: .seconds(VideoKeyframePolicy.initialAutoPlaySilenceWaitSeconds))
                guard self.phase == .watching else { return }
                if self.session.meter.systemLevel < VideoSilenceStopPolicy.activeAudioLevelThreshold,
                   self.session.lastSystemActiveAt == nil {
                    _ = BrowserWatchService.triggerPlayIfAuthorized(
                        pid: pid,
                        windowFrame: windowFrame
                    )
                }
            }

            await self.captureKeyframeStep()

            while !Task.isCancelled && self.phase == .watching {
                try? await Task.sleep(for: .seconds(VideoKeyframePolicy.pollIntervalSeconds))
                guard !Task.isCancelled, self.phase == .watching else { break }

                // If the user stopped recording from the main window or overlay, finalize gracefully.
                if !self.session.isActive && !self.session.isFinalizing {
                    await self.stopAndAnalyze()
                    return
                }

                await self.captureKeyframeStep()
                self.updateSilenceCountdown()
                if let count = self.silenceCountdownSeconds, count <= 0 {
                    await self.stopAndAnalyze()
                    return
                }
            }
        }
        return true
    }

    func stopAndAnalyze() async {
        guard phase == .watching else { return }
        let l = settings.l10n
        let isChinese = l.isChinese
        watchTask?.cancel()
        watchTask = nil
        silenceCountdownSeconds = nil
        phase = .analyzing
        statusMessage = l.t("videoWatch.statusAnalyzing")

        let contextKey = activeContextKey
        let videoStreamRunID = intelligence.beginPetChatStream(contextKey: contextKey)
        let videoStepID = intelligence.startPetChatStep(
            kind: .video,
            title: isChinese ? "梳理观看音轨与关键画面" : "Synthesizing video transcript & keyframes",
            runID: videoStreamRunID
        )
        intelligence.updatePetChatStreaming(l.t("videoWatch.analyzingReply"), runID: videoStreamRunID, contextKey: contextKey)

        let drained = await session.stopAndWait()

        // Wait briefly for in-flight visual captioning calls to finish cleanly.
        let pendingTasks = keyframeTasks
        keyframeTasks.removeAll()
        if !pendingTasks.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for t in pendingTasks {
                    group.addTask { await t.value }
                }
                group.addTask { try? await Task.sleep(for: .seconds(3.5)) }
                _ = await group.next()
                group.cancelAll()
            }
        }

        let expectedRecID = startedRecordingID
        startedRecordingID = nil
        guard let drained,
              expectedRecID == nil || drained.recording.id == expectedRecID
        else {
            intelligence.completePetChatStep(id: videoStepID, status: .failed, runID: videoStreamRunID)
            intelligence.clearActivePetChatRun()
            let msg = l.t("videoWatch.noRecording")
            phase = .failed(msg)
            return
        }

        var recording = drained.recording
        let segments = drained.segments
        let directory = drained.directory
        let finalKeyframes = collectedKeyframes.sorted { $0.offsetSeconds < $1.offsetSeconds }
        if !finalKeyframes.isEmpty {
            try? store.saveVideoKeyframes(finalKeyframes, in: directory)
        }

        let effectiveTitle = targetWindowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? recording.title : targetWindowTitle

        guard !segments.isEmpty || !finalKeyframes.isEmpty else {
            intelligence.completePetChatStep(id: videoStepID, status: .failed, runID: videoStreamRunID)
            let msg = l.t("videoWatch.emptyCapture")
            intelligence.appendPetChatAssistantMessage(msg, contextKey: contextKey, runID: videoStreamRunID)
            phase = .failed(msg)
            return
        }

        guard intelligence.isConfigured else {
            intelligence.completePetChatStep(id: videoStepID, status: .done, runID: videoStreamRunID)
            let fallbackText = Self.fallbackOfflineSummary(
                title: effectiveTitle,
                pageURL: pageURL,
                segments: segments,
                keyframes: finalKeyframes,
                isChinese: isChinese
            )
            let composed = MinutesSourceComposer.applying(
                source: recording.sourceContext,
                screenTexts: store.loadScreenTexts(in: directory),
                to: fallbackText,
                isChinese: isChinese
            )
            try? store.saveMinutesMarkdown(composed, in: directory)
            library.applyMinutes(composed, for: recording.id)
            lastCompletedRecordingID = recording.id
            lastCompletedContextKey = contextKey
            intelligence.appendPetChatAssistantMessage(fallbackText, contextKey: contextKey, runID: videoStreamRunID)
            phase = .completed(effectiveTitle)
            perception.showNotice(l.t("videoWatch.completedNotice"))
            return
        }

        do {
            let service = InsightService(client: LLMClient(settings: settings))
            let rawMarkdown = try await service.generateVideoAnalysisMarkdown(
                title: effectiveTitle,
                appName: targetAppName,
                pageURL: pageURL,
                segments: segments,
                keyframes: finalKeyframes,
                isChinese: isChinese,
                onPartial: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.intelligence.liveMinutesMarkdown = partial
                        self.intelligence.updatePetChatStreaming(partial, runID: videoStreamRunID, contextKey: contextKey)
                    }
                }
            )

            let linked = TimestampCitationPolicy.linkifyTimestamps(in: rawMarkdown)
            let composedMinutes = MinutesSourceComposer.applying(
                source: recording.sourceContext,
                screenTexts: store.loadScreenTexts(in: directory),
                to: linked,
                isChinese: isChinese
            )
            try? store.saveMinutesMarkdown(composedMinutes, in: directory)
            intelligence.liveMinutesMarkdown = composedMinutes
            library.applyMinutes(composedMinutes, for: recording.id)

            recording.title = String(effectiveTitle.prefix(48))
            if let tldr = Self.extractTLDR(from: rawMarkdown) {
                recording.summary = tldr
            }
            try? store.saveMetadataOnly(recording: recording, in: directory)
            library.upsertRecord(recording, segments: segments)
            library.select(id: recording.id)
            lastCompletedRecordingID = recording.id
            lastCompletedContextKey = contextKey

            let chatDigest = Self.buildPetChatSummary(
                title: recording.title,
                keyframesCount: finalKeyframes.count,
                segmentCount: segments.count,
                analysisMarkdown: rawMarkdown,
                isChinese: isChinese
            )
            intelligence.completePetChatStep(id: videoStepID, status: .done, runID: videoStreamRunID)
            intelligence.appendPetChatAssistantMessage(chatDigest, contextKey: contextKey, runID: videoStreamRunID)
            phase = .completed(recording.title)
            statusMessage = l.t("videoWatch.completedNotice")
            perception.showNotice(l.t("videoWatch.completedNotice"))
        } catch {
            intelligence.completePetChatStep(id: videoStepID, status: .failed, detail: error.localizedDescription, runID: videoStreamRunID)
            let msg = l.tf("videoWatch.analysisFailed", "\(error)")
            intelligence.appendPetChatErrorMessage(msg, contextKey: contextKey, runID: videoStreamRunID)
            phase = .failed(msg)
        }
    }

    func resetPhaseIfDone() {
        switch phase {
        case .completed, .failed:
            phase = .idle
            statusMessage = nil
        case .idle, .watching, .analyzing:
            break
        }
    }

    // MARK: - Private helpers

    private func captureKeyframeStep() async {
        guard phase == .watching,
              let windowID = activeWindowID,
              perception.isAttached,
              perception.attachedWindowIDValue == windowID,
              !perception.attachedOffSpace,
              perception.screenCaptureAuthorized,
              let directory = session.currentDirectory
        else { return }

        guard let frame = try? await perception.service.captureWindowFrame(
            windowID: windowID,
            maxWidth: 1280
        ) else { return }

        let sig = WindowAttachService.frameSignature(of: frame)
        let changed = FrameDiffPolicy.isChanged(previous: lastFrameSignature, next: sig)
        let offset = session.meter.elapsed
        guard VideoKeyframePolicy.shouldCaptureKeyframe(
            lastCaptureOffset: lastCaptureOffset,
            currentOffset: offset,
            existingCount: collectedKeyframes.count,
            frameChanged: changed
        ) else { return }

        lastFrameSignature = sig
        lastCaptureOffset = offset

        let lines = (try? await perception.service.recognizeScreenText(in: frame)) ?? []
        let ocrText = OCRTextCleaner.clean(lines: lines)
        let index = collectedKeyframes.count + 1
        let filename = String(format: "kf-%03d.jpg", index)
        let jpegData = BrowserWatchService.encodeJPEG(from: frame, maxDimension: 1024, quality: 0.72)
        if let jpegData {
            try? store.saveVideoKeyframeImageData(jpegData, filename: filename, in: directory)
        }

        let title = targetWindowTitle.isEmpty ? (perception.attached?.windowTitle ?? targetAppName) : targetWindowTitle
        let note = VideoKeyframeNote(
            offsetSeconds: offset,
            capturedAt: Date(),
            appName: targetAppName,
            windowTitle: title,
            pageURL: pageURL,
            ocrText: ocrText,
            visualCaption: nil,
            imageFilename: jpegData != nil ? filename : nil
        )
        collectedKeyframes.append(note)
        keyframesCount = collectedKeyframes.count
        if !ocrText.isEmpty {
            latestVisualNote = ContinuousWatchPolicy.summary(of: ocrText)
            let screenEntry = ScreenTextEntry(
                capturedAt: Date(),
                appName: targetAppName,
                windowTitle: title,
                text: ocrText
            )
            _ = intelligence.appendScreenText(screenEntry, directory: directory)
        }
        try? store.saveVideoKeyframes(collectedKeyframes, in: directory)

        if let jpegData, visionSupported, intelligence.isConfigured, settings.screenTextToLLMEnabled {
            let noteID = note.id
            let isChinese = settings.l10n.isChinese
            let settingsRef = settings
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                let fast = InsightService(client: LLMClient.fastTask(settings: settingsRef))
                do {
                    if let caption = try await fast.describeVideoKeyframe(
                        imageData: jpegData,
                        ocrText: ocrText,
                        windowTitle: title,
                        isChinese: isChinese
                    ) {
                        if let idx = self.collectedKeyframes.firstIndex(where: { $0.id == noteID }) {
                            self.collectedKeyframes[idx].visualCaption = caption
                            self.latestVisualNote = caption
                            if let dir = self.session.currentDirectory {
                                try? self.store.saveVideoKeyframes(self.collectedKeyframes, in: dir)
                            }
                        }
                    }
                } catch {
                    self.visionSupported = false
                }
            }
            keyframeTasks.append(task)
        }
    }

    private func updateSilenceCountdown() {
        let now = Date()
        if session.meter.systemLevel >= VideoSilenceStopPolicy.activeAudioLevelThreshold {
            lastAudioActiveAt = now
            silenceCountdownSeconds = nil
            silenceStreakSeconds = 0
            countdownDismissed = false
            return
        }
        let silentFor = lastAudioActiveAt.map { now.timeIntervalSince($0) } ?? 0
        guard VideoSilenceStopPolicy.shouldEnterCountdown(
            isWatching: phase == .watching,
            hasTranscriptContent: !session.segments.isEmpty,
            continuousSilenceSeconds: silentFor,
            countdownDismissed: countdownDismissed
        ) else {
            silenceCountdownSeconds = nil
            return
        }
        if let current = silenceCountdownSeconds {
            silenceCountdownSeconds = max(0, current - Int(VideoKeyframePolicy.pollIntervalSeconds.rounded()))
        } else {
            silenceCountdownSeconds = VideoSilenceStopPolicy.countdownDurationSeconds
        }
    }

    private static func extractTLDR(from markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
        let quotes = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix(">") }
            .map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !quotes.isEmpty else { return nil }
        return String(quotes.joined(separator: " ").prefix(220))
    }

    private static func buildPetChatSummary(
        title: String,
        keyframesCount: Int,
        segmentCount: Int,
        analysisMarkdown: String,
        isChinese: Bool
    ) -> String {
        let header = isChinese
            ? "✅ **视频分析完成：《\(title)》**\n（采集关键画面 \(keyframesCount) 帧 · 语音片段 \(segmentCount) 条，完整报告已保存至智能纪要）\n\n"
            : "✅ **Video Analysis Ready: \(title)**\n(\(keyframesCount) keyframes · \(segmentCount) transcript segments saved to Smart Minutes)\n\n"
        let trimmed = analysisMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        return header + trimmed
    }

    private static func fallbackOfflineSummary(
        title: String,
        pageURL: String?,
        segments: [Segment],
        keyframes: [VideoKeyframeNote],
        isChinese: Bool
    ) -> String {
        var out = isChinese
            ? "## 视频录制记录：《\(title)》\n"
            : "## Video Capture: \(title)\n"
        if let pageURL, !pageURL.isEmpty {
            out += isChinese ? "\n来源链接：\(pageURL)\n" : "\nURL: \(pageURL)\n"
        }
        let timeline = VideoAnalysisComposer.formatKeyframeTimeline(keyframes, isChinese: isChinese)
        if !timeline.isEmpty {
            out += (isChinese ? "\n### 关键画面摘要\n" : "\n### Keyframes\n") + timeline + "\n"
        }
        let transcript = InsightService.formatTranscript(segments)
        if !transcript.isEmpty {
            out += (isChinese ? "\n### 逐字稿\n" : "\n### Transcript\n") + transcript
        }
        return out
    }
}
