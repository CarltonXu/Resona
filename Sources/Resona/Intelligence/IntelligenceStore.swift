import AppKit
import Combine
import Foundation

/// Intelligence store (blueprint §2.4/§2.5, §5.3 slice 4).
///
/// Sole owner of intelligence state: per-task run/error state
/// (insight / QA / minutes / digest / Copilot / batch translation,
/// plus AI + connector connection tests), the live minutes draft and
/// its incremental cursor, live sprouts, Copilot input, and the
/// bounded live-translation queue. Views observe this store directly;
/// `AppState` (composition root) only holds it, feeds it session
/// facts, and triggers post-session automation.
///
/// Record access goes through the library seam only:
/// `library.snapshot(for:)` to read, `library.apply*` to write
/// artifacts back (selection-guarded there). The one exception is
/// sprout persistence into a still-live recording folder, whose
/// directory the composition root resolves via
/// `liveDirectoryProvider`.
///
/// Failure isolation: the LLM being unconfigured/slow/down, or a
/// connector failing, surfaces in the owning card and never blocks
/// capture or transcription.
@MainActor
final class IntelligenceStore: ObservableObject {
    // Task states (registry ids in `AITaskRegistry`).
    @Published private(set) var taskStates: [String: AITaskState] = [:]
    @Published var qaQuestion: String = ""
    @Published var streamingQAQuestion: String?
    @Published var streamingQAAnswer: String?
    @Published var liveMinutesMarkdown: String = ""
    @Published var digestStatus: String?
    @Published var digestSavedURL: URL?
    @Published var digestFiles: [URL] = []
    @Published var activeDigestTitle: String = ""
    @Published var activeDigestMarkdown: String = ""
    @Published var showDigestSheet: Bool = false
    var taskTargetRecordingID: [String: String] = [:]
    private var autoPostTasks: [String: Task<Void, Never>] = [:]
    @Published var liveSprouts: [LiveSproutItem] = []
    @Published var copilotInput: String = ""
    /// "问问它" chat stream beside the pet (transient; answers
    /// also persist as Q&A via receiveSprout). The context key
    /// is the attached window's label — a different window
    /// starts a fresh conversation.
    @Published private(set) var petChatMessages: [PetChatMessage] = []
    @Published var streamingPetChatAnswer: String?
    @Published private(set) var livePetChatSteps: [PetChatStep] = []
    @Published private(set) var petChatRunStartedAt: Date?
    @Published var streamingCopilotAnswer: String?
    private(set) var activePetChatRunID: UUID?
    private var activePetChatRunIdentity: AITaskRunIdentity?
    private(set) var petChatContextKey: String?
    private var petChatHistories: [String: [PetChatMessage]] = [:]
    private var loadedPetChatHistoryURL: URL?
    /// Chat panel open: suppresses the duplicate sprout bubble
    /// (the answer is already in the chat stream).
    @Published var petChatOpen = false
    /// Attached-window binding mirrored from PerceptionStore via
    /// the composition root (blueprint §2.9): minutes/insight
    /// context only; the recording's own sourceContext wins.
    @Published private(set) var attachedSource: AttachedWindowContext?
    /// This session's OCR screen-text entries (deduped).
    @Published private(set) var screenTexts: [ScreenTextEntry] = []
    /// Latest Scout/connector failure notice, shown in the sprout
    /// panel. Deduped: the same notice is not re-published.
    @Published var scoutFailureNotice: String?
    /// Latest reply-sprout suggestion for the pet bubble
    /// (copy or draft-fill into the attached window; never auto-sent).
    /// Cleared on dismiss/copy/detach/conversation moving on.
    @Published private(set) var replySuggestion: ReplySuggestion?
    /// Which alternative was copied last (bubble feedback).
    @Published private(set) var replyCopiedText: String?
    /// Which suggestion was draft-filled last (bubble feedback).
    @Published private(set) var replyFilledText: String?
    @Published var batchTranslateProgress: Double = 0
    @Published var batchProofreadProgress: Double = 0
    /// Recording IDs currently running background AI generation (title,
    /// summary, final minutes, proofread, batch translation) so sidebar rows
    /// can show an animated processing indicator.
    @Published private(set) var generatingRecordingIDs: Set<String> = []
    private var generatingCounts: [String: Int] = [:]
    @Published var aiTestRunning: Bool = false
    @Published var aiTestSuccess: Bool?
    @Published var aiTestMessage: String = ""
    @Published var connectorTestResults: [String: (ok: Bool, message: String)] = [:]
    @Published var qaScopeAll: Bool = false
    @Published var libraryQAs: [QAEntry] = []

    let settings: AppSettings
    let library: LibraryStore
    let store: RecordingStore
    let eventBus: ResonaEventBus
    private let llm: LLMChatClient
    private let translationService: TranslationService
    let insightService: InsightService
    let fastInsightService: InsightService
    let agentHub = AgentHubStore()
    var activeTaskHandles: [String: Task<Void, Never>] = [:]
    private var writebackGate = AIWritebackGate()
    private let connectors = ConnectorRegistry()
    private var scout: ProactiveScoutTentacle?
    let agentService: IntelligenceAgentService?
    let dataRootURL: URL?
    var scoutForAgent: ProactiveScoutTentacle? { scout }

    /// Composition-root hooks.
    var onError: ((String) -> Void)?
    /// Pet-voice hook: a 问问它 answer landed (spoken reply +
    /// bubble sync live in PetVoiceStore, wired by AppState).
    var onPetChatAnswer: ((String) -> Void)?
    var onPetChatFailed: ((String) -> Void)?
    /// Resolve a live (not yet library-listed) recording's folder.
    var liveDirectoryProvider: ((String) -> URL?)?
    /// Session facts for the Scout's narrow context.
    var sessionIsMeeting: () -> Bool = { false }
    var liveSegmentsProvider: () -> [Segment] = { [] }
    /// Id of the currently-live recording, nil between sessions.
    /// Sprouts from a previous session must not land in the new
    /// session's panel (they still persist to their own recording).
    var liveRecordingIDProvider: () -> String? = { nil }
    /// Known speaker names & glossary terms used to anchor transcript proofreading.
    var speakerNamesProvider: () -> [String] = { [] }
    var glossaryRightTermsProvider: () -> [String] = { [] }
    var onProofreadFinished: ((Int, Int) -> Void)?
    var onTranscriptMutated: ((String) -> Void)?
    var onMinutesSaved: ((String) -> Void)?

    // Live minutes incremental state.
    var minutesCursorID: UUID?
    /// Serializes minutes passes: a final pass queues behind an
    /// in-flight live pass instead of racing it for the same file
    /// and cursor. Plan/cursor are computed when the pass runs.
    var minutesChain: Task<Void, Never>?
    /// Bumped per session; late live-minutes results from a previous
    /// session never paint the new session's draft.
    var sessionGeneration = 0
    var lastMinutesSegmentCount = 0
    var lastMinutesUpdateAt: Date = .distantPast
    var lastScreenMinutesLLMAt: Date = .distantPast

    // Reply-sprout trigger state (ReplySproutPolicy decides;
    // this store owns timers and the LLM call).
    var replyHasBaseline = false
    var replyPendingSince: Date?
    var replyPendingEntry: ScreenTextEntry?
    var replyPendingRecordingID: String?
    var replyTimerTask: Task<Void, Never>?
    var replyTimerToken = 0
    /// In-flight generation, cancellable: a newer candidate,
    /// detach, pause or gate-off must kill it, and its result
    /// is identity-checked before publishing regardless.
    var replyGenerationTask: Task<Void, Never>?
    var replyGenerationToken = 0
    /// Cooldown / negative-cooldown horizon (per attachment;
    /// cleared on rebind). Dismiss snooze is the user's
    /// preference and survives rebinds.
    var replyCooldownUntil: Date?
    var replySnoozedUntil: Date?

    func setReplySuggestion(_ suggestion: ReplySuggestion?, copiedText: String?) {
        replySuggestion = suggestion
        replyCopiedText = copiedText
        if suggestion == nil {
            replyFilledText = nil
        }
    }

    func setReplyCopiedText(_ copiedText: String?) {
        replyCopiedText = copiedText
    }

    func setReplyFilledText(_ filledText: String?) {
        replyFilledText = filledText
    }
    /// Composition-root fact: attached + continuous watching
    /// on + not paused. Pause/continuous-off also actively
    /// interrupt via replyWatchingInterrupted().
    var replyWatchingAllowed: () -> Bool = { true }

    // Live translation queue.
    private var translationQueue = TranslationQueuePolicy()
    private var translationJobs: [UUID: TranslationJob] = [:]
    private var translationGeneration = 0

    func beginGenerating(recordingID: String) {
        let next = (generatingCounts[recordingID] ?? 0) + 1
        generatingCounts[recordingID] = next
        if next == 1 {
            generatingRecordingIDs.insert(recordingID)
        }
    }

    func endGenerating(recordingID: String) {
        guard let cur = generatingCounts[recordingID] else { return }
        if cur <= 1 {
            generatingCounts.removeValue(forKey: recordingID)
            generatingRecordingIDs.remove(recordingID)
        } else {
            generatingCounts[recordingID] = cur - 1
        }
    }

