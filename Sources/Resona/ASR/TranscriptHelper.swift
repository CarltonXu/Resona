import Foundation

/// Splits multi-sentence ASR segments at sentence-ending punctuation
/// and tracks stable sentence prefixes during streaming partials so
/// completed sentences can be finalized and translated early.
enum TranscriptSplitter {
    private static let sentenceEndings: Set<Character> = ["。", "？", "！", ".", "?", "!"]
    private static let minimumSpeakerSplitDuration = 0.5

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

    static func splitAtSpeakerChanges(_ sentences: [Segment], source: Segment) -> [Segment] {
        guard !source.speakerLocked, !source.speakerWindows.isEmpty else { return sentences }
        let points = SpeakerTimeline.changePoints(source: source)
            .filter { $0 > source.start && $0 < source.end }
            .sorted()
        guard !points.isEmpty else { return sentences }

        var result: [Segment] = []
        for sentence in sentences {
            guard !sentence.speakerLocked else {
                result.append(sentence)
                continue
            }
            let cuts = points.filter {
                $0 - sentence.start >= minimumSpeakerSplitDuration
                    && sentence.end - $0 >= minimumSpeakerSplitDuration
            }
            guard !cuts.isEmpty else {
                result.append(sentence)
                continue
            }
            result.append(contentsOf: split(sentence, at: cuts))
        }
        return result
    }

    private static func split(_ sentence: Segment, at points: [Double]) -> [Segment] {
        let text = sentence.text
        let characters = Array(text)
        guard characters.count > 1,
              sentence.end > sentence.start else { return [sentence] }

        let naturalBoundaries: Set<Character> = [",", "，", ";", "；", "、", ":", "："]
        var parts: [(text: String, end: Double)] = []
        var startIndex = 0
        var startTime = sentence.start
        var remainingPoints = points

        while let point = remainingPoints.first,
              point > startTime,
              point < sentence.end,
              startIndex < characters.count - 1 {
            if point - startTime < minimumSpeakerSplitDuration
                || sentence.end - point < minimumSpeakerSplitDuration {
                remainingPoints.removeFirst()
                continue
            }
            if let nextPoint = remainingPoints.dropFirst().first,
               nextPoint - point < minimumSpeakerSplitDuration {
                remainingPoints.removeFirst()
                continue
            }
            let duration = max(sentence.end - startTime, 0.001)
            let ratio = min(max((point - startTime) / duration, 0), 1)
            let targetIndex = min(max(Int((Double(characters.count - startIndex) * ratio).rounded()), 1), characters.count - startIndex - 1)
            let candidates = (startIndex..<(characters.count - 1)).filter {
                isNaturalBoundary(characters, at: $0, allowed: naturalBoundaries)
            }
            guard let boundary = candidates.min(by: {
                abs($0 - (startIndex + targetIndex)) < abs($1 - (startIndex + targetIndex))
            }), abs(boundary - (startIndex + targetIndex)) <= max(8, characters.count / 5) else {
                remainingPoints.removeFirst()
                continue
            }

            let endIndex = boundary + 1
            let part = String(characters[startIndex..<endIndex])
            guard !part.isEmpty else {
                remainingPoints.removeFirst()
                continue
            }
            parts.append((part, point))
            startIndex = endIndex
            startTime = point
            remainingPoints.removeFirst()
        }

        guard !parts.isEmpty, startIndex < characters.count else { return [sentence] }
        let tail = String(characters[startIndex...])
        guard !tail.isEmpty else { return [sentence] }

        var result: [Segment] = []
        let textParts = parts.map(\.text) + [tail]
        let rawParts = rawSlices(
            rawText: sentence.rawText,
            text: sentence.text,
            parts: textParts
        )
        var cursor = sentence.start
        for (index, part) in parts.enumerated() {
            let end = min(max(part.end, cursor), sentence.end)
            result.append(copy(
                sentence,
                rawText: rawParts[index],
                text: part.text,
                start: cursor,
                end: end,
                keepID: index == 0
            ))
            cursor = end
        }
        result.append(copy(
            sentence,
            rawText: rawParts[rawParts.count - 1],
            text: tail,
            start: cursor,
            end: sentence.end,
            keepID: false
        ))
        return result
    }

    private static func rawSlices(rawText: String, text: String, parts: [String]) -> [String] {
        guard rawText != text, !rawText.isEmpty, !text.isEmpty else {
            return rawText.isEmpty ? parts.map { _ in "" } : parts
        }
        let rawCharacters = Array(rawText)
        let textCount = max(text.count, 1)
        var result: [String] = []
        var start = 0
        var consumedText = 0
        for (index, part) in parts.enumerated() {
            consumedText += part.count
            let end = index == parts.count - 1
                ? rawCharacters.count
                : min(rawCharacters.count, max(start, Int((Double(consumedText) / Double(textCount) * Double(rawCharacters.count)).rounded())))
            result.append(String(rawCharacters[start..<end]))
            start = end
        }
        return result
    }

    private static func isNaturalBoundary(
        _ characters: [Character], at index: Int, allowed: Set<Character>
    ) -> Bool {
        let character = characters[index]
        guard allowed.contains(character) else { return false }
        guard index > 0, index + 1 < characters.count else { return false }
        if character == "," || character == "，" {
            if characters[index - 1].isNumber && characters[index + 1].isNumber {
                return false
            }
        }
        if character == ":" || character == "：" {
            if characters[index - 1].isNumber && characters[index + 1].isNumber {
                return false
            }
        }
        return true
    }

