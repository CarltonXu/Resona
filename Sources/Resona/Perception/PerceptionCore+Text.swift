import Foundation

// MARK: - Window identity matching / normalization

enum WindowMatching {
    /// Trim + collapse internal whitespace (incl. full-width space).
    static func cleaned(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{3000}" })
            .joined(separator: " ")
    }

    /// Display title: cleaned, with a trailing "- AppName" style
    /// suffix removed (Chrome/Office append it; the source label
    /// already carries the app name separately).
    static func cleanedTitle(_ title: String, appName: String) -> String {
        var result = cleaned(title)
        let app = cleaned(appName)
        guard !app.isEmpty else { return result }
        for separator in [" - ", " — ", " – ", " | ", " · "] {
            let suffix = separator + app
            if result.lowercased().hasSuffix(suffix.lowercased()),
               result.count > suffix.count {
                result = cleaned(String(result.dropLast(suffix.count)))
                break
            }
        }
        return result
    }

    static func normalizedKey(_ text: String) -> String {
        cleaned(text).lowercased()
    }

    /// Identity comparison for "is this still the window we bound":
    /// bundle id wins when both sides have one; an empty title on
    /// either side (permission not yet granted) does not break the
    /// match, a different non-empty title does.
    static func sameWindow(_ a: AttachedWindowContext,
                           _ b: AttachedWindowContext) -> Bool {
        if let lhs = a.bundleID, let rhs = b.bundleID, !lhs.isEmpty, !rhs.isEmpty {
            guard lhs == rhs else { return false }
        } else {
            guard normalizedKey(a.appName) == normalizedKey(b.appName) else {
                return false
            }
        }
        if a.windowTitle.isEmpty || b.windowTitle.isEmpty { return true }
        return normalizedKey(a.windowTitle) == normalizedKey(b.windowTitle)
    }
}

// MARK: - OCR text cleaning / dedup

enum OCRTextCleaner {
    static let maxLines = 120
    static let maxCharacters = 6000

    /// Clean one frame's recognized lines: trim, drop symbol-only
    /// noise and single Latin characters (window chrome artifacts),
    /// dedupe preserving order. Single CJK characters are kept —
    /// they carry meaning (e.g. a lone agenda item).
    static func clean(lines: [String]) -> String {
        var seen: Set<String> = []
        var kept: [String] = []
        for raw in lines {
            let line = WindowMatching.cleaned(raw)
            guard isMeaningful(line) else { continue }
            let key = comparisonKey(line)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            kept.append(line)
            if kept.count >= maxLines { break }
        }
        var text = kept.joined(separator: "\n")
        if text.count > maxCharacters {
            text = String(text.prefix(maxCharacters))
        }
        return text
    }

    static func isMeaningful(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        let meaningful = line.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        guard !meaningful.isEmpty else { return false }
        if meaningful.count == 1 {
            // Keep a lone CJK character, drop a lone Latin/digit.
            return meaningful.first.map { $0.value >= 0x2E80 } ?? false
        }
        return true
    }

