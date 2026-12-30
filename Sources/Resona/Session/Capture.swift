import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import OSLog

// Dual-track capture validated in the stage-0 spike on Carlton's M4 MacBook
// Air (macOS 27.0.1): Core Audio process tap for system/meeting audio plus
// AVAudioEngine for the microphone. Each track writes its own WAV file and
// forwards PCM buffers to the ASR pipeline.

typealias PCMHandler = (Track, AVAudioPCMBuffer) -> Void

enum CaptureError: LocalizedError, CustomStringConvertible {
    case osStatus(String, OSStatus)
    case message(String)

    var description: String {
        switch self {
        case .osStatus(let step, let status):
            return "\(step) failed with OSStatus \(status)"
        case .message(let text):
            return text
        }
    }

    var errorDescription: String? { description }
}

private func check(_ step: String, _ status: OSStatus) throws {
    guard status == noErr else { throw CaptureError.osStatus(step, status) }
}

final class MicrophoneRecorder {
    private static let logger = Logger(subsystem: "com.carlton.resona", category: "Capture")
    var isPaused = false
    var onWriteFailure: ((Error) -> Void)?
    private let engine = AVAudioEngine()
    private var writer: CheckpointM4AAudioWriter?
    private let handler: PCMHandler
    private let writeQueue = DispatchQueue(label: "resona.mic-write", qos: .userInitiated)
    private var dsp: MicAudioDSP?
    private var gapAligner = AudioGapAligner()
    private var configObserver: NSObjectProtocol?
    private var isStopping = false
    private var hasReportedWriteFailure = false

    init(handler: @escaping PCMHandler) {
        self.handler = handler
    }

