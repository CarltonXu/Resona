import SwiftUI

/// Live & archived Markdown Smart Minutes view with rich formatting,
/// tables, callouts, checklists, and visual Mermaid flowchart cards.
struct SmartMinutesView: View {
    let markdown: String
    var searchQuery: String = ""
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var intelligence: IntelligenceStore
    @EnvironmentObject var library: LibraryStore

    private var l: L10n { settings.l10n }

    @State private var timeline: SeenTimeline?
    @State private var timelineCount: Int
    @State private var scratchpadOpen = false
    @State private var scratchpadText = ""
    @State private var scratchpadLoadedKey = ""
    @State private var scratchpadSaveTask: Task<Void, Never>?
    @State private var isEditingMinutes = false
    @State private var minutesDraft = ""
    @State private var loadedMinutesEditKey = ""

    private var activeDirectory: URL? {
        if session.isActive && session.viewingLiveSession {
            return session.currentDirectory
        }
        if let rec = library.selectedRecording {
            return appState.store.directory(for: rec)
        }
        return nil
    }

    init(markdown: String, searchQuery: String = "") {
        self.markdown = markdown
        self.searchQuery = searchQuery
        _timeline = State(initialValue:
            MinutesTimelineCache.shared.timeline(for: markdown))
        _timelineCount = State(initialValue: markdown.utf8.count)
    }

    private func loadScratchpadIfNeeded() {
        scratchpadSaveTask?.cancel()
        scratchpadSaveTask = nil
        let key = activeDirectory?.path ?? ""
        guard key != scratchpadLoadedKey else { return }
        if !scratchpadLoadedKey.isEmpty {
            let prevURL = URL(fileURLWithPath: scratchpadLoadedKey)
            appState.store.saveScratchpad(scratchpadText, in: prevURL)
        }
        scratchpadLoadedKey = key
        if let dir = activeDirectory {
            scratchpadText = appState.store.loadScratchpad(in: dir)
            scratchpadOpen = !scratchpadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            scratchpadText = ""
            scratchpadOpen = false
        }
    }

