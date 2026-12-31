import Combine
import Foundation
import SwiftUI

/// Composition-root wiring for the pet voice domain.
///
/// This is the only place that knows both PetVoiceStore and
/// the other domains: it injects the store's action closures,
/// observes the settings that reconcile listening, routes
/// fast commands to Session/Perception/presentation, strips
/// wake phrases from live transcripts, and speaks 问问它
/// answers. AppState itself only creates the store and calls
/// `bindVoice()` — voice logic does not accumulate there.
extension AppState {
    func bindVoice() {
        var cursorHost: NSHostingView<PetVoiceCursorBadge>?
        Publishers.CombineLatest4(voice.$continuousVoiceMode, voice.$isCommandListening,
                                  voice.$micIsRunning, voice.$isSpeaking)
            .combineLatest(voice.$awaitingContinuousAnswer, voice.$partialText)
            .map { flags, awaiting, partial in
                VoiceCursorState.resolve(continuous: flags.0, listening: flags.1,
                                         micRunning: flags.2, speaking: flags.3,
                                         awaitingAnswer: awaiting, partial: partial)
            }
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self else { return }
                guard state != .hidden else {
                    DesktopActionHUD.setVoiceBadge(nil)
                    cursorHost = nil
                    return
                }
                let badge = PetVoiceCursorBadge(state: state, meterState: voice.meterState,
                                                language: settings.l10n)
                if let cursorHost {
                    cursorHost.rootView = badge
                } else {
                    cursorHost = NSHostingView(rootView: badge)
                }
                if case .transcript = state {
                    DesktopActionHUD.dismissFinishedResult()
                }
                DesktopActionHUD.setVoiceBadge(cursorHost)
            }
            .store(in: &voiceCancellables)

        voice.bind(actions: PetVoiceActions(
            execute: { [weak self] route in
                self?.executeVoiceCommand(route)
            },
            ask: { [weak self] question in
                guard let self,
                      (intelligence.canRunCopilotWithCurrentMode
                       || InstantDesktopRouter.canHandleWithoutLLM(question))
                else { return false }
                pet.openChatFromVoice()
                return askPetAboutAttachedWindow(question)
            },
            isRecording: { [weak self] in
                self?.session.isActive ?? false
            },
            isFinalizing: { [weak self] in
                self?.session.isFinalizing ?? false
            },
            isSpeakerphoneAudioPlaying: { [weak self] in
                guard let self, self.session.isRecording,
                      let lastSys = self.session.lastSystemActiveAt
                else { return false }
                return Date().timeIntervalSince(lastSys) < 1.5
                    && !AudioOutputRouter.isHeadphonesConnected()
            },
            isChatOpen: { [weak self] in
                self?.pet.chatOpen ?? false
            },
            reactToWake: { [weak self] in
                guard let self else { return }
                if !settings.showOctopusPet {
                    settings.showOctopusPet = true
                    pet.updateVisibility(appState: self)
                }
                pet.reactToWake()
            },
            wakeModelDir: { [weak self] in
                self?.setup.wakeModelDirectory
            },
            ensureWakeModel: { [weak self] in
                self?.setup.runWakeWordSetup()
            }
        ))

        // Rename is typed character by character; debounce so
        // the spotter rebuilds once, for the settled name.
        settings.$petName
            .dropFirst()
            .debounce(for: .milliseconds(800),
                      scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.voice.applySettings() }
            .store(in: &voiceCancellables)
        settings.$petWakeEnabled
            .dropFirst()
            .sink { [weak self] _ in self?.voice.applySettings() }
            .store(in: &voiceCancellables)
        settings.$petSpeechEnabled
            .dropFirst()
            .sink { [weak self] _ in
                self?.voice.speechSettingChanged()
            }
            .store(in: &voiceCancellables)
        settings.$hasCompletedOnboarding
            .dropFirst()
            .sink { [weak self] _ in self?.voice.applySettings() }
            .store(in: &voiceCancellables)
        settings.$preferredMicUID
            .dropFirst()
            .sink { [weak self] _ in self?.voice.handlePreferredMicChanged() }
            .store(in: &voiceCancellables)
        // Wake model (or the native library via engine setup)
        // landing starts listening without a relaunch.
        setup.$phase
            .sink { [weak self] phase in
                if case .succeeded = phase {
                    self?.voice.applySettings()
                }
            }
            .store(in: &voiceCancellables)