    /// Start capturing the selected or default input device.
    /// Pass `outputURL: nil` for transcript-only privacy mode (skips disk audio).
    @discardableResult
    func start(
        outputURL: URL?,
        preferredDeviceUID: String? = nil,
        enableHardwareAEC: Bool = false
    ) throws -> String? {
        hasReportedWriteFailure = false
        guard Self.hasValidDefaultInputDevice() else {
            throw CaptureError.message("No valid microphone input device available")
        }
        let input = engine.inputNode
        var activeUID = Self.defaultInputDeviceUID()
        if let preferred = preferredDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           preferred != activeUID,
           var targetDeviceID = AudioDeviceCatalog.deviceID(forUID: preferred),
           let audioUnit = input.audioUnit {
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &targetDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status == noErr {
                activeUID = preferred
            } else {
                Self.logger.warning("Failed to pin preferred mic \(preferred) (status \(status)); using system default")
            }
        }
        if enableHardwareAEC {
            // Enable Apple VoiceProcessingIO AEC only when explicitly requested;
            // fall back transparently if the hardware/aggregate rejects it, and keep
            // media ducking at minimum so other apps' audio isn't strongly attenuated.
            try? input.setVoiceProcessingEnabled(true)
            if #available(macOS 14.0, *) {
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.message("Microphone input format invalid (sampleRate=\(format.sampleRate), ch=\(format.channelCount))")
        }
        dsp = MicAudioDSP(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        gapAligner.reset()
        if let outputURL {
            writer = try CheckpointM4AAudioWriter(
                targetOutputURL: outputURL,
                inputFormat: format,
                bitRate: format.channelCount > 1 ? 96_000 : 64_000
            )
        } else {
            writer = nil
        }
        let deviceName = activeUID.flatMap { uid in
            AudioDeviceCatalog.inputDevices().first(where: { $0.uid == uid })?.name
        } ?? "Default Input"
        let diag = AudioCaptureDiagnosticReport(
            micDeviceName: deviceName,
            micDeviceUID: activeUID ?? "default",
            outputTransport: AudioRouteInspector.currentOutputTransportKind(),
            sampleRate: format.sampleRate,
            channels: Int(format.channelCount),
            hardwareAECEnabled: enableHardwareAEC,
            saveAudioFiles: outputURL != nil
        )
        Self.logger.info("Mic capture started: \(diag.formattedSummary)")

        isStopping = false
        installMicTap(on: input, format: format)
        installConfigChangeObserver()
        engine.prepare()
        try engine.start()
        return activeUID
    }

    private func installMicTap(on input: AVAudioInputNode, format: AVAudioFormat) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            let now = ProcessInfo.processInfo.systemUptime
            guard let self, !self.isPaused,
                  let copy = Self.copyBuffer(buffer)
            else { return }
            self.writeQueue.async {
                let gapFrames = self.gapAligner.silenceFramesBeforeBuffer(
                    sampleRate: copy.format.sampleRate,
                    frameCount: Int(copy.frameLength),
                    nowSeconds: now
                )
                if gapFrames > 0,
                   let silence = AudioBufferHelpers.makeSilenceBuffer(format: copy.format, frameCount: gapFrames) {
                    self.writeAudio(silence)
                    self.handler(.mic, silence)
                }
                if var dsp = self.dsp,
                   let channelPtrs = copy.floatChannelData {
                    let count = Int(copy.frameLength)
                    let channels = (0..<Int(copy.format.channelCount)).map { channelPtrs[$0] }
                    dsp.processPlanar(channels: channels, frameCount: count)
                    self.dsp = dsp
                }
                self.writeAudio(copy)
                self.handler(.mic, copy)
            }
        }
    }

    private func writeAudio(_ buffer: AVAudioPCMBuffer) {
        do {
            try writer?.write(buffer)
        } catch {
            guard !hasReportedWriteFailure else { return }
            hasReportedWriteFailure = true
            onWriteFailure?(error)
        }
    }

    private func installConfigChangeObserver() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isStopping else { return }
                let input = self.engine.inputNode
                input.removeTap(onBus: 0)
                self.engine.stop()
                let hwFormat = input.inputFormat(forBus: 0)
                let outFormat = input.outputFormat(forBus: 0)
                let format: AVAudioFormat
                if outFormat.sampleRate > 0, outFormat.channelCount > 0,
                   outFormat.sampleRate == hwFormat.sampleRate,
                   outFormat.channelCount == hwFormat.channelCount {
                    format = outFormat
                } else if hwFormat.sampleRate > 0, hwFormat.channelCount > 0 {
                    format = hwFormat
                } else {
                    return
                }
                self.installMicTap(on: input, format: format)
                self.engine.prepare()
                do {
                    try self.engine.start()
                    Self.logger.info("Mic capture recovered after audio route/config change (\(format.sampleRate) Hz)")
                } catch {
                    Self.logger.error("Mic capture restart after route change failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// UID of the current default input device, nil when there is
    /// none. SessionStore compares UIDs to tell a real device
    /// switch from unrelated connect/disconnect noise.
    static func defaultInputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID) == noErr,
            deviceID != kAudioObjectUnknown
        else { return nil }
        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidRef: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(
            deviceID, &uidAddress, 0, nil, &uidSize, &uidRef) == noErr,
            let uid = uidRef?.takeRetainedValue()
        else { return nil }
        return uid as String
    }

    static func hasValidDefaultInputDevice() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        )
        return status == noErr && deviceID != kAudioObjectUnknown
    }

    func stop() {
        isStopping = true
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writeQueue.sync {
            writer = nil
        }
    }

    private static func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(
            pcmFormat: buffer.format,
            frameCapacity: buffer.frameLength
        ) else { return nil }
        copy.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            let byteCount = frames * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], byteCount)
            }
            return copy
        }
        if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            let byteCount = frames * MemoryLayout<Int16>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], byteCount)
            }
            return copy
        }
        return nil
    }
}

final class SystemTapRecorder {
    /// When true, buffers are dropped: nothing is written or transcribed.
    var isPaused = false {
        didSet {
            if oldValue != isPaused {
                writeQueue.async { [weak self] in
                    self?.gapAligner.reset()
                }
            }
        }
    }
    var onWriteFailure: ((Error) -> Void)?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var writer: CheckpointM4AAudioWriter?
    private let handler: PCMHandler
    private let writeQueue = DispatchQueue(label: "resona.system-write", qos: .userInitiated)
    private let formatLock = NSLock()
    private var currentSampleRate: Double = 48000
    private var currentChannels: Int = 2
    private var isFloat32Format: Bool = true
    private var tapListenerBlock: AudioObjectPropertyListenerBlock?
    private var gapAligner = AudioGapAligner()
    private var hasReportedWriteFailure = false

