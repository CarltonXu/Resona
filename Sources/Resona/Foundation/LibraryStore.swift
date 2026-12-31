import AppKit
import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers

/// Library store (blueprint §2.3, §5.3 slice 3).
///
/// Sole owner of library state: recording list, filter/search,
/// selection and its loaded artifacts, storage/weekly/sprout
/// aggregates, rename/delete sheet state, and playback. Views observe
/// this store directly; `AppState` (composition root) only holds it,
/// calls `refresh()` when a session lands on disk, and reads the
/// selected snapshot when orchestrating intelligence. Pure logic
/// (search, grouping, Markdown) lives in `LibraryCore.swift`; file
/// IO stays in `RecordingStore` (shared with the session pipeline,
/// which writes recordings before the library ever sees them).
@MainActor
final class LibraryStore: ObservableObject {
    @Published var recordings: [Recording] = []
    @Published var filter: LibraryFilter = .all
    @Published var favoritesOnly: Bool = false {
        didSet { recomputeDerivedCounts() }
    }
    @Published var searchQuery: String = ""
    @Published private(set) var filterCounts: [LibraryFilter: Int] = [:]
    @Published var selectedRecordingID: String?
    @Published var selectedSegments: [Segment] = []
    @Published var selectedInsights: [Insight] = []
    @Published var selectedInsightIndex: Int = 0
    @Published var selectedQAs: [QAEntry] = []
    @Published var selectedMinutesMarkdown: String = ""
    @Published var selectedEmbeddings: [UUID: [Float]] = [:]
    @Published var storageBytes: Int64 = 0
    @Published var weeklyRecordingCount: Int = 0
    @Published var recentSprouts: [(recordingID: String, text: String, isTodo: Bool)] = []
    @Published var homeActionItems: [WorkspaceActionItem] = []
    @Published var homeCompletedActionItems: [WorkspaceActionItem] = []
    // Rename / delete confirmation state (no State wrapper available).
    @Published var renamingRecordingID: String?
    @Published var renameDraft: String = ""
    @Published var deletingRecording: Recording?
    /// Segment under the playback clock, mirrored from the controller
    /// so transcript rows observing the library highlight in sync.
    @Published var activePlaybackSegmentID: UUID?
    /// True while the selected recording's artifacts load off-main.
    @Published private(set) var isLoadingSelection = false
    @Published private(set) var isExporting = false

    let playback = PlaybackController()

    /// Composition-root hooks: selection changed (clear intelligence
    /// error state / leave live view), and export failures surface in
    /// the app's existing error banner.
    var onSelectionChanged: (() -> Void)?
    var onError: ((String) -> Void)?
    var onRecordingDeleted: ((String) -> Void)?
    var canDeleteRecording: ((Recording) -> Bool)?

    private let store: RecordingStore
    private let settings: AppSettings
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var actionItemsGeneration = 0
    private var indexTask: Task<Void, Never>?
    /// Normalized title + transcript per recording id, for search.
    /// Rebuilt off-main on every refresh — the invalidation point.
    private var searchIndex: [String: LibrarySearch.IndexEntry] = [:]
    /// History-connector index (title + summary + minutes + transcript),
    /// rebuilt in the same off-main pass as the search index. The
    /// history connector queries this in-memory index — it used to
    /// re-read every recording folder from disk per query (P1-6/7).
    private var historyIndex: [String: HistoryIndexEntry] = [:]

    struct HistoryIndexEntry {
        let title: String
        let entry: LibrarySearch.IndexEntry
        /// Original-case text the snippet is cut from.
        let snippetSource: String
    }
    private var cancellables: Set<AnyCancellable> = []
    /// Invalidates in-flight selection loads when the user moves on.
    private var selectionGeneration = 0
    /// Recording whose artifacts finished loading. Guards against
    /// same-id re-selection (SwiftUI List re-setting its selection
    /// binding on every body evaluation) clearing the loaded
    /// minutes/segments and invalidating the in-flight load —
    /// that loop left every recording's minutes blank and made
    /// regenerate run against zero segments.
    private var loadedRecordingID: String?
    private var writebackDuringLoad: Set<String> = []
    /// In-memory artifacts of recently viewed recordings (LRU,
    /// capped): switching back applies synchronously — no
    /// cleared-then-loaded flash of the detail pane/buttons.
    private struct CachedArtifacts {
        var segments: [Segment]
        var insights: [Insight]
        var qas: [QAEntry]
        var minutes: String
        var embeddings: [UUID: [Float]]
    }
    private var artifactCache: [String: CachedArtifacts] = [:]
    private var artifactCacheOrder: [String] = []
    private func cacheArtifacts(for id: String) {
        artifactCache[id] = CachedArtifacts(
            segments: selectedSegments, insights: selectedInsights,
            qas: selectedQAs, minutes: selectedMinutesMarkdown,
            embeddings: selectedEmbeddings)
        artifactCacheOrder.removeAll { $0 == id }
        artifactCacheOrder.append(id)
        while artifactCacheOrder.count > 8 {
            artifactCache.removeValue(
                forKey: artifactCacheOrder.removeFirst())
        }
    }
    private func syncCachedArtifacts(for id: String) {
        guard artifactCache[id] != nil else { return }
        cacheArtifacts(for: id)
    }

    init(store: RecordingStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        playback.$activeSegmentID
            .receive(on: RunLoop.main)
            .assign(to: &$activePlaybackSegmentID)
    }

    // MARK: - Derived

