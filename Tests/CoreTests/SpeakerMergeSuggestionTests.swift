import Foundation

func runSpeakerMergeSuggestionTests() {
    let firstID = UUID()
    let secondID = UUID()
    let first = Segment(id: firstID, track: .system, start: 0, end: 2,
                        language: "en", rawText: "one", text: "one",
                        speakerID: "a")
    let second = Segment(id: secondID, track: .system, start: 2, end: 4,
                         language: "en", rawText: "two", text: "two",
                         speakerID: "b")
    let speakers = [
        SpeakerSummary(id: "a", speakerID: "a", track: .system, displayName: "A",
                       role: nil, segmentCount: 1, firstSegmentID: firstID,
                       hasVoiceprint: true, isEnrolledProfile: false),
        SpeakerSummary(id: "b", speakerID: "b", track: .system, displayName: "B",
                       role: nil, segmentCount: 1, firstSegmentID: secondID,
                       hasVoiceprint: true, isEnrolledProfile: false)
    ]
    let embeddings = [firstID: [Float](arrayLiteral: 1, 0, 0),
                      secondID: [Float](arrayLiteral: 0.99, 0.05, 0)]

    let suggestion = SpeakerMergeSuggestionCore.bestSuggestion(
        speakers: speakers, segments: [first, second], embeddingsBySegmentID: embeddings)
    check(suggestion?.id == SpeakerMergeSuggestionCore.pairKey("a", "b"),
          "similar same-track groups should be recommended")
    check(SpeakerMergeSuggestionCore.bestSuggestion(
        speakers: speakers, segments: [first, second], embeddingsBySegmentID: embeddings,
        excludedPairs: [SpeakerMergeSuggestionCore.pairKey("a", "b")]) == nil,
          "excluded pairs should not be recommended")

    let differentTrack = Segment(id: secondID, track: .mic, start: 2, end: 4,
                                 language: "en", rawText: "two", text: "two",
                                 speakerID: "b")
    check(SpeakerMergeSuggestionCore.bestSuggestion(
        speakers: speakers, segments: [first, differentTrack], embeddingsBySegmentID: embeddings) == nil,
          "different tracks should not be compared")

    let locked = Segment(id: secondID, track: .system, start: 2, end: 4,
                         language: "en", rawText: "two", text: "two",
                         speakerID: "b", speakerLocked: true)
    check(SpeakerMergeSuggestionCore.bestSuggestion(
        speakers: speakers, segments: [first, locked], embeddingsBySegmentID: embeddings) == nil,
          "locked groups should not be recommended")

    var namedSpeakers = speakers
    namedSpeakers[0] = SpeakerSummary(id: "a", speakerID: "a", track: .system, displayName: "A",
                                      role: nil, segmentCount: 1, firstSegmentID: firstID,
                                      hasVoiceprint: true, isEnrolledProfile: true)
    namedSpeakers[1] = SpeakerSummary(id: "b", speakerID: "b", track: .system, displayName: "B",
                                      role: nil, segmentCount: 1, firstSegmentID: secondID,
                                      hasVoiceprint: true, isEnrolledProfile: true)
    check(SpeakerMergeSuggestionCore.bestSuggestion(
        speakers: namedSpeakers, segments: [first, second], embeddingsBySegmentID: embeddings) == nil,
          "different enrolled profiles should not be recommended")
}
