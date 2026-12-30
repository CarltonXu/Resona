import SwiftUI

/// Settings IA v2 (design: Resona_设置页重组设计.md v2, approved
/// with search included): seven pages — General / Recording &
/// Transcription / Subtitles / AI / Connectors / Desktop Pet /
/// Privacy & Data. Only UI placement, names and signposts moved;
/// preference keys, Keychain items and behaviour are unchanged
/// (see docs/settings-ia-mapping.md, 93 inventoried items).
///
/// This file is the shell (sidebar + search + routing) plus the
/// small shared components every page uses. Page bodies live in
/// SettingsGeneral/Recording/Subtitle/AI/Connectors/Pet/Privacy;
/// the search index lives in SettingsSearch.swift.

/// Canonical page ids and legacy deep-link mapping.
/// Old ids keep working: capture/engine land on Recording,
/// about lands on General; connectors/overlay/ai/general are
/// unchanged; pet/privacy are new. Unknown ids fall back to
/// General instead of a blank page.
enum SettingsTab {
    static let pages = ["general", "recording", "overlay", "ai",
                        "connectors", "pet", "storage", "privacy"]

    static func canonical(_ raw: String) -> String {
        switch raw {
        case "capture", "engine": return "recording"
        case "about": return "general"
        case "general", "recording", "overlay", "ai",
             "connectors", "pet", "storage", "privacy":
            return raw
        default: return "general"
        }
    }

    static func titleKey(_ page: String) -> String {
        switch page {
        case "recording": return "settings.recording"
        case "overlay": return "settings.overlay"
        case "ai": return "settings.ai"
        case "connectors": return "settings.connectors"
        case "pet": return "settings.pet"
        case "storage": return "settings.storage"
        case "privacy": return "settings.privacy"
        default: return "settings.general"
        }
    }

    static func icon(_ page: String) -> String {
        switch page {
        case "recording": return "waveform"
        case "overlay": return "captions.bubble"
        case "ai": return "sparkles"
        case "connectors": return "puzzlepiece.extension"
        case "pet": return "pawprint"
        case "storage": return "externaldrive"
        case "privacy": return "lock.shield"
        default: return "gearshape"
        }
    }
}

/// One scroll-to request (search hit or signpost jump). The
/// nonce makes repeat jumps to the same row re-trigger.
struct SettingsScrollRequest: Equatable {
    let page: String
    let targetID: String
    let nonce: Int
}

/// Jump to a page, optionally to one inventoried item on it
/// (scroll + brief highlight). Item ids are the search-index /
/// mapping ids.
typealias SettingsNavigate = (_ page: String, _ itemID: String?) -> Void

/// Per-section privacy badge: where the data goes, stated
/// plainly instead of implying it from page placement
/// (design v2, question 3).
enum SettingsPrivacyKind {
    case local, network, conditional

    func label(_ l: L10n) -> String {
        switch self {
        case .local: return l.t("settings.privacyLocal")
        case .network: return l.t("settings.privacyNetwork")
        case .conditional: return l.t("settings.privacyConditional")
        }
    }

    var icon: String {
        switch self {
        case .local: return "lock.fill"
        case .network: return "arrow.up.forward.circle"
        case .conditional: return "arrow.triangle.branch"
        }
    }
}

/// Where an endpoint actually sends data, judged by the
/// configured URL rather than the provider name: a "custom"
/// (or hand-edited "none") endpoint on localhost stays
/// on-device, and an unconfigured service sends nothing.
enum SettingsEndpoint {
    static func isLocal(_ urlString: String) -> Bool {
        let trimmed = urlString
            .trimmingCharacters(in: .whitespaces)
        guard let host = URL(string: trimmed)?.host?
            .lowercased() else { return false }
        return host == "localhost" || host == "::1"
            || host == "0.0.0.0" || host.hasPrefix("127.")
    }

    static func kind(urlString: String,
                     configured: Bool) -> SettingsPrivacyKind {
        guard configured else { return .local }
        return isLocal(urlString) ? .local : .network
    }
}

extension AppSettings {
    /// Privacy kind of the configured LLM endpoint.
    var llmPrivacyKind: SettingsPrivacyKind {
        SettingsEndpoint.kind(urlString: translationBaseURL,
                              configured: translationConfigured)
    }

    /// External connectors that would actually answer a Scout
    /// search: enabled AND credentialed, mirroring the
    /// ConnectorDescriptors guards. The local history source
    /// is not external and is counted separately everywhere.
    var activeExternalConnectorCount: Int {
        var count = 0
        if notionEnabled, !notionToken.isEmpty { count += 1 }
        if feishuEnabled, !feishuAppID.isEmpty,
           !feishuAppSecret.isEmpty { count += 1 }
        if customConnectorEnabled,
           !customConnectorURL.isEmpty { count += 1 }
        return count
    }

