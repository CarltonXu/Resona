import Foundation

/// Splits multi-sentence ASR segments at sentence-ending punctuation
/// and tracks stable sentence prefixes during streaming partials so
/// completed sentences can be finalized and translated early.
enum TranscriptSplitter {
    private static let sentenceEndings: Set<Character> = ["。", "？", "！", ".", "?", "!"]

    /// Split a segment containing multiple sentences into individual short segments,
    /// interpolating `start` and `end` proportionally by character count.
    static func splitSentences(from segment: Segment) -> [Segment] {
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        let parts = extractSentences(from: text)
        guard parts.count > 1 else { return [segment] }

        let totalChars = max(parts.reduce(0) { $0 + $1.count }, 1)
        let totalDuration = max(segment.end - segment.start, 0)
        var cursor = segment.start
        var result: [Segment] = []

        for (index, part) in parts.enumerated() {
            let ratio = Double(part.count) / Double(totalChars)
            let partEnd = (index == parts.count - 1)
                ? segment.end
                : min(segment.end, cursor + totalDuration * ratio)
            result.append(Segment(
                track: segment.track,
                start: (cursor * 1000).rounded() / 1000,
                end: (partEnd * 1000).rounded() / 1000,
                language: segment.language,
                rawText: part,
                text: part,
                isPartial: segment.isPartial,
                speakerID: segment.speakerID,
                speakerName: segment.speakerName,
                speakerRole: segment.speakerRole,
                tempEmbedding: index == 0 ? segment.tempEmbedding : nil
            ))
            cursor = partEnd
        }
        return result
    }

    /// Extract complete sentences ending with `。？！.?!`, leaving any trailing
    /// incomplete clause in `remainder`. Protects decimal numbers like `3.5`.
    static func extractCompletePrefix(from text: String) -> (complete: [String], remainder: String) {
        let chars = Array(text)
        var sentences: [String] = []
        var startIdx = 0

        for i in 0..<chars.count {
            let ch = chars[i]
            guard sentenceEndings.contains(ch) else { continue }
            if ch == "." && isDecimalOrAbbrevDot(chars: chars, index: i) {
                continue
            }
            // Consume consecutive punctuation (e.g. `...` or `？！`).
            var endIdx = i
            while endIdx + 1 < chars.count && sentenceEndings.contains(chars[endIdx + 1]) {
                endIdx += 1
            }
            if endIdx > i && ch == "." {
                // Avoid splitting on ellipsis `...` in the middle of an utterance.
                continue
            }
            let slice = String(chars[startIdx...i]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                sentences.append(slice)
            }
            startIdx = i + 1
        }

        let remainder = startIdx < chars.count
            ? String(chars[startIdx..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        return (sentences, remainder)
    }

    private static func extractSentences(from text: String) -> [String] {
        let (complete, remainder) = extractCompletePrefix(from: text)
        if remainder.isEmpty {
            return complete
        }
        return complete + [remainder]
    }

    private static func isDecimalOrAbbrevDot(chars: [Character], index i: Int) -> Bool {
        let prevIsDigit = i > 0 && chars[i - 1].isNumber
        let nextIsDigit = i + 1 < chars.count && chars[i + 1].isNumber
        if prevIsDigit && nextIsDigit { return true }
        // English period mid-word without trailing space is usually a domain/version (e.g. v0.9).
        if i + 1 < chars.count && !chars[i + 1].isWhitespace && !sentenceEndings.contains(chars[i + 1]) {
            return true
        }
        return false
    }
}

/// Tracks per-track streaming partial previews and promotes stable completed
/// sentences before the VAD segment ends, preventing duplicates when the final
/// segment later arrives.
///
/// The commit cursor is the list of sentences already promoted for the
/// current utterance — not a joined prefix string. Matching a new partial
/// against the cursor ignores whitespace, so Chinese text (no spaces
/// between sentences) and English text (spaces) follow the same rule, and
/// no separator is ever invented. Alignment also ignores sentence-ending
/// punctuation, so split/merge revisions of committed text still align;
/// a sentence inserted before the committed text is dropped rather than
/// duplicating it. Only when ASR rewrites the committed wording itself
/// does the tracker fall back to skipping by sentence count and suppress
/// further early commits for this utterance.
final class PartialCommitTracker {
    private var previousUncommittedText: [Track: String] = [:]
    private var committedSentences: [Track: [String]] = [:]
    private var committedEnd: [Track: Double] = [:]
    private var earlyCommitSuppressed: [Track: Bool] = [:]

    func reset() {
        previousUncommittedText.removeAll()
        committedSentences.removeAll()
        committedEnd.removeAll()
        earlyCommitSuppressed.removeAll()
    }

    private func resetTrack(_ track: Track) {
        previousUncommittedText[track] = nil
        committedSentences[track] = nil
        committedEnd[track] = nil
        earlyCommitSuppressed[track] = nil
    }

    /// Alignment form for cursor matching: whitespace and sentence-ending
    /// punctuation are ignored, so ASR inserting/removing a sentence
    /// boundary inside already-committed text (split/merge revision)
    /// still aligns instead of duplicating or swallowing content.
    private static func normalized(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && !"。？！.?!".contains($0) })
    }