    init(handler: @escaping PCMHandler) {
        self.handler = handler
    }

    /// Capture the whole system output, or one process when `pid` is given.
    /// Pass `outputURL: nil` for transcript-only privacy mode.
    func start(outputURL: URL?, pid: pid_t? = nil) throws {
        hasReportedWriteFailure = false
        let description: CATapDescription
        if let pid {
            let processObject = try Self.processObject(for: pid)
            description = CATapDescription(stereoMixdownOfProcesses: [processObject])
        } else {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        }
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted

        try check("AudioHardwareCreateProcessTap",
                  AudioHardwareCreateProcessTap(description, &tapID))

        // Create a tap-only private aggregate device without binding a physical
        // output sub-device, so Bluetooth A2DP/HFP sample-rate switches never
        // skew or corrupt the captured system audio stream.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Resona",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        try check("AudioHardwareCreateAggregateDevice",
                  AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID))

        let format = try (try? aggregateStreamFormat()) ?? tapFormat()
        guard format.sampleRate > 0, format.channelCount > 0,
              let inputFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: format.sampleRate,
                  channels: format.channelCount,
                  interleaved: false
              ) else {
            throw CaptureError.message("System audio tap format unavailable (permission may be pending)")
        }
        if let outputURL {
            writer = try CheckpointM4AAudioWriter(
                targetOutputURL: outputURL,
                inputFormat: inputFormat,
                bitRate: inputFormat.channelCount > 1 ? 96_000 : 64_000
            )
        } else {
            writer = nil
        }
        updateCurrentFormat(from: format)
        installTapFormatListener()
        gapAligner.reset()

        let queue = DispatchQueue(label: "resona.system-tap", qos: .userInitiated)
        var newProcID: AudioDeviceIOProcID?
        try check("AudioDeviceCreateIOProcIDWithBlock",
                  AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, queue) { [weak self] _, inputData, _, _, _ in
                      let now = ProcessInfo.processInfo.systemUptime
                      guard let self, !self.isPaused else { return }
                      let bufferList = UnsafeMutableAudioBufferListPointer(
                          UnsafeMutablePointer(mutating: inputData)
                      )
                      let (sampleRate, channels, isFloat) = self.snapshotFormat(for: bufferList)
                      guard let buffer = Self.copyToPCMBuffer(
                          bufferList: bufferList,
                          channels: channels,
                          sampleRate: sampleRate,
                          isFloat32: isFloat
                      ) else { return }
                      self.writeQueue.async {
                          let gapFrames = self.gapAligner.silenceFramesBeforeBuffer(
                              sampleRate: buffer.format.sampleRate,
                              frameCount: Int(buffer.frameLength),
                              nowSeconds: now
                          )
                          if gapFrames > 0,
                             let silence = AudioBufferHelpers.makeSilenceBuffer(format: buffer.format, frameCount: gapFrames) {
                              self.writeAudio(silence)
                              self.handler(.system, silence)
                          }
                          self.writeAudio(buffer)
                          self.handler(.system, buffer)
                      }
                  })
        procID = newProcID
        try check("AudioDeviceStart", AudioDeviceStart(aggregateID, procID))
    }

    private func writeAudio(_ buffer: AVAudioPCMBuffer) {
        do {
            try writer?.write(buffer)
        } catch {
            guard !hasReportedWriteFailure else { return }
            hasReportedWriteFailure = true
            onWriteFailure?(error)
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            if let listener = tapListenerBlock {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioTapPropertyFormat,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(tapID, &address, nil, listener)
                tapListenerBlock = nil
            }
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        writeQueue.sync {
            writer = nil
        }
    }

    private func updateCurrentFormat(from format: AVAudioFormat) {
        let asbd = format.streamDescription.pointee
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        formatLock.lock()
        if format.sampleRate > 0 { currentSampleRate = format.sampleRate }
        if format.channelCount > 0 { currentChannels = Int(format.channelCount) }
        isFloat32Format = isFloat
        formatLock.unlock()
    }

    private func snapshotFormat(for bufferList: UnsafeMutableAudioBufferListPointer) -> (Double, Int, Bool) {
        let actualChannels = bufferList.count == 1
            ? max(Int(bufferList[0].mNumberChannels), 1)
            : max(bufferList.count, 1)
        formatLock.lock()
        let changed = actualChannels != currentChannels
        formatLock.unlock()
        if changed, let refreshed = try? tapFormat() {
            updateCurrentFormat(from: refreshed)
        }
        formatLock.lock()
        let result = (currentSampleRate, actualChannels, isFloat32Format)
        formatLock.unlock()
        return result
    }

    private func installTapFormatListener() {
        guard tapID != kAudioObjectUnknown else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, let refreshed = try? self.tapFormat() else { return }
            self.updateCurrentFormat(from: refreshed)
        }
        tapListenerBlock = block
        AudioObjectAddPropertyListenerBlock(tapID, &address, DispatchQueue.global(qos: .userInitiated), block)
    }

    /// Copy raw IOProc buffers into a non-interleaved float32 PCM buffer.
    /// Handles one interleaved buffer or N planar buffers, Float32 or Int16.
    private static func copyToPCMBuffer(
        bufferList: UnsafeMutableAudioBufferListPointer,
        channels: Int,
        sampleRate: Double,
        isFloat32: Bool
    ) -> AVAudioPCMBuffer? {
        guard channels > 0, bufferList.count > 0 else { return nil }
        let bytesPerSample = isFloat32 ? MemoryLayout<Float>.size : MemoryLayout<Int16>.size
        let frames: Int
        if bufferList.count == 1 {
            let buffer = bufferList[0]
            frames = (Int(buffer.mDataByteSize) / bytesPerSample)
                / max(Int(buffer.mNumberChannels), 1)
        } else {
            frames = Int(bufferList[0].mDataByteSize) / bytesPerSample
        }
        guard frames > 0,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: sampleRate,
                  channels: AVAudioChannelCount(channels),
                  interleaved: false
              ),
              let output = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frames)
              ),
              let destination = output.floatChannelData
        else { return nil }
        output.frameLength = AVAudioFrameCount(frames)

        if bufferList.count == 1 {
            let buffer = bufferList[0]
            guard let raw = buffer.mData else { return output }
            let sourceChannels = max(Int(buffer.mNumberChannels), 1)
            if isFloat32 {
                let source = raw.assumingMemoryBound(to: Float.self)
                for channel in 0..<channels {
                    let sourceChannel = min(channel, sourceChannels - 1)
                    for frame in 0..<frames {
                        destination[channel][frame] = source[frame * sourceChannels + sourceChannel]
                    }
                }
            } else {
                let source = raw.assumingMemoryBound(to: Int16.self)
                for channel in 0..<channels {
                    let sourceChannel = min(channel, sourceChannels - 1)
                    for frame in 0..<frames {
                        destination[channel][frame] = Float(source[frame * sourceChannels + sourceChannel]) / 32768.0
                    }
                }
            }
        } else {
            for channel in 0..<channels {
                let sourceBuffer = bufferList[min(channel, bufferList.count - 1)]
                guard let raw = sourceBuffer.mData else { continue }
                let available = Int(sourceBuffer.mDataByteSize) / bytesPerSample
                if isFloat32 {
                    memcpy(destination[channel], raw, min(frames, available) * bytesPerSample)
                } else {
                    let source = raw.assumingMemoryBound(to: Int16.self)
                    for frame in 0..<min(frames, available) {
                        destination[channel][frame] = Float(source[frame]) / 32768.0
                    }
                }
            }
        }
        return output
    }

    private func aggregateStreamFormat() throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamDescription = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check("AudioObjectGetPropertyData(kAudioDevicePropertyStreamFormat)",
                  AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, &streamDescription))
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
            throw CaptureError.message("Could not build AVAudioFormat from aggregate stream format")
        }
        return format
    }

    private func tapFormat() throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamDescription = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check("AudioObjectGetPropertyData(kAudioTapPropertyFormat)",
                  AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &streamDescription))
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
            throw CaptureError.message("Could not build AVAudioFormat from tap format")
        }
        return format
    }

    private static func processObject(for pid: pid_t) throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = pid
        var processObject = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check("TranslatePIDToProcessObject",
                  AudioObjectGetPropertyData(
                      AudioObjectID(kAudioObjectSystemObject),
                      &address,
                      UInt32(MemoryLayout<pid_t>.size),
                      &qualifier,
                      &size,
                      &processObject
                  ))
        guard processObject != kAudioObjectUnknown else {
            throw CaptureError.message("PID \(pid) has no Core Audio process object")
        }
        return processObject
    }

    private static func defaultOutputDeviceUID() throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check("GetDefaultOutputDevice",
                  AudioObjectGetPropertyData(
                      AudioObjectID(kAudioObjectSystemObject),
                      &address, 0, nil, &size, &deviceID
                  ))

        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidRef: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check("GetDeviceUID",
                  AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, &uidRef))
        guard let uid = uidRef?.takeRetainedValue() else {
            throw CaptureError.message("Default output device has no UID")
        }
        return uid as String
    }
}

