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

struct OfflineSystemASRFeeder {
    private static let chunkSamples = 1024
    private static let bytesPerSample = MemoryLayout<Int16>.size

    private var gain = OfflineSystemGain()

    mutating func process(_ pcm16: Data) -> [Data] {
        guard !pcm16.isEmpty else { return [] }
        return chunks(from: gain.process(pcm16))
    }

    mutating func flush() -> [Data] {
        chunks(from: gain.flush())
    }

    private func chunks(from pcm16: Data) -> [Data] {
        guard !pcm16.isEmpty else { return [] }
        let chunkBytes = Self.chunkSamples * Self.bytesPerSample
        var chunks: [Data] = []
        var offset = 0
        while offset < pcm16.count {
            let end = min(offset + chunkBytes, pcm16.count)
            chunks.append(Data(pcm16[offset..<end]))
            offset = end
        }
        return chunks
    }
}

struct OfflineSystemGain {
    private static let windowSamples = 32_768
    private static let windowBytes = windowSamples * MemoryLayout<Int16>.size
    private static let analysisBlockSamples = 512
    private static let rampSamples = 1_024
    private static let targetRMS: Float = 0.0501187
    private static let maxBoost: Float = 15.848932
    private static let peakLimit: Float = 0.97
    private static let silenceRMS: Float = 0.0005
    private static let gateRMS: Double = 0.0251189
    private static let gateWindowCount = 4

    private var buffer = Data()
    private var pendingWindows: [Data] = []
    private var previousGain: Float = 1.0

    init() {}

    mutating func process(_ pcm16: Data) -> Data {
        guard !pcm16.isEmpty else { return Data() }
        buffer.append(pcm16)
        var output = Data()
        while buffer.count >= Self.windowBytes {
            let window = Data(buffer.prefix(Self.windowBytes))
            buffer.removeFirst(Self.windowBytes)
            pendingWindows.append(window)
            if pendingWindows.count == Self.gateWindowCount {
                output.append(processPendingWindows())
            }
        }
        return output
    }

    mutating func flush() -> Data {
        guard !buffer.isEmpty || !pendingWindows.isEmpty else {
            previousGain = 1.0
            return Data()
        }
        let pending = buffer
        buffer.removeAll(keepingCapacity: true)
        let evenCount = pending.count - pending.count % MemoryLayout<Int16>.size
        if evenCount > 0 {
            pendingWindows.append(Data(pending.prefix(evenCount)))
        }
        var output = pendingWindows.isEmpty ? Data() : processPendingWindows()
        if evenCount < pending.count {
            output.append(pending.dropFirst(evenCount))
        }
        previousGain = 1.0
        return output
    }

    private mutating func processPendingWindows() -> Data {
        let windows = pendingWindows
        pendingWindows.removeAll(keepingCapacity: true)
        let totalSamples = windows.reduce(0) { $0 + $1.count / MemoryLayout<Int16>.size }
        let totalRMS = sqrt(windows.reduce(0.0) { partial, window in
            let windowRMS = Self.rms(of: window)
            return partial + Double(windowRMS * windowRMS) * Double(window.count / MemoryLayout<Int16>.size)
        } / Double(max(1, totalSamples)))
        if totalRMS >= Double(Self.gateRMS) {
            previousGain = 1.0
            var output = Data()
            for window in windows {
                output.append(window)
            }
            return output
        }
        var output = Data()
        for window in windows {
            output.append(processWindow(window))
        }
        return output
    }

    private static func rms(of pcm16: Data) -> Float {
        let sampleCount = pcm16.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Float = 0
        pcm16.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for index in 0..<sampleCount {
                let offset = index * MemoryLayout<Int16>.size
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                let sample = Float(Int16(bitPattern: bits)) / 32768.0
                sumSquares += sample * sample
            }
        }
        return sqrt(sumSquares / Float(sampleCount))
    }

    private mutating func processWindow(_ pcm16: Data) -> Data {
        let sampleCount = pcm16.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return pcm16 }

        var samples = [Float](repeating: 0, count: sampleCount)
        pcm16.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for index in 0..<sampleCount {
                let offset = index * MemoryLayout<Int16>.size
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                samples[index] = Float(Int16(bitPattern: bits)) / 32768.0
            }
        }

        var sum: Float = 0
        var sumSquares: Float = 0
        var peak: Float = 0
        for sample in samples {
            sum += sample
            sumSquares += sample * sample
            peak = max(peak, abs(sample))
        }
        let rms = sqrt(sumSquares / Float(sampleCount))
        let mean = sum / Float(sampleCount)
        guard sampleCount >= Self.analysisBlockSamples * 4,
              rms > Self.silenceRMS,
              abs(mean) <= max(0.0005, rms * 0.25),
              rms < Self.targetRMS else {
            previousGain = 1.0
            return pcm16
        }

        var blockRMS: [Float] = []
        blockRMS.reserveCapacity((sampleCount + Self.analysisBlockSamples - 1) / Self.analysisBlockSamples)
        var offset = 0
        while offset < sampleCount {
            let end = min(sampleCount, offset + Self.analysisBlockSamples)
            var blockSumSquares: Float = 0
            for index in offset..<end {
                blockSumSquares += samples[index] * samples[index]
            }
            blockRMS.append(sqrt(blockSumSquares / Float(end - offset)))
            offset = end
        }
        let envelopeMean = blockRMS.reduce(0, +) / Float(blockRMS.count)
        let envelopeVariance = blockRMS.reduce(0) { partial, value in
            let difference = value - envelopeMean
            return partial + difference * difference
        } / Float(blockRMS.count)
        let envelopeVariation = envelopeMean > 1e-7
            ? sqrt(envelopeVariance) / envelopeMean
            : 0
        let activeThreshold = max(Self.silenceRMS * 2.0, envelopeMean * 0.25)
        let activeBlocks = blockRMS.reduce(0) { $0 + ($1 >= activeThreshold ? 1 : 0) }
        guard activeBlocks >= 4, envelopeVariation >= 0.08 else {
            previousGain = 1.0
            return pcm16
        }

        let requestedGain = min(Self.maxBoost, Self.targetRMS / rms)
        let peakGain = peak > 1e-7 ? Self.peakLimit / peak : Self.maxBoost
        let targetGain = max(1.0, min(requestedGain, peakGain))
        let startGain = min(previousGain, max(1.0, peakGain))
        return render(samples, startGain: startGain, targetGain: targetGain)
    }

    private mutating func render(_ samples: [Float], startGain: Float, targetGain: Float) -> Data {
        let sampleCount = samples.count
        let rampCount = min(sampleCount, Self.rampSamples)
        var output = Data(count: sampleCount * MemoryLayout<Int16>.size)
        output.withUnsafeMutableBytes { (rawBuffer: UnsafeMutableRawBufferPointer) in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for index in 0..<sampleCount {
                let ramp = index < rampCount
                    ? Float(index + 1) / Float(rampCount)
                    : 1.0
                let gain = startGain + (targetGain - startGain) * ramp
                let safeGain = min(gain, Self.peakLimit / max(abs(samples[index]), 1e-7))
                let scaled = Int((samples[index] * safeGain * 32768.0).rounded())
                let clamped = max(Int(Int16.min), min(Int(Int16.max), scaled))
                let bits = UInt16(bitPattern: Int16(clamped))
                let sampleOffset = index * MemoryLayout<Int16>.size
                bytes[sampleOffset] = UInt8(bits & 0xff)
                bytes[sampleOffset + 1] = UInt8(bits >> 8)
            }
        }
        previousGain = targetGain
        return output
    }
}
