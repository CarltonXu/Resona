import Foundation

/// Library domain — pure logic (blueprint §2.3, §5.3 slice 3).
///
/// Inventory (state / commands / events):
/// - State (owned by `LibraryStore`): recording list, filter, search
///   query + index, selection and its loaded artifacts (segments /
///   insights / QAs / minutes), storage bytes, weekly count, recent
///   sprouts, rename/delete sheet state, playback (`PlaybackController`).
/// - Commands: `refresh()`, `select(id:)`, `beginRename/commitRename`,
///   `toggleFavorite`, `delete`, `copyTranscript`, `export(_:recording:)`
///   via the exporter registry, playback play/pause/seek (on the
///   controller). Intelligence writes artifacts back through
///   `applyInsights/applyQAs/applyMinutes/updateSelectedSegments`.
/// - Events: selection change (composition-root callback clears
///   intelligence error state); list changes are observed directly by
///   views. Session end → composition root calls `refresh()`; the live
///   session never writes library state directly.
///
/// This file is Foundation-only so the core-test harness can compile it:
/// search tokenization/matching (P1-7), list grouping, and the Markdown
/// export primitive live here; file IO stays in `RecordingStore`,
/// panels/mixing in the exporter registry (`LibraryStore.swift`).

// MARK: - Search (P1-7)