/// Streams PCM buffers into an AAC-compressed `.m4a` file, converting sample rate
/// or channel count only when the hardware format exceeds AAC limits.
final class M4AAudioWriter {
    private let file: AVAudioFile
    private let processingFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    init(outputURL: URL, inputFormat: AVAudioFormat, bitRate: Int) throws {
        let targetChannels = AVAudioChannelCount(min(max(Int(inputFormat.channelCount), 1), 2))
        let targetRate = Self.aacSampleRate(for: inputFormat.sampleRate)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: targetRate,
            AVNumberOfChannelsKey: Int(targetChannels),
            AVEncoderBitRateKey: bitRate,
        ]
        if let configured = try? AVAudioFile(
            forWriting: outputURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ) {
            self.file = configured
        } else {
            // Fallback without explicit bit rate if the CoreAudio AAC encoder
            // rejects the bitRate for this hardware format.
            settings.removeValue(forKey: AVEncoderBitRateKey)
            self.file = try AVAudioFile(
                forWriting: outputURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        }
        self.processingFormat = file.processingFormat
        if inputFormat != processingFormat {
            self.converter = AVAudioConverter(from: inputFormat, to: processingFormat)
        }
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        if buffer.format == processingFormat {
            try file.write(from: buffer)
            return
        }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: processingFormat)
        }
        guard let converter else { return }
        let ratio = processingFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 256
        guard let converted = AVAudioPCMBuffer(
            pcmFormat: processingFormat,
            frameCapacity: capacity
        ) else { return }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error, converted.frameLength > 0 else { return }
        try file.write(from: converted)
    }

    private static func aacSampleRate(for sampleRate: Double) -> Double {
        let rounded = Int(sampleRate.rounded())
        if rounded == 44100 || rounded == 88200 || rounded == 176400 {
            return 44100
        }
        return 48000
    }
}

