import Foundation

/// Cross-library global Q&A & lightweight memo text polish extension on `IntelligenceStore`.
extension IntelligenceStore {
    var libraryQAFileURL: URL {
        DataStoragePaths.currentRootURL.appendingPathComponent("library-qa.json")
    }

    func loadLibraryQAs() {
        guard let data = try? Data(contentsOf: libraryQAFileURL),
              let entries = try? RecordingStore.decoder().decode([QAEntry].self, from: data)
        else {
            libraryQAs = []
            return
        }
        libraryQAs = entries
    }

    func saveLibraryQAs(_ entries: [QAEntry]) {
        let encoder = RecordingStore.encoder()
        if let data = try? encoder.encode(Array(entries.prefix(50))) {
            try? data.write(to: libraryQAFileURL, options: .atomic)
        }
    }

    func polishMemoText(_ rawText: String) async throws -> String {
        try await fastInsightService.polishMemoText(rawText)
    }

    func askActiveQAScope() {
        if qaScopeAll {
            askLibraryQuestion()
        } else {
            askQuestion()
        }
    }

    func askLibraryQuestion() {
        guard !state(for: .questionAnswer).isRunning else { return }
        let question = qaQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        guard canRunCopilotWithCurrentMode else {
            transition(.questionAnswer, .start)
            transition(.questionAnswer, .fail(settings.l10n.t("qa.notConfigured")))
            return
        }

        transition(.questionAnswer, .start)
        streamingQAQuestion = question
        streamingQAAnswer = ""

        let store = self.store
        let scoredRecs = library.searchHistoryCandidates(for: question, limit: 24)
        let candidateMeta = scoredRecs.map {
            (recording: $0, directory: store.directory(for: $0))
        }
        let history = Array(libraryQAs.prefix(3).map { ($0.question, $0.answer) })
        let throttle = PartialStreamThrottle(interval: 0.08)
        let onPartialHandler: @Sendable (String) -> Void = { [weak self] partial in
            guard throttle.shouldEmit(partial) else { return }
            Task { @MainActor [weak self] in
                self?.streamingQAAnswer = partial
            }
        }

        launchTrackedTask(.questionAnswer) { [weak self] in
            guard let self else { return }
            do {
                let candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)] =
                    await Task.detached(priority: .userInitiated) {
                        candidateMeta.map { item in
                            (item.recording,
                             store.loadSegments(in: item.directory),
                             store.loadInsight(in: item.directory),
                             store.loadMinutesMarkdown(in: item.directory))
                        }
                    }.value
                try Task.checkCancellation()
                let result = try await self.executeAgentLibraryQA(
                    question: question,
                    candidates: candidates,
                    history: history,
                    onPartial: onPartialHandler
                )
                let entry = QAEntry(
                    question: question,
                    answer: result.answer,
                    createdAt: Date(),
                    model: result.modelLabel
                )
                self.libraryQAs.insert(entry, at: 0)
                self.saveLibraryQAs(self.libraryQAs)
                self.qaQuestion = ""
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .succeed)
            } catch is CancellationError {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .reset)
            } catch LibraryQAEmptyError.noLocalEvidence {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .fail(self.settings.l10n.t("qa.libraryEmpty")))
            } catch {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .fail("\(error)"))
            }
        }
    }
}
