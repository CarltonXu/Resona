import Foundation

/// Injectable intelligence boundary used by integration tests and future
/// non-network providers. The production store keeps its existing service
/// implementations when this seam is nil.
@MainActor
protocol IntelligenceAgentService: AnyObject {
    func executeCopilot(
        question: String,
        contextSegments: [Segment],
        recordingID: String?,
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> LiveSproutItem

    func executeRecordingQA(
        question: String,
        recording: Recording,
        segments: [Segment],
        screenTexts: [ScreenTextEntry],
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String)

    func executeLibraryQA(
        question: String,
        candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)],
        history: [(question: String, answer: String)],
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> (answer: String, modelLabel: String)
}
