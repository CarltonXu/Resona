import Foundation

// MARK: - Mic Audio DSP (High-Pass Filter + Noise-Gated AGC + Soft Limiter)
//
// Inspired by Meetily's `audio_processing.rs` (80Hz HPF + loudness normalization +
// true-peak limiter) adapted for real-time Swift without external dependencies.
// Only applied to the microphone track; system digital audio stays untouched.

struct BiquadHighPassFilter: Equatable {
    private let b0: Float
    private let b1: Float
    private let b2: Float
    private let a1: Float
    private let a2: Float
    private var z1: Float = 0
    private var z2: Float = 0

    init(sampleRate: Double, cutoffHz: Double = 80.0) {
        let safeRate = max(sampleRate, 8000.0)
        let safeCutoff = min(max(cutoffHz, 20.0), safeRate * 0.4)
        let omega = 2.0 * Double.pi * safeCutoff / safeRate
        let cosW = cos(omega)
        let sinW = sin(omega)
        let q = sqrt(0.5) // 2nd-order Butterworth
        let alpha = sinW / (2.0 * q)
        let a0 = 1.0 + alpha

        b0 = Float(((1.0 + cosW) * 0.5) / a0)
        b1 = Float(-(1.0 + cosW) / a0)
        b2 = Float(((1.0 + cosW) * 0.5) / a0)
        a1 = Float((-2.0 * cosW) / a0)
        a2 = Float((1.0 - alpha) / a0)
    }

    mutating func processInPlace(_ samples: UnsafeMutablePointer<Float>, count: Int) {
        for i in 0..<count {
            let x = samples[i]
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            samples[i] = y
        }
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }
}

struct MicAudioDSP {
    let sampleRate: Double
    private var hpfChannels: [BiquadHighPassFilter]
    private(set) var currentGain: Float = 1.0

    static let noiseGateFloorRMS: Float = 0.008
    static let targetVoiceRMS: Float = 0.16
    static let maxBoostGain: Float = 3.5
    static let softLimitThreshold: Float = 0.90
    static let hardCeiling: Float = 0.98

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        let ch = max(1, channels)
        self.hpfChannels = (0..<ch).map { _ in
            BiquadHighPassFilter(sampleRate: sampleRate, cutoffHz: 80.0)
        }
    }

    /// Processes planar Float32 channels in-place:
    /// 1) 80 Hz high-pass filter removes table rumble, AC hum, and plosives.
    /// 2) Noise-gated RMS AGC boosts quiet/far-field speech without amplifying room silence.
    /// 3) Soft-knee limiter protects peaks from digital clipping.
    mutating func processPlanar(channels: [UnsafeMutablePointer<Float>], frameCount: Int) {
        guard frameCount > 0, !channels.isEmpty else { return }
        if hpfChannels.count != channels.count {
            hpfChannels = channels.indices.map { _ in
                BiquadHighPassFilter(sampleRate: sampleRate, cutoffHz: 80.0)
            }
        }

        // Step 1: 80 Hz high-pass per channel + RMS energy read on channel 0.
        var sumSq: Double = 0
        for chIdx in channels.indices {
            hpfChannels[chIdx].processInPlace(channels[chIdx], count: frameCount)
        }
        let primary = channels[0]
        for i in 0..<frameCount {
            let s = Double(primary[i])
            sumSq += s * s
        }
        let rms = Float(sqrt(sumSq / Double(frameCount)))

        // Step 2: Smooth noise-gated AGC gain update.
        let desiredGain: Float
        if rms >= Self.noiseGateFloorRMS {
            desiredGain = min(max(Self.targetVoiceRMS / rms, 1.0), Self.maxBoostGain)
        } else {
            desiredGain = 1.0
        }
        let coeff: Float = desiredGain < currentGain ? 0.35 : 0.14
        let startGain = currentGain
        let endGain = startGain + (desiredGain - startGain) * coeff
        currentGain = endGain

        // Step 3: Apply interpolated gain + soft-knee peak limiting.
        let stepGain = (endGain - startGain) / Float(max(1, frameCount))
        for chPtr in channels {
            for i in 0..<frameCount {
                let g = startGain + stepGain * Float(i)
                let boosted = chPtr[i] * g
                chPtr[i] = Self.softLimit(boosted)
            }
        }
    }

    static func softLimit(_ sample: Float) -> Float {
        let absVal = abs(sample)
        guard absVal > softLimitThreshold else { return sample }
        let sign: Float = sample >= 0 ? 1.0 : -1.0
        let excess = absVal - softLimitThreshold
        let limited = softLimitThreshold + excess * 0.18
        return sign * min(limited, hardCeiling)
    }
}

// MARK: - Gap Detection & Silence Alignment (Meetily ffmpeg_mixer.rs style)

struct AudioGapAligner: Equatable {
    static let minGapSeconds: Double = 0.25
    static let maxFillSeconds: Double = 3.0

    private var lastEndTimeSeconds: Double?

