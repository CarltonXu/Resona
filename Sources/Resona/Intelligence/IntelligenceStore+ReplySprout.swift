import AppKit
import Foundation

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

extension IntelligenceStore {
    func noteScreenTextForReplySprout(
        _ entry: ScreenTextEntry, recordingID: String?) {
        if replySuggestion != nil {
            setReplySuggestion(nil, copiedText: nil)
        }
        guard replyGatesOpen() else {
            replyHasBaseline = true
            cancelReplyWork()
            return
        }
        cancelReplyGeneration()
        let now = Date()
        switch ReplySproutPolicy.decide(
            hasBaseline: replyHasBaseline, now: now,
            pendingSince: replyPendingSince,
            suppressedUntil: replySuppressedUntil()) {
        case .baseline:
            replyHasBaseline = true
        case .suppressed(let until):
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

    func cancelReplyWork() {
        cancelReplyTimer()
        cancelReplyGeneration()
        replyPendingEntry = nil
        replyPendingSince = nil
        replyPendingRecordingID = nil
    }

    func resetReplySprout() {
        cancelReplyWork()
        replyHasBaseline = false
        replyCooldownUntil = nil
        setReplySuggestion(nil, copiedText: nil)
    }

    func replyWatchingInterrupted() {
        cancelReplyWork()
        replyHasBaseline = false
        setReplySuggestion(nil, copiedText: nil)
    }

    /// User is actively composing a reply in the attached window:
    /// cancel pending sprout work so Resona never interrupts.
    func noteUserTypingInAttachedWindow() {
        cancelReplyWork()
    }

    func replySproutSettingChanged() {
        if !settings.replySproutEnabled {
            replyWatchingInterrupted()
        }
    }

    func dismissReplySuggestion() {
        setReplySuggestion(nil, copiedText: nil)
        replySnoozedUntil = Date().addingTimeInterval(
            ReplySproutPolicy.dismissSnooze)
    }

    func copyReplySuggestion(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        setReplyCopiedText(text)
    }

    func markReplyFilled(_ text: String) {
        setReplyFilledText(text)
    }

    private func startReplyGeneration() {
        guard replyGenerationTask == nil else {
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
            raw = try await LLMClient.fastTask(settings: settings).chat(
                system: system, user: user, temperature: 0.4)
        } catch {
            if !Task.isCancelled,
               replyGenerationToken == token {
                replyCooldownUntil = Date().addingTimeInterval(
                    ReplySproutPolicy.negativeCooldown)
            }
            return
        }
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
        setReplySuggestion(suggestion, copiedText: nil)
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
}