/// Converts capture buffers (48 kHz stereo/mono float) to 16 kHz mono PCM16
/// for the ASR worker. When `alignToVADFrames` is true, accumulates into exact
/// 30ms (480-sample) chunks aligned to Silero VAD frame boundaries.
final class PCM16Converter {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var chunkAccumulator: FixedPCMChunkAccumulator?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16000,
        channels: 1,
        interleaved: true
    )!

    init(alignToVADFrames: Bool = false) {
        if alignToVADFrames {
            self.chunkAccumulator = FixedPCMChunkAccumulator()
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
        }
        guard let converter else { return nil }
        let ratio = 16000.0 / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)
        else { return nil }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0,
              let channel = output.int16ChannelData
        else { return nil }
        let raw = Data(bytes: channel[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
        guard chunkAccumulator != nil else { return raw }
        let chunks = chunkAccumulator!.append(raw)
        guard !chunks.isEmpty else { return nil }
        var combined = Data(capacity: chunks.reduce(0) { $0 + $1.count })
        for c in chunks { combined.append(c) }
        return combined
    }

    func flushRemainder() -> Data? {
        chunkAccumulator?.flush()
    }
}

enum AudioBufferHelpers {
    static func makeSilenceBuffer(format: AVAudioFormat, frameCount: Int) -> AVAudioPCMBuffer? {
        let clampedFrames = min(max(frameCount, 1), Int(format.sampleRate * 3.0))
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(clampedFrames)
        ) else { return nil }
        buffer.frameLength = AVAudioFrameCount(clampedFrames)
        let channels = Int(format.channelCount)
        if let floatData = buffer.floatChannelData {
            let bytes = clampedFrames * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memset(floatData[ch], 0, bytes)
            }
        } else if let intData = buffer.int16ChannelData {
            let bytes = clampedFrames * MemoryLayout<Int16>.size
            for ch in 0..<channels {
                memset(intData[ch], 0, bytes)
            }
        }
        return buffer
    }
}