    /// Whether any active external connector sends keywords
    /// off this Mac (a custom endpoint on localhost does not).
    var externalConnectorsSendOffDevice: Bool {
        if notionEnabled, !notionToken.isEmpty { return true }
        if feishuEnabled, !feishuAppID.isEmpty,
           !feishuAppSecret.isEmpty { return true }
        return customConnectorEnabled
            && !customConnectorURL.isEmpty
            && !SettingsEndpoint.isLocal(customConnectorURL)
    }
}

struct SettingsPrivacyBadge: View {
    let kind: SettingsPrivacyKind
    let l: L10n

    var body: some View {
        Label(kind.label(l), systemImage: kind.icon)
            .font(Theme.TypeScale.metaCaptionMedium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.subtleFill, in: Capsule())
    }
}

/// Grouped-form section header with optional privacy badge and
/// anchor. `fallbackHighlightIDs` are conditionally-present
/// items in this section: when a search/signpost jump targets
/// one that is not currently shown, the header highlights and
/// is the scroll target instead.
struct SettingsSectionHeader: View {
    let title: String
    var badge: SettingsPrivacyKind? = nil
    let l: L10n
    var anchorID: String? = nil
    var highlightID: String? = nil
    var fallbackHighlightIDs: [String] = []

    private var highlighted: Bool {
        guard let highlightID else { return false }
        return highlightID == anchorID
            || fallbackHighlightIDs.contains(highlightID)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(Theme.TypeScale.sectionTitle)
                .foregroundStyle(.secondary)
            if let badge {
                SettingsPrivacyBadge(kind: badge, l: l)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .background(
            highlighted ? Theme.accentTint : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .modifier(SettingsOptionalAnchor(anchorID: anchorID))
    }
}

/// `.id(optional)` would register an Optional identity that
/// `scrollTo(String)` never matches; apply the id only when
/// present.
struct SettingsOptionalAnchor: ViewModifier {
    let anchorID: String?
    func body(content: Content) -> some View {
        if let anchorID {
            content.id(anchorID)
        } else {
            content
        }
    }
}

extension View {
    /// Marks a settings row as a search/signpost target:
    /// scrollable by id, briefly highlighted after a jump.
    func settingsAnchor(_ id: String,
                        highlightID: String?) -> some View {
        self
            .padding(.horizontal, 4)
            .background(
                highlightID == id ? Theme.accentTint : Color.clear,
                in: RoundedRectangle(cornerRadius: 6,
                                     style: .continuous))
            .id(id)
    }
}

/// Read-only status + jump row (signpost). Never a second
/// switch: the real control stays on its feature page.
struct SettingsStatusJumpRow: View {
    let title: String
    let status: String
    var badge: SettingsPrivacyKind? = nil
    let l: L10n
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .foregroundStyle(.primary)
                if let badge {
                    SettingsPrivacyBadge(kind: badge, l: l)
                }
                Spacer()
                Text(status)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// In-page anchor strip for the two long pages (Recording,
/// Desktop Pet): one tap scrolls to a section header.
struct SettingsAnchorItem: Identifiable {
    let title: String
    let anchorID: String
    var id: String { anchorID }
}

struct SettingsAnchorBar: View {
    let items: [SettingsAnchorItem]
    let onTap: (String) -> Void

    var body: some View {
        WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(items) { item in
                Button {
                    onTap(item.anchorID)
                } label: {
                    Text(item.title)
                        .font(Theme.TypeScale.toolbarAction)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.subtleFill, in: Capsule())
                        .overlay(
                            Capsule().stroke(Theme.hairline, lineWidth: 1)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.window)
    }
}

/// Applies a pending scroll request to a page's form, both
/// when the page appears after a cross-page jump and when a
/// jump targets the already-visible page.
struct SettingsScrollModifier: ViewModifier {
    let proxy: ScrollViewProxy
    let request: SettingsScrollRequest?
    let page: String
    /// Called with the request nonce once the scroll has been
    /// dispatched, so the shell clears the request: revisiting
    /// the page later must not jump to the stale target again.
    let onConsumed: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { scroll() }
            .onChange(of: request) { scroll() }
    }

    private func scroll() {
        guard let request, request.page == page else { return }
        // Let the freshly switched page lay out first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            proxy.scrollTo(request.targetID, anchor: .center)
            onConsumed(request.nonce)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater: UpdateService
    @ObservedObject var setup: SetupStore

    @State private var searchQuery = ""
    @State private var searchFocused = false
    @State private var highlightID: String?
    @State private var scrollRequest: SettingsScrollRequest?
    @State private var jumpNonce = 0

    private var l: L10n { settings.l10n }
    private var page: String {
        SettingsTab.canonical(appState.settingsTab)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // User-resizable settings window with sensible min/default/max bounds.
        .frame(minWidth: 740, idealWidth: 880, maxWidth: .infinity,
               minHeight: 560, idealHeight: 680, maxHeight: .infinity)
        .background(SettingsWindowConfigurator().allowsHitTesting(false))
        .preferredColorScheme(colorScheme)
        .transaction { $0.animation = nil }
        .onAppear {
            // Normalise legacy deep links once, so the sidebar
            // selection and the shown page always agree.
            appState.settingsTab = page
        }
    }

    private var colorScheme: ColorScheme? {
        switch AppearanceMode(rawValue: settings.appearanceMode) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Clear a scroll request once its page has scrolled to
    /// it (nonce-checked so a newer jump is never eaten).
    private func consumeScroll(_ nonce: Int) {
        if scrollRequest?.nonce == nonce { scrollRequest = nil }
    }

    private func navigate(_ targetPage: String, _ itemID: String?) {
        let canonical = SettingsTab.canonical(targetPage)
        appState.settingsTab = canonical
        guard let itemID else { return }
        let entry = SettingsSearchIndex.entries
            .first { $0.id == itemID }
        jumpNonce += 1
        let nonce = jumpNonce
        highlightID = itemID
        scrollRequest = SettingsScrollRequest(
            page: canonical,
            targetID: entry?.scrollID ?? itemID,
            nonce: nonce)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if jumpNonce == nonce { highlightID = nil }
        }
    }

    // MARK: - Sidebar (search + seven pages / results)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(Theme.TypeScale.uiControl)
                SettingsNativeTextField(
                    text: $searchQuery,
                    prompt: l.t("settings.searchPlaceholder"),
                    isFocused: $searchFocused
                )
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(searchFocused ? Theme.accent : Color.primary.opacity(0.16),
                            lineWidth: searchFocused ? 1.5 : 1)
            )
            .padding(.bottom, 8)

            if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                ForEach(SettingsTab.pages, id: \.self) { tab in
                    pageRow(tab)
                }
                Spacer()
            } else {
                searchResults
            }
        }
        .padding(12)
        .frame(width: 242)
        .background(Theme.subtleFill)
    }

