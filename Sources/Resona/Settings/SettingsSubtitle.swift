import SwiftUI

/// Subtitle overlay page: presentation layer.
struct SettingsSubtitlePage: View {
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void

    private var l: L10n { settings.l10n }

    var body: some View {
        SettingsPageCanvas(
            scrollRequest: scrollRequest,
            page: "overlay",
            onScrollConsumed: onScrollConsumed
        ) {
                SettingsPageHeader(
                    icon: "captions.bubble.fill",
                    tint: Theme.accentSecondary,
                    title: l.t("settings.overlay"),
                    subtitle: l.t("overlay.pageSubtitle"),
                    statusText: settings.showOverlay
                        ? l.t("settings.statusOn")
                        : l.t("settings.statusOff"),
                    statusColor: settings.showOverlay ? Theme.accent : .secondary
                )

                SettingsCard {
                    SettingsControlRow(title: l.t("settings.showOverlay")) {
                        Toggle("", isOn: $settings.showOverlay)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("overlay.showOverlay", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.showFloatingBar")) {
                        Toggle("", isOn: $settings.showFloatingBar)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("overlay.showFloatingBar", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.showOriginal")) {
                        Toggle("", isOn: $settings.showOriginal)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("overlay.showOriginal", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.showTranslation")) {
                        Toggle("", isOn: $settings.showTranslation)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("overlay.showTranslation", highlightID: highlightID)

                    SettingsRowDivider()

                    SettingsControlRow(title: l.t("settings.edgeSnap")) {
                        Toggle("", isOn: $settings.overlayEdgeSnap)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .settingsAnchor("overlay.edgeSnap", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.panel"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    sliderRow(
                        title: l.t("settings.fontSize"),
                        valueText: "\(Int(settings.subtitleFontSize))"
                    ) {
                        Slider(value: $settings.subtitleFontSize, in: 14...28, step: 1)
                    }
                    .settingsAnchor("overlay.fontSize", highlightID: highlightID)

                    SettingsRowDivider()

                    sliderRow(
                        title: l.t("settings.opacity"),
                        valueText: "\(Int(settings.overlayOpacity * 100))%"
                    ) {
                        Slider(value: $settings.overlayOpacity, in: 0.35...0.95, step: 0.01)
                    }
                    .settingsAnchor("overlay.opacity", highlightID: highlightID)

                    SettingsRowDivider()

                    sliderRow(
                        title: l.t("settings.overlayWidth"),
                        valueText: "\(Int(settings.overlayWidth))"
                    ) {
                        Slider(value: $settings.overlayWidth, in: 520...960, step: 10)
                    }
                    .settingsAnchor("overlay.width", highlightID: highlightID)

                    SettingsRowDivider()

                    sliderRow(
                        title: l.t("settings.overlayHeight"),
                        valueText: "\(Int(settings.overlayMaxHeight))"
                    ) {
                        Slider(value: $settings.overlayMaxHeight, in: 160...420, step: 10)
                    }
                    .settingsAnchor("overlay.height", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.style"),
                        badge: .local, l: l)
                }

                SettingsCard {
                    OverlayStylePreview(settings: settings)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .settingsAnchor("overlay.preview", highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.preview"),
                        badge: .local, l: l)
                }
            }
        }

    private func sliderRow<SliderView: View>(
        title: String,
        valueText: String,
        @ViewBuilder slider: () -> SliderView
    ) -> some View {
        HStack(spacing: 14) {
            Text(title)
                .font(Theme.TypeScale.listRowRegular)
                .frame(width: 152, alignment: .leading)
            slider()
            Text(valueText)
                .font(Theme.TypeScale.uiControlMono)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}