enum AudioRouteInspector {
    /// Inspects the current default macOS output device transport type so
    /// VoiceProcessingIO AEC activates automatically on built-in/external speakers
    /// while preserving full-bandwidth fidelity on wired/Bluetooth headphones.
    static func currentOutputTransportKind() -> AudioOutputTransportKind {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return .unknown
        }

        var transportAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(
            deviceID, &transportAddress, 0, nil, &transportSize, &transport
        ) == noErr else {
            return .unknown
        }

        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeBuiltIn:
            var sourceAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var dataSource: UInt32 = 0
            var dsSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(
                deviceID, &sourceAddress, 0, nil, &dsSize, &dataSource
            ) == noErr {
                // 'hdpn' = Headphones
                let hdpn: UInt32 = 0x6864706e
                if dataSource == hdpn { return .wiredHeadphones }
            }
            return .builtInSpeaker
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI,
             kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypePCI:
            return .externalSpeakerOrDisplay
        default:
            return .unknown
        }
    }
}

/// Rolling 30s `.m4a` checkpoint writer that seals closed MP4 chunks (`moov` atom committed
/// every 30s) inside `<recordingDir>/.checkpoints/`, preventing total audio loss on `SIGKILL`.
final class CheckpointM4AAudioWriter {
    private let checkpointsDir: URL
    private let prefix: String
    private let inputFormat: AVAudioFormat
    private let bitRate: Int
    private var chunkIndex = 0
    private var framesInCurrentChunk: AVAudioFrameCount = 0
    private var currentWriter: M4AAudioWriter?

    init(targetOutputURL: URL, inputFormat: AVAudioFormat, bitRate: Int) throws {
        let recordingDir = targetOutputURL.deletingLastPathComponent()
        self.checkpointsDir = RollingCheckpointPolicy.checkpointDirectory(in: recordingDir)
        self.prefix = targetOutputURL.deletingPathExtension().lastPathComponent
        self.inputFormat = inputFormat
        self.bitRate = bitRate
        try FileManager.default.createDirectory(at: checkpointsDir, withIntermediateDirectories: true)
        try openNextChunk()
    }

    private func openNextChunk() throws {
        let filename = RollingCheckpointPolicy.chunkFilename(prefix: prefix, index: chunkIndex)
        let url = checkpointsDir.appendingPathComponent(filename)
        currentWriter = try M4AAudioWriter(outputURL: url, inputFormat: inputFormat, bitRate: bitRate)
        framesInCurrentChunk = 0
        chunkIndex += 1
    }

    func write(_ buffer: AVAudioPCMBuffer) throws {
        guard buffer.frameLength > 0 else { return }
        if currentWriter == nil {
            try openNextChunk()
        }
        try currentWriter?.write(buffer)
        framesInCurrentChunk += buffer.frameLength
        let maxFrames = AVAudioFrameCount(max(1.0, buffer.format.sampleRate) * RollingCheckpointPolicy.segmentDurationSeconds)
        if framesInCurrentChunk >= maxFrames {
            // Release AVAudioFile to flush MP4 moov atom safely to disk every 30s.
            currentWriter = nil
            framesInCurrentChunk = 0
        }
    }

