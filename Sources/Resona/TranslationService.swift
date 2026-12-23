import Foundation

/// Sentence translation for meeting captions. Prompt + glossary only;
/// transport lives in LLMClient, shared with the insight layer.
final class TranslationService {
    private let client: LLMChatClient
    private let glossaryText: String

    init(client: LLMChatClient) {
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
        let targetInstruction: String
        switch targetLanguage {
        case "zh":
            targetInstruction = "Translate the sentence into Simplified Chinese."
        case "en":
            targetInstruction = "Translate the sentence into natural English."
        case "ja":
            targetInstruction = "Translate the sentence into natural Japanese."
        case "ko":
            targetInstruction = "Translate the sentence into natural Korean."
        case "es":
            targetInstruction = "Translate the sentence into natural Spanish."
        case "th":
            targetInstruction = "Translate the sentence into natural Thai."
        case "fr":
            targetInstruction = "Translate the sentence into natural French."
        case "de":
            targetInstruction = "Translate the sentence into natural German."
        default:
            targetInstruction = """
            If the sentence is Chinese, translate into English; if it is English or \
            any other language (Spanish, Thai, Japanese, Korean, etc.), translate into \
            Simplified Chinese.
            """
        }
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
}
