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
final class PartialCommitTracker {
    private var previousPartialText: [Track: String] = [:]
    private var committedPrefix: [Track: String] = [:]
    private var committedCount: [Track: Int] = [:]
    private var committedEnd: [Track: Double] = [:]

    func reset() {
        previousPartialText.removeAll()
        committedPrefix.removeAll()
        committedCount.removeAll()
        committedEnd.removeAll()
    }

    /// Process a streaming `partial` segment.
    /// Returns newly stabilized complete sentences to commit immediately,
    /// plus the remaining partial segment to display in the preview row.
    func processPartial(_ partial: Segment) -> (newlyCommitted: [Segment], remainingPartial: Segment?) {
        let track = partial.track
        let fullText = partial.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return ([], nil) }

        let prevFull = previousPartialText[track] ?? ""
        previousPartialText[track] = fullText

        let alreadyCommitted = committedPrefix[track] ?? ""
        let uncommitedText: String
        if !alreadyCommitted.isEmpty, fullText.hasPrefix(alreadyCommitted) {
            uncommitedText = String(fullText.dropFirst(alreadyCommitted.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            uncommitedText = fullText
        }

        let (completeNow, remainder) = TranscriptSplitter.extractCompletePrefix(from: uncommitedText)
        let prevUncommitted: String
        if !alreadyCommitted.isEmpty, prevFull.hasPrefix(alreadyCommitted) {
            prevUncommitted = String(prevFull.dropFirst(alreadyCommitted.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            prevUncommitted = prevFull
        }

        var committedNow: [Segment] = []
        if let firstSentence = completeNow.first,
           firstSentence.count >= 4,
           prevUncommitted.hasPrefix(firstSentence),
           (!remainder.isEmpty || completeNow.count > 1) {
            // Sentence has been stable across two consecutive partials and the
            // speaker has already moved past it -> commit early!
            let baseStart = max(partial.start, committedEnd[track] ?? partial.start)
            let ratio = Double(firstSentence.count) / Double(max(uncommitedText.count, 1))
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
            let newPrefix = alreadyCommitted.isEmpty
                ? firstSentence
                : (alreadyCommitted + " " + firstSentence)
            committedPrefix[track] = newPrefix
            committedCount[track, default: 0] += 1
            committedEnd[track] = estEnd
        }

        let updatedPrefix = committedPrefix[track] ?? ""
        let displayText: String
        if !updatedPrefix.isEmpty, fullText.hasPrefix(updatedPrefix) {
            displayText = String(fullText.dropFirst(updatedPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if !updatedPrefix.isEmpty {
            // Fallback: strip by sentence count if prefix slightly shifted.
            let all = TranscriptSplitter.splitSentences(from: partial)
            let skip = min(committedCount[track] ?? 0, all.count)
            displayText = all.dropFirst(skip).map { $0.text }.joined(separator: " ")
        } else {
            displayText = fullText
        }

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
        let alreadyCommitted = committedPrefix[track] ?? ""
        let alreadyCount = committedCount[track] ?? 0
        let lastEnd = committedEnd[track] ?? segment.start

        // Reset tracker for the next utterance.
        previousPartialText[track] = nil
        committedPrefix[track] = nil
        committedCount[track] = nil
        committedEnd[track] = nil

        let fullText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return [] }

        if !alreadyCommitted.isEmpty {
            if fullText.hasPrefix(alreadyCommitted) {
                let tail = String(fullText.dropFirst(alreadyCommitted.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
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
            } else {
                let split = TranscriptSplitter.splitSentences(from: segment)
                guard alreadyCount < split.count else { return [] }
                return Array(split.dropFirst(alreadyCount))
            }
        }

        return TranscriptSplitter.splitSentences(from: segment)
    }
}
