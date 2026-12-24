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
    @Published var liveMinutesMarkdown: String = ""
    @Published var digestStatus: String?
    @Published var liveSprouts: [LiveSproutItem] = []
    @Published var copilotInput: String = ""
    /// "问问它" chat stream beside the pet (transient; answers
    /// also persist as Q&A via receiveSprout). The context key
    /// is the attached window's label — a different window
    /// starts a fresh conversation.
    @Published private(set) var petChatMessages: [PetChatMessage] = []
    private var petChatContextKey: String?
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
    /// (copy-only; never typed into any input, never sent).
    /// Cleared on dismiss/copy/detach/conversation moving on.
    @Published private(set) var replySuggestion: ReplySuggestion?
    /// Which alternative was copied last (bubble feedback).
    @Published private(set) var replyCopiedText: String?
    @Published var batchTranslateProgress: Double = 0
    @Published var aiTestRunning: Bool = false
    @Published var aiTestSuccess: Bool?
    @Published var aiTestMessage: String = ""
    @Published var connectorTestMessage: String = ""
    @Published var connectorTestSuccess: Bool?

    private let settings: AppSettings
    private let library: LibraryStore
    private let store: RecordingStore
    private let eventBus: ResonaEventBus
    private let llm: LLMClient
    private let translationService: TranslationService
    private let insightService: InsightService
    private let connectors = ConnectorRegistry()
    private var scout: ProactiveScoutTentacle?

    /// Composition-root hooks.
    var onError: ((String) -> Void)?
    /// Pet-voice hook: a 问问它 answer landed (spoken reply +
    /// bubble sync live in PetVoiceStore, wired by AppState).
    var onPetChatAnswer: ((String) -> Void)?
    /// Resolve a live (not yet library-listed) recording's folder.
    var liveDirectoryProvider: ((String) -> URL?)?
    /// Session facts for the Scout's narrow context.
    var sessionIsMeeting: () -> Bool = { false }
    var liveSegmentsProvider: () -> [Segment] = { [] }
    /// Id of the currently-live recording, nil between sessions.
    /// Sprouts from a previous session must not land in the new
    /// session's panel (they still persist to their own recording).
    var liveRecordingIDProvider: () -> String? = { nil }

    // Live minutes incremental state.
    private var minutesCursorID: UUID?
    /// Serializes minutes passes: a final pass queues behind an
    /// in-flight live pass instead of racing it for the same file
    /// and cursor. Plan/cursor are computed when the pass runs.
    private var minutesChain: Task<Void, Never>?
    /// Bumped per session; late live-minutes results from a previous
    /// session never paint the new session's draft.
    private var sessionGeneration = 0
    private var lastMinutesSegmentCount = 0
    private var lastMinutesUpdateAt: Date = .distantPast

    // Reply-sprout trigger state (ReplySproutPolicy decides;
    // this store owns timers and the LLM call).
    private var replyHasBaseline = false
    private var replyPendingSince: Date?
    private var replyPendingEntry: ScreenTextEntry?
    private var replyPendingRecordingID: String?
    private var replyTimerTask: Task<Void, Never>?
    private var replyTimerToken = 0
    /// In-flight generation, cancellable: a newer candidate,
    /// detach, pause or gate-off must kill it, and its result
    /// is identity-checked before publishing regardless.
    private var replyGenerationTask: Task<Void, Never>?
    private var replyGenerationToken = 0
    /// Cooldown / negative-cooldown horizon (per attachment;
    /// cleared on rebind). Dismiss snooze is the user's
    /// preference and survives rebinds.
    private var replyCooldownUntil: Date?
    private var replySnoozedUntil: Date?
    /// Composition-root fact: attached + continuous watching
    /// on + not paused. Pause/continuous-off also actively
    /// interrupt via replyWatchingInterrupted().
    var replyWatchingAllowed: () -> Bool = { true }

    // Live translation queue.
    private var translationQueue = TranslationQueuePolicy()
    private var translationJobs: [UUID: TranslationJob] = [:]
    private var translationGeneration = 0

    private struct TranslationJob {
        let segment: Segment
        let context: [Segment]
        let targetLanguage: String
        let generation: Int
        let apply: (String?, String?) -> Void
    }

    init(settings: AppSettings, library: LibraryStore,
         store: RecordingStore, eventBus: ResonaEventBus) {
        self.settings = settings
        self.library = library
        self.store = store
        self.eventBus = eventBus
        self.llm = LLMClient(settings: settings)
        self.translationService = TranslationService(client: llm)
        self.insightService = InsightService(client: llm)
        let scout = ProactiveScoutTentacle(context: ScoutContext(
            isEnabled: { [weak self] in self?.settings.proactiveScoutEnabled ?? false },
            isConfigured: { [weak self] in self?.isConfigured ?? false },
            isMeeting: { [weak self] in self?.sessionIsMeeting() ?? false },
            recentSegments: { [weak self] in self?.liveSegmentsProvider() ?? [] },
            screenContext: { [weak self] in self?.scoutScreenContext() ?? "" },
            search: { [weak self] query, recordingID, limit in
                guard let self else { return ConnectorSearchReport() }
                return await self.searchConnectors(
                    query: query, currentRecordingID: recordingID, perSourceLimit: limit)
            },
            makeClient: { [weak self] in
                // Fresh client so current provider/key settings apply.
                LLMClient(settings: self?.settings ?? AppSettings())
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

    // MARK: - Task state helpers

    func state(for task: AITaskDescriptor) -> AITaskState {
        taskStates[task.id] ?? .idle
    }

    private func transition(_ task: AITaskDescriptor, _ event: AITaskState.Event) {
        taskStates[task.id] = state(for: task).applying(event)
    }

    /// Clear per-selection task errors when the library selection
    /// moves (composition root forwards the library callback).
    func selectionChanged() {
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let insight = try await self.insightService.generate(
                    recording: snapshot.recording, segments: snapshot.segments,
                    screenTexts: self.llmScreenTexts(
                        directory: snapshot.directory))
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
                    try? self.store.save(recording: updatedRec,
                                         segments: snapshot.segments,
                                         in: snapshot.directory)
                    self.library.refresh()
                }
                self.transition(.insight, .succeed)
            } catch {
                self.transition(.insight, .fail("\(error)"))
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
        guard isConfigured else {
            transition(.questionAnswer, .start)
            transition(.questionAnswer, .fail(settings.l10n.t("qa.notConfigured")))
            return
        }
        transition(.questionAnswer, .start)
        let snapshot = library.snapshot(for: recording)
        let model = llm.modelName
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let answer = try await self.insightService.ask(
                    question: question, recording: snapshot.recording,
                    segments: snapshot.segments,
                    screenTexts: self.llmScreenTexts(
                        directory: snapshot.directory))
                let entry = QAEntry(
                    question: question, answer: answer,
                    createdAt: Date(), model: model)
                var updated = self.store.loadQAs(in: snapshot.directory)
                updated.insert(entry, at: 0)
                try? self.store.saveQAs(updated, in: snapshot.directory)
                if self.library.selectedRecordingID == recording.id {
                    self.library.applyQAs(updated, for: recording.id)
                    self.qaQuestion = ""
                }
                self.transition(.questionAnswer, .succeed)
            } catch {
                self.transition(.questionAnswer, .fail("\(error)"))
            }
        }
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

    // MARK: - Reply sprout (拟回复发芽)
    //
    // Attached to a chat window, a material OCR change arms a
    // stability timer (ReplySproutPolicy); when the content
    // settles, the configured LLM judges whether this is a
    // conversation with an unanswered message from the other
    // side and, only then, drafts one recommended reply plus
    // up to two alternatives. The bubble is copy-only — never
    // typed into the chat input, never sent. Gates, in order:
    // replySproutEnabled, screenTextToLLMEnabled (master gate:
    // off = screen text never leaves the machine, no draft),
    // LLM configured. Recording/quiet mode suppress the bubble
    // in the pet controller; the sprout is still recorded.

    /// One continuous-watching screen-text change landed
    /// (material entry, or a smaller change forwarded as a
    /// candidate frame so one new chat message in a dense
    /// window still triggers). Manual look-once never calls
    /// this. `recordingID` is where the sprout record belongs:
    /// the live recording, else today's daily 所见 record.
    func noteScreenTextForReplySprout(
        _ entry: ScreenTextEntry, recordingID: String?) {
        // A visible suggestion is stale once the conversation
        // moves on (user replied, new message…). Its sprout
        // record stays in the panel/record; the generic bubble
        // is suppressed for reply sprouts (isReplySprout), so
        // clearing here cannot resurrect it as a bubble.
        if replySuggestion != nil {
            replySuggestion = nil
            replyCopiedText = nil
        }
        guard replyGatesOpen() else {
            // Gate off: keep the baseline current so re-enabling
            // does not draft against ancient history, and cancel
            // anything pending/in flight — no text may leave.
            replyHasBaseline = true
            cancelReplyWork()
            return
        }
        // A newer candidate supersedes any in-flight draft:
        // cancel it so a stale reply can never publish over
        // the conversation that replaced it.
        cancelReplyGeneration()
        let now = Date()
        switch ReplySproutPolicy.decide(
            hasBaseline: replyHasBaseline, now: now,
            pendingSince: replyPendingSince,
            suppressedUntil: replySuppressedUntil()) {
        case .baseline:
            replyHasBaseline = true
        case .suppressed(let until):
            // Keep the candidate: re-check when suppression
            // ends instead of consuming the message silently.
            if replyPendingSince == nil {
                replyPendingSince = now
            }
            replyPendingEntry = entry
            replyPendingRecordingID = recordingID
            scheduleReplyTimer(
                delay: until.timeIntervalSince(now)
                    + ReplySproutPolicy.stabilityDelay)
        case .arm(let delay):
            if replyPendingSince == nil {
                replyPendingSince = now
            }
            replyPendingEntry = entry
            replyPendingRecordingID = recordingID
            scheduleReplyTimer(delay: delay)
        }
    }

    private func replyGatesOpen() -> Bool {
        settings.replySproutEnabled
            && settings.screenTextToLLMEnabled
            && isConfigured
            && attachedSource != nil
            && replyWatchingAllowed()
    }

    private func replySuppressedUntil() -> Date? {
        [replyCooldownUntil, replySnoozedUntil]
            .compactMap { $0 }.max()
    }

    private func scheduleReplyTimer(delay: Double) {
        replyTimerTask?.cancel()
        replyTimerToken += 1
        let token = replyTimerToken
        replyTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            guard !Task.isCancelled, let self,
                  self.replyTimerToken == token else { return }
            self.replyTimerTask = nil
            self.startReplyGeneration()
        }
    }

    private func cancelReplyTimer() {
        replyTimerToken += 1
        replyTimerTask?.cancel()
        replyTimerTask = nil
    }

    private func cancelReplyGeneration() {
        replyGenerationToken += 1
        replyGenerationTask?.cancel()
        replyGenerationTask = nil
    }

    /// Cancel timer + in-flight generation + pending candidate.
    private func cancelReplyWork() {
        cancelReplyTimer()
        cancelReplyGeneration()
        replyPendingEntry = nil
        replyPendingSince = nil
        replyPendingRecordingID = nil
    }

    private func resetReplySprout() {
        cancelReplyWork()
        replyHasBaseline = false
        replyCooldownUntil = nil
        replySuggestion = nil
        replyCopiedText = nil
    }

    /// Watching paused / continuous off / master gate off:
    /// stop everything now and rebuild the baseline on resume,
    /// so changes accumulated while paused are history, not a
    /// trigger. The visible bubble clears too.
    func replyWatchingInterrupted() {
        cancelReplyWork()
        replyHasBaseline = false
        replySuggestion = nil
        replyCopiedText = nil
    }

    /// Settings/menu toggled the feature off: cancel pending
    /// and in-flight work and clear the bubble at once.
    func replySproutSettingChanged() {
        if !settings.replySproutEnabled {
            replyWatchingInterrupted()
        }
    }

    /// User dismissed the bubble: snooze, per policy.
    func dismissReplySuggestion() {
        replySuggestion = nil
        replyCopiedText = nil
        replySnoozedUntil = Date().addingTimeInterval(
            ReplySproutPolicy.dismissSnooze)
    }

    /// Copy one suggested reply. This is the *only* action a
    /// suggestion offers — paste/send stays with the user.
    func copyReplySuggestion(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        replyCopiedText = text
    }

    private func startReplyGeneration() {
        guard replyGenerationTask == nil else {
            // Should not happen (new candidates cancel the old
            // generation), but never swallow a candidate.
            scheduleReplyTimer(delay: 2)
            return
        }
        replyGenerationToken += 1
        let token = replyGenerationToken
        replyGenerationTask = Task { @MainActor [weak self] in
            await self?.generateReplySuggestion(token: token)
            guard let self, self.replyGenerationToken == token
            else { return }
            self.replyGenerationTask = nil
        }
    }

    private func generateReplySuggestion(token: Int) async {
        guard let entry = replyPendingEntry else { return }
        let recordingID = replyPendingRecordingID
        let binding = attachedSource
        replyPendingEntry = nil
        replyPendingSince = nil
        replyPendingRecordingID = nil
        // Re-check every gate at fire time: toggles/pause may
        // have flipped while the stability timer slept.
        guard replyGatesOpen(),
              ReplySproutPolicy.mayGenerate(
                now: Date(),
                suppressedUntil: replySuppressedUntil())
        else { return }
        let l = settings.l10n
        let system = """
        你是 Resona 桌宠的后台发芽助手。用户把桌宠吸附在一个窗口上，\
        下面是该窗口的本地 OCR 文字（可能有识别误差、界面杂字）。\
        先判断：这是否是一个聊天对话窗口，且最新一条实质消息来自对方、\
        正在等用户回复（用户尚未回复、也不像正在输入）？\
        不是聊天、最新消息是用户自己发的、只是通知/广告/文档/代码、\
        或无法确定时，只输出 {"needed": false}，不要打扰。\
        是的话，站在用户立场拟回复：语气贴合上下文与双方关系，\
        语言与对方一致，简洁自然像真人打字，不要解释、不要客套模板，\
        每条不超过 120 字。\
        只输出 JSON：{"needed": true, "reply": "推荐回复", \
        "alternatives": ["备选1", "备选2"]}，备选与推荐语气或长短不同。
        """
        let user = "窗口：\(entry.sourceLabel)\n\n画面文字：\n"
            + ReplySproutPolicy.contextText(from: entry.text)
        let raw: String
        do {
            raw = try await LLMClient(settings: settings).chat(
                system: system, user: user, temperature: 0.4)
        } catch {
            // Silent, but negative-cooldown: a failing endpoint
            // must not be retried every OCR cycle. A cancelled
            // (superseded) request sets no cooldown.
            if !Task.isCancelled,
               replyGenerationToken == token {
                replyCooldownUntil = Date().addingTimeInterval(
                    ReplySproutPolicy.negativeCooldown)
            }
            return
        }
        // Identity check: superseded, detached/rebound (incl.
        // conversation switch), paused or gate-off while the
        // LLM was thinking — drop, never publish stale.
        guard !Task.isCancelled,
              replyGenerationToken == token,
              attachedSource == binding,
              replyGatesOpen()
        else { return }
        guard let suggestion = ReplySuggestionParser.parse(
            raw, sourceLabel: entry.sourceLabel)
        else {
            replyCooldownUntil = Date().addingTimeInterval(
                ReplySproutPolicy.negativeCooldown)
            return
        }
        replyCooldownUntil = Date().addingTimeInterval(
            ReplySproutPolicy.cooldown)
        replySuggestion = suggestion
        replyCopiedText = nil
        // Record through the existing sprout channel: panel +
        // Q&A persistence on the live/daily record (deletable
        // with it). Same id as the bubble; isReplySprout keeps
        // the generic bubble from ever re-showing it.
        var answer = suggestion.reply
        if !suggestion.alternatives.isEmpty {
            answer += "\n\n" + l.t("reply.alternatives") + "\n"
                + suggestion.alternatives
                    .map { "- \($0)" }.joined(separator: "\n")
        }
        answer += "\n\n> " + l.t("reply.copyOnlyNote")
        receiveSprout(LiveSproutItem(
            id: suggestion.id,
            title: l.tf("reply.sproutTitle", entry.sourceLabel),
            answer: answer, sources: [],
            isCopilotAnswer: false, isReplySprout: true),
            recordingID: recordingID)
    }

    /// OCR landed during a live session: fold it into the minutes
    /// now. With an LLM and enough transcript that is a normal
    /// (queued) minutes pass; otherwise the deterministic
    /// header + screen-text section alone becomes the draft, so
    /// the frame is visible even in listen-only/no-LLM mode and a
    /// later LLM pass strips and re-applies it.
    private var lastScreenMinutesLLMAt: Date = .distantPast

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

    // MARK: - Smart Minutes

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

    private func runMinutes(recording: Recording, segments: [Segment],
                            directory: URL, isFinal: Bool, live: Bool,
                            manual: Bool = false, generation: Int? = nil) {
        // Callers that enqueue after an await (post-session final)
        // must pass the generation captured at their entry, or a
        // late enqueue would adopt the new session's generation.
        let generation = generation ?? sessionGeneration
        let previous = minutesChain
        minutesChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.executeMinutes(
                recording: recording, segments: segments, directory: directory,
                isFinal: isFinal, live: live, manual: manual,
                generation: generation)
        }
    }

    private func executeMinutes(recording: Recording, segments: [Segment],
                                directory: URL, isFinal: Bool, live: Bool,
                                manual: Bool, generation: Int) async {
        // Non-live draft comes from this recording's folder, never
        // from whatever happens to be selected.
        let existing = live ? liveMinutesMarkdown
            : store.loadMinutesMarkdown(in: directory)
        // The cursor only describes the live draft; a saved recording
        // with an existing draft but no cursor gets a full pass. A
        // queued final pass for a previous session must not reuse
        // the new session's draft/cursor.
        let sameSession = generation == sessionGeneration
        // Perception context (blueprint §2.9): the recording's own
        // stamped source wins; the live binding is the fallback.
        // Screen texts merge session + persisted entries. The
        // managed header/section are stripped before the draft is
        // planned/fed to the LLM and re-applied deterministically
        // to the result — the model never authors the source line.
        let source = recording.sourceContext
            ?? (sameSession ? attachedSource : nil)
        let texts = mergedScreenTexts(directory: directory)
        let isChinese = settings.l10n.isChinese
        // Never generate from an empty transcript: a selection
        // that had not finished loading used to feed zero
        // segments into a full pass and overwrite minutes.md
        // on disk with an empty-context draft.
        guard !segments.isEmpty else {
            if manual {
                transition(.minutes, .start)
                transition(.minutes, .fail(
                    settings.l10n.t("minutes.noTranscript")))
            }
            return
        }
        let plan = MinutesPlanner.plan(
            segments: segments,
            existingDraft: live && !sameSession ? "" : existing,
            cursorID: live && sameSession ? minutesCursorID : nil)
        guard plan.mode != .upToDate else {
            // Transcript is folded, but a source/OCR frame may have
            // arrived since: refresh the managed parts without an
            // LLM pass.
            let recomposed = MinutesSourceComposer.applying(
                source: source, screenTexts: texts, to: existing,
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
                // Live pass already folded everything and saved to
                // disk but never applied; land it on the detail page.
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
        // Task state belongs to the current session's UI; a queued
        // pass from a previous session runs silently.
        if generation == sessionGeneration {
            transition(.minutes, .start)
        }
        do {
            let rawMD = try await insightService.generateMinutesMarkdown(
                recording: recording,
                segments: delta,
                existingMarkdown: plan.mode == .incremental
                    ? MinutesSourceComposer.strippingManaged(from: existing)
                    : "",
                isFinal: isFinal,
                source: source,
                screenTexts: settings.screenTextToLLMEnabled ? texts : [])
            guard !rawMD.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CaptureError.message(settings.l10n.t("minutes.emptyReply"))
            }
            let md = MinutesSourceComposer.applying(
                source: source, screenTexts: texts, to: rawMD,
                isChinese: isChinese)
            try store.saveMinutesMarkdown(md, in: directory)
            // Re-check after the await: the session may have rolled
            // over while the LLM was thinking. The file/apply below
            // are recording-addressed and always safe; the live
            // draft/cursor are not.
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
        } catch {
            if generation == sessionGeneration {
                transition(.minutes, .fail("\(error)"))
            }
        }
    }

    func copyMinutes(_ markdown: String) {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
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
        let entries = library.recordings
            .filter { $0.startedAt >= start && $0.kind != .screenWatch }
            .sorted { $0.startedAt < $1.startedAt }
            .map { recording in
                let snapshot = library.snapshot(for: recording)
                return (recording: recording,
                        segments: snapshot.segments,
                        insight: snapshot.insight)
            }
        guard !entries.isEmpty else {
            digestStatus = settings.l10n.t("digest.empty")
            return
        }
        transition(.digest, .start)
        digestStatus = nil
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let label = weekly
            ? "\(formatter.string(from: start)) ~ \(formatter.string(from: Date()))"
            : formatter.string(from: Date())
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let body = try await self.insightService.digest(
                    periodLabel: label, entries: entries)
                let support = FileManager.default.urls(
                    for: .applicationSupportDirectory, in: .userDomainMask
                ).first!
                let dir = support.appendingPathComponent("Resona/digests", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let name = "\(weekly ? "weekly" : "daily")-\(formatter.string(from: Date())).md"
                let url = dir.appendingPathComponent(name)
                try "# Resona \(label)\n\n\(body)".write(
                    to: url, atomically: true, encoding: .utf8)
                self.digestStatus = self.settings.l10n.tf("digest.saved", url.path)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                self.transition(.digest, .succeed)
            } catch {
                self.digestStatus = "\(error)"
                self.transition(.digest, .fail("\(error)"))
            }
        }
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
                || settings.autoMinutesOnStop
        else { return }
        let generation = sessionGeneration
        let wantTitle = settings.autoTitleOnStop
        let wantSummary = settings.autoSummaryOnStop
        let wantMinutes = settings.autoMinutesOnStop
        Task { @MainActor [weak self] in
            guard let self else { return }
            if wantTitle || wantSummary {
                let result: (title: String?, summary: String?)?
                do {
                    result = try await self.insightService.summarizeTitleAndDescription(
                        recording: recording, segments: segments)
                } catch {
                    result = nil
                    self.noteScoutFailure("\(error)")
                }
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
                        try? self.store.save(recording: updated, segments: segments,
                                             in: directory)
                        self.library.refresh()
                    }
                }
            }
            if wantMinutes {
                self.runMinutes(recording: recording, segments: segments,
                                directory: directory, isFinal: true, live: live,
                                generation: generation)
            }
        }
    }

    // MARK: - Copilot + sprouts

    func askCopilot(question: String, contextSegments: [Segment],
                    recordingID: String?,
                    attachedScreenEntry: ScreenTextEntry? = nil) {
        runCopilot(question: question,
                   contextSegments: contextSegments,
                   recordingID: recordingID,
                   attachedScreenEntry: attachedScreenEntry,
                   // Main-window Copilot keeps its accumulated
                   // session screen context (v0.14.5 behaviour);
                   // only the pet-chat path is explicit-only.
                   explicitScreenContext: attachedScreenEntry != nil,
                   history: [],
                   onAnswer: nil, onFailure: nil)
    }

    /// "问问它" chat turn: appends to the pet chat stream,
    /// carries prior Q&A as follow-up context only while the
    /// screen-text gate is on and a fresh frame is in context
    /// (PetChatPolicy — paused/gate-off never resurrects old
    /// screen-derived context), and surfaces failures in the
    /// stream instead of a toast behind the panel.
    @discardableResult
    func askPetChat(question: String, contextSegments: [Segment],
                    recordingID: String?,
                    attachedScreenEntry: ScreenTextEntry?,
                    contextKey: String) -> Bool {
        let trimmed = question.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !state(for: .copilot).isRunning else { return false }
        if petChatContextKey != contextKey {
            petChatMessages = []
            petChatContextKey = contextKey
        }
        let history = PetChatPolicy.history(
            messages: petChatMessages,
            screenContextAllowed: attachedScreenEntry != nil
                && settings.screenTextToLLMEnabled)
        petChatMessages = PetChatPolicy.capped(
            petChatMessages + [PetChatMessage(role: .user,
                                              text: trimmed)])
        runCopilot(question: trimmed,
                   contextSegments: contextSegments,
                   recordingID: recordingID,
                   attachedScreenEntry: attachedScreenEntry,
                   explicitScreenContext: true,
                   history: history,
                   onAnswer: { [weak self] item in
                       guard let self else { return }
                       self.petChatMessages = PetChatPolicy.capped(
                           self.petChatMessages + [PetChatMessage(
                               role: .assistant, text: item.answer)])
                       self.onPetChatAnswer?(item.answer)
                   },
                   onFailure: { [weak self] message in
                       guard let self else { return }
                       self.petChatMessages = PetChatPolicy.capped(
                           self.petChatMessages + [PetChatMessage(
                               role: .error, text: message)])
                   })
        return true
    }

    func clearPetChat() {
        petChatMessages = []
    }

    private func runCopilot(
        question: String, contextSegments: [Segment],
        recordingID: String?,
        attachedScreenEntry: ScreenTextEntry?,
        explicitScreenContext: Bool,
        history: [(question: String, answer: String)],
        onAnswer: ((LiveSproutItem) -> Void)?,
        onFailure: ((String) -> Void)?
    ) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state(for: .copilot).isRunning else { return }
        guard isConfigured else {
            let message = settings.l10n.t("error.aiNotConfigured")
            if let onFailure { onFailure(message) }
            else { onError?(message) }
            return
        }
        transition(.copilot, .start)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let scout = self.scout else {
                // Never leave Copilot stuck in .running (the
                // chat send button would stay dead forever).
                let message = self.settings.l10n.t(
                    "error.aiNotConfigured")
                if let onFailure { onFailure(message) }
                else { self.onError?(message) }
                self.transition(.copilot, .fail(message))
                return
            }
            do {
                // "问问它": the latest attached-window frame,
                // only through the screen-text-to-LLM gate.
                // Explicit context (possibly empty): the ask-pet
                // path must never fall back to accumulated
                // session screen texts — paused / gate-off /
                // no fresh frame means no screen text is sent.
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
                let item = try await scout.answerCopilot(
                    question: trimmed, recentSegments: contextSegments,
                    recordingID: recordingID,
                    screenContextOverride: override,
                    history: history)
                self.receiveSprout(item, recordingID: recordingID)
                onAnswer?(item)
                self.transition(.copilot, .succeed)
            } catch {
                if let onFailure { onFailure("\(error)") }
                else { self.onError?("\(error)") }
                self.transition(.copilot, .fail("\(error)"))
            }
        }
    }

    /// Sprout sink for Scout/Copilot: publish to the panel, persist
    /// as Q&A on the recording, and announce on the event bus.
    private func receiveSprout(_ item: LiveSproutItem, recordingID: String?) {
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
        query: String, currentRecordingID: String?, perSourceLimit: Int
    ) async -> ConnectorSearchReport<SourceHit> {
        let library = self.library
        let context = ConnectorContext(
            historyQuery: { query, excludeID, limit in
                library.historyHits(
                    query: query, excludeRecordingID: excludeID, limit: limit)
            },
            currentRecordingID: currentRecordingID)
        return await connectors.searchAll(
            query: query, settings: settings, context: context,
            perSourceLimit: perSourceLimit)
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
            self?.connectorTestSuccess = ok
            self?.connectorTestMessage = msg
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
        aiTestRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ms = try await client.testConnection()
                self.aiTestSuccess = true
                self.aiTestMessage = self.settings.l10n.tf("ai.testSuccess", ms)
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
    func translateSelectedRecording() {
        guard !state(for: .batchTranslation).isRunning,
              let recording = library.selectedRecording else { return }
        let service = TranslationService(client: LLMClient(settings: settings))
        guard service.isConfigured else { return }
        let snapshot = library.snapshot(for: recording)
        let pending = snapshot.segments.filter {
            ($0.translation ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            var completed = 0
            var failures = 0
            let total = Double(pending.count)
            await withTaskGroup(of: (UUID, String?).self) { group in
                var iterator = pending.makeIterator()
                var inFlight = 0
                func addNext() {
                    guard let segment = iterator.next() else { return }
                    inFlight += 1
                    let index = allSegments.firstIndex { $0.id == segment.id } ?? 0
                    let context = Array(allSegments[max(0, index - 3)..<index])
                    group.addTask {
                        let translated = try? await service.translate(
                            segment, context: context, targetLanguage: targetLang)
                        return (segment.id, translated)
                    }
                }
                for _ in 0..<min(3, pending.count) { addNext() }
                for await (segmentID, translated) in group {
                    inFlight -= 1
                    completed += 1
                    self.batchTranslateProgress = Double(completed) / total
                    if translated?.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty != false {
                        failures += 1
                    }
                    if let translated,
                       !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.library.updateSelectedSegments(for: recording.id) { selected in
                            if let idx = selected.firstIndex(where: { $0.id == segmentID }) {
                                selected[idx].translation = translated
                            }
                        }
                    }
                    addNext()
                }
            }
            if self.library.selectedRecordingID == recording.id {
                // Save against the freshest recording value so a
                // rename/summary during the batch is not reverted.
                let fresh = self.library.selectedRecording ?? recording
                do {
                    try self.store.save(
                        recording: fresh,
                        segments: self.library.selectedSegments, in: directory)
                } catch {
                    self.onError?("\(error)")
                }
            }
            if failures > 0 {
                self.onError?(self.settings.l10n.tf(
                    "translation.batchFailed", failures))
            }
            self.transition(.batchTranslation, .succeed)
        }
    }
}
