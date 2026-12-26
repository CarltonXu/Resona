import AppKit
import Foundation

// MARK: - Smart Minutes (streaming + incremental planning)

extension IntelligenceStore {
    func noteScreenTextForMinutes(recording: Recording,
                                  segments: [Segment], directory: URL) {
        // Continuous watching can mint an entry every ~10s;
        // the deterministic screen-text section refreshes every
        // time, but an LLM minutes pass at most once a minute
        // from screen changes alone.
        if isConfigured, settings.autoMinutesOnStop, segments.count >= 4,
           Date().timeIntervalSince(lastScreenMinutesLLMAt) >= 60 {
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
    /// every >= 6 new segments and >= 25 s. Incremental — only the
    /// delta since the cursor is sent with the capped draft.
    func maybeUpdateLiveMinutes(recording: Recording, segments: [Segment], directory: URL) {
        guard settings.autoMinutesOnStop, isConfigured,
              !state(for: .minutes).isRunning else { return }
        let newCount = segments.count - lastMinutesSegmentCount
        let elapsedSince = Date().timeIntervalSince(lastMinutesUpdateAt)
        let shouldTrigger = lastMinutesSegmentCount == 0
            ? newCount >= 4
            : (newCount >= 6 && elapsedSince >= 25)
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
        let previous = minutesChain
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await self.executeMinutes(
                recording: recording, segments: segments, directory: directory,
                isFinal: isFinal, live: live, manual: manual,
                generation: generation)
        }
        minutesChain = task
        activeTaskHandles[AITaskDescriptor.minutes.id] = task
    }

    private func executeMinutes(recording: Recording, segments: [Segment],
                                directory: URL, isFinal: Bool, live: Bool,
                                manual: Bool, generation: Int) async {
        let existing = live ? liveMinutesMarkdown
            : store.loadMinutesMarkdown(in: directory)
        let sameSession = generation == sessionGeneration
        let source = recording.sourceContext
            ?? (sameSession ? attachedSource : nil)
        let texts = mergedScreenTexts(directory: directory)
        let cleanedTexts = OCRTextCleaner.deduped(texts)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let isChinese = settings.l10n.isChinese
        guard !segments.isEmpty else {
            if manual {
                transition(.minutes, .start)
                transition(.minutes, .fail(
                    settings.l10n.t("minutes.noTranscript")))
            }
            return
        }
        let reuseSameSessionDraft = sameSession
            && (!manual || live)
            && !MinutesSourceComposer.strippingManaged(from: existing).isEmpty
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
        if generation == sessionGeneration {
            transition(.minutes, .start)
        }

        let throttle = PartialStreamThrottle(interval: 0.1)
        let shouldStreamToLive = live && generation == sessionGeneration
        let shouldStreamToSelected = !live && library.selectedRecordingID == recording.id
        let existingArg = plan.mode == .incremental
            ? MinutesSourceComposer.strippingManaged(from: existing)
            : ""
        let allowedScreenTexts = settings.screenTextToLLMEnabled ? texts : []
        let onPartialHandler: (@Sendable (String) -> Void)?
        if shouldStreamToLive || shouldStreamToSelected {
            onPartialHandler = { [weak self] partial in
                guard throttle.shouldEmit(partial) else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let composed = MinutesSourceComposer.applyingPrepared(
                        source: source, cleanedScreenTexts: cleanedTexts, to: partial,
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

        do {
            let template = MinutesTemplate.from(settings.minutesTemplate)
            let scratchpad = store.loadScratchpad(in: directory)
            let rawMD = try await insightService.generateMinutesMarkdown(
                recording: recording,
                segments: delta,
                existingMarkdown: existingArg,
                isFinal: isFinal,
                template: template,
                scratchpad: scratchpad,
                source: source,
                screenTexts: allowedScreenTexts,
                onPartial: onPartialHandler)
            guard !rawMD.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CaptureError.message(settings.l10n.t("minutes.emptyReply"))
            }
            let md = MinutesSourceComposer.applyingPrepared(
                source: source, cleanedScreenTexts: cleanedTexts, to: rawMD,
                isChinese: isChinese)
            try store.saveMinutesMarkdown(md, in: directory)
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
            if generation == sessionGeneration {
                transition(.minutes, .reset)
            }
        } catch {
            if generation == sessionGeneration {
                transition(.minutes, .fail("\(error)"))
            }
        }
        activeTaskHandles.removeValue(forKey: AITaskDescriptor.minutes.id)
    }

    func copyMinutes(_ markdown: String) {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }
}