        // Wake phrase / routed command utterances never reach
        // the transcript (see PetVoiceStore.stripTranscript).
        session.wakeStripper = { [weak self] text in
            self?.voice.stripTranscript(text) ?? text
        }
        // Single-mic sharing: live capture owns the AVAudioEngine tap
        // and forwards PCM16 + RMS to PetVoiceStore while active.
        session.onMicCaptureActiveChanged = { [weak self] active in
            self?.voice.setExternalMicActive(active)
        }
        session.onMicPCM = { [weak self] pcm, rms in
            self?.voice.ingestExternalMicPCM(pcm, rms: rms)
        }
        // Spoken 问问它 answers, bubble-synced by the store.
        intelligence.onPetChatAnswer = { [weak self] answer in
            self?.voice.speakAnswer(answer)
        }
        intelligence.onPetChatFailed = { [weak self] _ in
            self?.voice.noteContinuousTurnFailed()
        }
    }

    /// Fast-command execution (layer 1). Returns the short
    /// localized confirmation the store bubbles/speaks.
    /// Suggestion-only boundary holds: nothing here fills or
    /// sends anything in another app.
    private func executeVoiceCommand(
        _ route: CommandRoute
    ) -> String? {
        guard let command = route.command else { return nil }
        let l = settings.l10n
        switch command {
        case .startMeeting:
            guard !session.isActive else {
                return l.t("voice.fb.alreadyRecording")
            }
            session.toggle()
            return l.t("voice.fb.startMeeting")
        case .startMemo:
            guard !session.isActive else {
                return l.t("voice.fb.alreadyRecording")
            }
            session.toggleMemo()
            return l.t("voice.fb.startMemo")
        case .stopRecording:
            guard session.isActive else {
                return l.t("voice.fb.notRecording")
            }
            session.stop()
            return l.t("voice.fb.stopRecording")
        case .pauseRecording:
            guard session.isRecording else {
                return l.t("voice.fb.cannotPause")
            }
            session.pause()
            return l.t("voice.fb.pause")
        case .resumeRecording:
            guard session.isPaused else {
                return l.t("voice.fb.cannotPause")
            }
            session.resume()
            return l.t("voice.fb.resume")
        case .goPlay:
            settings.petActivityLevel =
                PetActivityLevel.lively.rawValue
            return l.t("voice.fb.goPlay")
        case .comeBack:
            settings.petActivityLevel =
                PetActivityLevel.quiet.rawValue
            if !settings.showOctopusPet {
                settings.showOctopusPet = true
                pet.updateVisibility(appState: self)
            }
            return l.t("voice.fb.comeBack")
        case .hidePet:
            settings.showOctopusPet = false
            pet.updateVisibility(appState: self)
            return l.t("voice.fb.hidePet")
        case .showPet:
            settings.showOctopusPet = true
            pet.updateVisibility(appState: self)
            return l.t("voice.fb.showPet")
        case .detach:
            guard perception.isAttached else {
                return l.t("voice.fb.notAttached")
            }
            perception.detach(reason: .manual)
            return l.t("voice.fb.detach")
        case .attachHint:
            if let candidate = pet.summonToExternalForegroundWindow(
                appState: self,
                focusTarget: true
            ) {
                let name = candidate.context.appName.isEmpty
                    ? candidate.context.sourceLabel
                    : candidate.context.appName
                return l.tf("voice.fb.attachedWindow", name)
            }
            if perception.isAttached {
                return l.tf("attach.watching",
                            perception.attached?.sourceLabel ?? "")
            }
            return l.t("voice.fb.attachHint")
        case .attachTargetApp:
            let query = (route.targetAppQuery ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            if !query.isEmpty,
               let target = WindowQuickSwitchPolicy.findCandidate(
                   matchingQuery: query,
                   in: perception.candidates(),
                   ownPID: ownPID
               ) {
                pet.attachProgrammatically(
                    to: target,
                    appState: self,
                    focusTarget: true
                )
                let name = target.context.appName.isEmpty
                    ? query
                    : target.context.appName
                return l.tf("voice.fb.attachedWindow", name)
            }
            return l.tf("voice.fb.windowNotFound", query)
        case .watchVideo:
            if !perception.isAttached {
                let candidate = DesktopControlService.attachToActiveBrowser(
                    perception: perception, focusApp: false
                )
                guard candidate != nil || perception.isAttached else {
                    return l.t("voice.fb.notAttached")
                }
            }
            guard videoWatch.startVideoWatch(autoPlayIfSilent: true) else {
                return l.t("videoWatch.sessionBusy")
            }
            return l.t("voice.fb.watchVideo")
        case .pauseWatching:
            guard perception.isAttached else {
                return l.t("voice.fb.notAttached")
            }
            perception.pauseWatching()
            return l.t("voice.fb.pauseWatching")
        case .resumeWatching:
            guard perception.isAttached else {
                return l.t("voice.fb.notAttached")
            }
            perception.resumeWatching()
            return l.t("voice.fb.resumeWatching")
        case .lookOnce:
            guard perception.isAttached else {
                return l.t("voice.fb.notAttached")
            }
            perception.captureScreenText()
            return l.t("voice.fb.lookOnce")
        case .openMain:
            pet.openMainWindow()
            return l.t("voice.fb.openMain")
        case .viewScreenRecord:
            pet.openMainWindow()
            openScreenRecord()
            return l.t("voice.fb.viewScreenRecord")
        case .askPet:
            pet.openChatFromVoice()
            return l.t("voice.fb.askPet")
        case .stopSpeaking:
            voice.interruptSpeech()
            return nil
        case .endContinuousVoice:
            voice.stopContinuousVoice(feedback: l.t("voice.continuousEnded"))
            return nil
        case .disableWake:
            settings.petWakeEnabled = false
            return l.t("voice.fb.disableWake")
        case .enableWake:
            settings.petWakeEnabled = true
            return l.t("voice.fb.enableWake")
        }
    }
}