    var filteredRecordings: [Recording] {
        let terms = LibrarySearch.terms(from: searchQuery)
        // Pure-punctuation query: no terms, but not a blank search —
        // fall back to whole-query substring (pre-slice behavior).
        let rawQuery = searchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return recordings.filter { recording in
            if favoritesOnly && !recording.isFavorite { return false }
            guard filter.matches(recording.kind) else { return false }
            guard !rawQuery.isEmpty else { return true }
            let index = searchIndex[recording.id]
                ?? LibrarySearch.IndexEntry(text: LibrarySearch.normalize(recording.title))
            if terms.isEmpty { return index.text.contains(rawQuery) }
            return LibrarySearch.matches(index: index, terms: terms)
        }
    }

    private func recomputeDerivedCounts() {
        var counts: [LibraryFilter: Int] = [:]
        for f in LibraryFilter.allCases { counts[f] = 0 }
        for rec in recordings where !favoritesOnly || rec.isFavorite {
            for f in LibraryFilter.allCases where f.matches(rec.kind) {
                counts[f, default: 0] += 1
            }
        }
        filterCounts = counts
    }

    func count(for filter: LibraryFilter) -> Int {
        filterCounts[filter] ?? 0
    }

    var selectedRecording: Recording? {
        recordings.first { $0.id == selectedRecordingID }
    }

    var selectedInsight: Insight? {
        guard selectedInsightIndex >= 0, selectedInsightIndex < selectedInsights.count else {
            return selectedInsights.first
        }
        return selectedInsights[selectedInsightIndex]
    }

    var storageLabel: String {
        settings.l10n.tf("library.storage", RecordingStore.formatBytes(storageBytes))
    }

    func recording(id: String) -> Recording? {
        recordings.first { $0.id == id }
    }

    /// Snapshot handed to exporters / intelligence: the recording plus
    /// everything loaded from its folder. Exporters never touch the
    /// store or the selection.
    func snapshot(for recording: Recording) -> RecordingSnapshot {
        let directory = store.directory(for: recording)
        // Prefer the loaded selection (it may carry just-applied
        // speaker tags / translations) over a fresh disk read.
        let isSelected = recording.id == selectedRecordingID
            && !isLoadingSelection
        return RecordingSnapshot(
            recording: recording,
            directory: directory,
            segments: isSelected ? selectedSegments : store.loadSegments(in: directory),
            insight: isSelected ? selectedInsight : store.loadInsight(in: directory),
            minutesMarkdown: isSelected ? selectedMinutesMarkdown : store.loadMinutesMarkdown(in: directory),
            scratchpad: store.loadScratchpad(in: directory),
            qas: isSelected ? selectedQAs : store.loadQAs(in: directory),
            screenTexts: store.loadScreenTexts(in: directory),
            isChinese: settings.l10n.isChinese
        )
    }

    // MARK: - Refresh / selection

    func refresh() {
        refreshGeneration += 1
        let generation = refreshGeneration
        let store = self.store
        let screenTextToLLM = settings.screenTextToLLMEnabled
        refreshTask?.cancel()
        indexTask?.cancel()
        refreshTask = Task { [weak self] in
            let listed = await Task.detached(priority: .userInitiated) {
                store.list()
            }.value
            guard !Task.isCancelled, let self, self.refreshGeneration == generation else { return }
            self.recordings = listed
            if let selectedRecordingID = self.selectedRecordingID,
               !listed.contains(where: { $0.id == selectedRecordingID }) {
                self.selectedRecordingID = nil
                self.selectedSegments = []
                self.selectedInsights = []
                self.selectedInsightIndex = 0
                self.selectedQAs = []
                self.selectedMinutesMarkdown = ""
                self.selectedEmbeddings = [:]
                self.loadedRecordingID = nil
                self.isLoadingSelection = false
            }
            self.weeklyRecordingCount = LibraryGrouping.weeklyCount(
                listed, now: Date(), calendar: .current)
            self.recomputeDerivedCounts()

            self.indexTask = Task { [weak self] in
                let (bytes, index, history, sprouts, actionItems, completedItems) = await Task.detached(priority: .utility) {
                    var built: [String: LibrarySearch.IndexEntry] = [:]
                    var builtHistory: [String: HistoryIndexEntry] = [:]
                    var collectedSprouts: [(recordingID: String, text: String, isTodo: Bool)] = []
                    var actionSources: [(id: String, title: String, minutesMarkdown: String, insightTodos: [String])] = []
                    for recording in listed {
                        if Task.isCancelled { break }
                        let directory = store.directory(for: recording)
                        let loadedSegments = store.loadSegments(in: directory)
                        let segmentTexts = loadedSegments.map(\.text)
                        let speakerNames = Array(Set(loadedSegments.compactMap { $0.speakerName })).filter { !$0.isEmpty }
                        let minutes = store.loadMinutesMarkdown(in: directory)
                        let loadedInsight = store.loadInsight(in: directory)
                        if recording.kind != .screenWatch {
                            actionSources.append((
                                id: recording.id,
                                title: recording.title,
                                minutesMarkdown: minutes,
                                insightTodos: loadedInsight?.todos ?? []
                            ))
                        }
                        var extraParts: [String] = []
                        if let sum = recording.summary, !sum.isEmpty { extraParts.append(sum) }
                        if !speakerNames.isEmpty { extraParts.append(speakerNames.joined(separator: " ")) }
                        if !minutes.isEmpty { extraParts.append(minutes) }
                        if let ins = loadedInsight {
                            extraParts.append(ins.summary)
                            extraParts.append(contentsOf: ins.todos)
                            extraParts.append(contentsOf: ins.ideas)
                        }
                        if recording.kind == .screenWatch {
                            let screenTexts = store.loadScreenTexts(in: directory)
                            extraParts.append(contentsOf: screenTexts.map(\.text))
                        }
                        built[recording.id] = LibrarySearch.IndexEntry(
                            title: recording.title,
                            segmentTexts: segmentTexts,
                            extraText: extraParts.joined(separator: " "))
                        let transcriptText = segmentTexts.joined(separator: " ")
                        let historyMinutes = recording.kind == .screenWatch
                            ? ""
                            : screenTextToLLM
                                ? minutes
                                : MinutesSourceComposer.strippingManaged(
                                    from: minutes)
                        let historyText = "\(recording.title)\n\(recording.summary ?? "")\n\(historyMinutes)\n\(transcriptText)"
                        builtHistory[recording.id] = HistoryIndexEntry(
                            title: recording.title,
                            entry: LibrarySearch.IndexEntry(
                                text: LibrarySearch.normalize(historyText)),
                            snippetSource: !historyMinutes.isEmpty
                                ? historyMinutes
                                : (!(recording.summary ?? "").isEmpty
                                    ? recording.summary! : transcriptText))
                        if collectedSprouts.count < 4, let insight = loadedInsight {
                            for todo in insight.todos where collectedSprouts.count < 4 {
                                collectedSprouts.append((recording.id, todo, true))
                            }
                            for idea in insight.ideas where collectedSprouts.count < 4 {
                                collectedSprouts.append((recording.id, idea, false))
                            }
                        }
                    }
                    let extractedItems = ActionItemsExtractor.extract(from: actionSources)
                    let completedItems = ActionItemsExtractor.extractCompleted(from: actionSources)
                    return (store.totalBytes(), built, builtHistory, sprouts: collectedSprouts, actionItems: extractedItems, completedItems: completedItems)
                }.value
                guard !Task.isCancelled, let self, self.refreshGeneration == generation else { return }
                self.actionItemsGeneration += 1
                self.storageBytes = bytes
                self.searchIndex = index
                self.historyIndex = history
                self.recentSprouts = sprouts
                self.homeActionItems = actionItems
                self.homeCompletedActionItems = completedItems
            }
        }
    }

