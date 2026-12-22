import Foundation

/// Owns the Python ASR worker process (asr/worker.py).
/// Frames in: 1-byte track id + 4-byte little-endian length + PCM16 payload.
/// Lines out: one JSON object per line (ready / segment / error / done).
final class ASRSidecar: ASREngine {
    let displayName = "Python sidecar"
    var onSegment: ((Segment) -> Void)?
    var onPartial: ((Segment) -> Void)?
    var onError: ((String) -> Void)?
    var onReady: (() -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private let writeQueue = DispatchQueue(label: "resona.asr.write")
    private let readQueue = DispatchQueue(label: "resona.asr.read")
    private var stdoutBuffer = Data()

    func start(settings: AppSettings) throws {
        let python = settings.pythonPath.isEmpty ? "/usr/bin/python3" : settings.pythonPath
        let worker = settings.workerPath.isEmpty
            ? (Bundle.main.resourcePath ?? "") + "/asr/worker.py"
            : settings.workerPath
        guard FileManager.default.fileExists(atPath: worker) else {
            throw CaptureError.message("找不到 ASR worker：\(worker)，请在设置里填写 worker.py 路径")
        }
        guard !settings.modelDir.isEmpty, !settings.vadModelPath.isEmpty else {
            throw CaptureError.message("请先在设置里填写 SenseVoice 模型目录和 Silero VAD 模型路径")
        }

        let glossary = (Bundle.main.resourcePath ?? "") + "/asr/glossary-asr.tsv"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [
            worker,
            "--model-dir", settings.modelDir,
            "--vad-model", settings.vadModelPath,
            "--glossary", glossary,
        ]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.readQueue.async {
                self?.consume(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty,
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return }
            self?.onError?("ASR worker: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        try process.run()
        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
    }

    func feed(track: Track, pcm16: Data) {
        guard let stdinHandle else { return }
        var frame = Data()
        frame.append(track.frameID)
        var length = UInt32(pcm16.count).littleEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(pcm16)
        writeQueue.async {
            try? stdinHandle.write(contentsOf: frame)
        }
    }

    func stop() {
        writeQueue.sync {
            try? stdinHandle?.close()
            stdinHandle = nil
        }
        let proc = process
        process = nil
        // Give the worker a moment to flush final segments, then terminate.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
            if proc?.isRunning == true {
                proc?.terminate()
            }
        }
    }

    private func consume(_ data: Data) {
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newline)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
            handle(line: line)
        }
    }

    private func handle(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String
        else { return }
        switch type {
        case "ready":
            onReady?()
        case "segment", "partial":
            guard let trackName = object["track"] as? String,
                  let track = Track(rawValue: trackName)
            else { return }
            let segment = Segment(
                track: track,
                start: object["start"] as? Double ?? 0,
                end: object["end"] as? Double ?? 0,
                language: object["language"] as? String ?? "",
                rawText: object["raw_text"] as? String ?? "",
                text: object["text"] as? String ?? "",
                isPartial: type == "partial"
            )
            if segment.isPartial {
                onPartial?(segment)
            } else {
                onSegment?(segment)
            }
        case "error":
            onError?(object["message"] as? String ?? "ASR worker error")
        default:
            break
        }
    }
}