/// Chinese-aware library search.
///
/// The old matcher required the whole query to appear verbatim
/// (`contains`), and the history connector split on whitespace/
/// punctuation and dropped terms shorter than 2 — so a Chinese query
/// like 「容灾演练」 missed 「容灾方案演练」, multi-keyword queries
/// only matched when typed in exact order with exact spacing, and a
/// single Chinese character never matched in the connector at all.
///
/// New semantics:
/// - The query is split into terms on whitespace/punctuation; every
///   term must match (AND), in any order, anywhere in title+transcript.
/// - Latin/digit/mixed terms keep the old substring behavior
///   (case-insensitive), so English search does not regress.
/// - A pure-CJK term of 1–2 characters matches as a substring.
/// - A pure-CJK term of 3+ characters matches as a substring, or as an
///   in-order subsequence within a bounded window — 「容灾演练」
///   matches 「容灾方案演练」 but not the same characters scattered
///   across a whole transcript.
/// - The index is the normalized (lowercased) title + transcript per
///   recording, rebuilt off-main on every `refresh()` (the existing
///   invalidation point); matching is a linear scan per term over
///   that text, which is fine at personal-library scale and avoids
///   re-reading segment files per keystroke.
enum LibrarySearch {
    /// Split a query into lowercased terms on whitespace/punctuation.
    /// Connectors inside identifiers (`2026-12-23`, `hyper_bdr`,
    /// `node.js`, `v0.13.2`) are kept so exact-identifier search does
    /// not degrade into scattered AND matching. Mixed CJK/Latin runs
    /// without spaces (`容灾演练RTO`) split at the script boundary.
    /// Single CJK characters are kept (meaningful queries); a query
    /// with no terms at all (pure punctuation) yields [] and callers
    /// fall back to whole-query substring matching.
    static func terms(from query: String) -> [String] {
        let connectors: Set<Character> = ["_", "-", "."]
        let tokens = query.lowercased()
            .split(whereSeparator: {
                $0.isWhitespace || ($0.isPunctuation && !connectors.contains($0))
            })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "_-.")) }
            .filter { !$0.isEmpty }
        return tokens.flatMap(splitScriptRuns)
    }

    /// Split a token into alternating CJK / non-CJK runs when it mixes
    /// both; pure tokens pass through unchanged.
    private static func splitScriptRuns(_ token: String) -> [String] {
        let chars = Array(token)
        guard chars.contains(where: isCJK), chars.contains(where: { !isCJK($0) }) else {
            return [token]
        }
        var runs: [String] = []
        var current = ""
        var currentIsCJK: Bool?
        for char in chars {
            let cjk = isCJK(char)
            if let currentIsCJK, currentIsCJK != cjk {
                runs.append(current)
                current = ""
            }
            currentIsCJK = cjk
            current.append(char)
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
    }

    /// Index text for one recording: title + transcript + optional metadata/minutes/insight.
    static func indexText(title: String, segmentTexts: [String], extraText: String = "") -> String {
        let base = title + " " + segmentTexts.joined(separator: " ")
        return extraText.isEmpty ? normalize(base) : normalize(base + " " + extraText)
    }

    /// All terms must match the normalized index text. An empty term
    /// list (blank query) matches everything, as before.
    static func matches(indexText: String, terms: [String]) -> Bool {
        terms.allSatisfy { termMatches($0, in: indexText) }
    }

    /// Pre-segmented index entry: characters are split once at index
    /// build time (off-main), so per-keystroke matching never pays
    /// grapheme segmentation over whole transcripts.
    struct IndexEntry {
        let text: String
        let characters: [Character]
        init(title: String, segmentTexts: [String], extraText: String = "") {
            text = indexText(title: title, segmentTexts: segmentTexts, extraText: extraText)
            characters = Array(text)
        }
        init(text: String) {
            self.text = text
            characters = Array(text)
        }
    }

    static func matches(index: IndexEntry, terms: [String]) -> Bool {
        terms.allSatisfy { term in
            if index.text.contains(term) { return true }
            let chars = Array(term)
            guard chars.count >= 3, chars.allSatisfy(isCJK) else { return false }
            return subsequenceMatch(chars, in: index.characters)
        }
    }

    /// How many terms match — the history connector's relevance score.
    static func matchCount(indexText: String, terms: [String]) -> Int {
        terms.reduce(0) { $0 + (termMatches($1, in: indexText) ? 1 : 0) }
    }

    /// Pre-segmented variant: no grapheme re-segmentation per term.
    static func matchCount(index: IndexEntry, terms: [String]) -> Int {
        terms.reduce(0) { count, term in
            if index.text.contains(term) { return count + 1 }
            let chars = Array(term)
            guard chars.count >= 3, chars.allSatisfy(isCJK) else { return count }
            return count + (subsequenceMatch(chars, in: index.characters) ? 1 : 0)
        }
    }

    static func termMatches(_ term: String, in normalizedText: String) -> Bool {
        guard !term.isEmpty else { return true }
        if normalizedText.contains(term) { return true }
        let chars = Array(term)
        guard chars.count >= 3, chars.allSatisfy(isCJK) else { return false }
        return subsequenceMatch(chars, in: Array(normalizedText))
    }

    /// Snippet around the first matching term, for history-connector
    /// hits. Falls back to the first character of a subsequence-only
    /// Chinese term, then to the head of the text.
    static func snippet(from text: String, terms: [String], maxLength: Int = 260) -> String {
        let lower = text.lowercased()
        for term in terms {
            let needle = lower.contains(term) ? term : String(term.prefix(1))
            guard !needle.isEmpty, let range = lower.range(of: needle) else { continue }
            let idx = text.distance(from: text.startIndex, to: range.lowerBound)
            let startOffset = max(0, idx - 60)
            let start = text.index(text.startIndex, offsetBy: startOffset)
            let end = text.index(
                start,
                offsetBy: min(maxLength, text.distance(from: start, to: text.endIndex)))
            return String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
        }
        return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)      // CJK Unified
                || (0x3400...0x4DBF).contains(scalar.value) // Extension A
                || (0xF900...0xFAFF).contains(scalar.value) // Compatibility
                || (0x3040...0x30FF).contains(scalar.value) // Hiragana/Katakana
                || (0xAC00...0xD7AF).contains(scalar.value) // Hangul syllables
        }
    }

    /// In-order subsequence match with a bounded span: the matched
    /// characters must fit within `max(count * 4, count + 8)` characters
    /// of text, so scattered common characters do not false-positive.
    /// Greedy scan, retrying from the next possible start character
    /// when a span overflows; each retry advances the start, and the
    /// scan stops at the first complete in-window match.
    private static func subsequenceMatch(_ chars: [Character], in haystack: [Character]) -> Bool {
        let maxSpan = max(chars.count * 4, chars.count + 8)
        var searchFrom = 0
        while searchFrom < haystack.count {
            // Find the next occurrence of the first character.
            var start = searchFrom
            while start < haystack.count, haystack[start] != chars[0] { start += 1 }
            guard start < haystack.count else { return false }
            var matched = 1
            var i = start + 1
            while i < haystack.count, matched < chars.count, i - start < maxSpan {
                if haystack[i] == chars[matched] { matched += 1 }
                i += 1
            }
            if matched == chars.count { return true }
            searchFrom = start + 1
        }
        return false
    }
}

// MARK: - List grouping

enum LibraryGroup: String, CaseIterable {
    case favorites
    case today
    case yesterday
    case thisWeek
    case earlier