    func select(id: String?) {
        // Same-id re-selection is a no-op once loading/loaded:
        // the List selection binding re-fires on body updates,
        // and clearing here would wipe the artifacts it just
        // loaded (blank minutes) in a self-sustaining loop.
        if id == selectedRecordingID,
           isLoadingSelection || loadedRecordingID == id {
            return
        }
        onSelectionChanged?()
        selectionGeneration += 1
        let generation = selectionGeneration
        selectedRecordingID = id
        loadedRecordingID = nil
        writebackDuringLoad = []
        guard let recording = recordings.first(where: { $0.id == id }) else {
            selectedSegments = []
            selectedInsights = []
            selectedInsightIndex = 0
            selectedQAs = []
            selectedMinutesMarkdown = ""
            selectedEmbeddings = [:]
            playback.load(directory: nil, segments: [])
            isLoadingSelection = false
            return
        }
        let directory = store.directory(for: recording)
        // Cached: apply in the same beat as the click — the
        // detail pane swaps content directly, buttons never
        // vanish and reappear (the pre-async presentation).
        if let cached = artifactCache[recording.id] {
            selectedSegments = cached.segments
            selectedInsights = cached.insights
            selectedInsightIndex = 0
            selectedQAs = cached.qas
            selectedMinutesMarkdown = cached.minutes
            selectedEmbeddings = cached.embeddings
            isLoadingSelection = false
            loadedRecordingID = recording.id
            playback.load(directory: directory,
                          segments: selectedSegments)
            return
        }
        // Small recording: synchronous fast path (a few file
        // reads, well under a frame budget at this size) —
        // same instant swap as before the async load existed.
        let artifactBytes = ["segments.json", "minutes.md",
                             "insights.json", "qa.json"].reduce(0) {
            $0 + ((try? FileManager.default.attributesOfItem(
                atPath: directory.appendingPathComponent($1).path))?[.size]
                as? Int ?? 0)
        }
        // A daily 所见 record never takes the synchronous path,
        // whatever its size: minutes.md is the day's OCR stream
        // (record and composed section both keep 300 entries), and reading + decoding it
        // in the click beat is what made summoning the main
        // window feel slow (Carlton, 2026-12-25). It loads
        // off-main below, timeline pre-parsed, and swaps in one
        // beat; revisits hit the artifact cache above.
        if artifactBytes < 768 * 1024,
           recording.kind != .screenWatch {
            selectedSegments = store.loadSegments(in: directory)
            selectedInsights = store.loadInsights(in: directory)
            selectedInsightIndex = 0
            selectedQAs = store.loadQAs(in: directory)
            selectedMinutesMarkdown = Self.recomposedMinutes(
                store: store, directory: directory,
                source: recording.sourceContext,
                isChinese: settings.l10n.isChinese)
            selectedEmbeddings = RecordingStore.loadVoiceprintEmbeddings(in: directory)
            isLoadingSelection = false
            loadedRecordingID = recording.id
            cacheArtifacts(for: recording.id)
            playback.load(directory: directory,
                          segments: selectedSegments)
            return
        }
        // Large recording: keep the previous detail on screen
        // (no cleared flash, buttons stay put) until the load
        // lands and swaps in one beat. Actions that would use
        // the stale artifacts are guarded by isLoadingSelection.
        // Load artifacts off-main: a daily 所见 record's minutes
        // alone can be hundreds of KB, and selection used to read
        // segments/insights/QA/minutes + probe audio synchronously
        // on the main thread, freezing the click that selected it.
        isLoadingSelection = true
        let store = self.store
        let source = recording.sourceContext
        let isChinese = settings.l10n.isChinese
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                let minutes = Self.recomposedMinutes(
                    store: store, directory: directory,
                    source: source, isChinese: isChinese)
                // Pre-parse the 所见 timeline off-main so the
                // swap frame only builds the visible cards.
                _ = MinutesTimelineCache.shared.timeline(for: minutes)
                return (
                    segments: store.loadSegments(in: directory),
                    insights: store.loadInsights(in: directory),
                    qas: store.loadQAs(in: directory),
                    minutes: minutes,
                    embeddings: RecordingStore.loadVoiceprintEmbeddings(in: directory)
                )
            }.value
            guard let self,
                  self.selectionGeneration == generation,
                  self.selectedRecordingID == recording.id
            else { return }
            // The pane still shows the previous recording (kept
            // to avoid the cleared flash): swap wholesale.
            // Live write-backs for THIS recording during the
            // load are newer than the disk snapshot and win.
            if !self.writebackDuringLoad.contains("segments") {
                self.selectedSegments = loaded.segments
            }
            if !self.writebackDuringLoad.contains("insights") {
                self.selectedInsights = loaded.insights
                self.selectedInsightIndex = 0
            }
            if !self.writebackDuringLoad.contains("qas") {
                self.selectedQAs = loaded.qas
            }
            if !self.writebackDuringLoad.contains("minutes") {
                self.selectedMinutesMarkdown = loaded.minutes
            }
            self.selectedEmbeddings = loaded.embeddings
            self.writebackDuringLoad = []
            self.isLoadingSelection = false
            self.loadedRecordingID = recording.id
            self.cacheArtifacts(for: recording.id)
            self.playback.load(
                directory: directory, segments: self.selectedSegments)
        }
    }

    /// Minutes for display, backfilled from screen-text.json:
    /// records composed before the 300-entry section cap carry
    /// only the latest 60 OCR entries in minutes.md while the
    /// entry file holds the full day. Recomposing the managed
    /// section from the entry file (LLM body preserved by the
    /// composer's strip/re-apply) makes the timeline show all
    /// 300 without a storage migration. No entry file (the
    /// common case) returns minutes.md untouched.
    nonisolated static func recomposedMinutes(
        store: RecordingStore, directory: URL,
        source: AttachedWindowContext?, isChinese: Bool) -> String {
        let minutes = store.loadMinutesMarkdown(in: directory)
        let entries = store.loadScreenTexts(in: directory)
        guard !entries.isEmpty else { return minutes }
        return MinutesSourceComposer.applying(
            source: source, screenTexts: entries, to: minutes,
            isChinese: isChinese)
    }

    // MARK: - Intelligence write-backs (artifacts for the selection)
    //
    // The intelligence layer owns generation; the library owns the
    // loaded artifacts. Each apply is selection-guarded so a late
    // completion cannot paint over a recording the user moved to.

    func applyInsights(_ insights: [Insight], for recordingID: String) {
        guard selectedRecordingID == recordingID else { return }
        if isLoadingSelection { writebackDuringLoad.insert("insights") }
        selectedInsights = insights
        selectedInsightIndex = 0
        syncCachedArtifacts(for: recordingID)
    }

    func applyQAs(_ entries: [QAEntry], for recordingID: String) {
        guard selectedRecordingID == recordingID else { return }
        if isLoadingSelection { writebackDuringLoad.insert("qas") }
        selectedQAs = entries
        syncCachedArtifacts(for: recordingID)
    }

    func applyMinutes(_ markdown: String, for recordingID: String) {
        guard selectedRecordingID == recordingID else { return }
        if isLoadingSelection { writebackDuringLoad.insert("minutes") }
        selectedMinutesMarkdown = markdown
        syncCachedArtifacts(for: recordingID)
    }

    /// Mutate the selected segments in place (speaker tagging, batch
    /// translation). Returns false when the selection moved on.
    @discardableResult
    func updateSelectedSegments(
        for recordingID: String,
        _ mutate: (inout [Segment]) -> Void
    ) -> Bool {
        guard selectedRecordingID == recordingID else { return false }
        if isLoadingSelection { writebackDuringLoad.insert("segments") }
        mutate(&selectedSegments)
        playback.updateSegments(selectedSegments)
        syncCachedArtifacts(for: recordingID)
        return true
    }

    func reloadSelectedPlayback() {
        guard let recording = selectedRecording else { return }
        let directory = store.directory(for: recording)
        selectedEmbeddings = RecordingStore.loadVoiceprintEmbeddings(in: directory)
        syncCachedArtifacts(for: recording.id)
        playback.load(directory: directory, segments: selectedSegments)
    }

    func reloadSelectedEmbeddings() {
        guard let recording = selectedRecording else { return }
        selectedEmbeddings = RecordingStore.loadVoiceprintEmbeddings(
            in: store.directory(for: recording))
        syncCachedArtifacts(for: recording.id)
    }

    // MARK: - History connector index query

    /// Bounded in-memory history search for the connector layer:
    /// scans the prebuilt index (never the disk), scores by matched
    /// term count, returns at most `limit` hits. Before the first
    /// index build lands this simply returns no hits.
    func historyHits(
        query: String,
        excludeRecordingID: String?,
        limit: Int
    ) -> [(title: String, snippet: String)] {
        let terms = LibrarySearch.terms(from: query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        var scored: [(score: Int, title: String, snippet: String)] = []
        for (id, item) in historyIndex where id != excludeRecordingID {
            let score = LibrarySearch.matchCount(index: item.entry, terms: terms)
            guard score > 0 else { continue }
            scored.append((
                score, item.title,
                LibrarySearch.snippet(from: item.snippetSource, terms: terms)))
        }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { (title: $0.title, snippet: $0.snippet) }
    }

    func searchSnippet(for recordingID: String) -> String? {
        let terms = LibrarySearch.terms(from: searchQuery)
        guard !terms.isEmpty, let item = historyIndex[recordingID] else { return nil }
        guard LibrarySearch.matchCount(index: item.entry, terms: terms) > 0 else { return nil }
        let snip = LibrarySearch.snippet(from: item.snippetSource, terms: terms, maxLength: 90)
        return snip.isEmpty ? nil : snip
    }

    // MARK: - Manage

    func beginRename(_ recording: Recording) {
        renamingRecordingID = recording.id
        renameDraft = recording.title
    }

    /// Incrementally insert or update a single recording in memory and in the
    /// search/history indexes, avoiding a full-disk scan of every folder.
    func upsertRecord(
        _ recording: Recording,
        segments: [Segment]? = nil,
        minutes: String? = nil,
        insight: Insight? = nil
    ) {
        if let idx = recordings.firstIndex(where: { $0.id == recording.id }) {
            recordings[idx] = recording
        } else {
            recordings.append(recording)
            recordings.sort { $0.startedAt > $1.startedAt }
        }
        weeklyRecordingCount = LibraryGrouping.weeklyCount(
            recordings, now: Date(), calendar: .current)
        recomputeDerivedCounts()

        let directory = store.directory(for: recording)
        let resolvedSegments = segments ?? (
            recording.id == selectedRecordingID && !isLoadingSelection
                ? selectedSegments : store.loadSegments(in: directory)
        )
        let segmentTexts = resolvedSegments.map(\.text)
        let speakerNames = Array(Set(resolvedSegments.compactMap { $0.speakerName })).filter { !$0.isEmpty }

        let resolvedMinutes = minutes ?? (
            recording.id == selectedRecordingID && !isLoadingSelection
                ? selectedMinutesMarkdown : store.loadMinutesMarkdown(in: directory)
        )
        let resolvedInsight = insight ?? (
            recording.id == selectedRecordingID && !isLoadingSelection
                ? selectedInsight : store.loadInsight(in: directory)
        )
        var extraParts: [String] = []
        if let sum = recording.summary, !sum.isEmpty { extraParts.append(sum) }
        if !speakerNames.isEmpty { extraParts.append(speakerNames.joined(separator: " ")) }
        if !resolvedMinutes.isEmpty { extraParts.append(resolvedMinutes) }
        if let ins = resolvedInsight {
            extraParts.append(ins.summary)
            extraParts.append(contentsOf: ins.todos)
            extraParts.append(contentsOf: ins.ideas)
        }
        searchIndex[recording.id] = LibrarySearch.IndexEntry(
            title: recording.title,
            segmentTexts: segmentTexts,
            extraText: extraParts.joined(separator: " ")
        )
        let transcriptText = segmentTexts.joined(separator: " ")
        let historyMinutes = recording.kind == .screenWatch
            ? ""
            : settings.screenTextToLLMEnabled
                ? resolvedMinutes
                : MinutesSourceComposer.strippingManaged(from: resolvedMinutes)
        let historyText = "\(recording.title)\n\(recording.summary ?? "")\n\(historyMinutes)\n\(transcriptText)"
        historyIndex[recording.id] = HistoryIndexEntry(
            title: recording.title,
            entry: LibrarySearch.IndexEntry(text: LibrarySearch.normalize(historyText)),
            snippetSource: !historyMinutes.isEmpty
                ? historyMinutes
                : (!(recording.summary ?? "").isEmpty ? recording.summary! : transcriptText)
        )

        if let insight {
            var updatedSprouts = recentSprouts.filter { $0.recordingID != recording.id }
            var fresh: [(recordingID: String, text: String, isTodo: Bool)] = []
            for todo in insight.todos where fresh.count < 4 {
                fresh.append((recording.id, todo, true))
            }
            for idea in insight.ideas where fresh.count < 4 {
                fresh.append((recording.id, idea, false))
            }
            updatedSprouts = Array((fresh + updatedSprouts).prefix(4))
            recentSprouts = updatedSprouts
        }
    }

    /// Incrementally remove one recording from memory and indexes without rescanning disk.
    func removeRecord(id: String) {
        recordings.removeAll { $0.id == id }
        searchIndex.removeValue(forKey: id)
        historyIndex.removeValue(forKey: id)
        recentSprouts.removeAll { $0.recordingID == id }
        weeklyRecordingCount = LibraryGrouping.weeklyCount(
            recordings, now: Date(), calendar: .current)
        recomputeDerivedCounts()
        if selectedRecordingID == id {
            playback.load(directory: nil, segments: [])
            selectedRecordingID = nil
            selectedSegments = []
            selectedInsights = []
            selectedInsightIndex = 0
            selectedQAs = []
            selectedMinutesMarkdown = ""
            loadedRecordingID = nil
            isLoadingSelection = false
        }
    }

    func commitRename() {
        guard let id = renamingRecordingID,
              var recording = recordings.first(where: { $0.id == id })
        else { renamingRecordingID = nil; return }
        let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            recording.title = title
            let directory = store.directory(for: recording)
            try? store.saveMetadataOnly(recording: recording, in: directory)
            upsertRecord(recording)
        }
        renamingRecordingID = nil
    }

    func updateRecordingDetails(_ recording: Recording, title: String? = nil, summary: String? = nil) {
        guard var updated = recordings.first(where: { $0.id == recording.id }) else { return }
        var changed = false
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != updated.title {
                updated.title = trimmed
                changed = true
            }
        }
        if let summary {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized: String? = trimmed.isEmpty ? nil : trimmed
            if normalized != updated.summary {
                updated.summary = normalized
                changed = true
            }
        }
        guard changed else { return }
        let directory = store.directory(for: updated)
        try? store.saveMetadataOnly(recording: updated, in: directory)
        upsertRecord(updated)
    }

    func resetForDirectorySwitch() {
        indexTask?.cancel()
        artifactCache.removeAll()
        artifactCacheOrder.removeAll()
        playback.load(directory: nil, segments: [])
        selectedRecordingID = nil
        selectedSegments = []
        selectedInsights = []
        selectedInsightIndex = 0
        selectedQAs = []
        selectedMinutesMarkdown = ""
        selectedEmbeddings = [:]
        loadedRecordingID = nil
        isLoadingSelection = false
        refresh()
    }

    func toggleFavorite(_ recording: Recording) {
        var updated = recording
        updated.isFavorite.toggle()
        let directory = store.directory(for: recording)
        try? store.saveMetadataOnly(recording: updated, in: directory)
        upsertRecord(updated)
    }

    func delete(_ recording: Recording) {
        if let canDeleteRecording, !canDeleteRecording(recording) {
            deletingRecording = nil
            onError?(settings.l10n.t("action.deleteBlockedActive"))
            return
        }
        let wasSelected = selectedRecordingID == recording.id
        artifactCache.removeValue(forKey: recording.id)
        artifactCacheOrder.removeAll { $0 == recording.id }
        let deletedBytes = store.bytes(of: recording)
        try? store.delete(recording: recording)
        deletingRecording = nil
        onRecordingDeleted?(recording.id)
        removeRecord(id: recording.id)
        homeActionItems.removeAll { $0.recordingID == recording.id }
        homeCompletedActionItems.removeAll { $0.recordingID == recording.id }
        if wasSelected {
            playback.load(directory: nil, segments: [])
        }
        storageBytes = max(0, storageBytes - deletedBytes)
    }

    func refreshActionItemsSnapshot() {
        actionItemsGeneration += 1
        let generation = actionItemsGeneration
        let listed = recordings.filter { $0.kind != .screenWatch }
        let store = self.store
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                let sources = listed.map { rec in
                    let dir = store.directory(for: rec)
                    return (
                        id: rec.id,
                        title: rec.title,
                        minutesMarkdown: store.loadMinutesMarkdown(in: dir),
                        insightTodos: store.loadInsight(in: dir)?.todos ?? []
                    )
                }
                return (
                    pending: ActionItemsExtractor.extract(from: sources),
                    completed: ActionItemsExtractor.extractCompleted(from: sources)
                )
            }.value
            guard let self, self.actionItemsGeneration == generation else { return }
            self.homeActionItems = result.pending
            self.homeCompletedActionItems = result.completed
        }
    }

    /// Search across ALL recordings using the pre-built `historyIndex` (no 80-item truncation),
    /// returning top matching records so Cross-Library Q&A reaches older meetings too.
    func searchHistoryCandidates(for query: String, limit: Int = 24) -> [Recording] {
        let nonScreen = recordings.filter { $0.kind != .screenWatch }
        guard !historyIndex.isEmpty else {
            return Array(nonScreen.prefix(limit))
        }
        let terms = LibrarySearch.terms(from: query)
        guard !terms.isEmpty else {
            return Array(nonScreen.prefix(limit))
        }
        let scored = nonScreen.compactMap { rec -> (Recording, Int)? in
            guard let entry = historyIndex[rec.id] else { return nil }
            let count = LibrarySearch.matchCount(index: entry.entry, terms: terms)
            return count > 0 ? (rec, count) : nil
        }.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.startedAt > rhs.0.startedAt
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    func refreshAfterSpeakerChanges(recordingIDs: Set<String>) {
        for id in recordingIDs where id != selectedRecordingID {
            artifactCache.removeValue(forKey: id)
        }
        artifactCacheOrder.removeAll { $0 != selectedRecordingID && recordingIDs.contains($0) }
        refresh()
    }

    func invalidateAfterAudioCleanup() {
        artifactCache.removeAll()
        artifactCacheOrder.removeAll()
        if selectedRecordingID != nil {
            reloadSelectedPlayback()
        }
        refresh()
    }

    // MARK: - Export (registry, blueprint §3.3)

    /// Run a registered exporter against a fresh snapshot. The save
    /// panel lives here (presentation concern shared by all file
    /// exporters); the exporter only writes to the chosen URL.
    /// Failures surface via `onError` and never modify the source.
    func export(_ target: ExportTarget, recording: Recording) {
        let snapshot = snapshot(for: recording)
        if let unavailable = target.unavailableReason(snapshot) {
            onError?(settings.l10n.t(unavailable))
            return
        }
        switch target.action {
        case .clipboard(let makeText):
            do {
                let text = try makeText(snapshot)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } catch {
                onError?("\(error)")
            }
        case .file(let write):
            let panel = NSSavePanel()
            panel.nameFieldStringValue = target.suggestedFilename(snapshot)
            panel.allowedContentTypes = target.allowedContentTypes(snapshot)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            isExporting = true
            Task { @MainActor [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try write(snapshot, url)
                    }.value
                } catch {
                    self?.onError?("\(error)")
                }
                self?.isExporting = false
            }
        }
    }
}