    /// Consolidate all valid closed checkpoint files for `prefix` into `targetOutputURL`.
    /// Removes the checkpoint chunks (and `.checkpoints` dir when empty).
    static func finalizeCheckpoints(
        in recordingDirectory: URL,
        prefix: String,
        into targetOutputURL: URL,
        quarantineCorrupted: Bool = false
    ) throws -> Bool {
        let fm = FileManager.default
        let ckptDir = RollingCheckpointPolicy.checkpointDirectory(in: recordingDirectory)
        guard fm.fileExists(atPath: ckptDir.path) else { return false }
        let names = (try? fm.contentsOfDirectory(atPath: ckptDir.path)) ?? []
        let sortedNames = RollingCheckpointPolicy.sortedChunkFilenames(names, prefix: prefix)
        guard !sortedNames.isEmpty else { return false }

        var healthy: [URL] = []
        for name in sortedNames {
            let url = ckptDir.appendingPathComponent(name)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > 512, (try? AVAudioFile(forReading: url)) != nil {
                healthy.append(url)
            } else if quarantineCorrupted {
                let qDir = recordingDirectory.appendingPathComponent("quarantined-broken-parts", isDirectory: true)
                try? fm.createDirectory(at: qDir, withIntermediateDirectories: true)
                let dst = qDir.appendingPathComponent(name)
                try? fm.removeItem(at: dst)
                try? fm.moveItem(at: url, to: dst)
            } else {
                try? fm.removeItem(at: url)
            }
        }

        if healthy.count == 1, let sole = healthy.first {
            try? fm.removeItem(at: targetOutputURL)
            try fm.moveItem(at: sole, to: targetOutputURL)
        } else if healthy.count > 1 {
            let tmpURL = recordingDirectory.appendingPathComponent("\(prefix)-ckpt-merged.m4a")
            do {
                try MicPartMerger.merge(parts: healthy, into: tmpURL)
                try? fm.removeItem(at: targetOutputURL)
                try fm.moveItem(at: tmpURL, to: targetOutputURL)
                for chunk in healthy { try? fm.removeItem(at: chunk) }
            } catch {
                try? fm.removeItem(at: tmpURL)
                throw error
            }
        }

        let remaining = (try? fm.contentsOfDirectory(atPath: ckptDir.path)) ?? []
        if remaining.isEmpty {
            try? fm.removeItem(at: ckptDir)
        }
        return !healthy.isEmpty
    }
}

/// CoreAudio input device enumeration & UID lookup (explicit mic selection).
enum AudioDeviceCatalog {
    static func inputDevices() -> [AudioInputDeviceInfo] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids
        ) == noErr else { return [] }

        let defaultUID = MicrophoneRecorder.defaultInputDeviceUID()
        var result: [AudioInputDeviceInfo] = []
        for id in ids where id != kAudioObjectUnknown {
            guard hasInputStreams(deviceID: id),
                  let uid = stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID: id, selector: kAudioObjectPropertyName)
            else { continue }
            let transport = transportKind(deviceID: id)
            result.append(AudioInputDeviceInfo(
                uid: uid,
                name: name,
                transport: transport,
                isDefault: uid == defaultUID
            ))
        }
        return result.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func deviceID(forUID targetUID: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr, size > 0 else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids
        ) == noErr else { return nil }
        return ids.first { id in
            stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) == targetUID
        }
    }

    private static func hasInputStreams(deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else {
            return false
        }
        return size > 0
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &ref) == noErr,
              let value = ref?.takeRetainedValue() else { return nil }
        return value as String
    }

    private static func transportKind(deviceID: AudioDeviceID) -> AudioOutputTransportKind {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var raw: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &raw) == noErr else {
            return .unknown
        }
        switch raw {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtInSpeaker
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .externalSpeakerOrDisplay
        default:
            return .unknown
        }
    }
}

/// Briefly wakes macOS CoreAudio / Bluetooth HAL with digital silence before starting
/// or hot-swapping capture streams to avoid idle IOProc stalls (Meetily wake_audio_connection).
enum AudioConnectionWaker {
    static func wakeOutputStream(durationMs: Int = 200) {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = engine.outputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let frames = max(256, Int(format.sampleRate * Double(durationMs) / 1000.0))
        guard let silence = AudioBufferHelpers.makeSilenceBuffer(format: format, frameCount: frames) else {
            return
        }
        do {
            try engine.start()
            player.play()
            player.scheduleBuffer(silence, completionHandler: nil)
            Thread.sleep(forTimeInterval: Double(durationMs) / 1000.0)
            player.stop()
            engine.stop()
        } catch {
            engine.stop()
        }
    }
}

/// Streams an AVAudioFile in fixed-size mono Float32 chunks at `targetFormat`
/// (handling channel downmix and sample-rate conversion when needed).
final class MonoAudioChunkReader {
    private let file: AVAudioFile
    private let targetFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let ratio: Double

