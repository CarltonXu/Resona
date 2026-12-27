import Foundation

// MARK: - Browser / Video Host Detection

enum BrowserWatchTargetPolicy {
    private static let browserBundlePrefixes: [String] = [
        "com.google.chrome",
        "com.apple.safari",
        "company.thebrowser.browser", // Arc
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.browser",
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "com.kagi.kagimacos", // Orion
        "org.chromium.chromium",
        "com.bilibili",
        "tv.danmaku.bili",
        "com.iqiyi",
        "com.youku",
        "com.tencent.tenvideo",
        "com.apple.quicktimeplayerx"
    ]

    private static let browserNameKeywords: [String] = [
        "chrome", "safari", "arc", "edge", "firefox", "brave", "opera",
        "vivaldi", "orion", "chromium", "浏览器", "bilibili", "哔哩哔哩",
        "爱奇艺", "优酷", "腾讯视频", "youtube", "quicktime"
    ]

    static func isBrowserOrVideoHost(appName: String, bundleID: String?) -> Bool {
        if let bundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bundle.isEmpty,
           browserBundlePrefixes.contains(where: { bundle.hasPrefix($0) }) {
            return true
        }
        let lower = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return browserNameKeywords.contains(where: { lower.contains($0) })
    }

    static func isPlayableBrowser(bundleID: String?, appName: String) -> Bool {
        isBrowserOrVideoHost(appName: appName, bundleID: bundleID)
    }

    /// Detects explicit user chat commands asking Resona to watch and analyze
    /// the attached browser video.
    static func isWatchVideoIntent(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleaned.count >= 4, cleaned.count <= 48 else { return false }
        let zhVerbs = ["看这个视频", "帮我看视频", "自动看视频", "看视频并分析", "看视频总结", "开始看视频", "帮我看下这个视频", "录制并分析这个视频"]
        if zhVerbs.contains(where: { cleaned.contains($0) }) {
            return true
        }
        let enVerbs = ["watch this video", "watch the video", "record and analyze this video", "analyze this video"]
        return enVerbs.contains(where: { cleaned.contains($0) })
    }
}

// MARK: - Keyframes & Visual Notes

struct VideoKeyframeNote: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var offsetSeconds: Double
    var capturedAt: Date
    var appName: String
    var windowTitle: String
    var pageURL: String?
    var ocrText: String
    var visualCaption: String?
    var imageFilename: String?

    var formattedTimestamp: String {
        let total = max(0, Int(offsetSeconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        if mins >= 60 {
            let hrs = mins / 60
            return String(format: "%d:%02d:%02d", hrs, mins % 60, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
}

enum VideoKeyframePolicy {
    static let pollIntervalSeconds: TimeInterval = 2.5
    static let minCaptureIntervalSeconds: TimeInterval = 8.0
    static let maxKeyframesPerSession = 24
    static let initialAutoPlaySilenceWaitSeconds: TimeInterval = 1.4

    static func shouldCaptureKeyframe(
        lastCaptureOffset: Double?,
        currentOffset: Double,
        existingCount: Int,
        frameChanged: Bool
    ) -> Bool {
        guard existingCount < maxKeyframesPerSession else { return false }
        guard let last = lastCaptureOffset else { return true }
        guard currentOffset - last >= minCaptureIntervalSeconds else { return false }
        return frameChanged
    }
}

// MARK: - Auto-stop silence detection for completed videos

enum VideoSilenceStopPolicy {
    static let silenceAutoPromptSeconds: TimeInterval = 10.0
    static let countdownDurationSeconds: Int = 5
    static let activeAudioLevelThreshold: Double = 0.018

    static func shouldEnterCountdown(
        isWatching: Bool,
        hasTranscriptContent: Bool,
        continuousSilenceSeconds: TimeInterval,
        countdownDismissed: Bool
    ) -> Bool {
        guard isWatching, hasTranscriptContent, !countdownDismissed else { return false }
        return continuousSilenceSeconds >= silenceAutoPromptSeconds
    }
}

// MARK: - Multimodal Prompt & Analysis Composer

enum VideoAnalysisComposer {
    static func formatKeyframeTimeline(
        _ notes: [VideoKeyframeNote],
        isChinese: Bool
    ) -> String {
        guard !notes.isEmpty else { return "" }
        let sorted = notes.sorted { $0.offsetSeconds < $1.offsetSeconds }
        var lines: [String] = []
        for note in sorted {
            let stamp = "[\(note.formattedTimestamp)]"
            var parts: [String] = []
            if let caption = note.visualCaption?.trimmingCharacters(in: .whitespacesAndNewlines),
               !caption.isEmpty {
                parts.append((isChinese ? "画面理解：" : "Visual: ") + caption)
            }
            let ocr = note.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ocr.isEmpty {
                let cappedOCR = ocr.count > 260 ? String(ocr.prefix(260)) + "…" : ocr
                parts.append((isChinese ? "画面文字：" : "On-screen text: ") + cappedOCR.replacingOccurrences(of: "\n", with: " / "))
            }
            if !parts.isEmpty {
                lines.append("\(stamp) \(parts.joined(separator: " | "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func buildAnalysisUserPrompt(
        title: String,
        appName: String,
        pageURL: String?,
        transcript: String,
        keyframes: [VideoKeyframeNote],
        isChinese: Bool
    ) -> String {
        var sections: [String] = []
        var meta = isChinese ? "来源应用：\(appName)\n标题：\(title)" : "Source app: \(appName)\nTitle: \(title)"
        if let url = pageURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
            meta += isChinese ? "\n页面地址：\(url)" : "\nPage URL: \(url)"
        }
        sections.append(meta)

        let timeline = formatKeyframeTimeline(keyframes, isChinese: isChinese)
        if !timeline.isEmpty {
            sections.append((isChinese ? "关键画面时间线：\n" : "Visual keyframe timeline:\n") + timeline)
        }
        if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append((isChinese ? "视频语音逐字稿：\n" : "Video audio transcript:\n") + transcript)
        }
        return sections.joined(separator: "\n\n")
    }
}