    private static func copy(
        _ sentence: Segment, rawText: String, text: String,
        start: Double, end: Double, keepID: Bool
    ) -> Segment {
        Segment(
            id: keepID ? sentence.id : UUID(),
            track: sentence.track,
            start: start,
            end: end,
            language: sentence.language,
            rawText: rawText,
            text: text,
            translation: keepID ? sentence.translation : nil,
            translationError: keepID ? sentence.translationError : nil,
            isPartial: sentence.isPartial,
            speakerID: sentence.speakerID,
            speakerName: sentence.speakerName,
            speakerRole: sentence.speakerRole,
            speakerLocked: sentence.speakerLocked,
            tempEmbedding: keepID ? sentence.tempEmbedding : nil,
            speakerWindows: keepID ? sentence.speakerWindows : []
        )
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
            let rawSlice = String(chars[startIdx...i]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let clean = LiveTranscriptPurifier.purify(rawSlice) {
                sentences.append(clean)
            }
            startIdx = i + 1
        }

        let rawRemainder = startIdx < chars.count
            ? String(chars[startIdx..<chars.count]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        let remainder = LiveTranscriptPurifier.purify(rawRemainder) ?? ""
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
    private var committedSegmentIDs: [Track: [UUID]] = [:]
    private var committedEnd: [Track: Double] = [:]
    private var earlyCommitSuppressed: [Track: Bool] = [:]
    private var finalEvidenceIDs: [Track: [UUID]] = [:]

    func reset() {
        previousUncommittedText.removeAll()
        committedSentences.removeAll()
        committedSegmentIDs.removeAll()
        committedEnd.removeAll()
        earlyCommitSuppressed.removeAll()
        finalEvidenceIDs.removeAll()
    }

    private func resetTrack(_ track: Track) {
        previousUncommittedText[track] = nil
        committedSentences[track] = nil
        committedSegmentIDs[track] = nil
        committedEnd[track] = nil
        earlyCommitSuppressed[track] = nil
    }

    private static let boundaryPunctuation: Set<Character> = [
        "。", "？", "！", ".", "?", "!", "，", "、", "；", "：", ",", ";", ":", "…", "—", "-"
    ]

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
        // Locate the cursor only at a sentence/clause boundary: a match starting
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
            // clause/sentence ending or whitespace for this to be a boundary.
            let beforeIndex = kept[offset - 1].index
            let afterBefore = fullText.index(after: beforeIndex)
            if afterBefore < fullText.endIndex,
               fullText[afterBefore].isWhitespace
                || boundaryPunctuation.contains(fullText[afterBefore]) {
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
            committedSegmentIDs[track, default: []].append(seg.id)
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
        finalEvidenceIDs[track] = committedSegmentIDs[track] ?? []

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

        // ASR revised committed text: first try anchoring on the last
        // committed sentence (protects when earlier sentences were revised or
        // clipped out of the rolling preview window).
        if committed.count > 1,
           let lastCommitted = committed.last,
           let tailAfterLast = Self.remainder(of: fullText, after: [lastCommitted]) {
            guard !tailAfterLast.isEmpty else { return [] }
            let tailSeg = Segment(
                track: track,
                start: min(max(lastEnd, segment.start), segment.end),
                end: segment.end,
                language: segment.language,
                rawText: tailAfterLast,
                text: tailAfterLast,
                isPartial: false,
                speakerID: segment.speakerID,
                speakerName: segment.speakerName,
                speakerRole: segment.speakerRole,
                tempEmbedding: segment.tempEmbedding
            )
            return TranscriptSplitter.splitSentences(from: tailSeg)
        }

        // Dedupe by sentence position when sentences stayed split.
        let split = TranscriptSplitter.splitSentences(from: segment)
        if committed.count < split.count {
            return Array(split.dropFirst(committed.count))
        }

        // Punctuation-merge safeguard: when final merges punctuation so
        // `split.count <= committed.count` yet contains substantial trailing
        // speech beyond the committed characters, recover that tail instead of
        // swallowing the rest of the utterance.
        if let recovered = Self.recoverUncommittedTail(
            from: fullText,
            committed: committed,
            segment: segment,
            lastCommittedEnd: lastEnd
        ) {
            return TranscriptSplitter.splitSentences(from: recovered)
        }
        return []
    }

    /// IDs of early-committed sentences belonging to the final VAD interval.
    /// The final embedding is one utterance-level evidence sample, so callers
    /// must store it once and may fan out only its resolved speaker metadata.
    func takeFinalEvidenceSegmentIDs(for track: Track) -> [UUID] {
        finalEvidenceIDs.removeValue(forKey: track) ?? []
    }

    private static func recoverUncommittedTail(
        from fullText: String,
        committed: [String],
        segment: Segment,
        lastCommittedEnd: Double
    ) -> Segment? {
        let committedNormCount = committed.reduce(0) { $0 + normalized($1).count }
        guard committedNormCount > 0 else { return nil }
        var keptIndices: [String.Index] = []
        var idx = fullText.startIndex
        while idx < fullText.endIndex {
            let ch = fullText[idx]
            if !ch.isWhitespace && !"。？！.?!".contains(ch) {
                keptIndices.append(idx)
            }
            idx = fullText.index(after: idx)
        }
        guard keptIndices.count > committedNormCount + 4 else { return nil }

        let basePos = committedNormCount - 1
        var cutIdx = fullText.index(after: keptIndices[basePos])
        let lowerBound = max(0, basePos - 2)
        let upperBound = min(keptIndices.count - 1, basePos + 5)
        for probe in lowerBound...upperBound {
            let afterProbe = fullText.index(after: keptIndices[probe])
            if afterProbe < fullText.endIndex,
               fullText[afterProbe].isWhitespace
                || boundaryPunctuation.contains(fullText[afterProbe]) {
                cutIdx = afterProbe
                break
            }
        }
        while cutIdx < fullText.endIndex,
              fullText[cutIdx].isWhitespace
                || boundaryPunctuation.contains(fullText[cutIdx]) {
            cutIdx = fullText.index(after: cutIdx)
        }
        guard cutIdx < fullText.endIndex else { return nil }
        let rawTail = String(fullText[cutIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cleanTail = LiveTranscriptPurifier.purify(rawTail), !cleanTail.isEmpty else {
            return nil
        }
        return Segment(
            track: segment.track,
            start: min(max(lastCommittedEnd, segment.start), segment.end),
            end: segment.end,
            language: segment.language,
            rawText: cleanTail,
            text: cleanTail,
            isPartial: false,
            speakerID: segment.speakerID,
            speakerName: segment.speakerName,
            speakerRole: segment.speakerRole,
            tempEmbedding: segment.tempEmbedding
        )
    }
}

enum TranscriptEvidenceBackfill {
    static func apply(
        embedding: [Float],
        speakerID: String?,
        speakerName: String?,
        speakerRole: String?,
        segments: inout [Segment],
        embeddingsBySegmentID: inout [UUID: [Float]]
    ) {
        for index in segments.indices {
            embeddingsBySegmentID[segments[index].id] = embedding
        }
        for index in segments.indices where !segments[index].speakerLocked {
            segments[index].speakerID = speakerID
            segments[index].speakerName = speakerName
            segments[index].speakerRole = speakerRole
        }
    }
}

/// Cross-track echo dedup for speaker playback （外放）.
///
/// With speakers on, the microphone hears the same meeting audio the
/// system tap captures, so both tracks transcribe it and the live
/// transcript shows every remote sentence twice. The system track is
/// authoritative (clean digital tap); a mic sentence that is a
/// near-copy of a system sentence sounding at the same time is echo
/// and is suppressed before commit — it never reaches persistence,
/// minutes, translation, Scout, or the whisper question. Already
/// persisted history is never rewritten; the only retroactive step
/// is removing a mic sentence committed seconds earlier in the live
/// session when the matching system sentence commits after it
/// (downstream consumers may already have seen that one; holding
/// every mic commit to prevent that would delay the user's own
/// speech, which is the worse trade).
///
/// Decision rules (all must hold):
/// - Time: the mic sentence starts no earlier than
///   `maxStartLeadSeconds` before the system sentence (echo cannot
///   precede its source; the allowance is ASR/VAD timestamp jitter)
///   and no later than `maxEchoStartLagSeconds` after the system
///   sentence ends (acoustic delay is milliseconds; the allowance
///   covers VAD segmentation offsets between the two tracks). A
///   person repeating the remote speaker's words after they finish
///   starts outside this window and is kept.
/// - Length: normalized text shorter than
///   `minimumNormalizedLength` is never suppressed, so backchannels
///   （好的 / 对 / "okay") spoken over the remote speaker survive.
/// - Text: either the mic text is contained in the system text
///   as a substantial fragment (`minimumContainmentRatio` — a
///   tiny verbatim slice of a long system utterance may be the
///   user saying a common phrase, and survives), or
///   character-bigram Dice
///   similarity on normalized text (lowercased, punctuation and
///   whitespace stripped) reaches `similarityThreshold` with a
///   length ratio of at least 0.6. The reverse containment (mic
///   text containing the system sentence plus the user's own words)
///   is deliberately kept: suppressing it would eat real speech.
///
/// Threshold calibration: degraded echo ASR (homophone
/// substitutions, dropped tail) scores Dice ≈0.87–0.95, a shifted
/// partial overlap ≈0.77, while different sentences on the same
/// topic score ≤0.45. 0.75 sits in the empty band, biased toward
/// keeping speech: a missed echo leaves one duplicate line, a
/// false suppression silently deletes something the user said.
/// With headphones (or no system track) there is no matching
/// reference text, so the filter is a no-op.
///
/// Why not audio-layer AEC first: the mic path is AVAudioEngine's
/// input node and the system path is a Core Audio process tap on a
/// private aggregate device — separate devices/clocks with no
/// shared render reference. VoiceProcessingIO / input-node voice
/// processing cancels what *this app* renders to the output device;
/// Resona renders nothing (the meeting app does), so it has no
/// reference signal for the echo that matters, and enabling it
/// would still impose AGC/noise-suppression colouring, format
/// changes, and Bluetooth HFP interactions on the mic recording.
/// A custom reference-based AEC (e.g. WebRTC AEC3 fed by the tap)
/// is possible in principle — the reference PCM exists — but needs
/// cross-clock delay/drift estimation for the speaker→room→mic
/// path, double-talk handling that risks eating the user's own
/// simultaneous speech, a vendored C++ DSP dependency, and a
/// decision on whether mic.m4a itself is cleaned. Text dedup has
/// none of those failure modes and is device/delay independent;
/// revisit AEC only if echo is shown to corrupt ASR of the user's
/// own double-talk speech, starting with offline evaluation on
/// recorded dual-track pairs.
enum CrossTrackEchoFilter {
    /// Dice similarity at or above which a mic sentence counts as
    /// a copy of a system sentence (see calibration note above).
    static let similarityThreshold = 0.75
    /// Normalized characters below which nothing is suppressed
    /// (backchannel protection).
    static let minimumNormalizedLength = 8
    /// Mic start may lag the system sentence's end by this much
    /// and still be echo (VAD segmentation offset allowance).
    static let maxEchoStartLagSeconds = 2.0
    /// Mic start may lead the system sentence's start by this much
    /// (ASR timestamp jitter); more than that is not echo.
    static let maxStartLeadSeconds = 0.5
    /// The "speaker echo deduped" notice re-shows at most this
    /// often, however many sentences are suppressed.
    static let noticeThrottleSeconds = 60.0
    /// Containment alone is not enough when the mic text is a
    /// tiny slice of a very long system utterance: a person
    /// saying a common phrase verbatim while the remote side
    /// talks at length must survive. Real fragments (mic VAD
    /// splitting a system sentence) are a substantial slice.
    static let minimumContainmentRatio = 0.25

    /// Lowercased, punctuation/whitespace/symbols stripped —
    /// letters (incl. CJK) and digits only, so ASR punctuation and
    /// casing differences between tracks disappear.
    private static let tradToSimpMap: [Character: Character] = {
        let trad = Array("萬與專業叢東絲兩嚴喪個臨為麗舉麼義烏樂喬習鄉書買亂爭於虧雲亞產親億僅從倉儀們價眾優夥會傘偉傳傷倫偽伯估伴伸似但佈位低住體何餘佛作你佩佳使來例侍供依俠偵側僑係保信修俱個倍們倒候借倡倦倫假偉偏做停健側偶偷償傑備傢催傳傷傾僅像僑僕偽僧價儀億儉儒儘償優儲允元兄充兆先光克免兒黨入全兩八公六共關興兵其具典兼內冊再冒寫軍農冠冬冰冶冷准涼凌減湊幾凡鳳憑凱出擊函刀分切刑劃列初判別利刪刮到制刷券刺刻則削前剛剝剩剪副割創劃劇劈劉劍劑力功加助努劫勁動務勝勞勢勤勸勿包匆化北匙匯區十千升午半華協南博占印危即卻卷廠廳歷厲壓厭厙原去參又及友反叔取受變敘口古句另只叫召可台史右葉號司各合吉同名後吐向嚇嗎君吝吞吟否吧含聽啟吳吸吹吻吼吾呀呂呆呈告員嗚呢周味呵呼命和咱哀品哇哈響哎啞員哥哦哩哪哭哮哲哺哼唆唇唉唐喚唔售唯唱唸商問啓啥啦啪喀喂善喇喊喋喘喜喝喧喪喬單嗎嗆視頻構設計這進遠違連遲還邁邊邏輯遺選適遭遮避邀鄰鄭鄧郵部都郭鄉醫醬釀採釋里重野量金針釣鈴銀銅銘銷銳錯錄錢錦錫鍋鍵鍾鎮鏡長門閃閉開閒間閣閥閱關闡防阻阿附際陳陸陽陰階隨險隱隻雄雅集雇雙雜離難雲零雷電需震霧露霸青靜非面革鞋音頁頂項順須預頑頓頗領頭題額顏願類顯風飄飛食飯飲飾飽餅養餐餘館首香馬駐駕驗驚骨高髮鬧鬱鬼魂魅魔魚魯鮮鯉鳥鳳鳴鴨鴻鵝鹿麥麵麻黃黎黑默點黨鼓鼠齊齒齡龍龜")
        let simp = Array("万与专业丛东丝两严丧个临为丽举么义乌乐乔习乡书买乱争于亏云亚产亲亿仅从仓仪们价众优伙会伞伟传伤伦伪伯估伴伸似但布位低住体何余佛作你佩佳使来例侍供依侠侦侧侨系保信修俱个倍们倒候借倡倦伦假伟偏做停健侧偶偷偿杰备家催传伤倾仅像侨仆伪僧价仪亿俭儒尽偿优储允元兄充兆先光克免儿党入全两八公六共关兴兵其具典兼内册再冒写军农冠冬冰冶冷准凉凌减凑几凡凤凭凯出击函刀分切刑划列初判别利删刮到制刷券刺刻则削前刚剥剩剪副割创划剧劈刘剑剂力功加助努劫劲动务胜劳势勤劝勿包匆化北匙汇区十千升午半华协南博占印危即却卷厂厅历厉压厌厍原去参又及友反叔取受变叙口古句另只叫召可台史右叶号司各合吉同名后吐向吓吗君吝吞吟否吧含听启吴吸吹吻吼吾呀吕呆呈告员呜呢周味呵呼命和咱哀品哇哈响哎哑员哥哦哩哪哭哮哲哺哼唆唇唉唐唤唔售唯唱念商问启啥啦啪喀喂善喇喊喋喘喜喝喧丧乔单吗呛视频构设计这进远违连迟还迈边逻辑遗选适遭遮避邀邻郑邓邮部都郭乡医酱酿采释里重野量金针钓铃银铜铭销锐错录钱锦锡锅键钟镇镜长门闪闭开闲间阁阀阅关阐防阻阿附际陈陆阳阴阶随险隐只雄雅集雇双杂离难云零雷电需震雾露霸青静非面革鞋音页顶项顺须预顽顿颇领头题额颜愿类显风飘飞食饭饮饰饱饼养餐余馆首香马驻驾验惊骨高发闹郁鬼魂魅魔鱼鲁鲜鲤鸟凤鸣鸭鸿鹅鹿麦面麻黄黎黑默点党鼓鼠齐齿龄龙龟")
        var map: [Character: Character] = [:]
        for (t, s) in zip(trad, simp) { map[t] = s }
        return map
    }()

    static func toSimplified(_ text: String) -> String {
        String(text.map { tradToSimpMap[$0] ?? $0 })
    }

    static func normalized(_ text: String) -> String {
        var result = ""
        for scalar in toSimplified(text).lowercased().unicodeScalars
        where CharacterSet.alphanumerics.contains(scalar) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// Character-bigram Dice similarity of the normalized texts,
    /// 0...1. Explainable and order-sensitive enough for CJK
    /// (no word boundaries) and English alike.
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        dice(Array(normalized(lhs)), Array(normalized(rhs)))
    }

    private static func dice(_ a: [Character], _ b: [Character]) -> Double {
        guard a.count >= 2, b.count >= 2 else {
            return (!a.isEmpty && a == b) ? 1.0 : 0.0
        }
        var counts: [String: Int] = [:]
        for i in 0..<(a.count - 1) {
            counts[String([a[i], a[i + 1]]), default: 0] += 1
        }
        var intersection = 0
        for i in 0..<(b.count - 1) {
            let key = String([b[i], b[i + 1]])
            if let count = counts[key], count > 0 {
                counts[key] = count - 1
                intersection += 1
            }
        }
        return Double(2 * intersection) / Double((a.count - 1) + (b.count - 1))
    }

    private static func isWithinEchoWindow(mic: Segment, reference: Segment) -> Bool {
        mic.start >= reference.start - maxStartLeadSeconds
            && mic.start <= reference.end + maxEchoStartLagSeconds
    }

    /// Reference candidates: the system segments themselves plus
    /// joins of 2–3 near-contiguous consecutive ones, because the
    /// mic track's VAD may merge sentences the system track split
    /// (and vice versa — that direction is the containment rule).
    private static func candidates(from reference: [Segment]) -> [Segment] {
        let sorted = reference
            .filter { $0.track == .system }
            .sorted { $0.start < $1.start }
        var result = sorted
        guard sorted.count > 1 else { return result }
        for width in 2...3 where sorted.count >= width {
            for i in 0...(sorted.count - width) {
                let group = Array(sorted[i..<(i + width)])
                var contiguous = true
                for j in 1..<group.count
                where group[j].start - group[j - 1].end > 3.0 {
                    contiguous = false
                }
                guard contiguous, let first = group.first, let last = group.last
                else { continue }
                let text = group.map { $0.text }.joined()
                result.append(Segment(
                    track: .system, start: first.start, end: last.end,
                    language: first.language, rawText: text, text: text))
            }
        }
        return result
    }

    /// Is this mic segment echo of any reference system segment?
    /// `reference` is recent committed system sentences plus the
    /// live system partial, supplied by the session store.
    static func isEcho(mic: Segment, reference: [Segment]) -> Bool {
        guard mic.track == .mic else { return false }
        let micText = normalized(mic.text)
        guard micText.count >= minimumNormalizedLength else { return false }
        for candidate in candidates(from: reference) {
            guard isWithinEchoWindow(mic: mic, reference: candidate)
            else { continue }
            let refText = normalized(candidate.text)
            guard refText.count >= minimumNormalizedLength else { continue }
            // Fragment of a longer system utterance: content is
            // already on the authoritative track.
            if refText.contains(micText),
               Double(micText.count) / Double(refText.count)
                   >= minimumContainmentRatio { return true }
            let shorter = min(micText.count, refText.count)
            let longer = max(micText.count, refText.count)
            guard Double(shorter) / Double(longer) >= 0.6 else { continue }
            if dice(Array(micText), Array(refText)) >= similarityThreshold {
                return true
            }
        }
        return false
    }

    /// Split an incoming mic batch into kept vs suppressed echo.
    /// Non-mic segments always pass through.
    static func partitionMicSegments(
        _ segments: [Segment], reference: [Segment]
    ) -> (kept: [Segment], suppressed: [Segment]) {
        var kept: [Segment] = []
        var suppressed: [Segment] = []
        for segment in segments {
            if isEcho(mic: segment, reference: reference) {
                suppressed.append(segment)
            } else {
                kept.append(segment)
            }
        }
        return (kept, suppressed)
    }

    /// IDs of already-committed mic segments that a newly
    /// committed system batch reveals as echo (the mic final won
    /// the race). Caller removes them from the live transcript
    /// and re-persists; persisted history of past sessions is
    /// never touched.
    static func echoSegmentIDs(
        in existing: [Segment], reference: [Segment]
    ) -> Set<UUID> {
        Set(existing
            .filter { isEcho(mic: $0, reference: reference) }
            .map { $0.id })
    }

    /// Is a buffered whisper entry mostly one of the mic segments
    /// just retro-removed as echo? The whisper buffer stores
    /// whole final-utterance text, which may carry a sentence or
    /// two around the echo; only entries the echo dominates are
    /// purged, so the user's own words in the same utterance
    /// survive.
    static func isMostlyEchoText(_ text: String,
                                 removed: [Segment]) -> Bool {
        let entry = normalized(text)
        guard entry.count >= minimumNormalizedLength else { return false }
        for segment in removed {
            let echo = normalized(segment.text)
            guard echo.count >= minimumNormalizedLength else { continue }
            if entry == echo { return true }
            if entry.contains(echo),
               Double(echo.count) / Double(entry.count) >= 0.6 {
                return true
            }
        }
        return false
    }

    /// Notice throttling: first suppression shows, repeats within
    /// the throttle window stay silent.
    static func shouldShowNotice(lastShownAt: Date?, now: Date) -> Bool {
        guard let lastShownAt else { return true }
        return now.timeIntervalSince(lastShownAt) >= noticeThrottleSeconds
    }
}

/// Extracts a concise `(wrong, right)` substitution pair when a user fixes a
/// misrecognized term or proper noun inline in a transcript line.
enum GlossaryDiffHelper {
    static func extractPair(original: String, edited: String) -> (wrong: String, right: String)? {
        let a = Array(original.trimmingCharacters(in: .whitespacesAndNewlines))
        let b = Array(edited.trimmingCharacters(in: .whitespacesAndNewlines))
        guard a != b, !a.isEmpty, !b.isEmpty else { return nil }

        var prefix = 0
        let minCount = min(a.count, b.count)
        while prefix < minCount && a[prefix] == b[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < (minCount - prefix)
            && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        // Never cut inside a continuous ASCII alphanumeric token (e.g. keep "海珀BDR" -> "HyperBDR" whole).
        while prefix > 0
            && (isASCIIWord(a[prefix - 1]))
            && (isASCIIWord(a[prefix]) || isASCIIWord(b[prefix])) {
            prefix -= 1
        }
        while suffix > 0
            && isASCIIWord(a[a.count - suffix])
            && (isASCIIWord(a[a.count - suffix - 1]) || isASCIIWord(b[b.count - suffix - 1])) {
            suffix -= 1
        }

        let wrong = String(a[prefix..<(a.count - suffix)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(b[prefix..<(b.count - suffix)])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wrong.isEmpty, !right.isEmpty, wrong != right,
              wrong.count <= 24, right.count <= 32,
              !wrong.contains("\t"), !right.contains("\t"),
              !wrong.contains("\n"), !right.contains("\n")
        else { return nil }
        return (wrong, right)
    }

    private static func isASCIIWord(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
    }
}

/// Acoustic energy gate for speakerphone mode: when the system track is
/// actively playing audio (e.g., a video or remote speaker) and the mic
/// level stays within the speakerphone echo envelope rather than a clear
/// near-field human interruption, suppress live mic preview rows so
/// distorted echo hallucinations do not flash into the transcript.
enum SpeakerphoneEchoGate {
    static let systemActiveWindowSeconds: TimeInterval = 0.8
    static let systemActiveThreshold: Double = 0.025

    static func shouldSuppressMicPreview(
        systemActiveRecently: Bool,
        micLevel: Double,
        systemLevel: Double
    ) -> Bool {
        guard systemActiveRecently else { return false }
        let nearFieldThreshold = max(0.08, systemLevel * 1.15)
        return micLevel < nearFieldThreshold
    }
}

/// Cleans common Whisper hallucinations and infinite phrase repetition loops
/// while leaving normal speech untouched (adapted from Meetily whisper_engine).
enum WhisperHallucinationFilter {
    private static let meaninglessExact: Set<String> = [
        "thank you", "thank you.", "thanks", "thanks.",
        "thank you for watching", "thank you for watching.",
        "thanks for watching", "thanks for watching.",
        "please subscribe", "bye", "bye.", "bye-bye", "goodbye",
        "you", "okay", "ok", "um", "uh", "hmm", "ah", "oh",
        "字幕由", "字幕提供", "字幕制作", "谢谢观看", "感谢观看", "感谢收看",
        "请不吝点赞 订阅 转发 打赏支持明镜与点点栏目",
        "subtitle by", "subtitles by", "amara.org",
    ]

    static func clean(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lowered = trimmed.lowercased()
        if meaninglessExact.contains(lowered) {
            return ""
        }
        for boilerplate in ["amara.org", "subtitles by", "subtitle by", "由amara.org提供字幕"] {
            if lowered.contains(boilerplate) && trimmed.count < 80 {
                return ""
            }
        }
        return collapseRepetitiveTokens(trimmed)
    }

    /// Collapse loops where a short token or phrase repeats >= 4 consecutive times
    /// (e.g., "对对对对对" or "okay okay okay okay okay" or "谢谢 谢谢 谢谢 谢谢").
    static func collapseRepetitiveTokens(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.count >= 4 {
            var deduped: [String] = []
            var repeatCount = 0
            for w in words {
                if let prev = deduped.last, prev.lowercased() == w.lowercased() {
                    repeatCount += 1
                    if repeatCount < 2 {
                        deduped.append(w)
                    }
                } else {
                    repeatCount = 0
                    deduped.append(w)
                }
            }
            let collapsedWords = deduped.joined(separator: " ")
            // Also collapse repeated 2-word phrases (>= 3 times).
            let collapsedPhrases = collapseRepeatedBiGrams(collapsedWords)
            if collapsedPhrases != text {
                return collapsedPhrases
            }
        }
        // Collapse >= 5 consecutive identical CJK characters (e.g. "啊啊啊啊啊")
        var result = ""
        var lastChar: Character?
        var charRun = 0
        for ch in text {
            if ch == lastChar, !ch.isNumber, !ch.isPunctuation {
                charRun += 1
                if charRun < 3 {
                    result.append(ch)
                }
            } else {
                lastChar = ch
                charRun = 0
                result.append(ch)
            }
        }
        return result
    }

    private static func collapseRepeatedBiGrams(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count >= 6 else { return text }
        var out: [String] = []
        var i = 0
        while i < words.count {
            if i + 3 < words.count {
                let p1 = words[i].lowercased() + " " + words[i + 1].lowercased()
                let p2 = words[i + 2].lowercased() + " " + words[i + 3].lowercased()
                if p1 == p2 {
                    out.append(words[i])
                    out.append(words[i + 1])
                    i += 2
                    while i + 1 < words.count,
                          (words[i].lowercased() + " " + words[i + 1].lowercased()) == p1 {
                        i += 2
                    }
                    continue
                }
            }
            out.append(words[i])
            i += 1
        }
        return out.joined(separator: " ")
    }
}

// MARK: - Live transcript purifier & short-segment coalescer

enum LiveTranscriptPurifier {
    private static let leadingPunctuation = CharacterSet(charactersIn: "，。、；：！？,.!?;:…·-— \t\n")
    private static let trimPunctuation = CharacterSet(charactersIn: "，。、；：！？,.!?;:…·-—\"'“”‘’()（）[]【】 \t\n")

    /// Known Whisper / SenseVoice silence & keyboard-click hallucinations + isolated filler utterances.
    /// Avoid filtering substantive short replies like "谢谢", "那个", "就是", "然后".
    private static let isolatedNoiseOrHallucinations: Set<String> = [
        "the", "yeah", "yes", "yep", "you", "thank you", "thanks",
        "thanks for watching", "thank you for watching", "bye", "um", "uh", "hmm", "hm", "oh", "ah",
        "うん", "ん", "はい", "あ", "え", "えー", "あの",
        "嗯", "额", "呃", "啊", "哦", "噢", "唉", "哎", "字幕"
    ]

    private static let leadingFillerPrefixes = [
        "额，", "额,", "额、", "嗯，", "嗯,", "嗯、", "呃，", "呃,", "呃、",
        "啊，", "啊,", "那个，", "那个,", "就是，", "就是,", "然后，", "然后,",
        "um,", "uh,", "well,"
    ]

    private static let stutterWords = ["那个", "就是", "然后", "这个", "对对"]

    static func purify(_ raw: String) -> String? {
        var text = stripLeadingPunctuation(raw)
        guard !text.isEmpty else { return nil }

        // Strip leading pause-separated oral fillers (e.g. "额，我们..." -> "我们...").
        var changed = true
        while changed {
            changed = false
            let lower = text.lowercased()
            for prefix in leadingFillerPrefixes {
                if lower.hasPrefix(prefix) {
                    text = stripLeadingPunctuation(String(text.dropFirst(prefix.count)))
                    changed = true
                    break
                }
            }
        }
        guard !text.isEmpty else { return nil }

        // Collapse consecutive oral stutters (e.g. "那个那个" -> "那个").
        for word in stutterWords {
            let doubled = word + word
            while text.contains(doubled) {
                text = text.replacingOccurrences(of: doubled, with: word)
            }
        }

        let bare = text
            .trimmingCharacters(in: trimPunctuation)
            .lowercased()
        if bare.isEmpty || isolatedNoiseOrHallucinations.contains(bare) {
            return nil
        }
        return text
    }

    static func stripLeadingPunctuation(_ raw: String) -> String {
        var scalars = raw.unicodeScalars
        while let first = scalars.first, leadingPunctuation.contains(first) {
            scalars.removeFirst()
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TranscriptCoalescer {
    /// Merge rapid, same-speaker short fragments (e.g. <= 2.0s gap, < 24 chars)
    /// into the previous bubble instead of spamming tiny fragments while
    /// keeping spans short enough for accurate linear karaoke timing.
    static func coalesce(_ newSegment: Segment, into segments: inout [Segment]) {
        guard let last = segments.last,
              last.track == newSegment.track,
              last.speakerID == newSegment.speakerID,
              !last.speakerLocked,
              !newSegment.speakerLocked,
              !endsSentence(last.text),
              newSegment.start >= last.end - 0.5,
              newSegment.start - last.end <= 2.0,
              last.text.count < 24,
              last.text.count + newSegment.text.count <= 72
        else {
            segments.append(newSegment)
            return
        }
        let sep = last.text.last.map { "，。！？,.!?".contains($0) ? "" : "，" } ?? "，"
        var merged = last
        let lastRaw = last.rawText.isEmpty ? last.text : last.rawText
        let newRaw = newSegment.rawText.isEmpty ? newSegment.text : newSegment.rawText
        merged.rawText = lastRaw + sep + newRaw
        merged.text = last.text + sep + newSegment.text
        merged.end = max(last.end, newSegment.end)
        if let t1 = last.translation, let t2 = newSegment.translation, !t1.isEmpty, !t2.isEmpty {
            merged.translation = t1 + " " + t2
        }
        segments[segments.count - 1] = merged
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else {
            return false
        }
        return "。？！.?!".contains(last)
    }
}

/// Visual turn block combining consecutive same-speaker segments under one
/// avatar and header while keeping each segment's exact `[start, end]` intact.
struct TranscriptTurnGroup: Identifiable, Equatable {
    let id: UUID
    let track: Track
    let speakerID: String?
    let speakerName: String?
    let speakerRole: String?
    let segments: [Segment]

    var firstSegment: Segment { segments[0] }
    var startLabel: String { segments[0].timeLabel }
}

enum TranscriptTurnGrouper {
    static func group(
        _ segments: [Segment],
        maxGap: TimeInterval = 8.0,
        maxTurnDuration: TimeInterval = 90.0,
        maxSegmentsPerTurn: Int = 10
    ) -> [TranscriptTurnGroup] {
        guard !segments.isEmpty else { return [] }
        var groups: [TranscriptTurnGroup] = []
        var bucket: [Segment] = []

        func flush() {
            guard let first = bucket.first else { return }
            groups.append(TranscriptTurnGroup(
                id: first.id,
                track: first.track,
                speakerID: first.speakerID,
                speakerName: first.speakerName,
                speakerRole: first.speakerRole,
                segments: bucket
            ))
            bucket.removeAll(keepingCapacity: true)
        }

        for seg in segments {
            guard let prev = bucket.last, let first = bucket.first else {
                bucket = [seg]
                continue
            }
            let sameKey = (prev.speakerID ?? "__nil_\(prev.track.rawValue)")
                == (seg.speakerID ?? "__nil_\(seg.track.rawValue)")
            let sameName = (prev.speakerName ?? "") == (seg.speakerName ?? "")
            let gap = seg.start - prev.end
            let span = seg.end - first.start
            if !prev.isPartial, !seg.isPartial,
               prev.track == seg.track,
               sameKey, sameName,
               gap <= maxGap,
               span <= maxTurnDuration,
               bucket.count < maxSegmentsPerTurn {
                bucket.append(seg)
            } else {
                flush()
                bucket = [seg]
            }
        }
        flush()
        return groups
    }
}

/// Maps one sub-segment inside a composed flowing turn paragraph back to its
/// UTF-16 character range and exact `[start, end]` timestamps.
struct TranscriptParagraphRun: Equatable {
    let segmentID: UUID
    let range: NSRange
    let start: Double
    let end: Double
}

struct TranscriptComposedParagraph: Equatable {
    let text: String
    let runs: [TranscriptParagraphRun]

    func run(atUTF16Offset offset: Int) -> TranscriptParagraphRun? {
        guard !runs.isEmpty else { return nil }
        let clamped = max(0, offset)
        if let exact = runs.first(where: {
            clamped >= $0.range.location && clamped <= $0.range.location + $0.range.length
        }) {
            return exact
        }
        return runs.min(by: { lhs, rhs in
            let ld = clamped < lhs.range.location
                ? lhs.range.location - clamped
                : clamped - (lhs.range.location + lhs.range.length)
            let rd = clamped < rhs.range.location
                ? rhs.range.location - clamped
                : clamped - (rhs.range.location + rhs.range.length)
            return ld < rd
        })
    }

    func run(forSegmentID id: UUID) -> TranscriptParagraphRun? {
        runs.first { $0.segmentID == id }
    }
}

/// Joins consecutive segments inside one speaker turn into a continuous,
/// full-width flowing paragraph while keeping every sentence's exact UTF-16
/// span and `[start, end]` timestamps intact for karaoke, seek, edit & search.
enum TranscriptParagraphComposer {
    private static let terminatingOrClausePunctuation: Set<Character> = [
        "。", "？", "！", "，", "、", "；", "：", "…",
        ".", "?", "!", ",", ";", ":"
    ]
    private static let fullWidthPunctuation: Set<Character> = [
        "。", "？", "！", "，", "、", "；", "：", "…", "”", "’", "）", "】"
    ]

    static func composeOriginal(from segments: [Segment]) -> TranscriptComposedParagraph {
        compose(from: segments) { $0.text }
    }

    static func composeTranslation(from segments: [Segment]) -> TranscriptComposedParagraph {
        compose(from: segments) { $0.translation ?? "" }
    }

    private static func compose(
        from segments: [Segment],
        extract: (Segment) -> String
    ) -> TranscriptComposedParagraph {
        var buffer = ""
        var utf16Cursor = 0
        var runs: [TranscriptParagraphRun] = []

        for seg in segments {
            let trimmed = extract(seg).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let lastChar = buffer.last, let nextFirst = trimmed.first {
                let sep = joinSeparator(after: lastChar, before: nextFirst)
                if !sep.isEmpty {
                    buffer.append(sep)
                    utf16Cursor += sep.utf16.count
                }
            }
            let len = trimmed.utf16.count
            runs.append(TranscriptParagraphRun(
                segmentID: seg.id,
                range: NSRange(location: utf16Cursor, length: len),
                start: seg.start,
                end: seg.end
            ))
            buffer.append(trimmed)
            utf16Cursor += len
        }
        return TranscriptComposedParagraph(text: buffer, runs: runs)
    }

    static func joinSeparator(after prevLast: Character, before nextFirst: Character) -> String {
        if terminatingOrClausePunctuation.contains(prevLast) {
            if fullWidthPunctuation.contains(prevLast) {
                return ""
            }
            return fullWidthPunctuation.contains(nextFirst) ? "" : " "
        }
        if prevLast.isASCII && (prevLast.isLetter || prevLast.isNumber)
            && nextFirst.isASCII && (nextFirst.isLetter || nextFirst.isNumber) {
            return " "
        }
        if fullWidthPunctuation.contains(prevLast) {
            return ""
        }
        if prevLast == "\"" || prevLast == "'" || prevLast == ")" {
            return nextFirst.isASCII ? " " : ""
        }
        return (!prevLast.isASCII || !nextFirst.isASCII) ? "，" : " "
    }
}