    mutating func silenceFramesBeforeBuffer(
        sampleRate: Double,
        frameCount: Int,
        nowSeconds: Double
    ) -> Int {
        guard sampleRate > 0, frameCount > 0 else { return 0 }
        let bufferDuration = Double(frameCount) / sampleRate
        defer {
            lastEndTimeSeconds = nowSeconds
        }
        guard let prevEnd = lastEndTimeSeconds else {
            return 0
        }
        let expectedArrival = prevEnd + bufferDuration
        let gap = nowSeconds - expectedArrival
        guard gap >= Self.minGapSeconds else { return 0 }
        let clampedGap = min(gap, Self.maxFillSeconds)
        return max(0, Int((clampedGap * sampleRate).rounded()))
    }

    mutating func reset() {
        lastEndTimeSeconds = nil
    }
}

// MARK: - Fixed 30ms Chunk Accumulator (16kHz -> 480 samples/frame)

struct FixedPCMChunkAccumulator {
    /// Silero VAD processes 30ms frames cleanly (480 samples = 960 bytes @ 16kHz PCM16).
    static let defaultChunkBytes = 480 * MemoryLayout<Int16>.size
    private var buffer = Data()
    let chunkBytes: Int

    init(chunkBytes: Int = defaultChunkBytes) {
        self.chunkBytes = max(2, chunkBytes)
    }

    mutating func append(_ pcm16Data: Data) -> [Data] {
        guard !pcm16Data.isEmpty else { return [] }
        buffer.append(pcm16Data)
        var chunks: [Data] = []
        while buffer.count >= chunkBytes {
            chunks.append(Data(buffer.prefix(chunkBytes)))
            buffer.removeFirst(chunkBytes)
        }
        return chunks
    }

    mutating func flush() -> Data? {
        guard !buffer.isEmpty else { return nil }
        defer { buffer.removeAll() }
        return buffer
    }
}

// MARK: - Smart Hardware AEC Policy (Speakers vs Headphones/Bluetooth)

enum AudioOutputTransportKind: Equatable {
    case builtInSpeaker
    case wiredHeadphones
    case bluetooth
    case externalSpeakerOrDisplay
    case unknown
}

enum HardwareAECMode: String, CaseIterable, Equatable {
    case auto
    case on
    case off

    static func from(_ raw: String) -> HardwareAECMode {
        HardwareAECMode(rawValue: raw) ?? .auto
    }
}

enum AudioOutputRoutePolicy {
    /// Keep Apple VoiceProcessingIO off in `.auto` mode: enabling
    /// `setVoiceProcessingEnabled(true)` switches macOS speaker HAL into
    /// voice-chat mode and ducks other apps' video/media output volume while
    /// offering no cross-app AEC reference for `CATapDescription` system audio
    /// (echo dedup is handled cleanly by `CrossTrackEchoFilter` + `MicAudioDSP`).
    static func shouldEnableHardwareAEC(
        mode: HardwareAECMode,
        outputTransport: AudioOutputTransportKind,
        captureSystem: Bool
    ) -> Bool {
        _ = outputTransport
        _ = captureSystem
        switch mode {
        case .off, .auto:
            return false
        case .on:
            return true
        }
    }
}

// MARK: - Input Device Metadata, Rolling Checkpoints & Capture Diagnostics (Meetily-inspired)

struct AudioInputDeviceInfo: Identifiable, Equatable {
    var id: String { uid }
    let uid: String
    let name: String
    let transport: AudioOutputTransportKind
    let isDefault: Bool
}

enum RollingCheckpointPolicy {
    static let segmentDurationSeconds: Double = 30.0
    static let checkpointFolderName = ".checkpoints"

    static func checkpointDirectory(in recordingDirectory: URL) -> URL {
        recordingDirectory.appendingPathComponent(checkpointFolderName, isDirectory: true)
    }

    static func chunkFilename(prefix: String, index: Int) -> String {
        String(format: "%@-ckpt-%03d.m4a", prefix, max(0, index))
    }

    static func chunkIndex(from filename: String, prefix: String) -> Int? {
        let head = "\(prefix)-ckpt-"
        guard filename.hasPrefix(head), filename.hasSuffix(".m4a") else { return nil }
        let digits = filename.dropFirst(head.count).dropLast(".m4a".count)
        return Int(digits)
    }

    static func sortedChunkFilenames(_ filenames: [String], prefix: String) -> [String] {
        filenames
            .compactMap { name -> (Int, String)? in
                guard let idx = chunkIndex(from: name, prefix: prefix) else { return nil }
                return (idx, name)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }
}

struct AudioCaptureDiagnosticReport: Equatable {
    let micDeviceName: String
    let micDeviceUID: String
    let outputTransport: AudioOutputTransportKind
    let sampleRate: Double
    let channels: Int
    let hardwareAECEnabled: Bool
    let saveAudioFiles: Bool

    var formattedSummary: String {
        let rateStr = String(format: "%.0fHz", sampleRate)
        return "mic='\(micDeviceName)' (\(micDeviceUID)), out=\(outputTransport), fmt=\(rateStr)/\(channels)ch, aec=\(hardwareAECEnabled), saveAudio=\(saveAudioFiles)"
    }
}
