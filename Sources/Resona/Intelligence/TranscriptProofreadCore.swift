import Foundation

/// Pure Foundation planning, JSON response parsing, and karaoke-alignment
/// safety guardrails for timestamp-anchored transcript proofreading.
enum TranscriptProofreadPolicy {
    static let defaultBatchSize = 8
    static let minRelativeLengthRatio = 0.45
    static let maxRelativeLengthRatio = 2.2

    /// Parse comma/newline/tab separated custom terminology hints into a trimmed deduplicated list.
    static func parseCustomTerms(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;\n\r\t")
        var seen = Set<String>()
        var out: [String] = []
        for token in raw.components(separatedBy: separators) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// Merge enrolled speaker names, user glossary right-hand terms, and custom hints
    /// into a bounded list for LLM prompt conditioning.
    static func collectHintTerms(
        speakerNames: [String],
        glossaryRightTerms: [String],
        customTerms: [String],
        limit: Int = 60
    ) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for source in [customTerms, speakerNames, glossaryRightTerms] {
            for item in source {
                let clean = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, clean.count >= 2 else { continue }
                let key = clean.lowercased()
                guard seen.insert(key).inserted else { continue }
                out.append(clean)
                if out.count >= limit { return out }
            }
        }
        return out
    }

    /// Plan non-partial non-empty segment index batches in chronological order.
    static func batchIndices(
        for segments: [Segment],
        batchSize: Int = defaultBatchSize
    ) -> [[Int]] {
        let candidates = segments.indices.filter {
            !segments[$0].isPartial
                && !segments[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !candidates.isEmpty else { return [] }
        let step = max(1, batchSize)
        return stride(from: 0, to: candidates.count, by: step).map {
            Array(candidates[$0..<min($0 + step, candidates.count)])
        }
    }

    /// Build system + user prompt asking the LLM to fix homophone typos, mixed CN/EN
    /// product/technical terms, obvious stutters, and punctuation while strictly keeping
    /// the 1-to-1 line count so segment `[start, end]` timestamps stay locked.
    static func buildBatchPrompt(
        batch: [Segment],
        context: [Segment],
        hints: [String]
    ) -> (system: String, user: String) {
        let hintsBlock = hints.isEmpty
            ? ""
            : "\nReference terminology & speaker names (prefer exact spelling when context matches):\n"
                + hints.joined(separator: ", ")

        let system = """
        You are an ASR transcript proofreader. Fix speech-recognition homophone slips \
        (e.g. "生利" -> "生意"), garbled Chinese-English mixed terms (e.g. "A阶 one" -> "AI One", \
        "chet card" -> "ChatCard"), obvious accidental filler stutters, and clearly misplaced \
        punctuation.

        STRICT RULES (to keep audio playback timestamps locked):
        1. Output MUST preserve exact 1-to-1 correspondence with the \(batch.count) numbered lines [1]..[\(batch.count)].
        2. NEVER merge adjacent lines, split a line, reorder clauses, translate, summarize, or omit spoken meaning.
        3. Keep each sentence's approximate spoken length and structure untouched unless fixing an error.
        4. Return ONLY a JSON array of \(batch.count) strings (e.g. ["...", "..."]), no markdown fence or explanation.\(hintsBlock)
        """

        let contextBlock = context.suffix(4)
            .map { seg -> String in
                let label = (seg.speakerName?.isEmpty == false ? seg.speakerName! : seg.track.rawValue)
                return "[\(label)] \(seg.text)"
            }
            .joined(separator: "\n")

        let numbered = batch.enumerated()
            .map { idx, seg in
                let label = (seg.speakerName?.isEmpty == false ? seg.speakerName! : seg.track.rawValue)
                return "[\(idx + 1)] (\(label)) \(seg.text)"
            }
            .joined(separator: "\n")

        let user = contextBlock.isEmpty
            ? "Lines to proofread:\n\(numbered)"
            : "Previous context (reference only, do not include in output):\n\(contextBlock)\n\nLines to proofread:\n\(numbered)"
        return (system, user)
    }

    /// Parse a JSON array of exact expected length from raw model output.
    static func parseBatchJSON(_ raw: String, expectedCount: Int) -> [String]? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "["),
           let end = trimmed.lastIndex(of: "]"),
           start <= end {
            trimmed = String(trimmed[start...end])
        }
        guard let data = trimmed.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
              arr.count == expectedCount else {
            return nil
        }
        return arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Guardrail preventing destructive edits or hallucinations from breaking
    /// linear karaoke alignment within a segment's `[start, end]` span.
    /// Returns `nil` when unchanged or unsafe.
    static func validatedEdit(original: String, candidate: String) -> String? {
        let cleanOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCand = stripLeadingSpeakerLabel(candidate, original: cleanOrig)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOrig.isEmpty, !cleanCand.isEmpty, cleanCand != cleanOrig else {
            return nil
        }
        if cleanOrig.count >= 8 {
            let minLen = max(2, Int(Double(cleanOrig.count) * minRelativeLengthRatio))
            let maxLen = Int(Double(cleanOrig.count) * maxRelativeLengthRatio) + 8
            guard cleanCand.count >= minLen, cleanCand.count <= maxLen else {
                return nil
            }
        }
        return cleanCand
    }

    private static func stripLeadingSpeakerLabel(_ text: String, original: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // If LLM echoed "[1] (Speaker) " or "(Speaker) " at the start when original had none, strip it.
        var out = trimmed
        if !original.hasPrefix("["),
           let range = out.range(of: #"^\[\d+\]\s*"#, options: .regularExpression) {
            out.removeSubrange(range)
        }
        if !original.hasPrefix("("),
           let range = out.range(of: #"^\([^)\n]{1,28}\)\s*"#, options: .regularExpression) {
            out.removeSubrange(range)
        }
        return out
    }
}
