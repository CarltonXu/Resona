import AppKit
import Foundation

// MARK: - Smart Minutes (streaming + incremental planning)

extension IntelligenceStore {
    func noteScreenTextForMinutes(recording: Recording,
                                  segments: [Segment], directory: URL) {
        // Continuous watching can mint an entry every ~10s;
        // the deterministic screen-text section refreshes every
        // time, while a calm background incremental LLM pass runs
        // at most once every 90s when new speech has arrived.
        if isConfigured, settings.autoMinutesOnStop,
           segments.count >= 4,
           segments.count > lastMinutesSegmentCount,
           !state(for: .minutes).isRunning,
           Date().timeIntervalSince(lastScreenMinutesLLMAt) >= 90 {
            lastScreenMinutesLLMAt = Date()
            lastMinutesSegmentCount = segments.count
            lastMinutesUpdateAt = Date()
            runMinutes(recording: recording, segments: segments,
                       directory: directory, isFinal: false, live: true)
            return
        }
        let existing = liveMinutesMarkdown.isEmpty
            ? store.loadMinutesMarkdown(in: directory)
            : liveMinutesMarkdown
        let composed = MinutesSourceComposer.applying(
            source: recording.sourceContext ?? attachedSource,
            screenTexts: mergedScreenTexts(directory: directory),
            to: existing, isChinese: settings.l10n.isChinese)
        guard composed != existing else { return }
        liveMinutesMarkdown = composed
        try? store.saveMinutesMarkdown(composed, in: directory)
    }

    /// Live rolling minutes: first pass after >= 4 segments, then
    /// every >= 10 new segments and >= 45 s. Incremental passes append
    /// only new delta points without erasing/rewriting existing text;
    /// ending the session (`isFinal == true`) consolidates everything once.
    func maybeUpdateLiveMinutes(recording: Recording, segments: [Segment], directory: URL) {
        guard settings.autoMinutesOnStop, isConfigured,
              !state(for: .minutes).isRunning else { return }
        let newCount = segments.count - lastMinutesSegmentCount
        let elapsedSince = Date().timeIntervalSince(lastMinutesUpdateAt)
        let shouldTrigger = lastMinutesSegmentCount == 0
            ? newCount >= 4
            : (newCount >= 10 && elapsedSince >= 45)
        guard shouldTrigger else { return }
        lastMinutesSegmentCount = segments.count
        lastMinutesUpdateAt = Date()
        runMinutes(recording: recording, segments: segments,
                   directory: directory, isFinal: false, live: true)
    }

    /// Manual minutes generation for the live session or the
    /// selected recording (composition root resolves which).
    func generateMinutes(recording: Recording, segments: [Segment],
                         directory: URL, isFinal: Bool, live: Bool) {
        guard !state(for: .minutes).isRunning else { return }
        guard isConfigured else {
            transition(.minutes, .start)
            transition(.minutes, .fail(settings.l10n.t("error.aiNotConfigured")))
            return
        }
        runMinutes(recording: recording, segments: segments,
                   directory: directory, isFinal: isFinal, live: live,
                   manual: true)
    }

