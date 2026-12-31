import Foundation

/// Pure session-domain decisions (blueprint §2.1/§4, §5.3 slice 6),
/// kept free of AppKit/SwiftUI/AVFoundation so the standalone core
/// test harness can lock them down. `SessionStore` executes these
/// decisions; it does not re-derive them inline.
enum SessionPolicy {
    static func isActive(_ state: SessionState) -> Bool {
        state == .recording || state == .paused
    }

    /// Stop-finalization in progress: capture ended, tail draining.
    /// Entry points that assume no live session stay closed.
    static func isFinalizing(_ state: SessionState) -> Bool {
        state == .stopping
    }

    static func isError(_ state: SessionState) -> Bool {
        if case .error = state { return true }
        return false
    }

    /// A live session may start only from idle/error, never while an
    /// import owns the pipeline, and never for `.imported` (imports
    /// are file sessions, not capture sessions).
    static func canStart(state: SessionState, kind: RecordingKind,
                         isImportingMedia: Bool) -> Bool {
        guard kind.isLiveCaptureKind, !isImportingMedia else { return false }
        return state == .idle || isError(state)
    }

    /// Media import may start only with no live/finalizing session
    /// and no import already running (§4.2 idle row).
    static func canImport(state: SessionState, isImportingMedia: Bool) -> Bool {
        state == .idle && !isImportingMedia
    }

    /// Session pipeline is occupied (starting/active/finalizing or
    /// importing): presentation autonomy (pet crawling/peeking)
    /// must stay out of the way, not just while recording.
    static func isSessionBusy(state: SessionState, isImportingMedia: Bool) -> Bool {
        isImportingMedia || state == .starting || isActive(state) || isFinalizing(state)
    }

    static func canPause(_ state: SessionState) -> Bool { state == .recording }
    static func canResume(_ state: SessionState) -> Bool { state == .paused }
    static func canStop(_ state: SessionState) -> Bool { isActive(state) }

    enum ToggleDecision: Equatable {
        case start(RecordingKind)
        case stop
        case ignore
    }

    /// Toggle semantics, including the memo hot-key guard: a memo
    /// toggle never interrupts a running meeting (a stray
    /// Option+Space must not kill a recording), while the generic
    /// toggle stops whatever is running. During starting/stopping
    /// every toggle is ignored — no queued stop/start (§4.2).
    static func decideToggle(state: SessionState, currentKind: RecordingKind,
                             requestedKind: RecordingKind,
                             memoOnly: Bool, isImportingMedia: Bool) -> ToggleDecision {
        if isActive(state) {
            if memoOnly && currentKind != .memo { return .ignore }
            return .stop
        }
        guard canStart(state: state, kind: requestedKind,
                       isImportingMedia: isImportingMedia) else { return .ignore }
        return .start(requestedKind)
    }
}

/// Which tracks a kind captures. Memos are mic-only by definition;
/// meetings follow the capture toggles (skipping mic when no
/// hardware exists); imported media captures nothing live.
struct CaptureTrackPlan: Equatable {
    let system: Bool
    let mic: Bool

    var hasAnyTrack: Bool { system || mic }

    static func plan(kind: RecordingKind, captureSystem: Bool,
                     captureMic: Bool, hasMicrophoneDevice: Bool) -> CaptureTrackPlan {
        switch kind {
        case .memo:
            return CaptureTrackPlan(system: false, mic: hasMicrophoneDevice)
        case .meeting:
            return CaptureTrackPlan(
                system: captureSystem,
                mic: captureMic && hasMicrophoneDevice)
        case .imported, .screenWatch:
            return CaptureTrackPlan(system: false, mic: false)
        }
    }
}

/// What happened to the microphone hardware mid-session.
enum MicDeviceEvent: Equatable {
    /// Core Audio default input device changed (headset unplugged,
    /// Bluetooth mic switched, user picked another input).
    case defaultInputChanged
    case deviceConnected
    case deviceDisconnected
    /// AVAudioEngine reconfigured itself (format/device change);
    /// its tap may be delivering silence even if the default
    /// device identity looks unchanged.
    case engineConfigurationChanged
}

/// Snapshot the device-change decision is made from. Device ids are
/// Core Audio UIDs (stable strings), nil when unknown/unavailable.
struct MicTrackContext: Equatable {
    let state: SessionState
    /// The session wanted a mic track (plan said mic).
    let micDesired: Bool
    /// A mic recorder is currently running.
    let micRunning: Bool
    let systemRunning: Bool
    let activeDeviceID: String?
    let newDefaultDeviceID: String?
    let newDefaultAvailable: Bool
    var preferredDeviceID: String? = nil
    var preferredDeviceAvailable: Bool = false
}