    /// Whitespace/punctuation-insensitive key for dedup: OCR of the
    /// same slide rarely reproduces spacing or punctuation exactly.
    static func comparisonKey(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }.map { Character($0) })
    }

    /// Merge a new entry into the session's list. A re-OCR of the
    /// same frame (equal key, or one text containing the other)
    /// keeps the longer text instead of stacking duplicates.
    /// Returns the merged list and whether anything changed.
    // Containment dedup used to recompute every entry's comparison
    // key for every pair and run naive String.contains over
    // multi-thousand-character OCR texts: 300 daily 所见 entries
    // took 16–48 s on the main thread (measured on Mac mini),
    // freezing the whole UI on every OCR entry and page switch.
    // The helpers below keep the exact same semantics (same scan
    // order, same equal/contained/replace outcomes) but compute
    // each key once as scalars and use a 32-scalar window-hash
    // index to find containment candidates: if A contains B, B's
    // first window occurs in A, so only owners of that window
    // hash can contain B. Candidates are verified exactly.
    private static let windowSize = 32

    private static func comparisonScalars(_ text: String) -> [UInt32] {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { $0.value }
    }

    private static func windowHash(_ scalars: ArraySlice<UInt32>) -> UInt64 {
        var hash: UInt64 = 0
        for value in scalars {
            hash = hash &* 31 &+ UInt64(value) &+ 1
        }
        return hash
    }

    private static func firstWindowHash(_ scalars: [UInt32]) -> UInt64? {
        guard scalars.count >= windowSize else { return nil }
        return windowHash(scalars.prefix(windowSize))
    }

    private static func allWindowHashes(_ scalars: [UInt32]) -> Set<UInt64> {
        guard scalars.count >= windowSize else { return [] }
        var hashes = Set<UInt64>()
        hashes.reserveCapacity(scalars.count)
        var hash = windowHash(scalars.prefix(windowSize))
        hashes.insert(hash)
        var power: UInt64 = 1
        for _ in 0..<(windowSize - 1) { power = power &* 31 }
        for index in windowSize..<scalars.count {
            hash = (hash &- (UInt64(scalars[index - windowSize]) &+ 1) &* power)
                &* 31 &+ UInt64(scalars[index]) &+ 1
            hashes.insert(hash)
        }
        return hashes
    }

    /// Window hashes at stride offsets, for the owner index:
    /// indexing every window of every kept entry is 1.8M entries
    /// at daily-record scale; stride 8 keeps the index small and
    /// probing the new key's windows at offsets 0..<8 still finds
    /// every possible containment (the aligned window is one of
    /// those probes whenever the new key is at least
    /// windowSize + stride long).
    private static let indexStride = 8

    private static func indexedWindowHashes(
        _ scalars: [UInt32]
    ) -> Set<UInt64> {
        guard scalars.count >= windowSize else { return [] }
        var hashes = Set<UInt64>()
        var start = 0
        while start + windowSize <= scalars.count {
            hashes.insert(windowHash(
                scalars[start..<(start + windowSize)]))
            start += indexStride
        }
        return hashes
    }

    /// Probe hashes for finding owners that could contain a key:
    /// nil when the key is too short for the stride index (caller
    /// falls back to checking every entry; the needle is short).
    private static func probeHashes(_ scalars: [UInt32]) -> [UInt64]? {
        guard scalars.count >= windowSize + indexStride else {
            return nil
        }
        return (0..<indexStride).map {
            windowHash(scalars[$0..<($0 + windowSize)])
        }
    }

    private static func containsScalars(
        _ haystack: [UInt32], _ needle: [UInt32]
    ) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else {
            return false
        }
        let first = needle[0]
        outer: for start in 0...(haystack.count - needle.count)
        where haystack[start] == first {
            for offset in 1..<needle.count
            where haystack[start + offset] != needle[offset] {
                continue outer
            }
            return true
        }
        return false
    }

    /// One ordered merge scan over precomputed keys. `ownersOfNew`
    /// restricts the existing-contains-new check to entries whose
    /// first window could match; nil means check every entry
    /// (short new key). Returns the index to replace, or nil with
    /// `isDuplicate` distinguishing dup from append.
    private static func mergeDecision(
        newKey: [UInt32],
        keys: [[UInt32]],
        ownersOfNew: Set<Int>?
    ) -> (replaceIndex: Int?, isDuplicate: Bool) {
        let newWindows = allWindowHashes(newKey)
        for (index, existingKey) in keys.enumerated() {
            if existingKey == newKey {
                return (nil, true)
            }
            if existingKey.count >= newKey.count,
               ownersOfNew?.contains(index) ?? true,
               containsScalars(existingKey, newKey) {
                return (nil, true)
            }
            if existingKey.count < newKey.count {
                let contained: Bool
                if let first = firstWindowHash(existingKey) {
                    contained = newWindows.contains(first)
                        && containsScalars(newKey, existingKey)
                } else {
                    contained = containsScalars(newKey, existingKey)
                }
                if contained {
                    return (index, false)
                }
            }
        }
        return (nil, false)
    }

    static func merging(_ entry: ScreenTextEntry,
                        into entries: [ScreenTextEntry])
        -> (entries: [ScreenTextEntry], changed: Bool) {
        let newKey = comparisonScalars(entry.text)
        guard !newKey.isEmpty else { return (entries, false) }
        let keys = entries.map { comparisonScalars($0.text) }
        var owners: Set<Int>? = nil
        if let probes = probeHashes(newKey) {
            let probeSet = Set(probes)
            owners = Set(keys.indices.filter {
                keys[$0].count >= newKey.count
                    && !indexedWindowHashes(keys[$0])
                        .isDisjoint(with: probeSet)
            })
        }
        let decision = mergeDecision(
            newKey: newKey, keys: keys, ownersOfNew: owners)
        if decision.isDuplicate {
            return (entries, false)
        }
        if let index = decision.replaceIndex {
            var out = entries
            out[index] = entry
            return (out, true)
        }
        return (entries + [entry], true)
    }

    static func deduped(_ entries: [ScreenTextEntry]) -> [ScreenTextEntry] {
        var kept: [ScreenTextEntry] = []
        var keys: [[UInt32]] = []
        // First-window hash -> kept indices that contain that
        // window somewhere (candidate owners for containment).
        var ownersByWindow: [UInt64: [Int]] = [:]
        for entry in entries {
            let newKey = comparisonScalars(entry.text)
            guard !newKey.isEmpty else { continue }
            var owners: Set<Int>? = nil
            if let probes = probeHashes(newKey) {
                owners = Set(probes.flatMap {
                    ownersByWindow[$0] ?? []
                })
            }
            let decision = mergeDecision(
                newKey: newKey, keys: keys, ownersOfNew: owners)
            if decision.isDuplicate {
                continue
            }
            if let index = decision.replaceIndex {
                kept[index] = entry
                keys[index] = newKey
                // Stale owner entries for the replaced slot are
                // harmless: candidates are verified against the
                // slot's current key. Index the new key's windows.
                for hash in indexedWindowHashes(newKey) {
                    ownersByWindow[hash, default: []].append(index)
                }
                continue
            }
            let index = kept.count
            kept.append(entry)
            keys.append(newKey)
            for hash in indexedWindowHashes(newKey) {
                ownersByWindow[hash, default: []].append(index)
            }
        }
        return kept
    }
}

