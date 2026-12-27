import AVFoundation
import Combine
import CoreAudio
import Foundation

// MARK: - Mic device-change recovery & interrupted-session recovery

extension SessionStore {
    /// Watch for the mic hardware changing under a live session:
    /// Core Audio default-input changes (headset unplugged,
    /// Bluetooth mic switch), AVCaptureDevice connect/disconnect,
    /// and AVAudioEngine reconfigurations. Events are debounced —
    /// a Bluetooth switch fires several at once while the device
    /// is still settling — then MicDeviceChangePolicy decides.
    func startDeviceMonitoring() {
        guard micDesired, deviceCancellables.isEmpty else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.scheduleMicDeviceEvent(.defaultInputChanged) }
        }
        defaultInputListener = listener
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address,
            DispatchQueue.main, listener)
        NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.scheduleMicDeviceEvent(.deviceConnected) }
            }
            .store(in: &deviceCancellables)
        NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.scheduleMicDeviceEvent(.deviceDisconnected) }
            }
            .store(in: &deviceCancellables)
        NotificationCenter.default.publisher(
            for: .AVAudioEngineConfigurationChange)
            .sink { [weak self] _ in
                Task { @MainActor in self?.scheduleMicDeviceEvent(.engineConfigurationChanged) }
            }
            .store(in: &deviceCancellables)
    }

    func stopDeviceMonitoring() {
        if let listener = defaultInputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address,
                DispatchQueue.main, listener)
            defaultInputListener = nil
        }
        deviceCancellables.removeAll()
        deviceEventTask?.cancel()
        deviceEventTask = nil
    }

    func resetDeviceRecoveryState() {
        stopDeviceMonitoring()
        micDesired = false
        systemDesired = false
        activeMicDeviceID = nil
        pcmHandler = nil
        micOutputURL = nil
        micPartURLs = []
        micPartOffsets = []
        micRestartInFlight = false
        micTrackInterrupted = false
        deviceNotice = nil
    }

    private func scheduleMicDeviceEvent(_ event: MicDeviceEvent) {
        deviceEventTask?.cancel()
        deviceEventTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.handleMicDeviceEvent(event)
        }
    }

    func handleMicDeviceEvent(_ event: MicDeviceEvent, attempt: Int = 0) {
        let context = MicTrackContext(
            state: state,
            micDesired: micDesired,
            micRunning: micRecorder != nil,
            systemRunning: systemRecorder != nil,
            activeDeviceID: activeMicDeviceID,
            newDefaultDeviceID: MicrophoneRecorder.defaultInputDeviceUID(),
            newDefaultAvailable: MicrophoneRecorder.hasValidDefaultInputDevice())
        switch MicDeviceChangePolicy.decide(event: event, context: context) {
        case .ignore:
            break
        case .markMicUnavailable:
            micRecorder?.stop()
            micRecorder = nil
            activeMicDeviceID = nil
            meter.micLevel = 0
            micTrackInterrupted = true
            deviceNotice = settings.l10n.t(context.systemRunning
                ? "session.micDeviceLostSystem" : "session.micDeviceLost")
        case .restartMicTrack:
            restartMicTrack(attempt: attempt)
        }
    }

    private func restartMicTrack(attempt: Int) {
        guard !micRestartInFlight, let handler = pcmHandler,
              let outputURL = micOutputURL else { return }
        micRestartInFlight = true
        micRecorder?.stop()
        micRecorder = nil
        let partURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent("mic-part\(micPartURLs.count + 2).m4a")
        let recorder = MicrophoneRecorder(handler: handler)
        let enableAEC = AudioOutputRoutePolicy.shouldEnableHardwareAEC(
            mode: .auto,
            outputTransport: AudioRouteInspector.currentOutputTransportKind(),
            captureSystem: systemRecorder != nil)
        do {
            let boundUID = try recorder.start(
                outputURL: persistAudioFilesToDisk ? partURL : nil,
                preferredDeviceUID: settings.preferredMicUID,
                enableHardwareAEC: enableAEC
            )
            if persistAudioFilesToDisk {
                micPartURLs.append(partURL)
                micPartOffsets.append(currentCaptureElapsed)
            }
            recorder.isPaused = state == .paused
            micRecorder = recorder
            activeMicDeviceID = boundUID ?? MicrophoneRecorder.defaultInputDeviceUID()
            micRestartInFlight = false
            micTrackInterrupted = false
            deviceNotice = settings.l10n.t("session.micDeviceRecovered")
        } catch {
            micRestartInFlight = false
            activeMicDeviceID = nil
            meter.micLevel = 0
            micTrackInterrupted = true
            switch MicDeviceChangePolicy.outcome(
                restartSucceeded: false, systemRunning: systemRecorder != nil) {
            case .recovered:
                break
            case .micUnavailableSystemContinues:
                deviceNotice = settings.l10n.t("session.micDeviceLostSystem")
            case .micUnavailableNoTrack:
                deviceNotice = settings.l10n.t("session.micDeviceLost")
            }
            if attempt == 0, isActive {
                deviceEventTask?.cancel()
                deviceEventTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, let self, self.isActive,
                          self.micRecorder == nil else { return }
                    self.handleMicDeviceEvent(.deviceConnected, attempt: 1)
                }
            }
        }
    }

    func dismissDeviceNotice() {
        deviceNotice = nil
    }

    /// Recover non-empty recordings interrupted by an unexpected crash/kill:
    /// rescues rolling `.checkpoints/*.m4a` chunks for system & mic, merges
    /// leftover `mic-part*.m4a` slices, backfills `endedAt`, and returns
    /// recovered recording titles for user notification.
    func recoverInterruptedRecordingsIfNeeded() async -> [String] {
        let store = self.store
        return await Task.detached(priority: .utility) {
            let candidates = store.interruptedRecordingsNeedingRecovery()
            guard !candidates.isEmpty else { return [] }
            let fm = FileManager.default
            var recoveredTitles: [String] = []
            for (var recording, dir, micParts) in candidates {
                // Step 1: Rescue closed 30s checkpoints for system and mic tracks.
                let sysURL = dir.appendingPathComponent("system.m4a")
                _ = try? CheckpointM4AAudioWriter.finalizeCheckpoints(
                    in: dir, prefix: "system", into: sysURL, quarantineCorrupted: true)
                let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: dir)
                if let ckptNames = try? fm.contentsOfDirectory(atPath: ckptDir.path) {
                    let prefixes = Set(ckptNames.compactMap { name -> String? in
                        guard let range = name.range(of: "-ckpt-") else { return nil }
                        return String(name[..<range.lowerBound])
                    })
                    for prefix in prefixes where prefix != "system" {
                        let dst = dir.appendingPathComponent("\(prefix).m4a")
                        _ = try? CheckpointM4AAudioWriter.finalizeCheckpoints(
                            in: dir, prefix: prefix, into: dst, quarantineCorrupted: true)
                    }
                }

                // Refresh mic parts after checkpoint rescue.
                let refreshedContents = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
                let refreshedMicNames = refreshedContents.filter {
                    ($0.hasPrefix("mic-part") && $0.hasSuffix(".m4a")) || $0 == "mic.m4a"
                }
                let effectiveMicParts = refreshedMicNames.isEmpty
                    ? micParts
                    : InterruptedRecordingRecoveryPolicy
                        .sortMicPartFilenames(refreshedMicNames)
                        .map { dir.appendingPathComponent($0) }

                let partFiles = effectiveMicParts.filter { $0.lastPathComponent.hasPrefix("mic-part") }
                if !partFiles.isEmpty {
                    let micURL = dir.appendingPathComponent("mic.m4a")
                    var healthyParts: [URL] = []
                    for part in effectiveMicParts {
                        let size = (try? part.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                        if size > 512, (try? AVAudioFile(forReading: part)) != nil {
                            healthyParts.append(part)
                        } else {
                            let qDir = dir.appendingPathComponent("quarantined-broken-parts", isDirectory: true)
                            try? fm.createDirectory(at: qDir, withIntermediateDirectories: true)
                            let dst = qDir.appendingPathComponent(part.lastPathComponent)
                            try? fm.removeItem(at: dst)
                            try? fm.moveItem(at: part, to: dst)
                        }
                    }
                    if healthyParts.count == 1, let sole = healthyParts.first {
                        if sole != micURL {
                            try? fm.removeItem(at: micURL)
                            try? fm.moveItem(at: sole, to: micURL)
                        }
                    } else if healthyParts.count > 1 {
                        let mergedURL = dir.appendingPathComponent("mic-merged.m4a")
                        do {
                            try MicPartMerger.merge(parts: healthyParts, into: mergedURL)
                            try? fm.removeItem(at: micURL)
                            try fm.moveItem(at: mergedURL, to: micURL)
                            for part in partFiles { try? fm.removeItem(at: part) }
                        } catch {
                            try? fm.removeItem(at: mergedURL)
                            // Quarantine broken crash parts so startup recovery never loops indefinitely.
                            let qDir = dir.appendingPathComponent("quarantined-broken-parts", isDirectory: true)
                            try? fm.createDirectory(at: qDir, withIntermediateDirectories: true)
                            for part in partFiles where fm.fileExists(atPath: part.path) {
                                let dst = qDir.appendingPathComponent(part.lastPathComponent)
                                try? fm.removeItem(at: dst)
                                try? fm.moveItem(at: part, to: dst)
                            }
                        }
                    }
                }

                if recording.endedAt == nil {
                    let segments = store.loadSegments(in: dir)
                    let audioDurations: [TimeInterval] = Track.allCases.compactMap { track in
                        guard let url = RecordingStore.audioFileURL(for: track, in: dir),
                              let file = try? AVAudioFile(forReading: url),
                              file.processingFormat.sampleRate > 0 else { return nil }
                        return Double(file.length) / file.processingFormat.sampleRate
                    }
                    let maxAudio = audioDurations.max()
                    let modDate = (try? fm.attributesOfItem(atPath: dir.appendingPathComponent("segments.json").path))?[.modificationDate] as? Date
                    recording.endedAt = InterruptedRecordingRecoveryPolicy.recoveredEndDate(
                        startedAt: recording.startedAt,
                        segments: segments,
                        audioDuration: maxAudio,
                        fallbackModDate: modDate
                    )
                    try? store.save(recording: recording, segments: segments, in: dir)
                }
                recoveredTitles.append(recording.title)
            }
            return recoveredTitles
        }.value
    }
}