enum MicDeviceDecision: Equatable {
    case ignore
    /// (Re)start the mic track on the current default device,
    /// appending to the existing mic file.
    case restartMicTrack
    /// No usable default device: mark the mic track interrupted,
    /// keep any system track and the record itself alive.
    case markMicUnavailable
}

/// Recording-time device-change policy (blueprint §2.1 gap P1-6):
/// unplugging a headset or switching a Bluetooth mic must never
/// silently kill the mic track. The session either recovers onto
/// the new default device or says so in the UI while the rest of
/// the session continues.
enum MicDeviceChangePolicy {
    static func decide(event: MicDeviceEvent, context: MicTrackContext) -> MicDeviceDecision {
        guard SessionPolicy.isActive(context.state), context.micDesired else {
            return .ignore
        }
        guard context.newDefaultAvailable || context.preferredDeviceAvailable else {
            // Nothing to recover onto. Only announce the transition
            // once; repeated events while already down are noise.
            return context.micRunning ? .markMicUnavailable : .ignore
        }
        if context.micRunning,
           let preferred = context.preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           context.activeDeviceID == preferred,
           context.preferredDeviceAvailable,
           event != .engineConfigurationChanged {
            // Pinned preferred device is still connected and active: ignore unrelated device events.
            return .ignore
        }
        if context.micRunning,
           (context.preferredDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           let active = context.activeDeviceID,
           active == context.newDefaultDeviceID,
           event != .engineConfigurationChanged {
            // Same device still default and still running: an
            // unrelated connect/disconnect elsewhere.
            return .ignore
        }
        // Device identity changed, the engine reconfigured under us,
        // or the track was down and a device is back: recover onto
        // the current default. Paused sessions restart too (the
        // recorder stays paused) so resume is not silently dead.
        return .restartMicTrack
    }

    enum RecoveryOutcome: Equatable {
        case recovered
        /// Restart failed but the system track keeps the record
        /// going; retry on the next device event.
        case micUnavailableSystemContinues
        /// Restart failed and there is no system track (memo):
        /// the session stays open and retries on the next device
        /// event instead of discarding the record.
        case micUnavailableNoTrack
    }

    static func outcome(restartSucceeded: Bool, systemRunning: Bool) -> RecoveryOutcome {
        if restartSucceeded { return .recovered }
        return systemRunning ? .micUnavailableSystemContinues : .micUnavailableNoTrack
    }
}

/// Pure rules for recovering non-empty interrupted recordings on launch
/// (process killed / crashed mid-session leaving `endedAt == nil` or
/// unmerged `mic-part*.m4a` recovery slices).
enum InterruptedRecordingRecoveryPolicy {
    static func needsRecovery(
        recording: Recording,
        micPartFilenames: [String],
        hasCheckpoints: Bool = false
    ) -> Bool {
        guard recording.kind.isLiveCaptureKind || recording.kind == .imported else { return false }
        return recording.endedAt == nil || !micPartFilenames.isEmpty || hasCheckpoints
    }

    /// Sort `mic.m4a`, `mic-part2.m4a`, ..., `mic-part10.m4a` in chronological part order.
    static func sortMicPartFilenames(_ names: [String]) -> [String] {
        names.sorted { lhs, rhs in
            partRank(lhs) < partRank(rhs)
        }
    }

    private static func partRank(_ name: String) -> Int {
        if name == "mic.m4a" { return 1 }
        if name.hasPrefix("mic-part"), name.hasSuffix(".m4a") {
            let digits = name.dropFirst("mic-part".count).dropLast(".m4a".count)
            if let num = Int(digits) { return num }
        }
        return Int.max
    }