// MARK: - Minutes source header + screen-text section
//
// The header and the trailing screen-text section are composed
// deterministically by the app, not by the LLM: the source must be
// exact even when the model paraphrases, and regeneration must
// replace the section instead of stacking copies. The HTML-comment
// marker delimits the managed section; `strippingManaged` removes
// both managed parts before a draft is fed back to the LLM.

enum MinutesSourceComposer {
    static let screenTextMarker = "<!-- resona:screen-text -->"
    /// Entries kept in the composed 画面文字 section. Carlton
    /// (2026-12-25): the 所见 timeline must show the full day —
    /// screen-text.json keeps 300, so the section does too
    /// (it used to cap at the 60-entry session window). LLM
    /// context stays bounded separately by contextBlock's
    /// character budget, so this cannot blow up prompts.
    static let maxSectionEntries = ScreenWatchDailyPolicy.maxEntriesPerDay

    static func headerLine(source: AttachedWindowContext,
                           isChinese: Bool) -> String? {
        let label = source.sourceLabel
        guard !label.isEmpty else { return nil }
        return isChinese ? "> 来源：\(label)" : "> Source: \(label)"
    }

    /// Apply/replace the managed header + screen-text section.
    /// Idempotent: applying twice yields the same document.
    static func applying(source: AttachedWindowContext?,
                         screenTexts: [ScreenTextEntry],
                         to markdown: String,
                         isChinese: Bool,
                         timeZone: TimeZone = .current) -> String {
        let cleaned = OCRTextCleaner.deduped(screenTexts)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return applyingPrepared(
            source: source,
            cleanedScreenTexts: cleaned,
            to: markdown,
            isChinese: isChinese,
            timeZone: timeZone)
    }