// MARK: - Exporter registry

/// Immutable view of one recording handed to exporters.
struct RecordingSnapshot {
    let recording: Recording
    let directory: URL
    let segments: [Segment]
    let insight: Insight?
    let minutesMarkdown: String
    var scratchpad: String = ""
    var qas: [QAEntry] = []
    var screenTexts: [ScreenTextEntry] = []
    let isChinese: Bool

    func audioURL(for track: Track) -> URL? {
        RecordingStore.audioFileURL(for: track, in: directory)
    }
}

enum ExportPlacement {
    /// Top-level menu button, before the audio submenu.
    case topLevel
    /// Inside the "Export Audio" submenu.
    case audioMenu
    /// Top-level menu button, after the audio submenu.
    case topLevelAfterAudio
}

/// What an exporter does with the snapshot. The associated closure is
/// required, so a registered target can never silently no-op or clear
/// the clipboard by forgetting to implement its half.
enum ExportAction {
    case file(write: (RecordingSnapshot, URL) throws -> Void)
    case clipboard(text: (RecordingSnapshot) throws -> String)
}

/// One registered export target. Adding a format = a new descriptor
/// (in its own file if it grows) + one line in `ExportRegistry.all`;
/// menus render from the registry, and neither the library store nor
/// the views gain a branch.
struct ExportTarget: Identifiable {
    let id: String
    let titleKey: String
    let placement: ExportPlacement
    let action: ExportAction
    /// Menu icon where the presentation shows one (detail header).
    var systemImage: String? = nil
    /// L10n key explaining why this target cannot run for the
    /// snapshot (e.g. missing audio track), nil when it can.
    var unavailableReason: (RecordingSnapshot) -> String? = { _ in nil }
    var suggestedFilename: (RecordingSnapshot) -> String = { "\($0.recording.title).md" }
    var allowedContentTypes: (RecordingSnapshot) -> [UTType] = { _ in [.plainText] }
}