    static func recoveredEndDate(
        startedAt: Date,
        segments: [Segment],
        audioDuration: TimeInterval?,
        fallbackModDate: Date?
    ) -> Date {
        let maxSegEnd = segments.map(\.end).max() ?? 0
        let span = max(maxSegEnd, audioDuration ?? 0)
        if span > 0 {
            return startedAt.addingTimeInterval(span)
        }
        if let fallbackModDate, fallbackModDate > startedAt {
            return fallbackModDate
        }
        return startedAt.addingTimeInterval(1)
    }
}

/// Contiguous time range used for speaker-filtered playback.
struct PlaybackTimeRange: Equatable {
    let start: Double
    let end: Double
}

/// Pure rules for playing back only segments belonging to a filtered speaker.
enum PlaybackFilterWindow {
    static func mergedRanges(
        from segments: [Segment],
        mergeGap: Double = 0.45,
        tailPadding: Double = 0.15
    ) -> [PlaybackTimeRange] {
        let valid = segments
            .filter { !$0.isPartial && $0.end >= $0.start }
            .sorted { $0.start < $1.start }
        guard !valid.isEmpty else { return [] }
        var ranges: [PlaybackTimeRange] = []
        for seg in valid {
            let s = max(0, seg.start)
            let e = max(s + 0.25, seg.end + tailPadding)
            if let last = ranges.last, s <= last.end + mergeGap {
                ranges[ranges.count - 1] = PlaybackTimeRange(
                    start: last.start,
                    end: max(last.end, e)
                )
            } else {
                ranges.append(PlaybackTimeRange(start: s, end: e))
            }
        }
        return ranges
    }

    enum StepAction: Equatable {
        case stay
        case jumpTo(Double)
        case finishAt(Double)
    }

    static func nextStep(at currentTime: Double, in ranges: [PlaybackTimeRange]) -> StepAction {
        guard let last = ranges.last else { return .stay }
        for range in ranges {
            if currentTime < range.start - 0.15 {
                return .jumpTo(range.start)
            }
            if currentTime <= range.end {
                return .stay
            }
        }
        return .finishAt(last.end)
    }
}

/// Detects prolonged dead air during an active unpaused recording (e.g., user
/// forgot to stop recording after a meeting ended) without false alarms.
struct SilenceMonitor: Equatable {
    static let defaultThresholdSeconds: TimeInterval = 300
    static let defaultCooldownSeconds: TimeInterval = 600
    static let voiceActivityRMS: Double = 0.008

    let thresholdSeconds: TimeInterval
    let cooldownSeconds: TimeInterval

    private(set) var lastActivityAt: Date?
    private(set) var lastAlertAt: Date?

    init(
        thresholdSeconds: TimeInterval = Self.defaultThresholdSeconds,
        cooldownSeconds: TimeInterval = Self.defaultCooldownSeconds
    ) {
        self.thresholdSeconds = thresholdSeconds
        self.cooldownSeconds = cooldownSeconds
    }

    mutating func reset(at now: Date = Date()) {
        lastActivityAt = now
        lastAlertAt = nil
    }

    mutating func noteActivity(at now: Date = Date()) {
        lastActivityAt = now
    }

    /// Check whether continuous silence has exceeded `thresholdSeconds` outside
    /// any prior cooldown. Returns `true` when an alert should be surfaced.
    mutating func checkSilence(
        isRecording: Bool,
        maxLevel: Double,
        now: Date = Date()
    ) -> Bool {
        guard isRecording else {
            lastActivityAt = now
            return false
        }
        if maxLevel >= Self.voiceActivityRMS {
            lastActivityAt = now
            return false
        }
        guard let last = lastActivityAt else {
            lastActivityAt = now
            return false
        }
        guard now.timeIntervalSince(last) >= thresholdSeconds else {
            return false
        }
        if let alerted = lastAlertAt,
           now.timeIntervalSince(alerted) < cooldownSeconds {
            return false
        }
        lastAlertAt = now
        return true
    }
}

/// Identifies known desktop meeting apps and gates non-intrusive "start recording?" prompts.
enum MeetingAlertPolicy {
    static let holdSeconds: TimeInterval = 8
    static let snoozeSeconds: TimeInterval = 1200

    struct AudioProcessActivity: Equatable {
        let bundleID: String
        let isRunningInput: Bool
    }

    struct KnownApp: Equatable {
        let bundleID: String
        let displayNameZH: String
        let displayNameEN: String
    }