    func isGenerating(recordingID: String) -> Bool {
        generatingRecordingIDs.contains(recordingID)
    }

    private struct TranslationJob {
        let segment: Segment
        let context: [Segment]
        let targetLanguage: String
        let generation: Int
        let apply: (String?, String?) -> Void
    }

    init(settings: AppSettings, library: LibraryStore,
         store: RecordingStore, eventBus: ResonaEventBus,
         llmClient: LLMChatClient? = nil,
         fastLLMClient: LLMChatClient? = nil,
         agentService: IntelligenceAgentService? = nil,
         dataRootURL: URL? = nil) {
        self.settings = settings
        self.library = library
        self.store = store
        self.eventBus = eventBus
        let primaryClient = llmClient ?? LLMClient(settings: settings)
        let fastClient = fastLLMClient ?? LLMClient.fastTask(settings: settings)
        self.llm = primaryClient
        self.translationService = TranslationService(client: fastClient)
        self.insightService = InsightService(client: llm)
        self.fastInsightService = InsightService(client: fastClient)
        self.agentService = agentService
        self.dataRootURL = dataRootURL
        let scout = ProactiveScoutTentacle(context: ScoutContext(
            isEnabled: { [weak self] in self?.settings.proactiveScoutEnabled ?? false },
            isConfigured: { [weak self] in self?.isConfigured ?? false },
            isMeeting: { [weak self] in self?.sessionIsMeeting() ?? false },
            recentSegments: { [weak self] in self?.liveSegmentsProvider() ?? [] },
            screenContext: { [weak self] in self?.scoutScreenContext() ?? "" },
            search: { [weak self] query, recordingID, limit in
                guard let self else { return ConnectorSearchReport() }
                return await self.searchConnectors(
                    query: query, currentRecordingID: recordingID,
                    perSourceLimit: limit, includeAutoScoutSkills: true)
            },
            makeClient: { [weak self] in
                // Use lightweight fast-task tier when configured for Scout.
                LLMClient.fastTask(settings: self?.settings ?? AppSettings())
            },
            failureNote: { [weak self] report in self?.failureNote(for: report) },
            onSprout: { [weak self] item, recordingID in
                self?.receiveSprout(item, recordingID: recordingID)
            },
            onFailure: { [weak self] message in
                self?.noteScoutFailure(message)
            }
        ))
        self.scout = scout
        eventBus.register(scout)
    }

    var isConfigured: Bool { llm.isConfigured }
    var modelName: String { llm.modelName }
    var currentModelName: String { llm.modelName }

    // MARK: - Task state helpers

    func beginTaskRun(
        _ task: AITaskDescriptor,
        recordingID: String? = nil,
        inputRevision: String? = nil,
        generation: Int? = nil,
        runID: UUID? = nil
    ) -> AITaskRunIdentity {
        writebackGate.begin(
            taskID: task.id,
            recordingID: recordingID,
            inputRevision: inputRevision,
            generation: generation ?? sessionGeneration,
            runID: runID ?? UUID()
        )
    }

    func isActiveTaskRun(_ identity: AITaskRunIdentity) -> Bool {
        writebackGate.accepts(
            identity,
            currentInputRevision: identity.inputRevision,
            currentGeneration: identity.generation,
            currentRecordingID: identity.recordingID
        )
    }

    func currentTranscriptRevision(for recordingID: String) -> String? {
        if liveRecordingIDProvider() == recordingID {
            return TranscriptRevision.fingerprint(liveSegmentsProvider())
        }
        guard let recording = library.recordings.first(where: { $0.id == recordingID }) else {
            return nil
        }
        return TranscriptRevision.fingerprint(library.snapshot(for: recording).segments)
    }

    func acceptsTaskRun(
        _ identity: AITaskRunIdentity,
        recordingID: String,
        expectedRevision: String? = nil,
        generation: Int? = nil
    ) -> Bool {
        let currentRevision = currentTranscriptRevision(for: recordingID)
        if let expectedRevision, currentRevision != expectedRevision {
            return false
        }
        return writebackGate.accepts(
            identity,
            currentInputRevision: currentRevision,
            currentGeneration: generation ?? sessionGeneration,
            currentRecordingID: recordingID
        )
    }

    func acceptsWriteback(
        _ identity: AITaskRunIdentity,
        currentInputRevision: String? = nil,
        currentRecordingID: String? = nil,
        currentGeneration: Int? = nil
    ) -> Bool {
        writebackGate.accepts(
            identity,
            currentInputRevision: currentInputRevision,
            currentGeneration: currentGeneration ?? sessionGeneration,
            currentRecordingID: currentRecordingID
        )
    }

    func acceptsAgentWriteback(_ identity: AITaskRunIdentity) -> Bool {
        if let recordingID = identity.recordingID {
            return acceptsTaskRun(
                identity,
                recordingID: recordingID,
                expectedRevision: identity.inputRevision,
                generation: identity.generation
            )
        }
        return acceptsWriteback(
            identity,
            currentInputRevision: identity.inputRevision,
            currentRecordingID: nil,
            currentGeneration: identity.generation
        )
    }

    func state(for task: AITaskDescriptor) -> AITaskState {
        taskStates[task.id] ?? .idle
    }

    func transition(_ task: AITaskDescriptor, _ event: AITaskState.Event) {
        taskStates[task.id] = state(for: task).applying(event)
    }

    /// Track an AI background task by descriptor id so any running insight/QA/
    /// minutes/digest/copilot/petChat/translation job can be cancelled cleanly.
    func launchTrackedTask(
        _ task: AITaskDescriptor,
        recordingID: String? = nil,
        operation: @escaping @MainActor () async -> Void
    ) {
        activeTaskHandles[task.id]?.cancel()
        let identity = beginTaskRun(task, recordingID: recordingID)
        if let recordingID {
            taskTargetRecordingID[task.id] = recordingID
        } else {
            taskTargetRecordingID.removeValue(forKey: task.id)
        }
        let handle = Task { @MainActor [weak self] in
            await operation()
            guard let self, self.isActiveTaskRun(identity) else { return }
            self.activeTaskHandles.removeValue(forKey: task.id)
            self.taskTargetRecordingID.removeValue(forKey: task.id)
        }
        activeTaskHandles[task.id] = handle
    }

    func launchTrackedTaskWithIdentity(
        _ task: AITaskDescriptor,
        recordingID: String? = nil,
        inputRevision: String? = nil,
        generation: Int? = nil,
        runID: UUID? = nil,
        operation: @escaping @MainActor (AITaskRunIdentity) async -> Void
    ) {
        activeTaskHandles[task.id]?.cancel()
        let identity = beginTaskRun(
            task, recordingID: recordingID, inputRevision: inputRevision,
            generation: generation, runID: runID)
        if let recordingID {
            taskTargetRecordingID[task.id] = recordingID
        } else {
            taskTargetRecordingID.removeValue(forKey: task.id)
        }
        let handle = Task { @MainActor [weak self] in
            await operation(identity)
            guard let self, self.isActiveTaskRun(identity) else { return }
            self.activeTaskHandles.removeValue(forKey: task.id)
            self.taskTargetRecordingID.removeValue(forKey: task.id)
        }
        activeTaskHandles[task.id] = handle
    }

    func cancelTasks(forRecordingID recordingID: String) {
        autoPostTasks[recordingID]?.cancel()
        autoPostTasks.removeValue(forKey: recordingID)
        let perRecordingTasks: [AITaskDescriptor] = [
            .insight, .minutes, .questionAnswer, .batchTranslation, .batchProofread,
        ]
        for task in perRecordingTasks where taskTargetRecordingID[task.id] == recordingID {
            cancelTask(task)
        }
        if generatingCounts[recordingID] != nil {
            generatingCounts.removeValue(forKey: recordingID)
            generatingRecordingIDs.remove(recordingID)
        }
    }

    /// Cancel an active AI task and restore its UI state back to idle.
    func cancelTask(_ task: AITaskDescriptor) {
        writebackGate.invalidate(taskID: task.id)
        activeTaskHandles.removeValue(forKey: task.id)?.cancel()
        if task == .minutes {
            minutesChain?.cancel()
            minutesChain = nil
        } else if task == .questionAnswer {
            streamingQAQuestion = nil
            streamingQAAnswer = nil
        } else if task == .petChat {
            clearActivePetChatRun()
        } else if task == .copilot {
            streamingCopilotAnswer = nil
        }
        if state(for: task).isRunning {
            transition(task, .reset)
        }
    }

    /// Clear per-selection task errors when the library selection
    /// moves (composition root forwards the library callback).
    func selectionChanged() {
        cancelTask(.questionAnswer)
        streamingQAQuestion = nil
        streamingQAAnswer = nil
        for task in [AITaskDescriptor.insight, .questionAnswer, .minutes] {
            if state(for: task).errorMessage != nil {
                transition(task, .reset)
            }
        }
    }

    // MARK: - Session lifecycle (composition-root driven)

