import AppKit
import CoreAudio
import Foundation

/// Lightweight, privacy-first detector that checks whether a known meeting app
/// is running AND the Mac's default audio output is actively playing sound while
/// Resona is idle — surfacing a gentle "Start recording?" prompt, never auto-recording.
@MainActor
final class MeetingAlertMonitor {
    private var timer: Timer?
    private var activeSince: Date?
    private var snoozedUntil: Date = .distantPast
    private var lastAlertedApp: String?

    var onDetected: ((String) -> Void)?
    var onCleared: (() -> Void)?

    func start(
        isEnabled: @escaping () -> Bool,
        isIdle: @escaping () -> Bool,
        isChinese: @escaping () -> Bool
    ) {
        stop()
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
        guard let matchedApp = MeetingAlertPolicy.matchApp(bundleIDs: runningIDs, isChinese: isChinese),
              Self.isDefaultInputRunning()
        else {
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