    func runMinutes(recording: Recording, segments: [Segment],
                    directory: URL, isFinal: Bool, live: Bool,
                    manual: Bool = false, generation: Int? = nil) {
        // Callers that enqueue after an await (post-session final)
        // must pass the generation captured at their entry, or a
        // late enqueue would adopt the new session's generation.
        let generation = generation ?? sessionGeneration
        let inputRevision = TranscriptRevision.fingerprint(segments)
        let identity = beginTaskRun(
            .minutes, recordingID: recording.id,
            inputRevision: inputRevision, generation: generation)
        let trackGenerating = !live || isFinal
        if trackGenerating {
            beginGenerating(recordingID: recording.id)
        }
        if isFinal || manual {
            activeTaskHandles[AITaskDescriptor.minutes.id]?.cancel()
        }
        let previous = minutesChain
        taskTargetRecordingID[AITaskDescriptor.minutes.id] = recording.id
        let task = Task { @MainActor [weak self] in
            defer {
                if trackGenerating {
                    self?.endGenerating(recordingID: recording.id)
                }
                if self?.isActiveTaskRun(identity) == true,
                   self?.taskTargetRecordingID[AITaskDescriptor.minutes.id] == recording.id {
                    self?.taskTargetRecordingID.removeValue(forKey: AITaskDescriptor.minutes.id)
                }
            }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            guard self.liveRecordingIDProvider() == recording.id
                    || self.library.recordings.contains(where: { $0.id == recording.id })
            else { return }
            await self.executeMinutes(
                recording: recording, segments: segments, directory: directory,
                isFinal: isFinal, live: live, manual: manual,
                generation: generation, inputRevision: inputRevision,
                identity: identity)
        }
        minutesChain = task
        activeTaskHandles[AITaskDescriptor.minutes.id] = task
    }

