import Foundation

/// Timestamp-anchored batch transcript proofreading service.
/// Fixes homophone errors and CN/EN mixed jargon 1-to-1 per `Segment`
/// while preserving `[start, end]` anchors so karaoke playback never drifts.
final class TranscriptProofreadService {
    private let client: LLMChatClient

    init(client: LLMChatClient) {
        self.client = client
    }

    var isConfigured: Bool { client.isConfigured }

    func proofreadBatch(
        _ segments: [Segment],
        context: [Segment],
        hints: [String]
    ) async throws -> [String?] {
        guard !segments.isEmpty else { return [] }
        let prompt = TranscriptProofreadPolicy.buildBatchPrompt(
            batch: segments, context: context, hints: hints
        )
        let raw = try await client.chat(
            system: prompt.system,
            user: prompt.user,
            temperature: 0.1
        )
        guard let parsed = TranscriptProofreadPolicy.parseBatchJSON(
            raw, expectedCount: segments.count
        ) else {
            return Array(repeating: nil, count: segments.count)
        }
        return zip(segments, parsed).map { seg, cand in
            TranscriptProofreadPolicy.validatedEdit(original: seg.text, candidate: cand)
        }
    }
}
