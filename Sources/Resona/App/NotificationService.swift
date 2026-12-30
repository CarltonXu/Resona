import AppKit
import Foundation
import UserNotifications

/// Native macOS notification delivery (`UNUserNotificationCenter`) for backgrounded
/// meeting detection, silence warnings, crash recovery reports, and completed tasks.
/// Safe to construct inside CLI/test harnesses: skips `UNUserNotificationCenter` when
/// not running inside an `.app` bundle.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    private static let meetingCategoryID = "RESONA_MEETING_ALERT"
    private static let startRecordingActionID = "RESONA_START_RECORDING"

    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else { return nil }
        return UNUserNotificationCenter.current()
    }

    private var didConfigureDelegate = false
    private var didRequestAuth = false

    var onActivateMainWindow: (() -> Void)?
    var onOpenRecording: ((String) -> Void)?
    var onStartMeetingFromAlert: ((String) -> Void)?

    /// Register notification delegate & action categories immediately at app launch
    /// so user clicks are routed cleanly even before Resona posts a new alert.
    func configure(isChinese: Bool) {
        guard let center else { return }
        if !didConfigureDelegate {
            didConfigureDelegate = true
            center.delegate = self
        }
        let action = UNNotificationAction(
            identifier: Self.startRecordingActionID,
            title: isChinese ? "开始双轨记录" : "Start Recording",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.meetingCategoryID,
            actions: [action],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    private func ensureReady() async -> UNUserNotificationCenter? {
        guard let center else { return nil }
        if !didConfigureDelegate {
            didConfigureDelegate = true
            center.delegate = self
        }
        if !didRequestAuth {
            didRequestAuth = true
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        return center
    }

    func notifyMeetingDetected(appName: String, isChinese: Bool) {
        configure(isChinese: isChinese)
        let title = isChinese ? "检测到会议音频：\(appName)" : "Meeting Audio Detected: \(appName)"
        let body = isChinese
            ? "点击切回 Resona 并一键开始会议录制与实时转写。"
            : "Click to switch to Resona and start recording with live transcription."
        post(
            identifier: "resona.meeting.\(appName)",
            title: title,
            body: body,
            respectForeground: true,
            categoryID: Self.meetingCategoryID,
            userInfo: ["kind": "meeting", "appName": appName]
        )
    }

    func notifySilenceAlert(isChinese: Bool) {
        let title = isChinese ? "长时间静音提醒" : "Extended Silence Alert"
        let body = isChinese
            ? "当前录音已持续静音超过 5 分钟，请检查麦克风或会议是否已结束。"
            : "No audio detected for over 5 minutes. Check your microphone or stop recording."
        post(
            identifier: "resona.silence",
            title: title,
            body: body,
            respectForeground: true,
            userInfo: ["kind": "silence"]
        )
    }

    func notifyRecovery(count: Int, latestTitle: String, latestID: String? = nil, isChinese: Bool) {
        let title = isChinese
            ? "已恢复 \(count) 条异常中断的录音"
            : "Recovered \(count) Interrupted Recording(s)"
        let body = isChinese
            ? "已从本地安全检查点抢救「\(latestTitle)」等记录。"
            : "Restored audio checkpoints and transcript for \"\(latestTitle)\"."
        var info: [String: Any] = ["kind": "recovery"]
        if let latestID { info["recordingID"] = latestID }
        post(
            identifier: "resona.recovery",
            title: title,
            body: body,
            respectForeground: false,
            userInfo: info
        )
    }

    func notifyTaskCompleted(title: String, body: String, recordingID: String? = nil) {
        var info: [String: Any] = ["kind": "done"]
        if let recordingID { info["recordingID"] = recordingID }
        post(
            identifier: "resona.done.\(UUID().uuidString)",
            title: title,
            body: body,
            respectForeground: true,
            userInfo: info
        )
    }

    private func post(
        identifier: String,
        title: String,
        body: String,
        respectForeground: Bool,
        categoryID: String? = nil,
        userInfo: [String: Any] = [:]
    ) {
        if respectForeground && NSApp.isActive {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let center = await self.ensureReady() else { return }
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = userInfo
            if let categoryID {
                content.categoryIdentifier = categoryID
            }
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let kind = userInfo["kind"] as? String ?? ""
        let recordingID = userInfo["recordingID"] as? String ?? ""
        let appName = userInfo["appName"] as? String ?? ""

        Task { @MainActor [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.onActivateMainWindow?()
            if actionID == Self.startRecordingActionID || kind == "meeting" {
                if actionID == Self.startRecordingActionID {
                    self.onStartMeetingFromAlert?(appName)
                }
            } else if !recordingID.isEmpty {
                self.onOpenRecording?(recordingID)
            }
        }
        completionHandler()
    }
}
