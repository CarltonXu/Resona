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
        if !screenCaptureAuthorized {
            UserDefaults.standard.set(
                true, forKey: Self.askedScreenCaptureKey)
            let granted = service.requestScreenCapture()
            updatePermissionState()
            guard granted && screenCaptureAuthorized else {
                showNotice(l.t("attach.permissionNeeded"), duration: 10)
                return
            }
            startContinuousWatchingIfNeeded()
        }
        setOCRRunning(true)
        setLastCaptureAttemptAt(Date())
        showNotice(l.t("attach.ocrRunning"), duration: 30)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setOCRRunning(false) }
            do {
                let lines = try await self.service
                    .captureScreenTextLines(windowID: windowID)
                guard self.isAttached,
                      self.attachedWindowID == windowID,
                      !self.watchingPaused,
                      !self.attachedOffSpace else { return }
                self.recordSuccessfulFrame()
                let text = OCRTextCleaner.clean(lines: lines)
                guard !text.isEmpty else {
                    self.showNotice(self.l.t("attach.ocrEmpty"))
                    return
                }
                self.noteSummary(of: text)
                let entry = ScreenTextEntry(
                    capturedAt: Date(), appName: context.appName,
                    windowTitle: context.windowTitle, text: text)
                self.setLatestScreenEntry(entry)
                let isNew = self.onScreenText?(entry, false)
                    ?? self.queuePendingScreenText(entry)
                if isNew {
                    self.incrementEntriesThisAttach()
                    self.emitCharGrab(text: text)
                }
                self.showNotice(isNew
                    ? self.l.tf("attach.ocrDone", text.count)
                    : self.l.t("attach.ocrDuplicate"))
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

    func noteSummary(of text: String) {
        let summary = ContinuousWatchPolicy.summary(of: text)
        guard summary != latestScreenSummary else { return }
        setLatestSummary(summary, at: Date())
    }

    /// Queue OCR taken outside a live session for the next one.
    @discardableResult
    func queuePendingScreenText(_ entry: ScreenTextEntry) -> Bool {
        let merged = OCRTextCleaner.merging(entry, into: pendingScreenTexts)
        pendingScreenTexts = OCRTextCleaner.capped(merged.entries)
        return merged.changed
    }

    /// Composition root drains pending OCR into a new session.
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
        if enabled, isAttached, !screenCaptureAuthorized {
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
        guard screenCaptureAuthorized else { return }
        let generation = continuousGate.begin()
        continuousTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                for: .seconds(ContinuousWatchPolicy.initialDelay))
            while !Task.isCancelled {
                guard let self, self.isAttached,
                      self.continuousGate.isCurrent(generation)
                else { break }
                await self.continuousCaptureOnce()
                try? await Task.sleep(
                    for: .seconds(ContinuousWatchPolicy.interval))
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
        guard !isOCRRunning,
              let context = attached, let windowID = attachedWindowID,
              ContinuousWatchPolicy.shouldCapture(
                now: Date(), lastCaptureAt: lastContinuousCaptureAt,
                attached: isAttached, paused: watchingPaused,
                enabled: settings.continuousWatchingEnabled,
                authorized: screenCaptureAuthorized,
                offSpace: attachedOffSpace)
        else { return }
        lastContinuousCaptureAt = Date()
        setLastCaptureAttemptAt(Date())
        do {
            let frame = try await service.captureWindowFrame(
                windowID: windowID, maxWidth: 1600)
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let signature = WindowAttachService
                .frameSignature(of: frame)
            let frameChanged = FrameDiffPolicy.isChanged(
                previous: lastFrameSignature, next: signature)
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
            continuousFailures = 0
            recordSuccessfulFrame()
            guard isAttached, attachedWindowID == windowID,
                  !watchingPaused, !attachedOffSpace else { return }
            let text = OCRTextCleaner.clean(lines: lines)
            guard !text.isEmpty else { return }
            noteSummary(of: text)
            setLatestScreenEntry(ScreenTextEntry(
                capturedAt: Date(), appName: context.appName,
                windowTitle: attached?.windowTitle
                    ?? context.windowTitle,
                text: text))
            if OCRTextCleaner.comparisonKey(text)
                != OCRTextCleaner.comparisonKey(lastGrabText) {
                emitCharGrab(text: text)
            }
            lastGrabText = text
            guard ContinuousWatchPolicy.isMaterialChange(
                previous: lastContinuousText, next: text)
            else {
                if Self.hasAddedLines(
                    previous: lastContinuousText, next: text) {
                    lastContinuousText = text
                    onReplyCandidateFrame?(ScreenTextEntry(
                        capturedAt: Date(),
                        appName: context.appName,
                        windowTitle: attached?.windowTitle
                            ?? context.windowTitle,
                        text: text))
                }
                return
            }
            if OCRSimilarity.isNearDuplicate(
                previous: lastContinuousText, next: text) {
                lastContinuousText = text
                return
            }
            lastContinuousText = text
            let entry = ScreenTextEntry(
                capturedAt: Date(), appName: context.appName,
                windowTitle: attached?.windowTitle
                    ?? context.windowTitle,
                text: text)
            let isNew = onScreenText?(entry, true)
                ?? queuePendingScreenText(entry)
            if isNew { incrementEntriesThisAttach() }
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

    private static func hasAddedLines(previous: String,
                                      next: String) -> Bool {
        guard !previous.isEmpty else { return false }
        let prev = Set(previous.split(separator: "\n").map {
            OCRTextCleaner.comparisonKey(String($0))
        })
        return next.split(separator: "\n").contains {
            let key = OCRTextCleaner.comparisonKey(String($0))
            return !key.isEmpty && !prev.contains(key)
        }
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
