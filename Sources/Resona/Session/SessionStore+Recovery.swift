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
        await recoverInterruptedRecordingsWithIDsIfNeeded().map(\.title)
    }

    func recoverInterruptedRecordingsWithIDsIfNeeded() async -> [(id: String, title: String)] {
        let store = self.store
        let recoveryService = FileRecordingRecoveryService(repository: store)
        let report = await recoveryService.recoverAll { candidates in
            await Task.detached(priority: .utility) {
                var recoveredIDs: [String] = []
                for candidate in candidates {
                    do {
                        try Self.recoverRecording(candidate, store: store)
                        recoveredIDs.append(candidate.recording.id)
                    } catch {
                        let directory = candidate.directory
                        if store.loadManifest(in: directory) != nil {
                            try? store.updateManifest(
                                in: directory, lifecycle: .recoverable,
                                failureMessage: error.localizedDescription)
                        } else if !store.manifestExists(in: directory) {
                            try? store.createManifest(
                                for: candidate.recording, lifecycle: .recoverable,
                                completedArtifacts: RecordingStore.artifactSet(in: directory),
                                failureMessage: error.localizedDescription)
                        }
                    }
                }
                return recoveredIDs
            }.value
        }
        for result in report.results {
            if case let .recoverable(reason) = result.outcome {
                let detail = SessionLifecycle.normalizedFailureDetail("\(result.title): \(reason)")
                let message = settings.l10n.tf("session.persistenceFailed", detail)
                persistenceNotice = message
                onError?(message)
                break
            }
        }
        return report.recoveredItems
    }

    private nonisolated static func recoverRecording(_ candidate: RecordingRecoveryCandidate, store: RecordingStore) throws {
        let fm = FileManager.default
        let directory = candidate.directory
        var recording = candidate.recording
        guard let segments = store.readableSegments(in: directory) else {
            throw CaptureError.message("Missing or unreadable segments.json")
        }

        try recoverAudio(in: directory, micParts: candidate.micParts)
        let manifest = store.loadManifest(in: directory)
        if manifest == nil, store.manifestExists(in: directory) {
            try store.createManifest(for: recording, lifecycle: .recoverable,
                                     completedArtifacts: RecordingStore.artifactSet(in: directory))
        }
        var recoveredEndDate: Date?
        if recording.endedAt == nil {
            let audioDurations = Track.allCases.compactMap { track -> TimeInterval? in
                guard let url = RecordingStore.audioFileURL(for: track, in: directory),
                      let file = try? AVAudioFile(forReading: url),
                      file.processingFormat.sampleRate > 0 else { return nil }
                return Double(file.length) / file.processingFormat.sampleRate
            }
            let segmentsURL = directory.appendingPathComponent("segments.json")
            let modDate = (try? fm.attributesOfItem(atPath: segmentsURL.path))?[.modificationDate] as? Date
            recoveredEndDate = InterruptedRecordingRecoveryPolicy.recoveredEndDate(
                startedAt: recording.startedAt, segments: segments,
                audioDuration: audioDurations.max(), fallbackModDate: modDate)
            try store.save(recording: recording, segments: segments, in: directory)
        }
        var artifacts = RecordingStore.artifactSet(in: directory)
        for (track, artifact) in [(Track.system, RecordingArtifact.systemAudio), (.mic, .micAudio)] {
            if let url = RecordingStore.audioFileURL(for: track, in: directory), !AudioFileCommit.isReadable(url) {
                artifacts.remove(artifact)
            }
        }
        let required = manifest?.requiredArtifacts ?? [.metadata, .segments, .markdown]
        guard artifacts.isSuperset(of: required) else {
            throw RecordingManifestError.incompleteArtifacts(recordingID: recording.id)
        }
        if let recoveredEndDate {
            recording.endedAt = recoveredEndDate
            try store.saveMetadataOnly(recording: recording, in: directory)
        }
        if let lifecycle = store.loadManifest(in: directory)?.lifecycle {
            if lifecycle != .finalizing {
                if lifecycle != .recoverable {
                    try store.updateManifest(in: directory, lifecycle: .recoverable)
                }
                try store.updateManifest(in: directory, lifecycle: .finalizing)
            }
            try store.updateManifest(in: directory, lifecycle: .completed, completedArtifacts: artifacts)
        }
    }

    private nonisolated static func recoverAudio(in directory: URL, micParts: [URL]) throws {
        let fm = FileManager.default
        let checkpointDirectory = RollingCheckpointPolicy.checkpointDirectory(in: directory)
        let initialNames = try fm.contentsOfDirectory(atPath: directory.path)
        let checkpointNames = try AudioFileCommit.directoryExists(checkpointDirectory)
            ? fm.contentsOfDirectory(atPath: checkpointDirectory.path) : []
        var prefixes: Set<String> = ["system", "mic"]
        prefixes.formUnion(micParts.compactMap { part in
            let prefix = part.deletingPathExtension().lastPathComponent
            return RecordingStore.legacyMergeTarget(for: "\(prefix)-ckpt-merged.m4a") == nil ? nil : prefix
        })
        prefixes.formUnion(initialNames.compactMap { name in
            let target = FileRecordingRecoveryService.checkpointCommitTarget(for: name)
                ?? RecordingStore.legacyMergeTarget(for: name)
            return target.map { String($0.dropLast(".m4a".count)) }
        })
        for name in checkpointNames {
            guard let marker = name.range(of: "-ckpt-") else { continue }
            let prefix = String(name[..<marker.lowerBound])
            if RecordingStore.legacyMergeTarget(for: "\(prefix)-ckpt-merged.m4a") != nil,
               RollingCheckpointPolicy.chunkIndex(from: name, prefix: prefix) != nil {
                prefixes.insert(prefix)
            }
        }
        for prefix in prefixes.sorted() {
            let output = directory.appendingPathComponent("\(prefix).m4a")
            let finalized = try CheckpointM4AAudioWriter.finalizeCheckpoints(
                in: directory, prefix: prefix, into: output, quarantineCorrupted: true)
            if !finalized, !AudioFileCommit.isReadable(output),
               initialNames.contains("\(prefix)-ckpt-merged.m4a")
                || !RollingCheckpointPolicy.sortedChunkFilenames(checkpointNames, prefix: prefix).isEmpty {
                throw CaptureError.message("No readable checkpoints for \(output.lastPathComponent)")
            }
        }

        let names = try fm.contentsOfDirectory(atPath: directory.path)
        let micNames = InterruptedRecordingRecoveryPolicy.sortMicPartFilenames(names.filter {
            $0 == "mic.m4a" || RecordingStore.isMicPartFilename($0)
        })
        let offsets = loadMicPartOffsets(in: directory)
        let timedParts = micNames.map { name in
            MicPartMerger.TimedPart(url: directory.appendingPathComponent(name),
                                   startOffset: name == "mic.m4a" ? 0 : offsets[name] ?? -1)
        }
        let micURL = directory.appendingPathComponent("mic.m4a")
        try MicPartMerger.finalize(timedParts: timedParts, into: micURL)
        let needsMic = micNames.contains { $0 != "mic.m4a" }
            || names.contains(FileRecordingRecoveryService.micCommitFilename)
            || names.contains("mic-merged.m4a")
        if needsMic {
            guard AudioFileCommit.isReadable(micURL) else {
                throw CaptureError.message("No readable microphone audio")
            }
            removeMicPartOffsets(in: directory)
        }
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
