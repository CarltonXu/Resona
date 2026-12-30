import AppKit
import CoreAudio
import Foundation

/// Lightweight, privacy-first detector that checks whether a known meeting app
/// process is actively capturing audio input (ignoring Resona's own wake-word mic)
/// while Resona is idle — surfacing a gentle "Start recording?" prompt, never auto-recording.
@MainActor
final class MeetingAlertMonitor {
    private var timer: Timer?
    private var activeSince: Date?
    private var snoozedUntil: Date = .distantPast
    private var lastAlertedApp: String?
    private var ownWakeMicActive: () -> Bool = { false }

    var onDetected: ((String) -> Void)?
    var onCleared: (() -> Void)?

    func start(
        isEnabled: @escaping () -> Bool,
        isIdle: @escaping () -> Bool,
        isChinese: @escaping () -> Bool,
        ownWakeMicActive: @escaping () -> Bool = { false }
    ) {
        stop()
        self.ownWakeMicActive = ownWakeMicActive
        timer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.evaluate(
                    enabled: isEnabled(),
                    idle: isIdle(),
                    isChinese: isChinese()
                )
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        activeSince = nil
    }

    func snooze() {
        snoozedUntil = Date().addingTimeInterval(MeetingAlertPolicy.snoozeSeconds)
        activeSince = nil
        lastAlertedApp = nil
        onCleared?()
    }

    private func evaluate(enabled: Bool, idle: Bool, isChinese: Bool) {
        let now = Date()
        guard enabled, idle, now >= snoozedUntil else {
            activeSince = nil
            if lastAlertedApp != nil {
                lastAlertedApp = nil
                onCleared?()
            }
            return
        }

        let runningIDs = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let processes = Self.activeAudioProcesses()
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.carlton.resona"
        let hasOtherInputProcess = processes.contains {
            $0.isRunningInput && !$0.bundleID.isEmpty && $0.bundleID != ownBundleID
        }
        let ownMicOnly = ownWakeMicActive() && !hasOtherInputProcess

        guard let matchedApp = MeetingAlertPolicy.detectActiveMeetingApp(
            processes: processes,
            runningBundleIDs: runningIDs,
            ownMicOnly: ownMicOnly,
            defaultInputRunning: Self.isDefaultInputRunning(),
            isChinese: isChinese
        ) else {
            activeSince = nil
            if lastAlertedApp != nil {
                lastAlertedApp = nil
                onCleared?()
            }
            return
        }

        if activeSince == nil {
            activeSince = now
            return
        }
        guard let since = activeSince,
              now.timeIntervalSince(since) >= MeetingAlertPolicy.holdSeconds
        else { return }

        if lastAlertedApp != matchedApp {
            lastAlertedApp = matchedApp
            onDetected?(matchedApp)
        }
    }

    /// Query CoreAudio process objects (macOS 14.4+) so we identify which app
    /// is genuinely running audio input rather than letting Resona's wake-word
    /// mic self-trigger alerts.
    static func activeAudioProcesses() -> [MeetingAlertPolicy.AudioProcessActivity] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids
        ) == noErr else {
            return []
        }
        var results: [MeetingAlertPolicy.AudioProcessActivity] = []
        results.reserveCapacity(ids.count)
        for id in ids where id != kAudioObjectUnknown {
            var bAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var bSize = UInt32(MemoryLayout<CFString?>.size)
            var cfBundle: Unmanaged<CFString>?
            guard AudioObjectGetPropertyData(id, &bAddr, 0, nil, &bSize, &cfBundle) == noErr,
                  let bundleID = cfBundle?.takeRetainedValue() as String?
            else { continue }

            var inRun: UInt32 = 0
            var rSize = UInt32(MemoryLayout<UInt32>.size)
            var iAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectGetPropertyData(id, &iAddr, 0, nil, &rSize, &inRun)
            results.append(.init(bundleID: bundleID, isRunningInput: inRun != 0))
        }
        return results
    }

    /// Check whether the default audio input (microphone) is actively running,
    /// avoiding false-positive meeting alerts when Lark/Feishu is open in the
    /// background while another app plays video/music through speakers.
    private static func isDefaultInputRunning() -> Bool {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return false
        }

        var isRunning: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &runAddr, 0, nil, &runSize, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }
}