    private func scheduleScratchpadSave() {
        guard let dir = activeDirectory else { return }
        let snapshot = scratchpadText
        scratchpadSaveTask?.cancel()
        scratchpadSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            appState.store.saveScratchpad(snapshot, in: dir)
        }
    }

    private func flushScratchpad() {
        scratchpadSaveTask?.cancel()
        scratchpadSaveTask = nil
        if let dir = activeDirectory {
            appState.store.saveScratchpad(scratchpadText, in: dir)
        }
    }

    private func commitMinutesEdit() {
        guard isEditingMinutes else { return }
        appState.saveEditedMinutes(minutesDraft)
        isEditingMinutes = false
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                let md = markdown
                if timeline == nil, activeDirectory != nil {
                    scratchpadCard
                }
                if timeline == nil,
                   md.contains(where: { !$0.isWhitespace }) {
                    HStack(spacing: 8) {
                        Spacer()
                        if isEditingMinutes {
                            Button {
                                minutesDraft = md
                                isEditingMinutes = false
                            } label: {
                                Text(l.t("action.cancel"))
                            }
                            .buttonStyle(SoftButtonStyle())
                            .controlSize(.small)

                            Button {
                                commitMinutesEdit()
                            } label: {
                                Label(l.t("action.save"), systemImage: "checkmark")
                            }
                            .buttonStyle(PrimaryPillButtonStyle())
                            .controlSize(.small)
                        } else {
                            Button {
                                minutesDraft = md
                                loadedMinutesEditKey = activeDirectory?.path ?? ""
                                isEditingMinutes = true
                            } label: {
                                Label(l.t("minutes.edit"), systemImage: "pencil")
                                    .font(Theme.TypeScale.toolbarAction)
                            }
                            .buttonStyle(SoftButtonStyle())
                            .controlSize(.small)
                            .disabled(intelligence.state(for: .minutes).isRunning)
                        }
                    }
                }
                // No trimmingCharacters here: it copies the whole
                // (possibly hundreds-of-KB) document per body eval.
                if let timeline, timelineCount == md.utf8.count {
                    SeenTimelineView(timeline: timeline, l: l)
                } else if isEditingMinutes {
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $minutesDraft)
                            .font(Theme.TypeScale.uiControlMono)
                            .frame(minHeight: 340)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .background(Theme.surface,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Theme.accentBorder, lineWidth: 1)
                            )
                        Text(l.t("minutes.editHint"))
                            .font(Theme.TypeScale.metaCaption)
                            .foregroundStyle(.secondary)
                    }
                } else if md.contains(where: { !$0.isWhitespace }) {
                    let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !q.isEmpty {
                        minutesSearchMatchesBanner(markdown: md, query: q)
                    }
                    RichMarkdownView(markdown: md)
                } else if library.isLoadingSelection {
                    // First load of a large record (所见 loads
                    // off-main): an honest spinner, not the
                    // "generate minutes" empty state flashing
                    // before the content lands.
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small)
                        Spacer()
                    }
                    .padding(.vertical, 48)
                } else {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Theme.accentTint)
                                .frame(width: 54, height: 54)
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(Theme.accent)
                        }
                        Text(intelligence.isConfigured
                             ? l.t("minutes.prompt")
                             : l.t("insight.notConfigured"))
                            .font(Theme.TypeScale.uiControl)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 360)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                }

                if let err = intelligence.state(for: .minutes).errorMessage {
                    Text(err)
                        .font(Theme.TypeScale.uiControl)
                        .foregroundStyle(Theme.recordRed)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        .onAppear { loadScratchpadIfNeeded() }
        .onDisappear {
            flushScratchpad()
            if isEditingMinutes {
                commitMinutesEdit()
            }
        }
        .onChange(of: activeDirectory?.path) {
            if isEditingMinutes {
                commitMinutesEdit()
            }
            loadScratchpadIfNeeded()
        }
        .onChange(of: markdown) {
            timeline = MinutesTimelineCache.shared
                .timeline(for: markdown)
            timelineCount = markdown.utf8.count
        }
    }

    private var scratchpadCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    scratchpadOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(Theme.accent)
                    Text(l.t("minutes.scratchpadTitle"))
                        .font(Theme.TypeScale.toolbarActionSemibold)
                        .foregroundStyle(.primary)
                    if !scratchpadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !scratchpadOpen {
                        Text(scratchpadText)
                            .font(Theme.TypeScale.toolbarActionRegular)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: scratchpadOpen ? "chevron.up" : "chevron.down")
                        .font(Theme.TypeScale.metaCaption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if scratchpadOpen {
                TextEditor(text: $scratchpadText)
                    .font(Theme.TypeScale.readingBody)
                    .frame(minHeight: 56, maxHeight: 110)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Theme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onChange(of: scratchpadText) {
                        scheduleScratchpadSave()
                    }
                Text(l.t("minutes.scratchpadHint"))
                    .font(Theme.TypeScale.metaCaption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.surface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

/// 所见 as a structured timeline instead of one giant Markdown
/// document: the LLM summary (when the user generated one) on
/// top, then one card per OCR entry, newest first, rendered
/// lazily so a 300-entry day costs only the visible cards in
/// the first frame. Card faces show a collapsed preview; the
/// full OCR text expands in place. Storage is untouched —
/// this parses the existing 画面文字 section of minutes.md.
private struct SeenTimelineView: View {
    let timeline: SeenTimeline
    let l: L10n
    @State private var expanded: Set<Int> = []

    var body: some View {
        if !timeline.summaryMarkdown.isEmpty {
            RichMarkdownView(markdown: timeline.summaryMarkdown)
            Divider().opacity(0.6).padding(.vertical, 2)
        }
        HStack(spacing: 6) {
            Image(systemName: "eye.fill")
                .font(Theme.TypeScale.uiControlSemibold)
                .foregroundStyle(Theme.accentSecondary)
            Text(headerText)
                .font(Theme.TypeScale.uiControlSemibold)
                .foregroundStyle(.secondary)
            Spacer()
        }
        ForEach(timeline.entries.reversed()) { entry in
            entryCard(entry)
        }
    }

    private var headerText: String {
        let latest = timeline.entries.last?.timestamp ?? ""
        if timeline.distinctSources > 1 {
            return l.tf("seen.timelineHeaderSources",
                        timeline.entries.count,
                        timeline.distinctSources, latest)
        }
        return l.tf("seen.timelineHeader",
                    timeline.entries.count, latest)
    }

    private func entryCard(_ entry: SeenTimelineEntry) -> some View {
        let isExpanded = expanded.contains(entry.id)
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                Text(entry.timeLabel)
                    .font(Theme.TypeScale.toolbarActionMono)
                    .foregroundStyle(Theme.accentSecondary)
                Circle()
                    .fill(Theme.accentSecondary.opacity(0.55))
                    .frame(width: 6, height: 6)
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 44)
            VStack(alignment: .leading, spacing: 6) {
                if !entry.source.isEmpty {
                    Text(entry.source)
                        .font(Theme.TypeScale.uiControlSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if isExpanded {
                    RichMarkdownView(
                        markdown: entry.text,
                        style: .compact()
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(entry.preview)
                        .font(Theme.TypeScale.readingBody)
                        .lineSpacing(3.5)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if entry.hasMore {
                    Button {
                        if isExpanded {
                            expanded.remove(entry.id)
                        } else {
                            expanded.insert(entry.id)
                        }
                    } label: {
                        Text(l.t(isExpanded
                                 ? "seen.collapse" : "seen.expand"))
                            .font(Theme.TypeScale.toolbarActionSemibold)
                            .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface,
                        in: RoundedRectangle(cornerRadius: 10,
                                             style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10,
                                 style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

private extension SmartMinutesView {
    @ViewBuilder
    func minutesSearchMatchesBanner(markdown: String, query: String) -> some View {
        let lower = query.lowercased()
        let lines = markdown
            .split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.lowercased().contains(lower) }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(lines.count) 条纪要匹配「\(query)」")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(Theme.accent)
                ForEach(Array(lines.prefix(8).enumerated()), id: \.offset) { _, line in
                    Text(highlightedAttributed(line, query: query))
                        .font(Theme.TypeScale.uiControl)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.accentTint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.accentBorder, lineWidth: 1))
        }
    }

    func highlightedAttributed(_ text: String, query: String) -> AttributedString {
        var attr = AttributedString(text)
        let lowerText = text.lowercased()
        let lowerQuery = query.lowercased()
        var searchStart = lowerText.startIndex
        while let range = lowerText.range(of: lowerQuery, range: searchStart..<lowerText.endIndex) {
            if let attrRange = Range(range, in: attr) {
                attr[attrRange].backgroundColor = Color.yellow.opacity(0.38)
                attr[attrRange].foregroundColor = .primary
            }
            searchStart = range.upperBound
        }
        return attr
    }
}