    var titleKey: String {
        switch self {
        case .favorites: return "library.favorites"
        case .today: return "library.today"
        case .yesterday: return "library.yesterday"
        case .thisWeek: return "library.thisWeek"
        case .earlier: return "library.earlier"
        }
    }
}

enum LibraryGrouping {
    /// Favorites first, then today / yesterday / this week / earlier —
    /// exactly the sidebar's previous inline grouping. Input order is
    /// preserved inside each group; empty groups are dropped.
    static func grouped(
        _ recordings: [Recording],
        now: Date,
        calendar: Calendar
    ) -> [(group: LibraryGroup, items: [Recording])] {
        var buckets: [LibraryGroup: [Recording]] = [:]
        for recording in recordings {
            let group: LibraryGroup
            if recording.isFavorite {
                group = .favorites
            } else if calendar.isDate(recording.startedAt, inSameDayAs: now) {
                group = .today
            } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                      calendar.isDate(recording.startedAt, inSameDayAs: yesterday) {
                group = .yesterday
            } else if let days = calendar.dateComponents(
                [.day], from: recording.startedAt, to: now
            ).day, days < 7 {
                group = .thisWeek
            } else {
                group = .earlier
            }
            buckets[group, default: []].append(recording)
        }
        return LibraryGroup.allCases.compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            return (group, items)
        }
    }

    /// Recordings started within the last 7 days (home overview count;
    /// same cutoff the library refresh used before the slice).
    static func weeklyCount(_ recordings: [Recording], now: Date, calendar: Calendar) -> Int {
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        return recordings.filter {
            $0.startedAt >= weekAgo && $0.kind != .screenWatch
        }.count
    }
}

// MARK: - Markdown export primitive

