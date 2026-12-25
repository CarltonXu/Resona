import SwiftUI

/// Subtitle overlay page: presentation layer, kept as its own
/// page unchanged (design v2, question 6) — burying font-size
/// tweaks inside the recording pipeline page helps nobody.
struct SettingsSubtitlePage: View {
    @ObservedObject var settings: AppSettings
    let highlightID: String?
    let scrollRequest: SettingsScrollRequest?
    let onScrollConsumed: (Int) -> Void

    private var l: L10n { settings.l10n }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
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
                }
                Section {
                    Toggle(l.t("settings.showOverlay"),
                           isOn: $settings.showOverlay)
                        .settingsAnchor("overlay.showOverlay",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.showFloatingBar"),
                           isOn: $settings.showFloatingBar)
                        .settingsAnchor("overlay.showFloatingBar",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.showOriginal"),
                           isOn: $settings.showOriginal)
                        .settingsAnchor("overlay.showOriginal",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.showTranslation"),
                           isOn: $settings.showTranslation)
                        .settingsAnchor("overlay.showTranslation",
                                        highlightID: highlightID)
                    Toggle(l.t("settings.edgeSnap"),
                           isOn: $settings.overlayEdgeSnap)
                        .settingsAnchor("overlay.edgeSnap",
                                        highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.panel"),
                        badge: .local, l: l)
                }
                Section {
                    HStack {
                        Text(l.t("settings.fontSize"))
                        Slider(value: $settings.subtitleFontSize,
                               in: 14...28, step: 1)
                        Text("\(Int(settings.subtitleFontSize))")
                            .monospacedDigit().frame(width: 28)
                    }
                    .settingsAnchor("overlay.fontSize",
                                    highlightID: highlightID)
                    HStack {
                        Text(l.t("settings.opacity"))
                        Slider(value: $settings.overlayOpacity,
                               in: 0.35...0.95, step: 0.01)
                        Text("\(Int(settings.overlayOpacity * 100))%")
                            .monospacedDigit().frame(width: 40)
                    }
                    .settingsAnchor("overlay.opacity",
                                    highlightID: highlightID)
                    HStack {
                        Text(l.t("settings.overlayWidth"))
                        Slider(value: $settings.overlayWidth,
                               in: 520...960, step: 10)
                        Text("\(Int(settings.overlayWidth))")
                            .monospacedDigit().frame(width: 36)
                    }
                    .settingsAnchor("overlay.width",
                                    highlightID: highlightID)
                    HStack {
                        Text(l.t("settings.overlayHeight"))
                        Slider(value: $settings.overlayMaxHeight,
                               in: 160...420, step: 10)
                        Text("\(Int(settings.overlayMaxHeight))")
                            .monospacedDigit().frame(width: 36)
                    }
                    .settingsAnchor("overlay.height",
                                    highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.style"),
                        badge: .local, l: l)
                }
                Section {
                    OverlayStylePreview(settings: settings)
                        .padding(.vertical, 4)
                        .settingsAnchor("overlay.preview",
                                        highlightID: highlightID)
                } header: {
                    SettingsSectionHeader(
                        title: l.t("settings.preview"),
                        badge: .local, l: l)
                }
            }
            .formStyle(.grouped)
            .modifier(SettingsScrollModifier(
                proxy: proxy, request: scrollRequest, page: "overlay",
                onConsumed: onScrollConsumed))
        }
    }
}