    /// New capture session: fresh sprouts/minutes/translation queue.
    /// Translation results from the previous session are dropped by
    /// generation, so a late backfill can never paint a new session.
    func beginSession() {
        sessionGeneration += 1
        scout?.cancelAnalysis()
        cancelTask(.minutes)
        cancelTask(.copilot)
        cancelTask(.petChat)
        streamingCopilotAnswer = nil
        liveSprouts.removeAll()
        replySuggestion = nil
        replyCopiedText = nil
        scoutFailureNotice = nil
        liveMinutesMarkdown = ""
        minutesCursorID = nil
        lastMinutesSegmentCount = 0
        lastMinutesUpdateAt = .distantPast
        transition(.minutes, .reset)
        // Screen texts reset per session; OCR taken just before
        // starting is re-added by the composition root from
        // PerceptionStore's pending queue. The attach binding
        // itself survives — it may predate the session.
        screenTexts = []
        translationGeneration += 1
        _ = translationQueue.reset()
        translationJobs.removeAll()
    }

    // MARK: - Insight

    func generateInsight() {
        guard let recording = library.selectedRecording,
              !state(for: .insight).isRunning else { return }
        guard isConfigured else {
            transition(.insight, .start)
            transition(.insight, .fail(settings.l10n.t("error.aiNotConfigured")))
            return
        }
        transition(.insight, .start)
        let snapshot = library.snapshot(for: recording)
        let inputRevision = TranscriptRevision.fingerprint(snapshot.segments)
        launchTrackedTaskWithIdentity(
            .insight, recordingID: recording.id, inputRevision: inputRevision
        ) { [weak self] identity in
            guard let self else { return }
            do {
                let insight = try await self.insightService.generate(
                    recording: snapshot.recording, segments: snapshot.segments,
                    screenTexts: self.llmScreenTexts(
                        directory: snapshot.directory))
                guard self.library.recordings.contains(where: { $0.id == recording.id }),
                      self.acceptsTaskRun(
                        identity, recordingID: recording.id,
                        expectedRevision: inputRevision
                      ) else {
                    if self.isActiveTaskRun(identity) {
                        self.transition(.insight, .reset)
                    }
                    return
                }
                let updatedList = try self.store.appendInsight(
                    insight, in: snapshot.directory)
                self.library.applyInsights(updatedList, for: recording.id)
                var updatedRec = recording
                var changed = false
                if self.settings.autoTitleOnStop,
                   let title = insight.title, !title.isEmpty,
                   recording.title.hasPrefix(String(recording.id.prefix(4))) {
                    updatedRec.title = title
                    changed = true
                }
                if self.settings.autoSummaryOnStop,
                   (updatedRec.summary ?? "").isEmpty {
                    updatedRec.summary = insight.summary
                    changed = true
                }
                if changed {
                    try? self.store.saveMetadataOnly(recording: updatedRec,
                                                     in: snapshot.directory)
                    self.library.upsertRecord(updatedRec,
                                              segments: snapshot.segments,
                                              insight: insight)
                } else {
                    self.library.upsertRecord(recording,
                                              segments: snapshot.segments,
                                              insight: insight)
                }
                self.transition(.insight, .succeed)
            } catch is CancellationError {
                if self.isActiveTaskRun(identity) {
                    self.transition(.insight, .reset)
                }
            } catch {
                if self.isActiveTaskRun(identity) {
                    self.transition(.insight, .fail("\(error)"))
                }
            }
        }
    }