enum ExportRegistry {
    /// Registration order is menu order: Markdown, DOCX, SRT, VTT, TXT,
    /// audio submenu (mixed / system / mic), copy transcript.
    static let all: [ExportTarget] = [
        markdown,
        docx,
        srt,
        vtt,
        plainText,
        audioMixed,
        audioSystem,
        audioMic,
        copyTranscript,
    ]

    static var topLevel: [ExportTarget] { all.filter { $0.placement == .topLevel } }
    static var audioMenu: [ExportTarget] { all.filter { $0.placement == .audioMenu } }
    static var topLevelAfterAudio: [ExportTarget] {
        all.filter { $0.placement == .topLevelAfterAudio }
    }

    static let markdown = ExportTarget(
        id: "markdown",
        titleKey: "action.exportMarkdown",
        placement: .topLevel,
        action: .file(write: { snapshot, url in
            let text = LibraryMarkdown.document(
                recording: snapshot.recording,
                segments: snapshot.segments,
                insight: snapshot.insight,
                minutesMarkdown: snapshot.minutesMarkdown,
                scratchpad: snapshot.scratchpad,
                qas: snapshot.qas,
                screenTexts: snapshot.screenTexts,
                isChinese: snapshot.isChinese)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }),
        systemImage: "square.and.arrow.up",
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, extension: "md")
        },
        allowedContentTypes: { _ in [.plainText] }
    )

    static let docx = ExportTarget(
        id: "docx",
        titleKey: "action.exportDOCX",
        placement: .topLevel,
        action: .file(write: { snapshot, url in
            try TranscriptExporter.writeDOCX(
                recording: snapshot.recording,
                segments: snapshot.segments,
                insight: snapshot.insight,
                minutesMarkdown: snapshot.minutesMarkdown,
                scratchpad: snapshot.scratchpad,
                qas: snapshot.qas,
                screenTexts: snapshot.screenTexts,
                isChinese: snapshot.isChinese,
                to: url
            )
        }),
        systemImage: "doc.richtext",
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, extension: "docx")
        },
        allowedContentTypes: { _ in
            [UTType(filenameExtension: "docx") ?? .data]
        }
    )

    static let srt = ExportTarget(
        id: "srt",
        titleKey: "action.exportSRT",
        placement: .topLevel,
        action: .file(write: { snapshot, url in
            let text = TranscriptExporter.srt(segments: snapshot.segments)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }),
        systemImage: "captions.bubble",
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, extension: "srt")
        },
        allowedContentTypes: { _ in [.plainText] }
    )

    static let vtt = ExportTarget(
        id: "vtt",
        titleKey: "action.exportVTT",
        placement: .topLevel,
        action: .file(write: { snapshot, url in
            let text = TranscriptExporter.vtt(segments: snapshot.segments)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }),
        systemImage: "captions.bubble.fill",
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, extension: "vtt")
        },
        allowedContentTypes: { _ in [.plainText] }
    )

    static let plainText = ExportTarget(
        id: "plainText",
        titleKey: "action.exportTXT",
        placement: .topLevel,
        action: .file(write: { snapshot, url in
            let text = TranscriptExporter.plainText(
                recording: snapshot.recording,
                segments: snapshot.segments,
                insight: snapshot.insight,
                scratchpad: snapshot.scratchpad,
                qas: snapshot.qas,
                screenTexts: snapshot.screenTexts,
                isChinese: snapshot.isChinese
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        }),
        systemImage: "doc.plaintext",
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, extension: "txt")
        },
        allowedContentTypes: { _ in [.plainText] }
    )

    static let copyTranscript = ExportTarget(
        id: "copyTranscript",
        titleKey: "action.copyTranscript",
        placement: .topLevelAfterAudio,
        action: .clipboard(text: { snapshot in
            LibraryMarkdown.document(
                recording: snapshot.recording,
                segments: snapshot.segments,
                insight: snapshot.insight,
                minutesMarkdown: snapshot.minutesMarkdown,
                scratchpad: snapshot.scratchpad,
                qas: snapshot.qas,
                screenTexts: snapshot.screenTexts,
                isChinese: snapshot.isChinese)
        }),
        systemImage: "doc.on.doc"
    )

    static let audioMixed = ExportTarget(
        id: "audioMixed",
        titleKey: "action.exportAudioMixed",
        placement: .audioMenu,
        action: .file(write: { snapshot, url in
            try AudioExport.mix(
                system: snapshot.audioURL(for: .system),
                mic: snapshot.audioURL(for: .mic),
                to: url)
        }),
        unavailableReason: { snapshot in
            (snapshot.audioURL(for: .system) == nil && snapshot.audioURL(for: .mic) == nil)
                ? "playback.noAudio" : nil
        },
        suggestedFilename: {
            TranscriptExporter.sanitizedFilename($0.recording.title, suffix: "mixed", extension: "m4a")
        },
        allowedContentTypes: { _ in [.mpeg4Audio, .wav] }
    )

    static let audioSystem = singleTrack(id: "audioSystem", track: .system,
                                         titleKey: "action.exportAudioSystem",
                                         suffix: "system")
    static let audioMic = singleTrack(id: "audioMic", track: .mic,
                                      titleKey: "action.exportAudioMic",
                                      suffix: "mic")

    private static func singleTrack(
        id: String, track: Track, titleKey: String, suffix: String
    ) -> ExportTarget {
        ExportTarget(
            id: id,
            titleKey: titleKey,
            placement: .audioMenu,
            action: .file(write: { snapshot, url in
                guard let source = snapshot.audioURL(for: track) else {
                    throw CaptureError.message("no audio to export")
                }
                let fm = FileManager.default
                try? fm.removeItem(at: url)
                try fm.copyItem(at: source, to: url)
            }),
            unavailableReason: { snapshot in
                snapshot.audioURL(for: track) == nil ? "playback.noAudio" : nil
            },
            suggestedFilename: { snapshot in
                let ext = snapshot.audioURL(for: track)?.pathExtension ?? "wav"
                return TranscriptExporter.sanitizedFilename(
                    snapshot.recording.title, suffix: suffix, extension: ext)
            },
            allowedContentTypes: { snapshot in
                let ext = snapshot.audioURL(for: track)?.pathExtension.lowercased()
                return [ext == "m4a" ? .mpeg4Audio : .wav]
            }
        )
    }
}

