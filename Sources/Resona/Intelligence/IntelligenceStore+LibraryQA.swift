import Foundation

/// Cross-library global Q&A & lightweight memo text polish extension on `IntelligenceStore`.
extension IntelligenceStore {
    private var libraryQAFileURL: URL {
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

    private func saveLibraryQAs(_ entries: [QAEntry]) {
        let encoder = RecordingStore.encoder()
        if let data = try? encoder.encode(Array(entries.prefix(50))) {
            try? data.write(to: libraryQAFileURL, options: .atomic)
        }
    }

    func polishMemoText(_ rawText: String) async throws -> String {
        try await insightService.polishMemoText(rawText)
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
        guard isConfigured else {
            transition(.questionAnswer, .start)
            transition(.questionAnswer, .fail(settings.l10n.t("qa.notConfigured")))
            return
        }

        transition(.questionAnswer, .start)
        streamingQAQuestion = question
        streamingQAAnswer = ""
        let model = llmModelNameForQA

        let candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)] =
            library.recordings.prefix(80).map { rec in
                let snap = library.snapshot(for: rec)
                return (snap.recording, snap.segments, snap.insight, snap.minutesMarkdown)
            }

        let chunks = LibrarySearchScorer.selectEvidence(question: question, candidates: candidates)
        guard !chunks.isEmpty else {
            streamingQAQuestion = nil
            streamingQAAnswer = nil
            transition(.questionAnswer, .fail(settings.l10n.t("qa.libraryEmpty")))
            return
        }

        final class QAThrottle: @unchecked Sendable {
            var lastPaintAt = Date.distantPast
        }
        let throttle = QAThrottle()
        let onPartialHandler: @Sendable (String) -> Void = { [weak self] partial in
            let now = Date()
            guard now.timeIntervalSince(throttle.lastPaintAt) >= 0.08 else { return }
            throttle.lastPaintAt = now
            Task { @MainActor [weak self] in
                self?.streamingQAAnswer = partial
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let answer = try await self.insightService.askAcrossLibrary(
                    question: question,
                    chunks: chunks,
                    onPartial: onPartialHandler
                )
                let entry = QAEntry(
                    question: question,
                    answer: answer,
                    createdAt: Date(),
                    model: model
                )
                self.libraryQAs.insert(entry, at: 0)
                self.saveLibraryQAs(self.libraryQAs)
                self.qaQuestion = ""
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .succeed)
            } catch {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .fail("\(error)"))
            }
        }
    }

    private var llmModelNameForQA: String {
        let model = settings.translationModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "LLM" : model
    }
}