enum LibraryMarkdown {
    /// The Markdown document for a recording — preserves `RecordingStore.markdown`
    /// output when optional `minutesMarkdown` is empty, while supporting Smart Minutes,
    /// enrolled speaker names, and localized headings when requested.
    static func document(
        recording: Recording,
        segments: [Segment],
        insight: Insight? = nil,
        minutesMarkdown: String = "",
        scratchpad: String = "",
        qas: [QAEntry] = [],
        screenTexts: [ScreenTextEntry] = [],
        isChinese: Bool = true
    ) -> String {
        let l = L10n(mode: isChinese ? "zh" : "en")
        var lines: [String] = ["# \(recording.title)", ""]
        var hasPriorSections = false
        if let summary = recording.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            lines.append("> \(summary)")
            lines.append("")
            hasPriorSections = true
        }
        if let source = recording.sourceContext,
           let header = MinutesSourceComposer.headerLine(
               source: source, isChinese: isChinese) {
            lines.append(header)
            lines.append("")
            hasPriorSections = true
        }
        let bodyMinutes = MinutesSourceComposer.strippingManaged(from: minutesMarkdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !bodyMinutes.isEmpty {
            lines.append(isChinese ? "## 智能纪要" : "## Smart Minutes")
            lines.append("")
            lines.append(bodyMinutes)
            lines.append("")
            hasPriorSections = true
        }
        if let insight {
            lines.append(isChinese ? "## AI 洞察" : "## AI Insight")
            lines.append("")
            lines.append(insight.summary)
            lines.append("")
            if !insight.tags.isEmpty {
                lines.append((isChinese ? "标签：" : "Tags: ") + insight.tags.map { "#\($0)" }.joined(separator: "  "))
                lines.append("")
            }
            if !insight.todos.isEmpty {
                lines.append(isChinese ? "### 待办" : "### Action Items")
                lines.append(contentsOf: insight.todos.map { "- [ ] \($0)" })
                lines.append("")
            }
            if !insight.ideas.isEmpty {
                lines.append(isChinese ? "### 关键想法" : "### Key Ideas")
                lines.append(contentsOf: insight.ideas.map { "- \($0)" })
                lines.append("")
            }
            hasPriorSections = true
        }
        let cleanScratchpad = scratchpad.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanScratchpad.isEmpty {
            lines.append(isChinese ? "## 手写要点" : "## Scratchpad Notes")
            lines.append("")
            lines.append(cleanScratchpad)
            lines.append("")
            hasPriorSections = true
        }
        if !qas.isEmpty {
            lines.append(isChinese ? "## 问答记录" : "## Q&A History")
            lines.append("")
            for qa in qas.reversed() {
                lines.append("**Q:** \(qa.question)")
                lines.append("")
                lines.append(qa.answer)
                lines.append("")
            }
            hasPriorSections = true
        }
        if !screenTexts.isEmpty {
            lines.append(isChinese ? "## 画面文字 / 所见记录" : "## Screen Context / Seen Log")
            lines.append("")
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            for entry in screenTexts {
                let src = entry.sourceLabel.isEmpty ? "" : " · \(entry.sourceLabel)"
                lines.append("### \(df.string(from: entry.capturedAt))\(src)")
                lines.append("")
                lines.append(entry.text)
                lines.append("")
            }
            hasPriorSections = true
        }
        let shouldEmitTranscriptSection = !segments.isEmpty
            || (insight != nil && recording.kind != .screenWatch)
        if shouldEmitTranscriptSection {
            if hasPriorSections {
                lines.append(isChinese ? "## 逐字稿" : "## Transcript")
                lines.append("")
            }
            for segment in segments.sorted(by: { $0.start < $1.start }) {
                let speaker = (segment.speakerName?.isEmpty == false ? segment.speakerName : nil)
                    ?? segment.track.displayName(l)
                lines.append("**[\(segment.timeLabel)] \(speaker)** \(segment.text)")
                if let translation = segment.translation, !translation.isEmpty {
                    lines.append("> \(translation)")
                }
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Audio retention policy

/// Decides when raw audio files may be pruned to reclaim disk space while
/// preserving all transcripts, minutes, insights, Q&A, and favorited items.
enum AudioRetentionPolicy {
    static let presetDays: [Int] = [0, 7, 30, 90]

    static func isEligibleForAudioCleanup(
        recording: Recording,
        retentionDays: Int,
        now: Date = Date()
    ) -> Bool {
        guard retentionDays > 0,
              !recording.isFavorite,
              recording.kind != .screenWatch
        else { return false }
        let reference = recording.endedAt ?? recording.startedAt
        return now.timeIntervalSince(reference) >= Double(retentionDays) * 86_400
    }
}

// MARK: - Global action-items extractor

struct WorkspaceActionItem: Identifiable, Equatable {
    var id: String { "\(recordingID)|\(lineIndex ?? -1)|\(isCompleted)|\(text)" }
    let recordingID: String
    let recordingTitle: String
    let lineIndex: Int?
    let text: String
    var isCompleted: Bool = false
}

enum MinutesTodoToggler {
    /// Toggles a Markdown task item (`- [ ] ` <-> `- [x] ` / `- [X] `) by line index
    /// (verified against expected text) or first matching line fallback.
    static func toggleTodo(
        in markdown: String,
        lineIndex: Int?,
        expectedText: String
    ) -> String? {
        var lines = markdown
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        let targetNorm = expectedText.trimmingCharacters(in: .whitespacesAndNewlines)

        func toggledLine(_ line: String) -> String? {
            let leading = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
            let rest = String(line.dropFirst(leading.count))
            for marker in ["- ", "* "] {
                if rest.hasPrefix("\(marker)[ ] ") {
                    return leading + "\(marker)[x] " + rest.dropFirst(6)
                }
                if rest.hasPrefix("\(marker)[x] ") || rest.hasPrefix("\(marker)[X] ") {
                    return leading + "\(marker)[ ] " + rest.dropFirst(6)
                }
            }
            return nil
        }

        func extractBody(_ line: String) -> String? {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "* [X] "] {
                if trimmed.hasPrefix(prefix) {
                    return String(trimmed.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        if let idx = lineIndex, idx >= 0, idx < lines.count,
           let body = extractBody(lines[idx]),
           targetNorm.isEmpty || body == targetNorm,
           let replaced = toggledLine(lines[idx]) {
            lines[idx] = replaced
            return lines.joined(separator: "\n")
        }

        for idx in lines.indices {
            if let body = extractBody(lines[idx]), body == targetNorm,
               let replaced = toggledLine(lines[idx]) {
                lines[idx] = replaced
                return lines.joined(separator: "\n")
            }
        }
        return nil
    }
}

struct WorkspaceActionItemGroup: Identifiable, Equatable {
    var id: String { recordingID }
    let recordingID: String
    let recordingTitle: String
    let items: [WorkspaceActionItem]
}

enum HomeActionItemsDisplayPolicy {
    static let collapsedLimit = 6

    static func visibleItems(
        from items: [WorkspaceActionItem],
        expanded: Bool,
        collapsedLimit: Int = collapsedLimit
    ) -> [WorkspaceActionItem] {
        guard !expanded, items.count > collapsedLimit else { return items }
        return Array(items.prefix(max(0, collapsedLimit)))
    }

    static func overflowCount(
        totalCount: Int,
        collapsedLimit: Int = collapsedLimit
    ) -> Int {
        max(0, totalCount - max(0, collapsedLimit))
    }

    /// Groups items by source recording while preserving the input's recording order.
    static func grouped(_ items: [WorkspaceActionItem]) -> [WorkspaceActionItemGroup] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [WorkspaceActionItem]] = [:]
        for item in items {
            if buckets[item.recordingID] == nil {
                order.append(item.recordingID)
                titles[item.recordingID] = item.recordingTitle
                buckets[item.recordingID] = []
            }
            buckets[item.recordingID]?.append(item)
        }
        return order.compactMap { recID in
            guard let list = buckets[recID], let title = titles[recID] else { return nil }
            return WorkspaceActionItemGroup(recordingID: recID, recordingTitle: title, items: list)
        }
    }
}

enum ActionItemsExtractor {
    private static func checklistBody(from trimmedLine: String, prefixes: [String]) -> String? {
        for prefix in prefixes {
            if trimmedLine.hasPrefix(prefix) {
                let body = String(trimmedLine.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return body.isEmpty ? nil : body
            }
        }
        return nil
    }

    static func extract(
        from sources: [(id: String, title: String, minutesMarkdown: String, insightTodos: [String])],
        limit: Int? = nil
    ) -> [WorkspaceActionItem] {
        if let limit, limit <= 0 { return [] }
        var out: [WorkspaceActionItem] = []
        var seen: Set<String> = []
        for src in sources {
            let lines = src.minutesMarkdown.split(separator: "\n", omittingEmptySubsequences: false)
            var hasMinutesChecklist = false
            for (idx, raw) in lines.enumerated() {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if let body = checklistBody(from: trimmed, prefixes: ["- [ ] ", "* [ ] "]) {
                    hasMinutesChecklist = true
                    let dedup = "\(src.id)|\(body)"
                    if seen.insert(dedup).inserted {
                        out.append(WorkspaceActionItem(
                            recordingID: src.id,
                            recordingTitle: src.title,
                            lineIndex: idx,
                            text: body
                        ))
                        if let limit, out.count >= limit { return out }
                    }
                } else if checklistBody(from: trimmed, prefixes: ["- [x] ", "- [X] ", "* [x] ", "* [X] "]) != nil {
                    // Track recordings whose minutes already manage checklist tasks
                    // so completed tasks do not reappear as uncheckable insight todos.
                    hasMinutesChecklist = true
                }
            }
            guard !hasMinutesChecklist else { continue }
            for todo in src.insightTodos {
                let body = todo.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !body.isEmpty else { continue }
                let dedup = "\(src.id)|\(body)"
                if seen.insert(dedup).inserted {
                    out.append(WorkspaceActionItem(
                        recordingID: src.id,
                        recordingTitle: src.title,
                        lineIndex: nil,
                        text: body
                    ))
                    if let limit, out.count >= limit { return out }
                }
            }
        }
        return out
    }

    static func extractCompleted(
        from sources: [(id: String, title: String, minutesMarkdown: String, insightTodos: [String])],
        limit: Int? = nil
    ) -> [WorkspaceActionItem] {
        if let limit, limit <= 0 { return [] }
        var out: [WorkspaceActionItem] = []
        var seen: Set<String> = []
        for src in sources {
            let lines = src.minutesMarkdown.split(separator: "\n", omittingEmptySubsequences: false)
            for (idx, raw) in lines.enumerated() {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard let body = checklistBody(
                    from: trimmed,
                    prefixes: ["- [x] ", "- [X] ", "* [x] ", "* [X] "]
                ) else { continue }
                let dedup = "\(src.id)|\(body)"
                if seen.insert(dedup).inserted {
                    out.append(WorkspaceActionItem(
                        recordingID: src.id,
                        recordingTitle: src.title,
                        lineIndex: idx,
                        text: body,
                        isCompleted: true
                    ))
                    if let limit, out.count >= limit { return out }
                }
            }
        }
        return out
    }

    static func extract(
        from sources: [(id: String, title: String, minutesMarkdown: String)],
        limit: Int? = nil
    ) -> [WorkspaceActionItem] {
        extract(
            from: sources.map { ($0.id, $0.title, $0.minutesMarkdown, []) },
            limit: limit
        )
    }
}