    /// The part of `fullText` after the committed sentences, or nil when
    /// the committed cursor cannot be located at all (ASR rewrote the
    /// committed wording). If ASR inserted a sentence before the
    /// committed text, the cursor is located inside the full text and
    /// only what follows it is returned: the inserted sentence is
    /// dropped rather than duplicating the committed one.
    private static func remainder(of fullText: String, after committed: [String]) -> String? {
        let target = committed.map { normalized($0) }.joined()
        guard !target.isEmpty else { return fullText }
        // Kept (alignment-relevant) characters with their original index,
        // so a normalized offset can be mapped back into `fullText`.
        var kept: [(character: Character, index: String.Index)] = []
        var index = fullText.startIndex
        while index < fullText.endIndex {
            let character = fullText[index]
            if !character.isWhitespace && !"。？！.?!".contains(character) {
                kept.append((character, index))
            }
            index = fullText.index(after: index)
        }
        let normalizedFull = String(kept.map { $0.character })
        // Locate the cursor only at a sentence boundary: a match starting
        // mid-sentence (inserted sentence containing the committed text)
        // would produce fragments and duplicates, so keep searching.
        var searchStart = normalizedFull.startIndex
        var matchRange: Range<String.Index>?
        while let range = normalizedFull.range(
            of: target, range: searchStart..<normalizedFull.endIndex) {
            let offset = normalizedFull.distance(
                from: normalizedFull.startIndex, to: range.lowerBound)
            if offset == 0 {
                matchRange = range
                break
            }
            // Character before the match in the original text must be a
            // sentence ending or whitespace for this to be a boundary.
            let beforeIndex = kept[offset - 1].index
            let afterBefore = fullText.index(after: beforeIndex)
            if afterBefore < fullText.endIndex,
               fullText[afterBefore].isWhitespace
                || "。？！.?!".contains(fullText[afterBefore]) {
                matchRange = range
                break
            }
            searchStart = normalizedFull.index(after: range.lowerBound)
        }
        guard let range = matchRange else { return nil }
        let consumed = normalizedFull.distance(
            from: normalizedFull.startIndex, to: range.upperBound)
        guard consumed < kept.count else { return "" }
        // Skip the committed sentence's own trailing punctuation/space,
        // which alignment ignored, so it does not leak into the remainder.
        var remainderStart = fullText.index(after: kept[consumed - 1].index)
        while remainderStart < fullText.endIndex,
              fullText[remainderStart].isWhitespace
                || "。？！.?!".contains(fullText[remainderStart]) {
            remainderStart = fullText.index(after: remainderStart)
        }
        return String(fullText[remainderStart...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Display/fallback remainder when the cursor no longer matches:
    /// skip the first `count` sentences by position.
    private static func remainderBySentenceCount(of fullText: String, skipping count: Int) -> String {
        let (complete, remainder) = TranscriptSplitter.extractCompletePrefix(from: fullText)
        var parts = complete
        if !remainder.isEmpty { parts.append(remainder) }
        guard count < parts.count else { return "" }
        return parts.dropFirst(count).joined(separator: " ")
    }

    /// Process a streaming `partial` segment.
    /// Returns newly stabilized complete sentences to commit immediately,
    /// plus the remaining partial segment to display in the preview row.
    func processPartial(_ partial: Segment) -> (newlyCommitted: [Segment], remainingPartial: Segment?) {
        let track = partial.track
        let fullText = partial.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return ([], nil) }

        let committed = committedSentences[track] ?? []
        let uncommittedText: String
        if let remainder = Self.remainder(of: fullText, after: committed) {
            uncommittedText = remainder
        } else {
            // ASR revised text we already committed. Never commit again
            // for this utterance; show only what follows by sentence count.
            earlyCommitSuppressed[track] = true
            uncommittedText = Self.remainderBySentenceCount(
                of: fullText, skipping: committed.count)
        }

        let (completeNow, remainder) = TranscriptSplitter.extractCompletePrefix(from: uncommittedText)
        let prevUncommitted = previousUncommittedText[track] ?? ""

        var committedNow: [Segment] = []
        if earlyCommitSuppressed[track] != true,
           let firstSentence = completeNow.first,
           firstSentence.count >= 4,
           Self.normalized(prevUncommitted).hasPrefix(Self.normalized(firstSentence)),
           (!remainder.isEmpty || completeNow.count > 1) {
            // Sentence has been stable across two consecutive partials and the
            // speaker has already moved past it -> commit early!
            let baseStart = max(partial.start, committedEnd[track] ?? partial.start)
            let ratio = Double(firstSentence.count) / Double(max(uncommittedText.count, 1))
            let estEnd = min(partial.end, baseStart + max(partial.end - baseStart, 0.3) * ratio)
            let seg = Segment(
                track: track,
                start: (baseStart * 1000).rounded() / 1000,
                end: (estEnd * 1000).rounded() / 1000,
                language: partial.language,
                rawText: firstSentence,
                text: firstSentence,
                isPartial: false
            )
            committedNow.append(seg)
            committedSentences[track, default: []].append(firstSentence)
            committedEnd[track] = estEnd
        }

        let updatedCommitted = committedSentences[track] ?? []
        let displayText = Self.remainder(of: fullText, after: updatedCommitted)
            ?? Self.remainderBySentenceCount(of: fullText, skipping: updatedCommitted.count)
        previousUncommittedText[track] = displayText

        let remaining: Segment? = displayText.isEmpty ? nil : Segment(
            track: track,
            start: committedEnd[track] ?? partial.start,
            end: partial.end,
            language: partial.language,
            rawText: displayText,
            text: displayText,
            isPartial: true
        )
        return (committedNow, remaining)
    }

    /// Process a final VAD segment, stripping any sentences already early-committed
    /// during this utterance and splitting the remainder into clean short sentences.
    func processFinal(_ segment: Segment) -> [Segment] {
        let track = segment.track
        let committed = committedSentences[track] ?? []
        let lastEnd = committedEnd[track] ?? segment.start

        // Reset tracker for the next utterance.
        resetTrack(track)

        let fullText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return [] }
        guard !committed.isEmpty else {
            return TranscriptSplitter.splitSentences(from: segment)
        }

        if let tail = Self.remainder(of: fullText, after: committed) {
            guard !tail.isEmpty else { return [] }
            let tailSeg = Segment(
                track: track,
                start: min(max(lastEnd, segment.start), segment.end),
                end: segment.end,
                language: segment.language,
                rawText: tail,
                text: tail,
                isPartial: false,
                speakerID: segment.speakerID,
                speakerName: segment.speakerName,
                speakerRole: segment.speakerRole,
                tempEmbedding: segment.tempEmbedding
            )
            return TranscriptSplitter.splitSentences(from: tailSeg)
        }

        // ASR revised committed text: dedupe by sentence position. If the
        // final has no sentences beyond the committed count, returning
        // nothing avoids duplicates (the committed text stands).
        let split = TranscriptSplitter.splitSentences(from: segment)
        guard committed.count < split.count else { return [] }
        return Array(split.dropFirst(committed.count))
    }
}