/// Dual-track mixdown export (moved verbatim from AppState; sample-
/// summed with clamping, chunked so long recordings stay flat in memory).
enum AudioExport {
    static func mix(system: URL?, mic: URL?, to output: URL) throws {
        let fm = FileManager.default
        let systemFile = try system.map { try AVAudioFile(forReading: $0) }
        let micFile = try mic.map { try AVAudioFile(forReading: $0) }
        guard systemFile != nil || micFile != nil else {
            throw CaptureError.message("no audio to export")
        }

        let isWAV = output.pathExtension.lowercased() == "wav"
        let rate = max(
            systemFile?.processingFormat.sampleRate ?? 0,
            micFile?.processingFormat.sampleRate ?? 0
        )
        let targetRate: Double = isWAV
            ? (rate > 0 ? rate : 48000)
            : (rate == 44100 ? 44100 : 48000)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ) else {
            throw CaptureError.message("cannot create export format")
        }

        let chunkFrames: AVAudioFrameCount = 65536
        let systemReader = systemFile.map { MonoAudioChunkReader(file: $0, targetFormat: targetFormat) }
        let micReader = micFile.map { MonoAudioChunkReader(file: $0, targetFormat: targetFormat) }

        try? fm.removeItem(at: output)
        let settings: [String: Any] = isWAV
            ? [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: targetRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
            ]
            : [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: targetRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000,
            ]
        let outFile = try AVAudioFile(
            forWriting: output, settings: settings,
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        guard let outBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat, frameCapacity: chunkFrames
        ) else {
            throw CaptureError.message("cannot create export buffer")
        }

        while true {
            let sysSamples = try systemReader?.read(maxFrames: chunkFrames) ?? []
            let micSamples = try micReader?.read(maxFrames: chunkFrames) ?? []
            let count = max(sysSamples.count, micSamples.count)
            if count == 0 { break }
            outBuffer.frameLength = AVAudioFrameCount(count)
            if let dst = outBuffer.floatChannelData?[0] {
                for frame in 0..<count {
                    let a = frame < sysSamples.count ? sysSamples[frame] : 0
                    let b = frame < micSamples.count ? micSamples[frame] : 0
                    dst[frame] = max(-1, min(1, a + b))
                }
            }
            try outFile.write(from: outBuffer)
        }
    }
}