    static let knownApps: [KnownApp] = [
        .init(bundleID: "com.tencent.meeting", displayNameZH: "腾讯会议", displayNameEN: "Tencent Meeting"),
        .init(bundleID: "us.zoom.xos", displayNameZH: "Zoom", displayNameEN: "Zoom"),
        .init(bundleID: "com.bytedance.feishu", displayNameZH: "飞书", displayNameEN: "Feishu"),
        .init(bundleID: "com.electron.lark", displayNameZH: "Lark / 飞书", displayNameEN: "Lark"),
        .init(bundleID: "com.microsoft.teams2", displayNameZH: "Microsoft Teams", displayNameEN: "Microsoft Teams"),
        .init(bundleID: "com.microsoft.teams", displayNameZH: "Microsoft Teams", displayNameEN: "Microsoft Teams"),
        .init(bundleID: "com.alibaba.DingTalkMac", displayNameZH: "钉钉", displayNameEN: "DingTalk"),
        .init(bundleID: "com.cisco.webexmeetingsapp", displayNameZH: "Webex", displayNameEN: "Webex"),
    ]

    static func detectActiveMeetingApp(
        processes: [AudioProcessActivity],
        runningBundleIDs: [String],
        ownMicOnly: Bool,
        defaultInputRunning: Bool,
        isChinese: Bool
    ) -> String? {
        for proc in processes where proc.isRunningInput {
            let pidBundle = proc.bundleID
            for app in knownApps
            where pidBundle == app.bundleID || pidBundle.hasPrefix(app.bundleID + ".") {
                return isChinese ? app.displayNameZH : app.displayNameEN
            }
        }
        guard processes.isEmpty && !ownMicOnly && defaultInputRunning else { return nil }
        return matchApp(bundleIDs: runningBundleIDs, isChinese: isChinese)
    }

    static func matchApp(bundleIDs: [String], isChinese: Bool) -> String? {
        let set = Set(bundleIDs)
        for app in knownApps where set.contains(app.bundleID) {
            return isChinese ? app.displayNameZH : app.displayNameEN
        }
        return nil
    }
}

/// Automatically stops a live `.meeting` recording after an active meeting call ends
/// (either the meeting app closes or stops capturing audio) and channels stay quiet.
struct MeetingAutoStopTracker: Equatable {
    static let quietAfterCallEndedSeconds: TimeInterval = 45
    static let quietAfterAppExitSeconds: TimeInterval = 20
    /// Apps whose sole purpose is conferencing (exiting them while quiet strongly implies call end).
    static let dedicatedMeetingBundleIDs: Set<String> = [
        "com.tencent.meeting",
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.cisco.webexmeetingsapp",
    ]

    private(set) var trackedBundleIDs: Set<String> = []
    private(set) var sawRunningInput = false
    private(set) var quietSince: Date?

    mutating func reset() {
        trackedBundleIDs.removeAll()
        sawRunningInput = false
        quietSince = nil
    }

    mutating func update(
        enabled: Bool,
        isMeetingRecording: Bool,
        processes: [MeetingAlertPolicy.AudioProcessActivity],
        runningBundleIDs: [String],
        maxLevel: Double,
        now: Date = Date()
    ) -> Bool {
        guard enabled, isMeetingRecording else {
            quietSince = nil
            return false
        }
        let runningSet = Set(runningBundleIDs)
        var anyTrackedRunningInput = false
        for proc in processes where proc.isRunningInput {
            for known in MeetingAlertPolicy.knownApps
            where proc.bundleID == known.bundleID || proc.bundleID.hasPrefix(known.bundleID + ".") {
                trackedBundleIDs.insert(known.bundleID)
                sawRunningInput = true
                anyTrackedRunningInput = true
            }
        }
        if trackedBundleIDs.isEmpty, maxLevel >= SilenceMonitor.voiceActivityRMS {
            for known in MeetingAlertPolicy.knownApps
            where Self.dedicatedMeetingBundleIDs.contains(known.bundleID)
                && runningSet.contains(known.bundleID) {
                trackedBundleIDs.insert(known.bundleID)
            }
        }
        guard !trackedBundleIDs.isEmpty else {
            quietSince = nil
            return false
        }
        if anyTrackedRunningInput || maxLevel >= SilenceMonitor.voiceActivityRMS {
            quietSince = nil
            return false
        }
        let anyTrackedProcessOpen = !trackedBundleIDs.isDisjoint(with: runningSet)
        if anyTrackedProcessOpen && !sawRunningInput {
            return false
        }
        if quietSince == nil {
            quietSince = now
            return false
        }
        let threshold = anyTrackedProcessOpen
            ? Self.quietAfterCallEndedSeconds
            : Self.quietAfterAppExitSeconds
        guard let since = quietSince, now.timeIntervalSince(since) >= threshold else {
            return false
        }
        quietSince = nil
        return true
    }
}
