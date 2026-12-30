import Foundation

// MARK: - PerceptionStore: manual OCR, continuous watching & notices

extension PerceptionStore {
    // MARK: Manual one-frame OCR

    /// "看一眼画面文字": capture the attached window once, OCR
    /// locally, hand the cleaned entry to the composition root.
    /// Permission denial degrades to listen-only with a visible
    /// notice — recording is never blocked by the eye.
    func captureScreenText() {
        guard let context = attached, let windowID = attachedWindowID,
              !isOCRRunning else { return }
        guard !attachedOffSpace else {
            showNotice(l.t("attach.offSpacePaused"))
            return
        }
        updatePermissionState()
        setOCRRunning(true)
        setLastCaptureAttemptAt(Date())
        showNotice(l.t("attach.ocrRunning"), duration: 30)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setOCRRunning(false) }

            // L1 fast path: bounded Accessibility tree read before screen-capture OCR.
            if self.accessibilityTrusted, let pid = self.attachedPID {
                let snapshot = await self.service.readAccessibilitySnapshot(
                    pid: pid, windowFrame: self.attachedWindowFrame)
                guard self.isAttached,
                      self.attachedWindowID == windowID,
                      !self.watchingPaused,
                      !self.attachedOffSpace else { return }
                let isTyping = self.typingTracker.update(
                    focusedText: snapshot.focusedInputText, now: Date())
                if isTyping {
                    self.onUserTypingDetected?()
                }
                let title = self.attached?.windowTitle ?? context.windowTitle
                if HybridPerceptionPolicy.isSubstantialAXText(
                    snapshot.lines, windowTitle: title) {
                    self.setCaptureSource(.ax)
                    self.applyManualCaptureLines(snapshot.lines, context: context)
                    return
                }
            }

            self.setCaptureSource(.none)
            if !self.screenCaptureAuthorized {
                UserDefaults.standard.set(
                    true, forKey: Self.askedScreenCaptureKey)
                let granted = self.service.requestScreenCapture()
                self.updatePermissionState()
                guard granted && self.screenCaptureAuthorized else {
                    self.showNotice(self.l.t("attach.permissionNeeded"),
                                    duration: 10)
                    return
                }
                self.startContinuousWatchingIfNeeded()
            }

