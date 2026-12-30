import SwiftUI

/// Toolbar update badge. Observes the update store directly so download
/// progress re-renders only this badge, not the whole main window
/// (blueprint §5.3 sample slice).
struct UpdateToolbarBadge: View {
    @ObservedObject var updater: UpdateService
    let l: L10n
    let onTap: () -> Void

    var body: some View {
        if let release = updater.availableRelease {
            Button(action: onTap) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(Theme.TypeScale.metaCaptionSemibold)
                    if case .downloading(_, let progress, _, _) = updater.state {
                        Text("\(Int(progress * 100))%")
                            .font(Theme.TypeScale.metaMono)
                    } else {
                        Text(l.tf("update.badge", release.tagName))
                            .font(Theme.TypeScale.metaCaptionSemibold)
                    }
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.accentTint, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
    }
}

/// User-facing text for an update failure; integrity failures are
/// explained in the UI language, other errors keep their message.
func updateFailureText(_ failure: UpdateFailure, _ l: L10n) -> String {
    switch failure {
    case .message(let msg):
        return msg
    case .integrityCheckFailed:
        return l.t("update.integrityFailed")
    }
}

struct UpdateSheetView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss
    @State private var restartBlocked = false

    private var l: L10n { settings.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let release = updater.availableRelease {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.accentGradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: "sparkles")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.tf("update.title", release.tagName))
                            .font(Theme.TypeScale.pageTitle)
                        Text(l.tf("update.currentToNew", UpdateService.currentVersion, release.version))
                            .font(Theme.TypeScale.toolbarActionMono)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let date = release.publishedAt {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Text(l.t("update.releaseNotes"))
                    .font(Theme.TypeScale.sectionTitle)

                ScrollView {
                    if release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(l.t("update.noNotes"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        RichMarkdownView(markdown: release.notes)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 160, maxHeight: 240)
                .background(Theme.subtleFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                updateFooter(release: release)
            } else if case .failed(let failure) = updater.state {
                VStack(alignment: .leading, spacing: 12) {
                    Label(updateFailureText(failure, l), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    HStack {
                        Spacer()
                        Button(l.t("update.cancel")) { dismiss() }
                            .buttonStyle(SoftButtonStyle())
                        Button(l.t("update.retry")) { appState.checkForUpdates(manual: true) }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 500)
    }

    @ViewBuilder
    private func updateFooter(release: AppReleaseInfo) -> some View {
        switch updater.state {
        case .downloading(_, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l.t("update.downloading"))
                        .font(Theme.TypeScale.uiControlMedium)
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(Theme.TypeScale.uiControlMono)
                        .foregroundStyle(Theme.accent)
                }
                ProgressView(value: progress)
                    .tint(Theme.accent)
                HStack {
                    Text(formatBytesPair(received: received, total: total))
                        .font(Theme.TypeScale.toolbarActionMono)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l.t("update.cancel")) {
                        updater.cancelDownload()
                    }
                    .buttonStyle(SoftButtonStyle())
                }
            }
        case .preparing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.t("update.preparing"))
                    .font(Theme.TypeScale.uiControlMedium)
                Spacer()
            }
        case .readyToRestart(let info, _, _, _):
            VStack(alignment: .leading, spacing: 10) {
                Label(l.tf("update.readyToRestart", info.tagName),
                      systemImage: "checkmark.circle.fill")
                    .font(Theme.TypeScale.uiControlMedium)
                    .foregroundStyle(.green)
                if restartBlocked && appState.hasWorkBlockingTermination {
                    Text(l.isChinese
                         ? "请等待录音、导入或数据处理完成后再重启。"
                         : "Wait for recording, importing, or data operations to finish before restarting.")
                        .foregroundStyle(.secondary)
                } else if updater.restartDidNotFinish {
                    Text(l.isChinese
                         ? "未能正常重启，更新未应用。请重试或打开安装包。"
                         : "Resona could not restart normally. The update was not applied. Try again or open the installer.")
                        .foregroundStyle(.secondary)
                    Button(l.t("update.openInstaller")) { updater.openDownloadedInstaller() }
                        .buttonStyle(SoftButtonStyle())
                }
                HStack {
                    Button(l.t("update.later")) {
                        dismiss()
                    }
                    .buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(l.t("update.restartNow")) {
                        restartBlocked = !appState.confirmUpdateRestart()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        case .downloaded:
            VStack(alignment: .leading, spacing: 10) {
                Label(l.t("update.downloaded"), systemImage: "checkmark.circle.fill")
                    .font(Theme.TypeScale.uiControlMedium)
                    .foregroundStyle(.green)
                HStack {
                    Button(l.t("update.openInstaller")) {
                        updater.openDownloadedInstaller()
                    }
                    .buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(l.t("update.installAndRestart")) {
                        updater.installDownloadedUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        case .installing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(l.t("update.installing"))
                    .font(Theme.TypeScale.uiControlMedium)
                Spacer()
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
                if let name = release.assetName, release.assetSize > 0 {
                    Text("\(name) · \(ByteCountFormatter.string(fromByteCount: release.assetSize, countStyle: .file))")
                        .font(Theme.TypeScale.toolbarActionRegular)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(l.t("update.skipVersion")) {
                        appState.skipAvailableUpdate()
                    }
                    .buttonStyle(SoftButtonStyle())

                    Button(l.t("update.openGitHub")) {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(SoftButtonStyle())

                    Spacer()

                    Button(l.t("update.downloadAndUpdate")) {
                        updater.downloadUpdate(release)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
        }
    }

    private func formatBytesPair(received: Int64, total: Int64) -> String {
        let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        if total > 0 {
            let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            return "\(got) / \(all)"
        }
        return got
    }
}