    func copyTodos() {
        guard let insight = library.selectedInsight, !insight.todos.isEmpty else { return }
        let text = insight.todos.map { "- [ ] \($0)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Q&A

    func askQuestion() {
        guard let recording = library.selectedRecording,
              !state(for: .questionAnswer).isRunning else { return }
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
        let snapshot = library.snapshot(for: recording)
        let screenTexts = llmScreenTexts(directory: snapshot.directory)
        let history = Array(store.loadQAs(in: snapshot.directory).prefix(3).map { ($0.question, $0.answer) })
        let inputRevision = TranscriptRevision.fingerprint(snapshot.segments)
        launchTrackedTaskWithIdentity(
            .questionAnswer, recordingID: recording.id, inputRevision: inputRevision
        ) { [weak self] identity in
            guard let self else { return }
            let throttle = PartialStreamThrottle(interval: 0.08)
            let onPartialHandler: @Sendable (String) -> Void = { [weak self] partial in
                guard throttle.shouldEmit(partial) else { return }
                Task { @MainActor [weak self] in
                    guard let self,
                          self.library.selectedRecordingID == recording.id,
                          self.acceptsTaskRun(
                            identity, recordingID: recording.id,
                            expectedRevision: inputRevision
                          ) else { return }
                    self.streamingQAAnswer = partial
                }
            }
            do {
                let result = try await self.executeAgentRecordingQA(
                    question: question,
                    recording: snapshot.recording,
                    segments: snapshot.segments,
                    screenTexts: screenTexts,
                    history: history,
                    onPartial: onPartialHandler
                )
                guard self.library.recordings.contains(where: { $0.id == recording.id }),
                      self.acceptsTaskRun(
                        identity, recordingID: recording.id,
                        expectedRevision: inputRevision
                      ) else {
                    if self.isActiveTaskRun(identity) {
                        self.streamingQAQuestion = nil
                        self.streamingQAAnswer = nil
                        self.transition(.questionAnswer, .reset)
                    }
                    return
                }
                let entry = QAEntry(
                    question: question, answer: result.answer,
                    createdAt: Date(), model: result.modelLabel)
                var updated = self.store.loadQAs(in: snapshot.directory)
                updated.insert(entry, at: 0)
                try? self.store.saveQAs(updated, in: snapshot.directory)
                if self.library.selectedRecordingID == recording.id {
                    self.library.applyQAs(updated, for: recording.id)
                    self.qaQuestion = ""
                }
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                self.transition(.questionAnswer, .succeed)
            } catch is CancellationError {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                if self.isActiveTaskRun(identity) {
                    self.transition(.questionAnswer, .reset)
                }
            } catch {
                self.streamingQAQuestion = nil
                self.streamingQAAnswer = nil
                if self.isActiveTaskRun(identity) {
                    self.transition(.questionAnswer, .fail("\(error)"))
                }
            }
        }
    }

    func deleteQA(_ entry: QAEntry) {
        if qaScopeAll {
            libraryQAs.removeAll { $0.id == entry.id }
            saveLibraryQAs(libraryQAs)
            return
        }
        guard let rec = library.selectedRecording else { return }
        let dir = store.directory(for: rec)
        var list = store.loadQAs(in: dir)
        list.removeAll { $0.id == entry.id }
        try? store.saveQAs(list, in: dir)
        library.applyQAs(list, for: rec.id)
    }

    func appendTextToScratchpad(_ addition: String, forRecordingID recID: String?) {
        let trimmed = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let rec = library.recordings.first(where: { $0.id == recID }) ?? library.selectedRecording
        else { return }
        let dir = store.directory(for: rec)
        let existing = store.loadScratchpad(in: dir).trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = existing.isEmpty ? trimmed : "\(existing)\n\n\(trimmed)"
        store.saveScratchpad(updated, in: dir)
    }

    // MARK: - Perception context (blueprint §2.9)

    func setAttachedSource(_ source: AttachedWindowContext?) {
        // A title change is a conversation change (WeChat
        // switching contacts): reset, so a reply drafted for
        // one person can never bubble over another's window.
        let sameBinding = (attachedSource == nil && source == nil)
            || (attachedSource != nil && source != nil
                && attachedSource?.appName == source?.appName
                && attachedSource?.attachedAt == source?.attachedAt
                && attachedSource?.windowTitle
                    == source?.windowTitle)
        attachedSource = source
        if !sameBinding {
            resetReplySprout()
        }
    }

    /// Accept one OCR entry from PerceptionStore (via the
    /// composition root). Deduped against this session's entries;
    /// persisted beside the recording when its folder is known.
    /// Returns false for a duplicate frame.
    @discardableResult
    func appendScreenText(_ entry: ScreenTextEntry,
                          directory: URL?) -> Bool {
        let merged = OCRTextCleaner.merging(entry, into: screenTexts)
        screenTexts = OCRTextCleaner.capped(merged.entries)
        if let directory {
            let onDisk = store.loadScreenTexts(in: directory)
            // Persisted entries cap at the same 300 the timeline
            // shows; the in-memory session window stays 60.
            let all = OCRTextCleaner.capped(
                OCRTextCleaner.deduped(onDisk + screenTexts),
                max: MinutesSourceComposer.maxSectionEntries)
            try? store.saveScreenTexts(all, in: directory)
        }
        return merged.changed
    }

    /// Session entries merged with whatever is persisted for a
    /// recording (regeneration after relaunch still sees OCR).
    func mergedScreenTexts(directory: URL) -> [ScreenTextEntry] {
        // Session entries belong to the live recording only; an
        // older recording's insight must not absorb them.
        let isLiveDirectory = liveRecordingIDProvider().flatMap {
            liveDirectoryProvider?($0)
        } == directory
        return OCRTextCleaner.deduped(
            store.loadScreenTexts(in: directory)
                + (isLiveDirectory ? screenTexts : []))
    }

    /// Screen texts allowed into LLM prompts (user boundary
    /// setting). The local minutes section always keeps them.
    func llmScreenTexts(directory: URL) -> [ScreenTextEntry] {
        settings.screenTextToLLMEnabled
            ? mergedScreenTexts(directory: directory) : []
    }

    /// Attached-window context for Scout/Copilot: source plus
    /// (when allowed) the latest screen text, so sprouts are
    /// based on what was heard *and* seen.
    func scoutScreenContext() -> String {
        MinutesSourceComposer.contextBlock(
            source: attachedSource,
            screenTexts: settings.screenTextToLLMEnabled
                ? screenTexts : [],
            isChinese: settings.l10n.isChinese)
    }

    // MARK: - Digest

    func generateDigest(weekly: Bool) {
        guard !state(for: .digest).isRunning else { return }
        guard isConfigured else {
            digestStatus = settings.l10n.t("error.aiNotConfigured")
            return
        }
        let calendar = Calendar.current
        let start = weekly
            ? calendar.date(byAdding: .day, value: -7, to: Date())!
            : calendar.startOfDay(for: Date())
        let store = self.store
        let candidateMeta = library.recordings
            .filter { $0.startedAt >= start && $0.kind != .screenWatch }
            .sorted { $0.startedAt < $1.startedAt }
            .map { (recording: $0, directory: store.directory(for: $0)) }
        guard !candidateMeta.isEmpty else {
            digestStatus = settings.l10n.t("digest.empty")
            return
        }
        transition(.digest, .start)
        digestStatus = nil
        digestSavedURL = nil
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let label = weekly
            ? "\(formatter.string(from: start)) ~ \(formatter.string(from: Date()))"
            : formatter.string(from: Date())
        launchTrackedTask(.digest) { [weak self] in
            guard let self else { return }
            do {
                let entries = await Task.detached(priority: .userInitiated) {
                    candidateMeta.map { item in
                        (recording: item.recording,
                         segments: store.loadSegments(in: item.directory),
                         insight: store.loadInsight(in: item.directory),
                         minutesMarkdown: store.loadMinutesMarkdown(in: item.directory))
                    }
                }.value
                try Task.checkCancellation()
                let summaryLang = SummaryLanguageOption.from(self.settings.summaryLanguage)
                let body = try await self.insightService.digest(
                    periodLabel: label,
                    entries: entries,
                    summaryLanguage: summaryLang)
                let dir = DataStoragePaths.digestsURL()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = "\(weekly ? "weekly" : "daily")-\(formatter.string(from: Date())).md"
                let url = dir.appendingPathComponent(name)
                try "# Resona \(label)\n\n\(body)".write(
                    to: url, atomically: true, encoding: .utf8)
                self.digestSavedURL = url
                self.activeDigestTitle = "Resona \(label)"
                self.activeDigestMarkdown = body
                self.loadDigestHistory()
                self.digestStatus = self.settings.l10n.t(
                    weekly ? "digest.weeklyReady" : "digest.dailyReady"
                )
                self.showDigestSheet = true
                self.transition(.digest, .succeed)
            } catch is CancellationError {
                self.digestSavedURL = nil
                self.digestStatus = nil
                self.transition(.digest, .reset)
            } catch {
                self.digestSavedURL = nil
                self.digestStatus = "\(error)"
                self.transition(.digest, .fail("\(error)"))
            }
        }
    }

    func dismissDigestStatus() {
        digestStatus = nil
        digestSavedURL = nil
    }

    func loadDigestHistory() {
        let dir = DataStoragePaths.digestsURL()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            digestFiles = []
            return
        }
        digestFiles = urls
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func openDigest(_ url: URL) {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        digestSavedURL = url
        let lines = content.components(separatedBy: .newlines)
        if let first = lines.first, first.hasPrefix("# ") {
            activeDigestTitle = String(first.dropFirst(2))
            activeDigestMarkdown = lines.dropFirst().joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            activeDigestTitle = url.deletingPathExtension().lastPathComponent
            activeDigestMarkdown = content
        }
        loadDigestHistory()
        showDigestSheet = true
    }

    func revealSavedDigest() {
        if let url = digestSavedURL {
            openDigest(url)
        }
    }

    func revealSavedDigestInFinder() {
        guard let url = digestSavedURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Post-session automation (composition root triggers)

    /// Auto title / summary / final minutes after a session lands.
    /// Final minutes reuse the live draft + cursor incrementally when
    /// present; otherwise a bounded full pass.
    func autoTitleAndSummarizeIfNeeded(
        recording: Recording, segments: [Segment], directory: URL,
        live: Bool = true
    ) {
        guard !segments.isEmpty, isConfigured,
              settings.autoTitleOnStop || settings.autoSummaryOnStop
                || settings.autoMinutesOnStop || settings.autoProofreadOnStop
        else { return }
        let generation = sessionGeneration
        let wantTitle = settings.autoTitleOnStop
        let wantSummary = settings.autoSummaryOnStop
        let wantMinutes = settings.autoMinutesOnStop
        let wantProofread = settings.autoProofreadOnStop
        beginGenerating(recordingID: recording.id)
        autoPostTasks[recording.id]?.cancel()
        autoPostTasks[recording.id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.autoPostTasks.removeValue(forKey: recording.id)
                self.endGenerating(recordingID: recording.id)
            }
            var workingSegments = segments
            if wantProofread {
                workingSegments = await self.runProofreadPass(
                    recording: recording,
                    segments: workingSegments,
                    directory: directory,
                    customTermsText: self.settings.proofreadCustomTerms
                )
            }
            guard !Task.isCancelled,
                  self.library.recordings.contains(where: { $0.id == recording.id })
            else { return }
            if wantTitle || wantSummary {
                let result: (title: String?, summary: String?)?
                do {
                    result = try await self.fastInsightService.summarizeTitleAndDescription(
                        recording: recording, segments: workingSegments)
                } catch {
                    result = nil
                    self.onError?("\(error)")
                }
                guard !Task.isCancelled,
                      self.library.recordings.contains(where: { $0.id == recording.id })
                else { return }
                if let result {
                    var updated = self.library.recordings.first { $0.id == recording.id }
                        ?? recording
                    var changed = false
                    if wantTitle, let title = result.title, !title.isEmpty,
                       updated.title.hasPrefix(String(updated.id.prefix(4))) {
                        updated.title = title
                        changed = true
                    }
                    if wantSummary, let summary = result.summary, !summary.isEmpty {
                        updated.summary = summary
                        changed = true
                    }
                    if changed {
                        try? self.store.saveMetadataOnly(recording: updated,
                                                         in: directory)
                        self.library.upsertRecord(updated, segments: workingSegments)
                    }
                }
            }
            guard !Task.isCancelled,
                  self.library.recordings.contains(where: { $0.id == recording.id })
            else { return }
            if wantMinutes {
                self.runMinutes(recording: recording, segments: workingSegments,
                                directory: directory, isFinal: true, live: live,
                                generation: generation)
            }
        }
    }

    // MARK: - Copilot + sprouts

    func askCopilot(question: String, contextSegments: [Segment],
                    recordingID: String?,
                    attachedScreenEntry: ScreenTextEntry? = nil) {
        streamingCopilotAnswer = ""
        let throttle = PartialStreamThrottle(interval: 0.08)
        let onPartialHandler: @Sendable (String) -> Void = { [weak self] partial in
            guard throttle.shouldEmit(partial) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.state(for: .copilot).isRunning else { return }
                self.streamingCopilotAnswer = partial.isEmpty ? "" : partial
            }
        }
        runCopilot(question: question,
                   contextSegments: contextSegments,
                   recordingID: recordingID,
                   attachedScreenEntry: attachedScreenEntry,
                   // Main-window Copilot keeps its accumulated
                   // session screen context (v0.14.5 behaviour);
                   // only the pet-chat path is explicit-only.
                   explicitScreenContext: attachedScreenEntry != nil,
                   history: [],
                   onPartial: onPartialHandler,
                   onAnswer: { [weak self] _ in
                       self?.streamingCopilotAnswer = nil
                   },
                   onFailure: { [weak self] _ in
                       self?.streamingCopilotAnswer = nil
                   })
    }

    /// "问问它" chat turn: appends to the pet chat stream,
    /// carries prior Q&A as follow-up context only while the
    /// screen-text gate is on and a fresh frame is in context
    /// (PetChatPolicy — paused/gate-off never resurrects old
    /// screen-derived context), and surfaces failures in the
    /// stream instead of a toast behind the panel.
    /// Sync visible Pet Chat messages with `contextKey` (`""` for unattached desktop chat,
    /// or `attached.sourceLabel`). Restores saved local history instead of discarding.
    func syncPetChatContext(_ contextKey: String) {
        loadPetChatHistoriesIfNeeded()
        if petChatContextKey != contextKey {
            cancelTask(.petChat)
            petChatContextKey = contextKey
            petChatMessages = petChatHistories[contextKey] ?? []
            activePetChatRunID = nil
            streamingPetChatAnswer = nil
            livePetChatSteps = []
            petChatRunStartedAt = nil
        } else if petChatMessages.isEmpty, let cached = petChatHistories[contextKey], !cached.isEmpty {
            petChatMessages = cached
        }
    }

    /// Migrates an in-flight desktop-automation Pet Chat run across attached windows
    /// (for example when a task launched from WeChat opens and auto-attaches to Chrome)
    /// without cancelling the task or dropping its live steps / final reply.
    func migrateActivePetChatContext(to newContextKey: String) {
        loadPetChatHistoriesIfNeeded()
        guard let runID = activePetChatRunID else {
            syncPetChatContext(newContextKey)
            return
        }
        guard petChatContextKey != newContextKey else { return }

        let oldKey = petChatContextKey
        var carriedUserMessage: PetChatMessage?
        if let oldKey {
            var oldMessages = petChatHistories[oldKey] ?? petChatMessages
            if oldMessages.last?.role == .user {
                carriedUserMessage = oldMessages.removeLast()
                savePetChatHistory(for: oldKey, messages: oldMessages)
            }
        } else if petChatMessages.last?.role == .user {
            carriedUserMessage = petChatMessages.removeLast()
        }

        var nextMessages = petChatHistories[newContextKey] ?? []
        if let carried = carriedUserMessage,
           !(nextMessages.last?.role == .user && nextMessages.last?.text == carried.text) {
            nextMessages = PetChatPolicy.capped(nextMessages + [carried])
            savePetChatHistory(for: newContextKey, messages: nextMessages)
        }

        petChatContextKey = newContextKey
        petChatMessages = nextMessages
        activePetChatRunIdentity = beginTaskRun(
            .petChat,
            recordingID: activePetChatRunIdentity?.recordingID,
            inputRevision: newContextKey,
            generation: sessionGeneration,
            runID: runID
        )
        if streamingPetChatAnswer == nil {
            streamingPetChatAnswer = ""
        }
    }

    /// Starts a token-scoped streaming run for Pet Chat. Stale background updates
    /// from earlier/cancelled runs carry an outdated `runID` and are discarded cleanly.
    @discardableResult
    func beginPetChatStream(contextKey: String, preserveSteps: Bool = false) -> UUID {
        syncPetChatContext(contextKey)
        let runID = UUID()
        activePetChatRunIdentity = beginTaskRun(
            .petChat,
            inputRevision: contextKey,
            generation: sessionGeneration,
            runID: runID
        )
        activePetChatRunID = runID
        streamingPetChatAnswer = ""
        if !preserveSteps {
            livePetChatSteps = []
            petChatRunStartedAt = Date()
        } else if petChatRunStartedAt == nil {
            petChatRunStartedAt = Date()
        }
        return runID
    }

    func updatePetChatStreaming(_ partial: String, runID: UUID, contextKey: String) {
        guard acceptsPetChatRun(runID, contextKey: contextKey),
              petChatContextKey == contextKey,
              streamingPetChatAnswer != nil else { return }
        streamingPetChatAnswer = partial.isEmpty ? "" : partial
    }

    @discardableResult
    func startPetChatStep(
        id: UUID = UUID(),
        kind: PetChatStep.Kind,
        title: String,
        detail: String? = nil,
        runID: UUID? = nil
    ) -> UUID? {
        if let runID, activePetChatRunID != runID { return nil }
        let step = PetChatStep(
            id: id,
            kind: kind,
            title: title,
            detail: detail,
            status: .running,
            startedAt: Date()
        )
        livePetChatSteps.append(step)
        if livePetChatSteps.count > 32 {
            livePetChatSteps.removeFirst(livePetChatSteps.count - 32)
        }
        return step.id
    }

    func completePetChatStep(
        id: UUID?,
        status: PetChatStep.Status = .done,
        detail: String? = nil,
        runID: UUID? = nil
    ) {
        if let runID, activePetChatRunID != runID { return }
        let idx: Int?
        if let id {
            idx = livePetChatSteps.firstIndex(where: { $0.id == id })
        } else {
            idx = livePetChatSteps.lastIndex(where: { $0.status == .running })
        }
        guard let idx else { return }
        livePetChatSteps[idx].status = status
        livePetChatSteps[idx].finishedAt = Date()
        if let detail {
            livePetChatSteps[idx].detail = detail
        }
    }

    func finishRemainingRunningPetChatSteps(status: PetChatStep.Status = .done, runID: UUID? = nil) {
        if let runID, activePetChatRunID != runID { return }
        let now = Date()
        for idx in livePetChatSteps.indices where livePetChatSteps[idx].status == .running {
            livePetChatSteps[idx].status = status
            livePetChatSteps[idx].finishedAt = now
        }
    }

    func clearActivePetChatRun(preserveSteps: Bool = false, expectedRunID: UUID? = nil) {
        if let expectedRunID, activePetChatRunID != expectedRunID {
            return
        }
        activePetChatRunID = nil
        activePetChatRunIdentity = nil
        streamingPetChatAnswer = nil
        if !preserveSteps {
            livePetChatSteps = []
            petChatRunStartedAt = nil
        }
    }

    @discardableResult
    func askPetChat(question: String, contextSegments: [Segment],
                    recordingID: String?,
                    attachedScreenEntry: ScreenTextEntry?,
                    contextKey: String,
                    skipAppendingUserMessage: Bool = false,
                    preserveSteps: Bool = false) -> Bool {
        let trimmed = question.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !state(for: .petChat).isRunning else { return false }
        let runID = beginPetChatStream(contextKey: contextKey, preserveSteps: preserveSteps)
        let screenHistoryAllowed = contextKey.isEmpty
            ? true
            : (attachedScreenEntry != nil && settings.screenTextToLLMEnabled)
        let history = PetChatPolicy.history(
            messages: petChatMessages,
            screenContextAllowed: screenHistoryAllowed)
        if !skipAppendingUserMessage {
            appendPetChatUserMessage(trimmed, contextKey: contextKey)
        }
        let throttle = PartialStreamThrottle(interval: 0.06)
        let onPartialHandler: @Sendable (String) -> Void = { [weak self] partial in
            guard throttle.shouldEmit(partial) else { return }
            Task { @MainActor [weak self] in
                self?.updatePetChatStreaming(partial, runID: runID, contextKey: contextKey)
            }
        }
        let onStepStart: @MainActor @Sendable (UUID, PetChatStep.Kind, String, String?) -> Void = { [weak self] id, kind, title, detail in
            _ = self?.startPetChatStep(id: id, kind: kind, title: title, detail: detail, runID: runID)
        }
        let onStepFinish: @MainActor @Sendable (UUID, PetChatStep.Status, String?) -> Void = { [weak self] id, status, detail in
            self?.completePetChatStep(id: id, status: status, detail: detail, runID: runID)
        }
        runCopilot(task: .petChat,
                   question: trimmed,
                   contextSegments: contextSegments,
                   recordingID: recordingID,
                   attachedScreenEntry: attachedScreenEntry,
                   explicitScreenContext: true,
                   history: history,
                   runID: runID,
                   onPartial: onPartialHandler,
                   onStepStart: onStepStart,
                   onStepFinish: onStepFinish,
                   onAnswer: { [weak self] item in
                       guard let self else { return }
                       self.appendPetChatAssistantMessage(
                           item.answer,
                           contextKey: contextKey,
                           runID: runID
                       )
                   },
                   onFailure: { [weak self] message in
                       guard let self else { return }
                       self.appendPetChatErrorMessage(
                           message,
                           contextKey: contextKey,
                           runID: runID
                       )
                       self.onPetChatFailed?(message)
                   })
        return true
    }

    func appendPetChatUserMessage(_ text: String, contextKey: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        syncPetChatContext(contextKey)
        let existing = petChatHistories[contextKey] ?? (petChatContextKey == contextKey ? petChatMessages : [])
        if existing.last?.role == .user && existing.last?.text == trimmed {
            return
        }
        let updated = PetChatPolicy.capped(
            existing + [PetChatMessage(role: .user, text: trimmed)]
        )
        savePetChatHistory(for: contextKey, messages: updated)
        if petChatContextKey == contextKey {
            petChatMessages = updated
        }
    }

    func appendPetChatAssistantMessage(
        _ text: String,
        contextKey: String,
        steps: [PetChatStep]? = nil,
        durationMs: Int? = nil,
        runID: UUID? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearActivePetChatRun()
            return
        }
        if let runID {
            guard acceptsPetChatRun(runID, contextKey: contextKey) else { return }
        }
        loadPetChatHistoriesIfNeeded()
        activePetChatRunID = nil
        streamingPetChatAnswer = nil
        finishRemainingRunningPetChatSteps(status: .done)
        let recordedSteps = steps ?? livePetChatSteps
        let elapsedMs = durationMs ?? petChatRunStartedAt.map {
            max(0, Int((Date().timeIntervalSince($0) * 1000).rounded()))
        }
        livePetChatSteps = []
        petChatRunStartedAt = nil

        let existing = petChatHistories[contextKey] ?? (petChatContextKey == contextKey ? petChatMessages : [])
        if existing.last?.role == .assistant && existing.last?.text == trimmed {
            return
        }
        let updated = PetChatPolicy.capped(
            existing + [PetChatMessage(
                role: .assistant,
                text: trimmed,
                steps: recordedSteps,
                durationMs: elapsedMs
            )]
        )
        savePetChatHistory(for: contextKey, messages: updated)
        if petChatContextKey == contextKey {
            petChatMessages = updated
        }
        onPetChatAnswer?(trimmed)
    }