            do {
                let lines = try await self.service
                    .captureScreenTextLines(windowID: windowID)
                guard self.isAttached,
                      self.attachedWindowID == windowID,
                      !self.watchingPaused,
                      !self.attachedOffSpace else { return }
                self.setCaptureSource(.ocr)
                self.applyManualCaptureLines(lines, context: context)
            } catch PerceptionServiceError.screenCaptureDenied {
                self.updatePermissionState()
                self.showNotice(self.l.t("attach.permissionNeeded"),
                                duration: 10)
            } catch {
                self.incrementCaptureFailures()
                self.showNotice(self.l.t("attach.ocrFailed"))
            }
        }
    }

    private func applyManualCaptureLines(
        _ lines: [String], context: AttachedWindowContext
    ) {
        recordSuccessfulFrame()
        let text = OCRTextCleaner.clean(lines: lines)
        guard !text.isEmpty else {
            showNotice(l.t("attach.ocrEmpty"))
            return
        }
        noteSummary(of: text)
        let entry = ScreenTextEntry(
            capturedAt: Date(), appName: context.appName,
            windowTitle: attached?.windowTitle ?? context.windowTitle,
            text: text)
        setLatestScreenEntry(entry)
        let isNew = onScreenText?(entry, false)
            ?? queuePendingScreenText(entry)
        if isNew {
            incrementEntriesThisAttach()
            emitCharGrab(text: text)
        }
        showNotice(isNew
            ? l.tf("attach.ocrDone", text.count)
            : l.t("attach.ocrDuplicate"))
    }

    func noteSummary(of text: String) {
        let summary = ContinuousWatchPolicy.summary(of: text)
        guard summary != latestScreenSummary else { return }
        setLatestSummary(summary, at: Date())
    }

    /// Record & dedupe OCR taken outside a live session (for standalone daily 所见记录).
    @discardableResult
    func queuePendingScreenText(_ entry: ScreenTextEntry) -> Bool {
        let merged = OCRTextCleaner.merging(entry, into: pendingScreenTexts)
        pendingScreenTexts = OCRTextCleaner.capped(merged.entries)
        return merged.changed
    }

    /// Clears and returns the pre-session OCR buffer when starting/resetting a session.
    func takePendingScreenTexts() -> [ScreenTextEntry] {
        defer { pendingScreenTexts = [] }
        return pendingScreenTexts
    }

    func openScreenCaptureSettings() {
        service.openScreenCaptureSettings()
    }

    // MARK: Continuous watching (sustained perception)

    func pauseWatching() {
        guard isAttached, !watchingPaused else { return }
        setWatchingPaused(true)
        setLatestScreenEntry(nil)
        lastGrabText = ""
        onWatchingInterrupted?()
        showNotice(l.t("attach.watchingPaused"))
    }

    func resumeWatching() {
        guard isAttached, watchingPaused else { return }
        setWatchingPaused(false)
        lastContinuousText = ""
        lastFrameSignature = []
        staticHeartbeat.reset()
        onWatchingInterrupted?()
        lastContinuousCaptureAt = nil
        showNotice(l.t("attach.watchingResumed"))
        stopContinuousWatching()
        startContinuousWatchingIfNeeded()
    }

    func setContinuousWatchingEnabled(_ enabled: Bool) {
        settings.continuousWatchingEnabled = enabled
        continuousSettingChanged()
        if enabled, isAttached, !canWatchScreenContent {
            UserDefaults.standard.set(
                true, forKey: Self.askedScreenCaptureKey)
            let granted = service.requestScreenCapture()
            updatePermissionState()
            if granted && screenCaptureAuthorized {
                startContinuousWatchingIfNeeded()
            } else {
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
            }
        }
    }

    func continuousSettingChanged() {
        if settings.continuousWatchingEnabled {
            lastContinuousText = ""
            lastFrameSignature = []
            staticHeartbeat.reset()
            onWatchingInterrupted?()
            startContinuousWatchingIfNeeded()
        } else {
            stopContinuousWatching()
            onWatchingInterrupted?()
        }
    }

    func startContinuousWatchingIfNeeded() {
        guard ContinuousWatchPolicy.shouldStart(
            attached: isAttached,
            enabled: settings.continuousWatchingEnabled,
            alreadyRunning: continuousTask != nil)
        else { return }
        updatePermissionState()
        guard canWatchScreenContent else { return }
        let generation = continuousGate.begin()
        continuousTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                for: .seconds(ContinuousWatchPolicy.initialDelay))
            while !Task.isCancelled {
                guard let self, self.isAttached,
                      self.continuousGate.isCurrent(generation)
                else { break }
                await self.continuousCaptureOnce()
                let delay = self.lastCaptureUsedAX
                    ? ContinuousWatchPolicy.axInterval
                    : ContinuousWatchPolicy.interval
                try? await Task.sleep(for: .seconds(delay))
            }
            if let self, self.continuousGate.isCurrent(generation) {
                self.continuousTask = nil
            }
        }
    }

    func stopContinuousWatching() {
        continuousGate.invalidate()
        continuousTask?.cancel()
        continuousTask = nil
    }

    private func continuousCaptureOnce() async {
        updatePermissionState()
        let activeInterval = lastCaptureUsedAX
            ? ContinuousWatchPolicy.axInterval
            : ContinuousWatchPolicy.interval
        guard !isOCRRunning,
              let context = attached, let windowID = attachedWindowID,
              ContinuousWatchPolicy.shouldCapture(
                now: Date(), lastCaptureAt: lastContinuousCaptureAt,
                attached: isAttached, paused: watchingPaused,
                enabled: settings.continuousWatchingEnabled,
                authorized: canWatchScreenContent,
                offSpace: attachedOffSpace,
                minInterval: activeInterval)
        else { return }
        lastContinuousCaptureAt = Date()
        setLastCaptureAttemptAt(Date())

        // L1: try fast bounded Accessibility read before expensive screenshot + Vision OCR.
        if accessibilityTrusted, let pid = attachedPID {
            let snapshot = await service.readAccessibilitySnapshot(
                pid: pid, windowFrame: attachedWindowFrame)
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let isTyping = typingTracker.update(
                focusedText: snapshot.focusedInputText, now: Date())
            if isTyping {
                onUserTypingDetected?()
            }
            let title = attached?.windowTitle ?? context.windowTitle
            if HybridPerceptionPolicy.isSubstantialAXText(
                snapshot.lines, windowTitle: title) {
                let text = OCRTextCleaner.clean(lines: snapshot.lines)
                if !text.isEmpty {
                    setCaptureSource(.ax)
                    continuousFailures = 0
                    recordSuccessfulFrame()
                    processContinuousText(
                        text, context: context,
                        allowReplySprout: !isTyping)
                    return
                }
            }
        }

        guard screenCaptureAuthorized else {
            setCaptureSource(.none)
            return
        }

        do {
            let frame = try await service.captureWindowFrame(
                windowID: windowID, maxWidth: 1600)
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            setCachedWindowFrame(windowID: windowID, image: frame)
            let signature = WindowAttachService
                .frameSignature(of: frame)
            let frameChanged = FrameDiffPolicy.isChanged(
                previous: lastFrameSignature, next: signature)
            if let current = attached,
               current.bundleID == "com.tencent.xinWeChat",
               current.windowTitle.isEmpty || current.windowTitle == "微信" || current.windowTitle == "WeChat" || frameChanged,
               let headerTitle = await service.detectWeChatHeaderTitle(in: frame),
               !headerTitle.isEmpty {
                updateAttachedTitle(headerTitle)
            }
            if !frameChanged,
               !staticHeartbeat.heartbeatDue(now: Date()) {
                if let entry = latestScreenEntry {
                    setLatestScreenEntry(ScreenTextEntry(
                        capturedAt: Date(),
                        appName: entry.appName,
                        windowTitle: entry.windowTitle,
                        text: entry.text))
                }
                return
            }
            if frameChanged { staticHeartbeat.noteChange() }
            let lines = try await service
                .recognizeScreenText(in: frame)
            lastFrameSignature = signature
            staticHeartbeat.noteOCR(at: Date())
            setCaptureSource(.ocr)
            continuousFailures = 0
            recordSuccessfulFrame()
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let text = OCRTextCleaner.clean(lines: lines)
            guard !text.isEmpty else { return }
            processContinuousText(text, context: context, allowReplySprout: true)
        } catch PerceptionServiceError.screenCaptureDenied {
            stopContinuousWatching()
            updatePermissionState()
            if !continuousNoticeShown {
                continuousNoticeShown = true
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
            }
        } catch PerceptionServiceError.windowNotFound {
            stopContinuousWatching()
        } catch {
            continuousFailures += 1
            setConsecutiveCaptureFailures(continuousFailures)
            if continuousFailures
                >= ContinuousWatchPolicy.maxConsecutiveFailures {
                stopContinuousWatching()
                if !continuousNoticeShown {
                    continuousNoticeShown = true
                    showNotice(l.t("attach.ocrFailed"), duration: 10)
                }
            }
        }
    }

    private func processContinuousText(
        _ text: String,
        context: AttachedWindowContext,
        allowReplySprout: Bool
    ) {
        noteSummary(of: text)
        let title = attached?.windowTitle ?? context.windowTitle
        setLatestScreenEntry(ScreenTextEntry(
            capturedAt: Date(), appName: context.appName,
            windowTitle: title, text: text))
        if OCRTextCleaner.comparisonKey(text)
            != OCRTextCleaner.comparisonKey(lastGrabText) {
            emitCharGrab(text: text)
        }
        lastGrabText = text
        guard ContinuousWatchPolicy.isMaterialChange(
            previous: lastContinuousText, next: text)
        else {
            let addedText = Self.addedSubstantiveText(
                previous: lastContinuousText, next: text)
            if !addedText.isEmpty {
                let incEntry = ScreenTextEntry(
                    capturedAt: Date(),
                    appName: context.appName,
                    windowTitle: title,
                    text: addedText)
                lastContinuousText = text
                let isNew = onScreenText?(incEntry, allowReplySprout)
                    ?? queuePendingScreenText(incEntry)
                if isNew { incrementEntriesThisAttach() }
                if allowReplySprout {
                    onReplyCandidateFrame?(ScreenTextEntry(
                        capturedAt: Date(),
                        appName: context.appName,
                        windowTitle: title,
                        text: text))
                }
            }
            return
        }
        if OCRSimilarity.isNearDuplicate(
            previous: lastContinuousText, next: text) {
            let addedText = Self.addedSubstantiveText(
                previous: lastContinuousText, next: text)
            if !addedText.isEmpty {
                let incEntry = ScreenTextEntry(
                    capturedAt: Date(),
                    appName: context.appName,
                    windowTitle: title,
                    text: addedText)
                lastContinuousText = text
                let isNew = onScreenText?(incEntry, allowReplySprout)
                    ?? queuePendingScreenText(incEntry)
                if isNew { incrementEntriesThisAttach() }
                if allowReplySprout {
                    onReplyCandidateFrame?(ScreenTextEntry(
                        capturedAt: Date(),
                        appName: context.appName,
                        windowTitle: title,
                        text: text))
                }
            } else {
                lastContinuousText = text
            }
            return
        }
        lastContinuousText = text
        let entry = ScreenTextEntry(
            capturedAt: Date(), appName: context.appName,
            windowTitle: title, text: text)
        let isNew = onScreenText?(entry, allowReplySprout)
            ?? queuePendingScreenText(entry)
        if isNew { incrementEntriesThisAttach() }
    }

    private static func addedSubstantiveText(previous: String,
                                             next: String) -> String {
        guard !previous.isEmpty else { return "" }
        let prev = Set(previous.split(separator: "\n").map {
            OCRTextCleaner.comparisonKey(String($0))
        })
        let added = next.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                let key = OCRTextCleaner.comparisonKey(line)
                return key.count >= 4 && !prev.contains(key)
            }
        return added.joined(separator: "\n")
    }

    func emitCharGrab(text: String) {
        bumpCharGrab(sample: String(text.prefix(48)))
    }

    // MARK: Notice

    func showNotice(_ text: String, duration: Double = 6) {
        setNoticeText(text)
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.setNoticeText(nil)
        }
    }
}
