import Foundation

/// Sentence translation for meeting captions. Prompt + glossary only;
/// transport lives in LLMClient, shared with the insight layer.
final class TranslationService {
    private static func loadGlossaryText() -> String {
        var lines: [String] = []
        let path = (Bundle.main.resourcePath ?? "") + "/asr/glossary-translation.tsv"
        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
            for line in content.split(separator: "\n")
            where !line.hasPrefix("#") && line.contains("\t") {
                let parts = line.split(separator: "\t")
                if parts.count >= 2 {
                    lines.append("- \(parts[0]) => \(parts[1])")
                }
            }
        }
        for pair in ASRGlossary.loadUserRules() {
            lines.append("- \(pair.wrong) => \(pair.right)")
        }
        return lines.joined(separator: "\n")
    }

    private let client: LLMChatClient
    private var glossaryText: String { Self.loadGlossaryText() }

    init(client: LLMChatClient) {
        self.client = client
    }

    var isConfigured: Bool { client.isConfigured }

    private static func targetInstruction(for targetLanguage: String) -> String {
        switch targetLanguage {
        case "zh":
            return "Translate into Simplified Chinese."
        case "en":
            return "Translate into natural English."
        case "ja":
            return "Translate into natural Japanese."
        case "ko":
            return "Translate into natural Korean."
        case "es":
            return "Translate into natural Spanish."
        case "th":
            return "Translate into natural Thai."
        case "fr":
            return "Translate into natural French."
        case "de":
            return "Translate into natural German."
        default:
            return """
            If a sentence is Chinese, translate into English; if it is English or \
            any other language (Spanish, Thai, Japanese, Korean, etc.), translate into \
            Simplified Chinese.
            """
        }
    }

    /// Translate one finalized sentence into `targetLanguage`.
    /// When `targetLanguage == "auto"`, English -> Simplified Chinese,
    /// Simplified/Traditional Chinese -> English, and other languages -> Simplified Chinese.
    func translate(
        _ segment: Segment,
        context: [Segment],
        targetLanguage: String = "auto"
    ) async throws -> String {
        let contextText = context.suffix(3)
            .map { "[\($0.track.displayName(L10n(mode: "zh")))] \($0.text)" }
            .joined(separator: "\n")
        let targetInstruction = Self.targetInstruction(for: targetLanguage)
        let system = """
        You are a meeting interpreter. \(targetInstruction) Output \
        only the translation. Keep product names, numbers, dates and amounts \
        exactly. Use this glossary when relevant:
        \(glossaryText)
        """
        let user = contextText.isEmpty
            ? segment.text
            : "Recent context (do not translate):\n\(contextText)\n\nTranslate this sentence:\n\(segment.text)"
        return try await client.chat(system: system, user: user, temperature: 0.1)
    }

    /// Translate a small batch (typically 4–6 sentences) in a single LLM request,
    /// returning one translated string per input segment in order.
    func translateBatch(
        _ segments: [Segment],
        context: [Segment],
        targetLanguage: String = "auto"
    ) async throws -> [String] {
        guard !segments.isEmpty else { return [] }
        if segments.count == 1 {
            let single = try await translate(
                segments[0], context: context, targetLanguage: targetLanguage)
            return [single]
        }
        let targetInstruction = Self.targetInstruction(for: targetLanguage)
        let contextText = context.suffix(3)
            .map { "[\($0.track.displayName(L10n(mode: "zh")))] \($0.text)" }
            .joined(separator: "\n")
        let system = """
        You are a meeting interpreter. \(targetInstruction) Keep product names, \
        numbers, dates and amounts exactly. Use this glossary when relevant:
        \(glossaryText)

        Translate EACH numbered line [1]..[\(segments.count)] in order and return ONLY a \
        JSON array of \(segments.count) strings (e.g. ["...", "..."]), with no markdown \
        fence or extra commentary.
        """
        let numbered = segments.enumerated()
            .map { "[\($0.offset + 1)] \($0.element.text)" }
            .joined(separator: "\n")
        let user = contextText.isEmpty
            ? numbered
            : "Recent context (do not translate):\n\(contextText)\n\nSentences:\n\(numbered)"
        let raw = try await client.chat(system: system, user: user, temperature: 0.1)
        if let parsed = Self.parseBatchJSON(raw, expectedCount: segments.count) {
            return parsed
        }
        // Fallback sequentially if the model returned non-JSON or mismatched count.
        var results: [String] = []
        results.reserveCapacity(segments.count)
        for (idx, seg) in segments.enumerated() {
            try Task.checkCancellation()
            let segContext = context + Array(segments.prefix(idx))
            let translated = try await translate(
                seg, context: segContext, targetLanguage: targetLanguage)
            results.append(translated)
        }
        return results
    }

    private static func parseBatchJSON(_ raw: String, expectedCount: Int) -> [String]? {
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
        let cleaned = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard cleaned.allSatisfy({ !$0.isEmpty }) else { return nil }
        return cleaned
    }
}