    /// Variant taking already-deduped screen-text entries so streaming
    /// live-minutes deltas don't re-run OCR deduplication on every chunk.
    static func applyingPrepared(source: AttachedWindowContext?,
                                 cleanedScreenTexts: [ScreenTextEntry],
                                 to markdown: String,
                                 isChinese: Bool,
                                 timeZone: TimeZone = .current) -> String {
        var body = strippingManaged(from: markdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let source, let header = headerLine(source: source,
                                               isChinese: isChinese) {
            body = body.isEmpty ? header : header + "\n\n" + body
        }
        let entries = OCRTextCleaner.capped(
            cleanedScreenTexts, max: maxSectionEntries)
        guard !entries.isEmpty else { return body }
        var section = [screenTextMarker,
                       isChinese ? "## 画面文字" : "## Screen Text", ""]
        for entry in entries {
            let stamp = timestamp(entry.capturedAt, timeZone: timeZone)
            let label = entry.sourceLabel
            let attribution = label.isEmpty
                ? "> \(stamp)"
                : (isChinese ? "> 来源：\(label) · \(stamp)"
                             : "> Source: \(label) · \(stamp)")
            section.append(attribution)
            section.append("")
            section.append(entry.text)
            section.append("")
        }
        let sectionText = section.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? sectionText : body + "\n\n" + sectionText
    }

    /// Remove the managed header line and screen-text section,
    /// leaving the LLM-authored body.
    static func strippingManaged(from markdown: String) -> String {
        var text = markdown
        if let markerRange = text.range(of: screenTextMarker) {
            text = String(text[..<markerRange.lowerBound])
        }
        var lines = text.components(separatedBy: "\n")
        // Managed header is the first non-empty line when present.
        if let first = lines.firstIndex(where: {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) {
            let line = lines[first].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("> 来源：") || line.hasPrefix("> Source:") {
                lines.remove(at: first)
            }
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prompt context block for minutes/insight/QA. Empty when
    /// there is nothing bound — prompts stay byte-identical to the
    /// pre-perception shape in that case.
    static func contextBlock(source: AttachedWindowContext?,
                             screenTexts: [ScreenTextEntry],
                             isChinese: Bool) -> String {
        var parts: [String] = []
        if let source, !source.sourceLabel.isEmpty {
            parts.append(isChinese
                ? "来源窗口：\(source.sourceLabel)"
                : "Source window: \(source.sourceLabel)")
        }
        // Latest entries within a character budget: continuous
        // watching can accrue many frames; prompts stay bounded
        // and the freshest screen state wins.
        var entries: [ScreenTextEntry] = []
        var budget = 12000
        for entry in OCRTextCleaner.deduped(screenTexts)
            .filter({ !$0.text.isEmpty }).reversed() {
            if entry.text.count > budget, !entries.isEmpty { break }
            budget -= entry.text.count
            entries.insert(entry, at: 0)
            if budget <= 0 { break }
        }
        if !entries.isEmpty {
            let heading = isChinese
                ? "画面文字（吸附期间持续本地 OCR，可能有识别误差；与逐字稿一起理解）："
                : "Screen text (continuous local OCR while attached; may contain recognition errors; read together with the transcript):"
            let body = entries.map { entry -> String in
                let stamp = timestamp(entry.capturedAt,
                                      timeZone: .current)
                return entry.sourceLabel.isEmpty
                    ? "[\(stamp)]\n\(entry.text)"
                    : "[\(entry.sourceLabel) · \(stamp)]\n\(entry.text)"
            }.joined(separator: "\n---\n")
            parts.append(heading + "\n" + body)
        }
        return parts.joined(separator: "\n\n")
    }

    private static let utcStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let localStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        if timeZone == .current {
            return localStampFormatter.string(from: date)
        }
        if timeZone.secondsFromGMT() == 0 {
            return utcStampFormatter.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Seen timeline (所见时间线 presentation)
//
// Carlton's field feedback (2026-12-25): switching to the 所见
// minutes page flashed an initialization state, then loaded.
// Root cause: the daily record is a stream of up to 300 OCR
// entries, but the page rendered it as one giant Markdown
// document — every view recreation re-parsed it off-main and
// showed a plain-text prefix until the parse landed, and the
// first frame paid for laying out thousands of blocks.
//
// The fix is presentation, not storage: minutes.md stays the
// on-disk format (no migration), but a document carrying the
// managed screen-text section is parsed once into a structured
// timeline — LLM summary on top, one card per OCR entry — and
// rendered lazily, so the first frame only ever builds the
// visible cards. Parsing is a single linear scan, cheap enough
// to run synchronously on a cache miss (measured on a synthetic
// 300-entry record), and MinutesTimelineCache makes every
// revisit (tab switch, session switch, window re-summon) a
// cache hit applied in the view's first frame: no placeholder,
// no prefix, no swap. Ordinary meeting minutes without the
// managed section parse to nil and keep the Markdown renderer.

struct SeenTimelineEntry: Identifiable, Equatable, Sendable {
    /// Chronological index in the stored document (stable
    /// across the newest-first display order).
    var id: Int
    /// "腾讯会议 · 周会"; empty when the entry had no label.
    var source: String
    /// "2026-12-25 09:41" exactly as composed.
    var timestamp: String
    var text: String
    /// Whitespace-collapsed head of the text for the card face;
    /// the full text stays one tap away (expand).
    var preview: String
    var hasMore: Bool

    var timeLabel: String { String(timestamp.suffix(5)) }
    var dateLabel: String { String(timestamp.prefix(10)) }
}

struct SeenTimeline: Equatable, Sendable {
    /// LLM-authored minutes body above the screen-text section
    /// (managed header stripped); empty for a pure 所见 record.
    var summaryMarkdown: String
    /// Chronological, as stored. Views display newest first.
    var entries: [SeenTimelineEntry]
    var distinctSources: Int
}

enum SeenTimelineParser {
    static let previewLimit = 280

    /// Parse a minutes document carrying the managed
    /// screen-text section. Nil when there is no such section
    /// or it holds no attributable entries (the caller falls
    /// back to the Markdown renderer — never a blank page).
    static func parse(_ markdown: String) -> SeenTimeline? {
        guard let marker = markdown.range(
            of: MinutesSourceComposer.screenTextMarker)
        else { return nil }
        let section = markdown[marker.upperBound...]
        // Lines scanned on UTF-8 bytes, zero-copy: a 300-entry
        // day is ~12k lines / ~900 KB, and grapheme-aware
        // splitting (or components(separatedBy:) bridging every
        // line to a fresh String) dominated the parse.
        var entries: [SeenTimelineEntry] = []
        entries.reserveCapacity(64)
        var current: (source: String, timestamp: String)?
        var bodyStart: String.Index?
        var previousBlank = true

        func flush(upTo end: String.Index) {
            guard let current, let bodyStart else { return }
            var raw = section[bodyStart..<end]
            while let first = raw.first, first.isWhitespace {
                raw = raw.dropFirst()
            }
            while let last = raw.last, last.isWhitespace {
                raw = raw.dropLast()
            }
            guard !raw.isEmpty else { return }
            let text = String(raw)
            let (preview, previewCount) =
                collapsedPreview(of: text)
            entries.append(SeenTimelineEntry(
                id: entries.count,
                source: current.source,
                timestamp: current.timestamp,
                text: text,
                preview: preview,
                hasMore: previewCount >= previewLimit
                    || text.utf8.count
                        > preview.utf8.count + 40))
        }

        var lineStart = section.startIndex
        while lineStart < section.endIndex {
            let lineEnd = section.utf8[lineStart...]
                .firstIndex(of: 0x0A) ?? section.endIndex
            let line = section[lineStart..<lineEnd]
            lineStart = lineEnd < section.endIndex
                ? section.index(after: lineEnd) : section.endIndex
            // No per-line trimming allocation: attribution and
            // heading lines have the composer's exact shape,
            // and blankness stops at the first visible byte.
            if current == nil, entries.isEmpty,
               line == "## 画面文字" || line == "## Screen Text" {
                previousBlank = true
                continue
            }
            // An attribution line only opens an entry after a
            // blank line (the composer's shape), so OCR text
            // quoting a similar line mid-entry cannot split it.
            if previousBlank, line.hasPrefix("> "),
               let attribution = parseAttribution(line) {
                flush(upTo: line.startIndex)
                current = attribution
                bodyStart = line.endIndex
                previousBlank = false
                continue
            }
            previousBlank = line.utf8.allSatisfy {
                $0 == 0x20 || $0 == 0x09 || $0 == 0x0D
            }
        }
        flush(upTo: section.endIndex)
        guard !entries.isEmpty else { return nil }
        return SeenTimeline(
            summaryMarkdown: summary(
                before: markdown[..<marker.lowerBound]),
            entries: entries,
            distinctSources: Set(entries.map(\.source)
                .filter { !$0.isEmpty }).count)
    }

    /// Whitespace-collapsed head of the entry text, built
    /// character by character with an early stop at the limit
    /// (splitting + joining the first 1,200 chars per entry
    /// cost more than the rest of the parse combined).
    private static func collapsedPreview(
        of text: String) -> (String, Int) {
        var preview = ""
        preview.reserveCapacity(previewLimit)
        var count = 0
        var pendingSpace = false
        for char in text {
            if char.isWhitespace {
                pendingSpace = count > 0
                continue
            }
            if pendingSpace {
                preview.append(" ")
                count += 1
                pendingSpace = false
            }
            preview.append(char)
            count += 1
            if count >= previewLimit { break }
        }
        return (preview, count)
    }

    /// LLM body above the marker with the managed source
    /// header removed — the prefix only, never a second scan
    /// of the whole document.
    private static func summary(before prefix: Substring) -> String {
        var lines = prefix.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: {
            !$0.allSatisfy { $0.isWhitespace }
        }) {
            let line = lines[first]
                .trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("> 来源：")
                || line.hasPrefix("> Source:") {
                lines.remove(at: first)
            }
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "> 来源：腾讯会议 · 周会 · 2026-12-25 09:41",
    /// "> Source: Zoom · 2026-12-25 09:41", or "> 2026-12-25 09:41".
    private static func parseAttribution(
        _ line: Substring
    ) -> (source: String, timestamp: String)? {
        guard line.hasPrefix("> ") else { return nil }
        let rest = String(line.dropFirst(2))
        guard rest.count >= 16 else { return nil }
        let stamp = String(rest.suffix(16))
        guard isTimestamp(stamp) else { return nil }
        var source = String(rest.dropLast(16))
        if source.hasSuffix(" · ") { source = String(source.dropLast(3)) }
        else if !source.isEmpty { return nil }
        if source.hasPrefix("来源：") { source = String(source.dropFirst(3)) }
        if source.hasPrefix("Source: ") { source = String(source.dropFirst(8)) }
        return (source.trimmingCharacters(in: .whitespaces), stamp)
    }

    /// "yyyy-MM-dd HH:mm" shape check (digits + separators).
    private static func isTimestamp(_ s: String) -> Bool {
        let chars = Array(s)
        guard chars.count == 16 else { return false }
        for (index, char) in chars.enumerated() {
            switch index {
            case 4, 7: guard char == "-" else { return false }
            case 10: guard char == " " else { return false }
            case 13: guard char == ":" else { return false }
            default: guard char.isNumber else { return false }
            }
        }
        return true
    }
}

/// Last-few parsed timelines keyed by the exact document, so
/// recreating the minutes view (tab switch, window re-summon,
/// switching back to a viewed record) renders the timeline in
/// its first frame instead of re-parsing behind a placeholder.
/// Negative results are cached too: an ordinary meeting's
/// minutes must not re-scan for the marker on every revisit.
/// Thread-safe; the library prewarms it off-main while loading
/// a large record, before the minutes are published.
final class MinutesTimelineCache: @unchecked Sendable {
    static let shared = MinutesTimelineCache()
    private let lock = NSLock()
    private var entries: [(markdown: String, timeline: SeenTimeline?)] = []
    private let capacity = 6

    /// Byte-exact document identity. String == on a ~900 KB
    /// Chinese document walks grapheme clusters (~4.6 ms
    /// measured); UTF-8 byte comparison is a memcmp.
    private static func sameDocument(
        _ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count
            && a.utf8.elementsEqual(b.utf8)
    }

    func timeline(for markdown: String) -> SeenTimeline? {
        lock.lock()
        if let hit = entries.firstIndex(where: {
            Self.sameDocument($0.markdown, markdown)
        }) {
            let found = entries.remove(at: hit)
            entries.append(found)
            lock.unlock()
            return found.timeline
        }
        lock.unlock()
        let parsed = SeenTimelineParser.parse(markdown)
        lock.lock()
        entries.removeAll {
            Self.sameDocument($0.markdown, markdown)
        }
        entries.append((markdown, parsed))
        while entries.count > capacity { entries.removeFirst() }
        lock.unlock()
        return parsed
    }
}

enum ScreenTextSessionTarget: Equatable {
    case liveSession
    case dailyScreenWatch
}

enum ScreenTextSessionIsolation {
    static func target(sessionActive: Bool, sessionFinalizing: Bool) -> ScreenTextSessionTarget {
        (sessionActive || sessionFinalizing) ? .liveSession : .dailyScreenWatch
    }

    /// Screen content captured before starting a recording belongs strictly to
    /// today's standalone `所见记录` (`dailyScreenWatch`) and must never carry
    /// over into a subsequent meeting/memo recording or its summary.
    static let inheritPreSessionEntriesOnBegin = false
}