    func appendPetChatErrorMessage(
        _ text: String,
        contextKey: String,
        runID: UUID? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearActivePetChatRun()
            return
        }
        if let runID {
            guard acceptsPetChatRun(runID, contextKey: contextKey) else { return }
        }
        loadPetChatHistoriesIfNeeded()
        activePetChatRunID = nil
        streamingPetChatAnswer = nil
        finishRemainingRunningPetChatSteps(status: .failed)
        let recordedSteps = livePetChatSteps
        let elapsedMs = petChatRunStartedAt.map {
            max(0, Int((Date().timeIntervalSince($0) * 1000).rounded()))
        }
        livePetChatSteps = []
        petChatRunStartedAt = nil

        let base = petChatContextKey == contextKey ? petChatMessages : (petChatHistories[contextKey] ?? [])
        let updated = PetChatPolicy.capped(
            base + [PetChatMessage(
                role: .error,
                text: trimmed,
                steps: recordedSteps,
                durationMs: elapsedMs
            )]
        )
        if petChatContextKey == contextKey {
            petChatMessages = updated
        }
    }

    func reloadForStorageSwitch(currentPetChatContextKey: String) {
        loadLibraryQAs()
        loadedPetChatHistoryURL = nil
        petChatHistories = [:]
        petChatContextKey = nil
        petChatMessages = []
        clearActivePetChatRun()
        syncPetChatContext(currentPetChatContextKey)
        agentHub.reloadAll()
    }

    func replaceLiveScreenTexts(_ entries: [ScreenTextEntry], directory: URL?) {
        screenTexts = OCRTextCleaner.capped(OCRTextCleaner.deduped(entries))
        if let directory {
            try? store.saveScreenTexts(entries, in: directory)
        }
    }

    func clearPetChat() {
        loadPetChatHistoriesIfNeeded()
        clearActivePetChatRun()
        petChatMessages = []
        if let key = petChatContextKey {
            petChatHistories.removeValue(forKey: key)
            writePetChatHistoriesToDisk()
        }
    }

    private func petChatHistoryURL() -> URL {
        (dataRootURL ?? DataStoragePaths.currentRootURL)
            .appendingPathComponent("pet-chat-history.json")
    }

    private func loadPetChatHistoriesIfNeeded() {
        let url = petChatHistoryURL()
        guard loadedPetChatHistoryURL != url else { return }
        loadedPetChatHistoryURL = url
        guard let data = try? Data(contentsOf: url) else {
            petChatHistories = [:]
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        petChatHistories = (try? decoder.decode([String: [PetChatMessage]].self, from: data)) ?? [:]
    }

    private func savePetChatHistory(for key: String, messages: [PetChatMessage]) {
        loadPetChatHistoriesIfNeeded()
        let persistable = PetChatPolicy.capped(messages.filter { $0.role != .error })
        if persistable.isEmpty {
            petChatHistories.removeValue(forKey: key)
        } else {
            petChatHistories[key] = persistable
        }
        if petChatHistories.count > 20 {
            let sortedKeys = petChatHistories.sorted { lhs, rhs in
                let lt = lhs.value.last?.createdAt ?? .distantPast
                let rt = rhs.value.last?.createdAt ?? .distantPast
                return lt > rt
            }.prefix(20).map(\.key)
            petChatHistories = Dictionary(uniqueKeysWithValues: sortedKeys.compactMap { k in
                petChatHistories[k].map { (k, $0) }
            })
        }
        writePetChatHistoriesToDisk()
    }

    private func writePetChatHistoriesToDisk() {
        let url = petChatHistoryURL()
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(petChatHistories) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func runCopilot(
        task: AITaskDescriptor = .copilot,
        question: String, contextSegments: [Segment],
        recordingID: String?,
        attachedScreenEntry: ScreenTextEntry?,
        explicitScreenContext: Bool,
        history: [(question: String, answer: String)],
        runID: UUID? = nil,
        onPartial: (@Sendable (String) -> Void)? = nil,
        onStepStart: (@MainActor @Sendable (UUID, PetChatStep.Kind, String, String?) -> Void)? = nil,
        onStepFinish: (@MainActor @Sendable (UUID, PetChatStep.Status, String?) -> Void)? = nil,
        onAnswer: ((LiveSproutItem) -> Void)?,
        onFailure: ((String) -> Void)?
    ) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state(for: task).isRunning else { return }
        guard canRunCopilotWithCurrentMode else {
            let message = settings.l10n.t("error.aiNotConfigured")
            if let onFailure { onFailure(message) }
            else { onError?(message) }
            return
        }
        transition(task, .start)
        let transcriptRevision = TranscriptRevision.fingerprint(contextSegments)
        let inputRevision: String
        if recordingID != nil {
            inputRevision = transcriptRevision
        } else {
            inputRevision = AITaskInputRevision.fingerprint(
                [trimmed, transcriptRevision, attachedScreenEntry?.text ?? ""]
            )
        }
        launchTrackedTaskWithIdentity(
            task,
            recordingID: recordingID,
            inputRevision: inputRevision,
            generation: sessionGeneration,
            runID: runID
        ) { [weak self] identity in
            guard let self else { return }
            do {
                let override: String? = explicitScreenContext
                    ? (attachedScreenEntry.map { entry in
                        self.settings.screenTextToLLMEnabled
                            ? MinutesSourceComposer.contextBlock(
                                source: self.attachedSource,
                                screenTexts: [entry],
                                isChinese: self.settings.l10n.isChinese)
                            : ""
                    } ?? "")
                    : nil
                let guardedPartial = onPartial.map { partial -> (@Sendable (String) -> Void) in
                    { [weak self] value in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.acceptsAgentWriteback(identity) else { return }
                            partial(value)
                        }
                    }
                }
                let item = try await self.executeAgentCopilot(
                    question: trimmed,
                    recentSegments: contextSegments,
                    recordingID: recordingID,
                    screenContextOverride: override,
                    history: history,
                    includeDesktopTools: task == .petChat,
                    onPartial: guardedPartial,
                    onStepStart: onStepStart,
                    onStepFinish: onStepFinish
                )
                guard self.acceptsAgentWriteback(identity) else { return }
                if task == .petChat {
                    self.activePetChatRunIdentity = identity
                }
                self.receiveSprout(item, recordingID: recordingID)
                onAnswer?(item)
                self.transition(task, .succeed)
            } catch is CancellationError {
                if task == .petChat {
                    guard self.isActiveTaskRun(identity) else { return }
                    self.clearActivePetChatRun()
                } else if task == .copilot {
                    guard self.isActiveTaskRun(identity) else { return }
                    self.streamingCopilotAnswer = nil
                }
                if self.isActiveTaskRun(identity) { self.transition(task, .reset) }
            } catch {
                guard self.isActiveTaskRun(identity) else { return }
                if let onFailure { onFailure("\(error)") }
                else { self.onError?("\(error)") }
                self.transition(task, .fail("\(error)"))
            }
        }
    }

    private func acceptsPetChatRun(_ runID: UUID, contextKey: String) -> Bool {
        guard activePetChatRunID == runID,
              petChatContextKey == contextKey,
              let identity = activePetChatRunIdentity else { return false }
        return acceptsAgentWriteback(identity)
    }

    /// Sprout sink for Scout/Copilot: publish to the panel, persist
    /// as Q&A on the recording, and announce on the event bus.
    func receiveSprout(_ item: LiveSproutItem, recordingID: String?) {
        // Panel only for the current context: a late sprout from a
        // previous session persists to its recording but does not
        // appear in the new session's panel.
        if let liveID = liveRecordingIDProvider() {
            if recordingID == liveID {
                liveSprouts.insert(item, at: 0)
            }
        } else {
            liveSprouts.insert(item, at: 0)
        }
        if let recordingID {
            persistSproutAsQA(item, recordingID: recordingID)
        }
        eventBus.publish(.tentacleInsightReady(
            title: item.title, body: item.answer, recordingID: recordingID ?? ""))
    }

    private func persistSproutAsQA(_ item: LiveSproutItem, recordingID: String) {
        let dir: URL?
        if let rec = library.recording(id: recordingID) {
            dir = library.snapshot(for: rec).directory
        } else {
            dir = liveDirectoryProvider?(recordingID)
        }
        guard let dir else { return }
        let prefix = item.isCopilotAnswer ? "[Copilot] " : "💡 "
        var answerText = item.answer
        if !item.sources.isEmpty {
            let refs = item.sources.map { "[\($0.sourceName)] \($0.title)" }
                .joined(separator: " · ")
            answerText += "\n\n> 来源：\(refs)"
        }
        if let failureNote = item.failureNote {
            answerText += "\n\n> \(failureNote)"
        }
        let entry = QAEntry(
            question: prefix + item.title,
            answer: answerText,
            createdAt: Date(),
            model: llm.modelName
        )
        var existing = store.loadQAs(in: dir)
        existing.insert(entry, at: 0)
        try? store.saveQAs(existing, in: dir)
        library.applyQAs(existing, for: recordingID)
    }

    private func noteScoutFailure(_ message: String) {
        let notice = settings.l10n.tf("connectors.scoutFailed", message)
        if scoutFailureNotice != notice {
            scoutFailureNotice = notice
        }
    }

    /// Settings toggled Scout: disabling cancels any in-flight
    /// analysis so no further transcript leaves the machine.
    func scoutSettingChanged() {
        if !settings.proactiveScoutEnabled {
            scout?.cancelAnalysis()
            scoutFailureNotice = nil
        }
    }

    // MARK: - Connectors

    func searchConnectors(
        query: String, currentRecordingID: String?, perSourceLimit: Int,
        includeAutoScoutSkills: Bool = false,
        excluding: Set<String> = []
    ) async -> ConnectorSearchReport<SourceHit> {
        let library = self.library
        let context = ConnectorContext(
            historyQuery: { query, excludeID, limit in
                library.historyHits(
                    query: query, excludeRecordingID: excludeID, limit: limit)
            },
            currentRecordingID: currentRecordingID)
        async let baseReport = connectors.searchAll(
            query: query, settings: settings, context: context,
            perSourceLimit: perSourceLimit, excluding: excluding)
        async let skillReport: ConnectorSearchReport<SourceHit>? = includeAutoScoutSkills
            ? searchAutoScoutSkills(query: query, perSourceLimit: perSourceLimit)
            : nil
        var report = await baseReport
        if let sr = await skillReport {
            report.hits.append(contentsOf: sr.hits)
            report.failures.append(contentsOf: sr.failures)
        }
        return report
    }

    /// Localized one-line summary of failed sources, nil when all
    /// sources answered (hits or genuinely empty).
    func failureNote(for report: ConnectorSearchReport<SourceHit>) -> String? {
        guard report.hasFailures else { return nil }
        let parts = report.failures.map { failure in
            "\(failure.sourceName)（\(reasonText(failure.failure))）"
        }
        return settings.l10n.tf(
            "connectors.sourcesUnavailable", parts.joined(separator: "、"))
    }

    private func reasonText(_ failure: ConnectorFailure) -> String {
        let l = settings.l10n
        switch failure {
        case .notConfigured: return l.t("connectors.failNotConfigured")
        case .http(let code): return l.tf("connectors.failHTTP", code)
        case .network(let detail): return detail
        case .invalidResponse: return l.t("connectors.failInvalid")
        case .timeout: return l.t("connectors.failTimeout")
        }
    }

    func testConnector(id: String) {
        guard let descriptor = ConnectorDescriptors.descriptor(id: id),
              let test = descriptor.test else { return }
        let settings = self.settings
        Task { @MainActor [weak self] in
            let (ok, msg) = await test(settings)
            self?.connectorTestResults[id] = (ok, msg)
        }
    }

    // MARK: - AI connection test

    func testAIConnection() {
        guard !aiTestRunning else { return }
        guard settings.translationConfigured else {
            aiTestSuccess = false
            aiTestMessage = settings.l10n.t("error.aiNotConfigured")
            return
        }
        aiTestSuccess = nil
        aiTestMessage = ""
        let client = LLMClient(settings: settings)
        let fastModel = settings.translationFastModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryModel = settings.translationModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let fastClient: LLMClient? = (!fastModel.isEmpty && fastModel != primaryModel)
            ? LLMClient.fastTask(settings: settings)
            : nil
        aiTestRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ms = try await client.testConnection()
                var msg = self.settings.l10n.tf("ai.testSuccess", ms)
                if let fastClient {
                    do {
                        let fastMs = try await fastClient.testConnection()
                        msg += " · Fast(\(fastModel)) \(fastMs) ms"
                    } catch {
                        self.aiTestSuccess = false
                        self.aiTestMessage = "\(msg) · Fast(\(fastModel)): \(error)"
                        self.aiTestRunning = false
                        return
                    }
                }
                self.aiTestSuccess = true
                self.aiTestMessage = msg
            } catch {
                self.aiTestSuccess = false
                self.aiTestMessage = "\(error)"
            }
            self.aiTestRunning = false
        }
    }

    // MARK: - Live translation (bounded queue, P1-8)

    var translationConfigured: Bool { translationService.isConfigured }

    /// Enqueue one finalized sentence for live translation. At most
    /// 3 requests run concurrently; excess sentences queue FIFO and
    /// the oldest queued is dropped (marked via `apply(nil, reason)`)
    /// rather than growing latency without bound. Results are
    /// generation-guarded: a backfill from a previous session is
    /// discarded, never painted onto the new session.
    func enqueueLiveTranslation(
        segment: Segment,
        context: [Segment],
        targetLanguage: String,
        apply: @escaping (String?, String?) -> Void
    ) {
        let job = TranslationJob(
            segment: segment, context: context,
            targetLanguage: targetLanguage,
            generation: translationGeneration, apply: apply)
        switch translationQueue.submit(segment.id) {
        case .startNow:
            translationJobs[segment.id] = job
            runTranslationJob(id: segment.id)
        case .queued:
            translationJobs[segment.id] = job
        case .queuedDropping(let droppedID):
            if let dropped = translationJobs.removeValue(forKey: droppedID) {
                dropped.apply(nil, settings.l10n.t("translation.dropped"))
            }
            translationJobs[segment.id] = job
        case .duplicate:
            break
        case .dropped:
            apply(nil, settings.l10n.t("translation.dropped"))
        }
    }

    private func runTranslationJob(id: UUID) {
        guard let job = translationJobs[id] else { return }
        let service = translationService
        Task { @MainActor [weak self] in
            var translated: String?
            var failure: String?
            do {
                translated = try await service.translate(
                    job.segment, context: job.context,
                    targetLanguage: job.targetLanguage)
            } catch {
                failure = "\(error)"
            }
            guard let self else { return }
            self.translationJobs[id] = nil
            if job.generation == self.translationGeneration {
                job.apply(translated, failure)
            }
            if let next = self.translationQueue.finish(id) {
                self.runTranslationJob(id: next)
            }
        }
    }

    // MARK: - Batch translation (selected recording)

    /// Translate every untranslated segment of the selected
    /// recording with bounded concurrency (3), applying by segment
    /// id so out-of-order completions cannot cross sentences.
    func translateSelectedRecording(retranslateExisting: Bool = false) {
        guard !state(for: .batchTranslation).isRunning,
              let recording = library.selectedRecording else { return }
        let service = TranslationService(client: LLMClient.fastTask(settings: settings))
        guard service.isConfigured else {
            transition(.batchTranslation, .start)
            transition(.batchTranslation, .fail(settings.l10n.t("error.aiNotConfigured")))
            return
        }
        let snapshot = library.snapshot(for: recording)
        let pending = snapshot.segments.filter { seg in
            guard !seg.isPartial else { return false }
            if retranslateExisting {
                return !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return (seg.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !pending.isEmpty else {
            settings.showTranslation = true
            return
        }
        transition(.batchTranslation, .start)
        batchTranslateProgress = 0
        settings.showTranslation = true
        let allSegments = snapshot.segments
        let targetLang = settings.translationTargetLanguage
        let directory = snapshot.directory
        let indexByID = Dictionary(
            uniqueKeysWithValues: allSegments.enumerated().map { ($0.element.id, $0.offset) })
        let batchSize = 6
        let batches: [[Segment]] = stride(from: 0, to: pending.count, by: batchSize).map {
            Array(pending[$0..<min($0 + batchSize, pending.count)])
        }

        let inputRevision = TranscriptRevision.fingerprint(snapshot.segments)
        beginGenerating(recordingID: recording.id)
        launchTrackedTaskWithIdentity(
            .batchTranslation,
            recordingID: recording.id,
            inputRevision: inputRevision
        ) { [weak self] identity in
            guard let self else { return }
            defer { self.endGenerating(recordingID: recording.id) }
            var completed = 0
            var failures = 0
            var updatedSegments = allSegments
            let total = Double(pending.count)

            await withTaskGroup(of: [(UUID, String?)].self) { group in
                var iterator = batches.makeIterator()
                func addNext() {
                    guard !Task.isCancelled, let batch = iterator.next() else { return }
                    let firstIdx = indexByID[batch[0].id] ?? 0
                    let context = Array(allSegments[max(0, firstIdx - 3)..<firstIdx])
                    group.addTask {
                        if let translated = try? await service.translateBatch(
                            batch, context: context, targetLanguage: targetLang),
                           translated.count == batch.count {
                            return zip(batch, translated).map { ($0.id, $1) }
                        }
                        return batch.map { ($0.id, nil) }
                    }
                }
                for _ in 0..<min(2, batches.count) { addNext() }
                for await batchResults in group {
                    for (segmentID, translated) in batchResults {
                        completed += 1
                        let clean = translated?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if clean.isEmpty {
                            failures += 1
                        } else {
                            if let idx = indexByID[segmentID] {
                                updatedSegments[idx].translation = clean
                            }
                        }
                    }
                    if self.isActiveTaskRun(identity),
                       self.library.selectedRecordingID == recording.id {
                        self.batchTranslateProgress = Double(completed) / total
                    }
                    addNext()
                }
            }

            // Every batch only touched `updatedSegments`. The writeback gate is
            // checked once after all batches so a stale request can never paint
            // partial translations into the selected transcript or disk.
            let runIsActive = self.isActiveTaskRun(identity)
            guard !Task.isCancelled,
                  failures == 0,
                  self.acceptsTaskRun(
                    identity,
                    recordingID: recording.id,
                    expectedRevision: inputRevision
                  ),
                  self.library.recordings.contains(where: { $0.id == recording.id })
            else {
                if !runIsActive {
                    return
                } else if Task.isCancelled {
                    self.transition(.batchTranslation, .reset)
                } else if failures > 0 {
                    let msg = self.settings.l10n.tf("translation.batchFailed", failures)
                    self.onError?(msg)
                    self.transition(.batchTranslation, .fail(msg))
                } else {
                    self.transition(.batchTranslation, .reset)
                }
                return
            }

            // Persist translated segments back to disk only after the identity,
            // recording selection, transcript revision and generation all pass.
            guard self.library.recordings.contains(where: { $0.id == recording.id }) else {
                self.transition(.batchTranslation, .reset)
                return
            }
            let fresh = (self.library.selectedRecordingID == recording.id
                ? self.library.selectedRecording
                : nil)
                ?? self.store.loadRecording(in: directory)
                ?? recording
            do {
                try self.store.save(recording: fresh, segments: updatedSegments, in: directory)
                self.library.upsertRecord(fresh, segments: updatedSegments)
                if self.library.selectedRecordingID == recording.id {
                    _ = self.library.updateSelectedSegments(for: recording.id) { selected in
                        selected = updatedSegments
                    }
                }
            } catch {
                let message = "\(error)"
                self.onError?(message)
                self.transition(.batchTranslation, .fail(message))
                return
            }
            self.transition(.batchTranslation, .succeed)
        }
    }

    // MARK: - Batch proofreading (timestamp-anchored, preserves [start, end])

    func proofreadSelectedRecording(customTermsText: String? = nil) {
        guard !state(for: .batchProofread).isRunning,
              let recording = library.selectedRecording else { return }
        let service = TranscriptProofreadService(client: LLMClient.fastTask(settings: settings))
        guard service.isConfigured else {
            transition(.batchProofread, .start)
            transition(.batchProofread, .fail(settings.l10n.t("error.aiNotConfigured")))
            return
        }
        let snapshot = library.snapshot(for: recording)
        let batches = TranscriptProofreadPolicy.batchIndices(for: snapshot.segments)
        guard !batches.isEmpty else { return }

        transition(.batchProofread, .start)
        batchProofreadProgress = 0
        let hints = TranscriptProofreadPolicy.collectHintTerms(
            speakerNames: speakerNamesProvider(),
            glossaryRightTerms: glossaryRightTermsProvider(),
            customTerms: TranscriptProofreadPolicy.parseCustomTerms(
                customTermsText ?? settings.proofreadCustomTerms
            )
        )

        let inputRevision = TranscriptRevision.fingerprint(snapshot.segments)
        beginGenerating(recordingID: recording.id)
        launchTrackedTaskWithIdentity(
            .batchProofread, recordingID: recording.id, inputRevision: inputRevision
        ) { [weak self] identity in
            guard let self else { return }
            defer { self.endGenerating(recordingID: recording.id) }
            let (_, changedCount, failedCount) = await self.executeProofreadBatches(
                service: service,
                recording: recording,
                allSegments: snapshot.segments,
                batches: batches,
                directory: snapshot.directory,
                hints: hints,
                updateProgress: true,
                expectedRevision: inputRevision,
                runIdentity: identity
            )
            if Task.isCancelled {
                self.transition(.batchProofread, .reset)
                return
            }
            if failedCount > 0 && changedCount == 0 {
                let err = self.settings.l10n.tf("transcript.proofreadFailed", failedCount)
                self.onError?(err)
                self.transition(.batchProofread, .fail(err))
                return
            }
            self.transition(.batchProofread, .succeed)
            self.onProofreadFinished?(changedCount, failedCount)
        }
    }

    private func runProofreadPass(
        recording: Recording,
        segments: [Segment],
        directory: URL,
        customTermsText: String
    ) async -> [Segment] {
        let service = TranscriptProofreadService(client: LLMClient.fastTask(settings: settings))
        guard service.isConfigured else { return segments }
        let batches = TranscriptProofreadPolicy.batchIndices(for: segments)
        guard !batches.isEmpty else { return segments }
        let hints = TranscriptProofreadPolicy.collectHintTerms(
            speakerNames: speakerNamesProvider(),
            glossaryRightTerms: glossaryRightTermsProvider(),
            customTerms: TranscriptProofreadPolicy.parseCustomTerms(customTermsText)
        )
        let (finalSegments, _, _) = await executeProofreadBatches(
            service: service,
            recording: recording,
            allSegments: segments,
            batches: batches,
            directory: directory,
            hints: hints,
            updateProgress: false,
            expectedRevision: TranscriptRevision.fingerprint(segments)
        )
        return finalSegments
    }

    private func executeProofreadBatches(
        service: TranscriptProofreadService,
        recording: Recording,
        allSegments: [Segment],
        batches: [[Int]],
        directory: URL,
        hints: [String],
        updateProgress: Bool,
        expectedRevision: String,
        runIdentity: AITaskRunIdentity? = nil
    ) async -> ([Segment], Int, Int) {
        var updatedSegments = allSegments
        var completed = 0
        var changedCount = 0
        var failedCount = 0
        let total = Double(batches.reduce(0) { $0 + $1.count })

        await withTaskGroup(of: [(UUID, String?)].self) { group in
            var iterator = batches.makeIterator()
            func addNext() {
                guard !Task.isCancelled, let indices = iterator.next(),
                      let firstIdx = indices.first else { return }
                let batch = indices.map { allSegments[$0] }
                let context = Array(allSegments[max(0, firstIdx - 4)..<firstIdx])
                group.addTask {
                    if let edits = try? await service.proofreadBatch(
                        batch, context: context, hints: hints),
                       edits.count == batch.count {
                        return zip(batch, edits).map { ($0.id, $1) }
                    }
                    return batch.map { ($0.id, nil) }
                }
            }
            for _ in 0..<min(2, batches.count) { addNext() }
            for await batchResults in group {
                let writebackIsCurrent: Bool
                if let runIdentity {
                    writebackIsCurrent = acceptsTaskRun(
                        runIdentity, recordingID: recording.id,
                        expectedRevision: expectedRevision
                    )
                } else {
                    writebackIsCurrent = currentTranscriptRevision(
                        for: recording.id) == expectedRevision
                }
                guard writebackIsCurrent else {
                    group.cancelAll()
                    return
                }
                for (segmentID, edited) in batchResults {
                    completed += 1
                    if let edited, !edited.isEmpty {
                        if let idx = updatedSegments.firstIndex(where: { $0.id == segmentID }) {
                            if updatedSegments[idx].rawText.isEmpty {
                                updatedSegments[idx].rawText = updatedSegments[idx].text
                            }
                            if updatedSegments[idx].text != edited {
                                updatedSegments[idx].text = edited
                                changedCount += 1
                            }
                        }
                    } else {
                        failedCount += 1
                    }
                }
                if updateProgress, total > 0 {
                    self.batchProofreadProgress = Double(completed) / total
                }
                addNext()
            }
        }

        let finalWritebackIsCurrent: Bool
        if let runIdentity {
            finalWritebackIsCurrent = acceptsTaskRun(
                runIdentity, recordingID: recording.id,
                expectedRevision: expectedRevision
            )
        } else {
            finalWritebackIsCurrent = currentTranscriptRevision(
                for: recording.id) == expectedRevision
        }
        guard !Task.isCancelled, finalWritebackIsCurrent,
              self.library.recordings.contains(where: { $0.id == recording.id })
        else { return (updatedSegments, changedCount, failedCount) }
        let fresh = (self.library.selectedRecordingID == recording.id
            ? self.library.selectedRecording : nil)
            ?? self.store.loadRecording(in: directory)
            ?? recording
        let finalSegments: [Segment]
        if self.library.selectedRecordingID == recording.id,
           self.library.selectedSegments.count == updatedSegments.count {
            var merged = self.library.selectedSegments
            let updates = Dictionary(uniqueKeysWithValues: updatedSegments.map { ($0.id, $0) })
            for index in merged.indices {
                guard let update = updates[merged[index].id] else { continue }
                merged[index].rawText = update.rawText
                merged[index].text = update.text
            }
            finalSegments = merged
        } else {
            finalSegments = updatedSegments
        }
        do {
            try self.store.save(recording: fresh, segments: finalSegments, in: directory)
            self.library.upsertRecord(fresh, segments: finalSegments)
            if changedCount > 0 {
                self.store.removeMinutesCache(in: directory)
                self.onTranscriptMutated?(recording.id)
            }
        } catch {
            self.onError?("\(error)")
        }
        return (finalSegments, changedCount, failedCount)
    }
}

/// Thread-safe streaming throttle shared by Q&A, Minutes, Library Q&A and Pet Chat.
final class PartialStreamThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private var lastPaintAt = Date.distantPast

    init(interval: TimeInterval = 0.08) {
        self.interval = interval
    }

    func shouldEmit(_ partial: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if partial.isEmpty {
            lastPaintAt = Date()
            return true
        }
        let now = Date()
        guard now.timeIntervalSince(lastPaintAt) >= interval else { return false }
        lastPaintAt = now
        return true
    }
}