    private func executeMinutes(recording: Recording, segments: [Segment],
                                directory: URL, isFinal: Bool, live: Bool,
                                manual: Bool, generation: Int,
                                inputRevision: String,
                                identity: AITaskRunIdentity) async {
        guard acceptsTaskRun(
            identity, recordingID: recording.id,
            expectedRevision: inputRevision, generation: generation
        ) else { return }
        let existing = live ? liveMinutesMarkdown
            : store.loadMinutesMarkdown(in: directory)
        let sameSession = generation == sessionGeneration
        let source = recording.sourceContext
            ?? (sameSession ? attachedSource : nil)
        let texts = mergedScreenTexts(directory: directory)
        let cleanedTexts = OCRTextCleaner.deduped(texts)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let isChinese = settings.l10n.isChinese
        guard !segments.isEmpty || !cleanedTexts.isEmpty else {
            if manual {
                transition(.minutes, .start)
                transition(.minutes, .fail(
                    settings.l10n.t("minutes.noTranscript")))
            }
            return
        }
        let existingBody = MinutesSourceComposer.strippingManaged(from: existing)
        // Only reuse the locked live draft during active recording updates;
        // on stop (`isFinal == true`), consolidate the full meeting into one clean draft.
        let reuseSameSessionDraft = sameSession
            && !isFinal
            && (!manual || live)
            && !existingBody.isEmpty
        let plan = MinutesPlanner.plan(
            segments: segments,
            existingDraft: reuseSameSessionDraft ? existing : "",
            cursorID: reuseSameSessionDraft ? minutesCursorID : nil)
        guard plan.mode != .upToDate else {
            let recomposed = MinutesSourceComposer.applyingPrepared(
                source: source, cleanedScreenTexts: cleanedTexts, to: existing,
                isChinese: isChinese)
            if recomposed != existing {
                try? store.saveMinutesMarkdown(recomposed, in: directory)
                if live && sameSession {
                    liveMinutesMarkdown = recomposed
                }
                if isFinal || !live {
                    library.applyMinutes(recomposed, for: recording.id)
                }
                return
            }
            if isFinal {
                library.applyMinutes(
                    store.loadMinutesMarkdown(in: directory),
                    for: recording.id)
            }
            if manual {
                onError?(settings.l10n.t("minutes.upToDate"))
            }
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, $0) })
        let delta = plan.segmentIDs.compactMap { byID[$0] }
        var startedRunning = false
        if generation == sessionGeneration {
            transition(.minutes, .start)
            startedRunning = true
        }
        defer {
            if startedRunning && state(for: .minutes).isRunning && generation == sessionGeneration {
                transition(.minutes, .reset)
            }
        }

        let throttle = PartialStreamThrottle(interval: 0.1)
        let shouldStreamToLive = live && generation == sessionGeneration
        let shouldStreamToSelected = !live && library.selectedRecordingID == recording.id
        let existingArg = plan.mode == .incremental
            ? existingBody
            : ""
        let allowLivePartialStream = shouldStreamToLive || shouldStreamToSelected
        let onPartialHandler: (@Sendable (String) -> Void)?
        if allowLivePartialStream {
            let isIncremental = plan.mode == .incremental
            onPartialHandler = { [weak self] partial in
                let trimmedPartial = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedPartial.isEmpty else { return }
                if isIncremental && MinutesIncrementalComposer.isNoOpDelta(trimmedPartial) {
                    return
                }
                guard throttle.shouldEmit(partial) else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let bodyToShow = isIncremental
                        ? MinutesIncrementalComposer.mergeDelta(
                            existingBody: existingArg,
                            deltaMarkdown: partial,
                            isChinese: isChinese)
                        : partial
                    let composed = MinutesSourceComposer.applyingPrepared(
                        source: source, cleanedScreenTexts: cleanedTexts, to: bodyToShow,
                        isChinese: isChinese)
                    if shouldStreamToLive,
                       self.sessionGeneration == generation,
                       self.liveRecordingIDProvider() == nil
                        || self.liveRecordingIDProvider() == recording.id {
                        self.liveMinutesMarkdown = composed
                    } else if shouldStreamToSelected,
                              self.library.selectedRecordingID == recording.id {
                        self.library.applyMinutes(composed, for: recording.id)
                    }
                }
            }
        } else {
            onPartialHandler = nil
        }

        let backupMarkdown = existing
        do {
            let templateID = recording.minutesTemplate ?? settings.minutesTemplate
            let template = MinutesTemplate.from(templateID)
            let customTemplate = Self.resolveCustomTemplate(id: templateID)
            let focusPrompt = store.loadFocusPrompt(in: directory)
            let scratchpad = store.loadScratchpad(in: directory)
            let targetLanguage = SummaryLanguageOption.from(
                recording.summaryLanguage ?? settings.summaryLanguage
            )

            let formattedTranscript = InsightService.formatTranscriptForMinutes(segments)
            let allowedScreenTexts = settings.screenTextToLLMEnabled ? texts : []
            let extraScreenContext = allowedScreenTexts.map(\.text).joined(separator: "\n")
            let fp = MinutesTranslationCache.fingerprint(
                transcript: formattedTranscript,
                templateID: templateID,
                focusPrompt: focusPrompt,
                model: settings.translationModel,
                extraContext: extraScreenContext
            )

            let rawMD: String
            var updatedCache = store.loadMinutesCache(in: directory)

            if manual, plan.mode == .full,
               let cached = updatedCache,
               cached.sourceFingerprint == fp,
               !cached.baseMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if targetLanguage.rawValue == cached.baseLanguage {
                    rawMD = cached.baseMarkdown
                } else if let hit = cached.translations[targetLanguage.rawValue],
                          !hit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rawMD = hit
                } else if targetLanguage != .auto {
                    rawMD = try await insightService.translateMarkdown(
                        cached.baseMarkdown,
                        to: targetLanguage,
                        onPartial: onPartialHandler
                    )
                    updatedCache?.translations[targetLanguage.rawValue] = rawMD
                } else {
                    rawMD = cached.baseMarkdown
                }
            } else {
                rawMD = try await insightService.generateMinutesMarkdown(
                    recording: recording,
                    segments: delta,
                    existingMarkdown: existingArg,
                    isFinal: isFinal,
                    template: template,
                    customTemplate: customTemplate,
                    focusPrompt: focusPrompt,
                    summaryLanguage: targetLanguage,
                    scratchpad: scratchpad,
                    source: source,
                    screenTexts: allowedScreenTexts,
                    onPartial: onPartialHandler)
                if plan.mode == .full && (isFinal || !live) {
                    var fresh = MinutesTranslationCache(
                        sourceFingerprint: fp,
                        baseLanguage: targetLanguage.rawValue,
                        baseMarkdown: rawMD,
                        translations: [:]
                    )
                    if targetLanguage != .auto {
                        fresh.translations[targetLanguage.rawValue] = rawMD
                    }
                    updatedCache = fresh
                }
            }

            guard !rawMD.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CaptureError.message(settings.l10n.t("minutes.emptyReply"))
            }
            if plan.mode == .incremental && MinutesIncrementalComposer.isNoOpDelta(rawMD) {
                if live, generation == sessionGeneration,
                   liveRecordingIDProvider() == nil
                    || liveRecordingIDProvider() == recording.id {
                    minutesCursorID = plan.newCursorID
                }
                if generation == sessionGeneration {
                    transition(.minutes, .succeed)
                }
                activeTaskHandles.removeValue(forKey: AITaskDescriptor.minutes.id)
                return
            }
            let mergedBody = plan.mode == .incremental
                ? MinutesIncrementalComposer.mergeDelta(
                    existingBody: existingArg,
                    deltaMarkdown: rawMD,
                    isChinese: isChinese)
                : rawMD
            let md = MinutesSourceComposer.applyingPrepared(
                source: source, cleanedScreenTexts: cleanedTexts, to: mergedBody,
                isChinese: isChinese)
            guard liveRecordingIDProvider() == recording.id
                    || library.recordings.contains(where: { $0.id == recording.id })
            else {
                if generation == sessionGeneration {
                    transition(.minutes, .reset)
                }
                activeTaskHandles.removeValue(forKey: AITaskDescriptor.minutes.id)
                return
            }
            guard acceptsTaskRun(
                identity, recordingID: recording.id,
                expectedRevision: inputRevision, generation: generation
            ) else {
                activeTaskHandles.removeValue(forKey: AITaskDescriptor.minutes.id)
                return
            }
            if plan.mode == .full && !existingBody.isEmpty && (manual || isFinal) {
                store.appendMinutesRevision(
                    backupMarkdown,
                    templateID: templateID,
                    language: targetLanguage.rawValue,
                    note: manual ? "regenerate" : "final",
                    in: directory
                )
            }
            try store.saveMinutesMarkdown(md, in: directory)
            onMinutesSaved?(recording.id)
            if let updatedCache {
                store.saveMinutesCache(updatedCache, in: directory)
            }
            if live, generation == sessionGeneration,
               liveRecordingIDProvider() == nil
                || liveRecordingIDProvider() == recording.id {
                liveMinutesMarkdown = md
                minutesCursorID = plan.newCursorID
            }
            if isFinal || !live {
                library.applyMinutes(md, for: recording.id)
            }
            if generation == sessionGeneration {
                transition(.minutes, .succeed)
            }
        } catch is CancellationError {
            // Preserve prior minutes on cancellation instead of leaving streamed partials behind.
            if !backupMarkdown.isEmpty {
                try? store.saveMinutesMarkdown(backupMarkdown, in: directory)
                if shouldStreamToLive && sessionGeneration == generation {
                    liveMinutesMarkdown = backupMarkdown
                } else if shouldStreamToSelected && library.selectedRecordingID == recording.id {
                    library.applyMinutes(backupMarkdown, for: recording.id)
                }
            }
            if generation == sessionGeneration {
                transition(.minutes, .reset)
            }
        } catch {
            // Preserve prior minutes on failure / reasoning leak guard.
            if !backupMarkdown.isEmpty {
                try? store.saveMinutesMarkdown(backupMarkdown, in: directory)
                if shouldStreamToLive && sessionGeneration == generation {
                    liveMinutesMarkdown = backupMarkdown
                } else if shouldStreamToSelected && library.selectedRecordingID == recording.id {
                    library.applyMinutes(backupMarkdown, for: recording.id)
                }
            }
            if generation == sessionGeneration {
                transition(.minutes, .fail("\(error)"))
            }
        }
        activeTaskHandles.removeValue(forKey: AITaskDescriptor.minutes.id)
    }

    static func resolveCustomTemplate(id: String) -> CustomTemplateSpec? {
        let dir = DataStoragePaths.templatesURL()
        let (specs, _) = CustomTemplateStore.loadValidated(from: dir)
        return specs.first { $0.id == id }
    }

    func copyMinutes(_ markdown: String) {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }
}
