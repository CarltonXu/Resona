import AVFoundation
import Combine
import CoreAudio
import Foundation

// MARK: - Mic device-change recovery & interrupted-session recovery

extension SessionStore {
    func makeAudioWriteFailureHandler() -> (Error) -> Void {
        let recordingID = currentRecording?.id ?? finalizingRecordingID
        let directory = currentDirectory
        return { [weak self] error in
            DispatchQueue.main.async { [weak self] in
                guard let self, let recordingID,
                      self.currentRecording?.id == recordingID
                        || self.finalizingRecordingID == recordingID
                else { return }
                self.audioWriteFailed = true
                self.onError?(self.settings.l10n.tf(
                    "session.audioWriteFailed", error.localizedDescription))
                if let directory {
                    try? self.store.updateManifest(
                        in: directory,
                        lifecycle: .recoverable,
                        failureMessage: error.localizedDescription)
                }
            }
        }
    }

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
        let preferredUID = settings.preferredMicUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredAvailable = !preferredUID.isEmpty && AudioDeviceCatalog.deviceID(forUID: preferredUID) != nil
        let context = MicTrackContext(
            state: state,
            micDesired: micDesired,
            micRunning: micRecorder != nil,
            systemRunning: systemRecorder != nil,
            activeDeviceID: activeMicDeviceID,
            newDefaultDeviceID: MicrophoneRecorder.defaultInputDeviceUID(),
            newDefaultAvailable: MicrophoneRecorder.hasValidDefaultInputDevice(),
            preferredDeviceID: preferredUID.isEmpty ? nil : preferredUID,
            preferredDeviceAvailable: preferredAvailable)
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
        recorder.onWriteFailure = makeAudioWriteFailureHandler()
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
                Self.saveMicPartOffsets(
                    urls: micPartURLs,
                    offsets: micPartOffsets,
                    in: outputURL.deletingLastPathComponent()
                )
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
        let recoveryService = FileRecordingRecoveryService(repository: store)
        let report = await recoveryService.recoverAll { candidates in
            await Task.detached(priority: .utility) {
            guard !candidates.isEmpty else { return [] }
            let fm = FileManager.default
            var recoveredTitles: [String] = []
            for candidate in candidates {
                var recording = candidate.recording
                let dir = candidate.directory
                let micParts = candidate.micParts
                let manifestFileExists = store.manifestExists(in: dir)
                let hasManifest = store.loadManifest(in: dir) != nil
                var recoveryFailed = false
                // Clean any stranded intermediate merge files from an interrupted finalization.
                let orphanedMerged = dir.appendingPathComponent("mic-merged.m4a")
                if fm.fileExists(atPath: orphanedMerged.path) {
                    try? fm.removeItem(at: orphanedMerged)
                }
                if let dirNames = try? fm.contentsOfDirectory(atPath: dir.path) {
                    for name in dirNames where name.contains("-ckpt-merged.m4a") {
                        try? fm.removeItem(at: dir.appendingPathComponent(name))
                    }
                }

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
                        let savedOffsets = Self.loadMicPartOffsets(in: dir)
                        do {
                            if !savedOffsets.isEmpty {
                                var timedParts: [MicPartMerger.TimedPart] = []
                                for part in healthyParts {
                                    let offset: TimeInterval
                                    if part.lastPathComponent == "mic.m4a" {
                                        offset = 0
                                    } else {
                                        offset = savedOffsets[part.lastPathComponent] ?? -1
                                    }
                                    timedParts.append(.init(url: part, startOffset: offset))
                                }
                                try MicPartMerger.merge(timedParts: timedParts, into: mergedURL)
                            } else {
                                try MicPartMerger.merge(parts: healthyParts, into: mergedURL)
                            }
                            try? fm.removeItem(at: micURL)
                            try fm.moveItem(at: mergedURL, to: micURL)
                            for part in partFiles { try? fm.removeItem(at: part) }
                            Self.removeMicPartOffsets(in: dir)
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
                    do {
                        try store.save(recording: recording, segments: segments, in: dir)
                    } catch {
                        recoveryFailed = true
                        if hasManifest {
                            try? store.updateManifest(
                                in: dir,
                                lifecycle: .recoverable,
                                failureMessage: error.localizedDescription
                            )
                        }
                    }
                }
                let artifacts = RecordingStore.artifactSet(in: dir)
                let hasRequiredArtifacts = store.loadManifest(in: dir)?.isComplete(
                    with: artifacts
                ) ?? Set([RecordingArtifact.metadata, .segments, .markdown]).isSubset(of: artifacts)
                let canComplete = !recoveryFailed && hasRequiredArtifacts
                if hasManifest {
                    if !canComplete {
                        try? store.updateManifest(
                            in: dir,
                            lifecycle: .recoverable,
                            failureMessage: recoveryFailed
                                ? "Recovery could not persist the recording"
                                : "Recovery is missing required recording artifacts"
                        )
                    } else {
                        do {
                            if let manifest = store.loadManifest(in: dir),
                               manifest.lifecycle != .recoverable,
                               manifest.lifecycle != .finalizing {
                                try store.updateManifest(
                                    in: dir,
                                    lifecycle: .recoverable,
                                    failureMessage: "Recovery resumed"
                                )
                            }
                            if store.loadManifest(in: dir)?.lifecycle != .finalizing {
                                try store.updateManifest(in: dir, lifecycle: .finalizing)
                            }
                            try store.updateManifest(
                                in: dir,
                                lifecycle: .completed,
                                completedArtifacts: artifacts
                            )
                            recoveredTitles.append(recording.title)
                        } catch {
                            try? store.updateManifest(
                                in: dir,
                                lifecycle: .recoverable,
                                failureMessage: error.localizedDescription
                            )
                        }
                    }
                } else if manifestFileExists {
                    do {
                        try store.createManifest(
                            for: recording,
                            lifecycle: .recoverable,
                            completedArtifacts: artifacts,
                            failureMessage: canComplete
                                ? "Recovery resumed"
                                : (recoveryFailed
                                    ? "Recovery could not persist the recording"
                                    : "Recovery is missing required recording artifacts")
                        )
                        if canComplete {
                            try store.updateManifest(in: dir, lifecycle: .finalizing)
                            try store.updateManifest(
                                in: dir,
                                lifecycle: .completed,
                                completedArtifacts: artifacts,
                                failureMessage: nil
                            )
                            recoveredTitles.append(recording.title)
                        }
                    } catch {
                        continue
                    }
                } else {
                    recoveredTitles.append(recording.title)
                }
            }
            return recoveredTitles
            }.value
        }
        return report.recoveredTitles
    }

    nonisolated static let micPartOffsetsFilename = "mic-part-offsets.json"

    nonisolated static func saveMicPartOffsets(urls: [URL], offsets: [TimeInterval], in directory: URL) {
        var map: [String: TimeInterval] = [:]
        for (idx, url) in urls.enumerated() where idx < offsets.count {
            map[url.lastPathComponent] = offsets[idx]
        }
        let target = directory.appendingPathComponent(micPartOffsetsFilename)
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: target, options: .atomic)
        }
    }

    nonisolated static func loadMicPartOffsets(in directory: URL) -> [String: TimeInterval] {
        let target = directory.appendingPathComponent(micPartOffsetsFilename)
        guard let data = try? Data(contentsOf: target),
              let map = try? JSONDecoder().decode([String: TimeInterval].self, from: data)
        else { return [:] }
        return map
    }

    nonisolated static func removeMicPartOffsets(in directory: URL) {
        let target = directory.appendingPathComponent(micPartOffsetsFilename)
        try? FileManager.default.removeItem(at: target)
    }
}