    init(file: AVAudioFile, targetFormat: AVAudioFormat) {
        self.file = file
        self.targetFormat = targetFormat
        if file.processingFormat != targetFormat {
            self.converter = AVAudioConverter(from: file.processingFormat, to: targetFormat)
            self.ratio = targetFormat.sampleRate / file.processingFormat.sampleRate
        } else {
            self.converter = nil
            self.ratio = 1.0
        }
    }

    func read(maxFrames: AVAudioFrameCount) throws -> [Float] {
        let remaining = file.length - file.framePosition
        if remaining <= 0 { return [] }

        let inputCapacity = AVAudioFrameCount(
            max(1, min(AVAudioFramePosition(Double(maxFrames) / ratio), remaining))
        )
        guard let inBuffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: inputCapacity
        ) else { return [] }
        try file.read(into: inBuffer, frameCount: inputCapacity)
        if inBuffer.frameLength == 0 { return [] }

        guard let converter else {
            guard let ch = inBuffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: ch, count: Int(inBuffer.frameLength)))
        }

        let outCapacity = AVAudioFrameCount(Double(inBuffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: outCapacity
        ) else { return [] }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inBuffer
        }
        if let error { throw error }
        guard status != .error, outBuffer.frameLength > 0,
              let ch = outBuffer.floatChannelData?[0]
        else { return [] }
        return Array(UnsafeBufferPointer(start: ch, count: Int(outBuffer.frameLength)))
    }
}

/// Merges mic part files (device recovery segments) into one
/// mic.m4a by decoding and re-encoding once. Parts may differ in
/// sample rate / channel count (headset vs built-in mic); the
/// writer's converter absorbs that. Synchronous and CPU-bound —
/// call off the main actor for long recordings.
enum MicPartMerger {
    struct TimedPart {
        let url: URL
        let startOffset: TimeInterval
    }

    static func merge(parts: [URL], into outputURL: URL) throws {
        let timed = parts.map { TimedPart(url: $0, startOffset: -1) }
        try merge(timedParts: timed, into: outputURL)
    }

    /// Merge hardware-switched mic parts while inserting digital silence across
    /// positive wall-clock gaps so mic & system tracks stay sample-synchronized.
    static func merge(timedParts: [TimedPart], into outputURL: URL) throws {
        guard let first = timedParts.first else { return }
        let firstFile = try AVAudioFile(forReading: first.url)
        let targetFormat = firstFile.processingFormat
        let writer = try M4AAudioWriter(
            outputURL: outputURL,
            inputFormat: targetFormat,
            bitRate: targetFormat.channelCount > 1 ? 96_000 : 64_000)
        var writtenSeconds: TimeInterval = 0

        for part in timedParts {
            if part.startOffset >= 0 {
                let gap = min(part.startOffset - writtenSeconds, 300.0)
                if gap > 0.05 {
                    let rate = targetFormat.sampleRate
                    var remainingFrames = Int64(gap * rate)
                    let blockFrames = AVAudioFrameCount(max(512, Int(rate * 0.5)))
                    if let silentBuffer = AVAudioPCMBuffer(
                        pcmFormat: targetFormat, frameCapacity: blockFrames
                    ) {
                        while remainingFrames > 0 {
                            let step = AVAudioFrameCount(min(Int64(blockFrames), remainingFrames))
                            silentBuffer.frameLength = step
                            try writer.write(silentBuffer)
                            remainingFrames -= Int64(step)
                        }
                        writtenSeconds += gap
                    }
                }
            }
            let file = try AVAudioFile(forReading: part.url)
            let format = file.processingFormat
            let chunkFrames = AVAudioFrameCount(format.sampleRate)
            var fileFrames: AVAudioFramePosition = 0
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: chunkFrames) else { break }
                try file.read(into: buffer, frameCount: chunkFrames)
                guard buffer.frameLength > 0 else { break }
                try writer.write(buffer)
                fileFrames += AVAudioFramePosition(buffer.frameLength)
            }
            if format.sampleRate > 0 {
                writtenSeconds += Double(fileFrames) / format.sampleRate
            }
        }
    }
}
