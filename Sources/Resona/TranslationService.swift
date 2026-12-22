import Foundation

/// Sentence translation for meeting captions. Prompt + glossary only;
/// transport lives in LLMClient, shared with the insight layer.
final class TranslationService {
    private let client: LLMClient
    private let glossaryText: String

    init(client: LLMClient) {
        self.client = client
        let path = (Bundle.main.resourcePath ?? "") + "/asr/glossary-translation.tsv"
        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
            glossaryText = content
                .split(separator: "\n")
                .filter { !$0.hasPrefix("#") && $0.contains("\t") }
                .map { line -> String in
                    let parts = line.split(separator: "\t")
                    return parts.count >= 2 ? "- \(parts[0]) => \(parts[1])" : ""
                }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        } else {
            glossaryText = ""
        }
    }

    var isConfigured: Bool { client.isConfigured }

    /// Translate one finalized sentence. Direction is inferred from the
    /// sentence language: English -> Simplified Chinese, Chinese -> English.
    func translate(_ segment: Segment, context: [Segment]) async throws -> String {
        let contextText = context.suffix(3)
            .map { "[\($0.track.displayName(L10n(mode: "zh")))] \($0.text)" }
            .joined(separator: "\n")
        let system = """
        You are a meeting interpreter. Translate the sentence into the other \
        language: English to Simplified Chinese, Chinese to English. Output \
        only the translation. Keep product names, numbers, dates and amounts \
        exactly. Use this glossary when relevant:
        \(glossaryText)
        """
        let user = contextText.isEmpty
            ? segment.text
            : "Recent context (do not translate):\n\(contextText)\n\nTranslate this sentence:\n\(segment.text)"
        return try await client.chat(system: system, user: user, temperature: 0.1)
    }
}