    private func pageRow(_ tab: String) -> some View {
        let selected = page == tab
        return Button {
            appState.settingsTab = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: SettingsTab.icon(tab))
                    .font(Theme.TypeScale.listRowRegular.weight(.medium))
                    .frame(width: 18, alignment: .center)
                Text(l.t(SettingsTab.titleKey(tab)))
                    .font(selected ? Theme.TypeScale.listTitleSemibold : Theme.TypeScale.listRowRegular)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? Theme.accent : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                selected ? Theme.accentTint : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private var searchResults: some View {
        let results = SettingsSearchIndex.matches(
            query: searchQuery, l: l,
            petName: appState.voice.petName)
        return Group {
            if results.isEmpty {
                Text(l.t("settings.searchNoResults"))
                    .font(Theme.TypeScale.uiControl)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(results) { entry in
                            Button {
                                searchQuery = ""
                                navigate(entry.page, entry.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(SettingsSearchIndex
                                        .displayTitle(
                                            entry, l: l,
                                            petName: appState.voice.petName))
                                        .font(Theme.TypeScale.uiControl)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text(l.t(SettingsTab
                                                .titleKey(entry.page))
                                         + " · "
                                         + SettingsSearchIndex
                                            .displaySection(
                                                entry, l: l,
                                                petName: appState.voice.petName))
                                        .font(Theme.TypeScale.metaCaption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Detail routing

    @ViewBuilder
    private var detail: some View {
        switch page {
        case "recording":
            SettingsRecordingPage(
                settings: settings, setup: setup,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        case "overlay":
            SettingsSubtitlePage(
                settings: settings,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll)
        case "ai":
            SettingsAIPage(
                settings: settings,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        case "connectors":
            SettingsConnectorsPage(
                settings: settings,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        case "pet":
            SettingsPetPage(
                settings: settings, setup: setup,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        case "storage":
            SettingsStoragePage(
                settings: settings,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        case "privacy":
            SettingsPrivacyPage(
                settings: settings,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        default:
            SettingsGeneralPage(
                settings: settings,
                updater: updater, setup: setup,
                highlightID: highlightID,
                scrollRequest: scrollRequest,
                onScrollConsumed: consumeScroll,
                navigate: navigate)
        }
    }
}

/// Configures the Settings NSWindow with transparent titlebar,
/// free edge/corner resizing, default initial size, and min/max bounds.
struct SettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ConfigView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ConfigView)?.applyWindowBounds()
    }

    private final class ConfigView: NSView {
        private var configuredWindowID: ObjectIdentifier?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowBounds()
        }

        func applyWindowBounds() {
            guard let window else { return }
            let minSize = NSSize(width: 740, height: 560)
            let defaultSize = NSSize(width: 880, height: 680)
            let maxSize = NSSize(width: 1200, height: 920)

            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.resizable) {
                window.styleMask.insert(.resizable)
            }
            window.contentMinSize = minSize
            window.contentMaxSize = maxSize
            window.minSize = minSize
            window.maxSize = maxSize

            let id = ObjectIdentifier(window)
            guard configuredWindowID != id else { return }
            configuredWindowID = id

            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                window.styleMask.insert(.resizable)
                window.minSize = minSize
                window.maxSize = maxSize
                window.contentMinSize = minSize
                window.contentMaxSize = maxSize
                let size = window.frame.size
                if size.width < minSize.width || size.height < minSize.height {
                    window.setContentSize(defaultSize)
                }
            }
        }
    }
}
