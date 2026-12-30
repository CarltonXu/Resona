import Foundation

struct SpeakerMergeSuggestion: Equatable, Identifiable {
    let firstSpeakerID: String
    let secondSpeakerID: String
    let score: Float
    let evidenceCount: Int

    var id: String {
        SpeakerMergeSuggestionCore.pairKey(firstSpeakerID, secondSpeakerID)
    }
}

enum SpeakerMergeSuggestionCore {
    static let recommendationThreshold: Float = 0.84

    private struct Group {
        let summary: SpeakerSummary
        let centroid: [Float]
        let evidenceCount: Int
        let hasLockedSegment: Bool
    }

    static func pairKey(_ first: String, _ second: String) -> String {
        [first, second].sorted().joined(separator: "\u{1F}")
    }

    static func bestSuggestion(
        speakers: [SpeakerSummary],
        segments: [Segment],
        embeddingsBySegmentID: [UUID: [Float]] = [:],
        excludedPairs: Set<String> = [],
        threshold: Float = recommendationThreshold
    ) -> SpeakerMergeSuggestion? {
        var allEmbeddings = embeddingsBySegmentID
        for segment in segments where allEmbeddings[segment.id] == nil {
            if let embedding = segment.tempEmbedding {
                allEmbeddings[segment.id] = embedding
            }
        }

        let lockedSpeakerIDs = Set(segments.compactMap {
            $0.speakerLocked ? $0.speakerID : nil
        })
        var groups: [Group] = []
        for speaker in speakers {
            guard let speakerID = speaker.speakerID, !speakerID.isEmpty else { continue }
            let groupSegments = segments.filter { segment in
                guard !segment.isPartial, segment.track == speaker.track else { return false }
                return segment.speakerID == speakerID
            }
            let vectors = deduplicatedVectors(groupSegments.compactMap { allEmbeddings[$0.id] })
            groups.append(Group(
                summary: speaker,
                centroid: centroid(vectors),
                evidenceCount: vectors.count,
                hasLockedSegment: groupSegments.contains(where: \.speakerLocked)
            ))
        }

        var best: SpeakerMergeSuggestion?
        for firstIndex in groups.indices {
            for secondIndex in groups.indices where secondIndex > firstIndex {
                let first = groups[firstIndex]
                let second = groups[secondIndex]
                guard first.summary.track == second.summary.track,
                      first.summary.id != second.summary.id,
                      first.summary.speakerID != second.summary.speakerID,
                      !first.summary.isEnrolledProfile || !second.summary.isEnrolledProfile,
                      !lockedSpeakerIDs.contains(first.summary.speakerID!),
                      !lockedSpeakerIDs.contains(second.summary.speakerID!),
                      !first.hasLockedSegment,
                      !second.hasLockedSegment,
                      !first.centroid.isEmpty,
                      !second.centroid.isEmpty
                else { continue }

                let key = pairKey(first.summary.id, second.summary.id)
                guard !excludedPairs.contains(key) else { continue }
                let score = VoiceprintVector.cosineSimilarity(first.centroid, second.centroid)
                guard score >= threshold else { continue }
                let candidate = SpeakerMergeSuggestion(
                    firstSpeakerID: first.summary.id,
                    secondSpeakerID: second.summary.id,
                    score: score,
                    evidenceCount: first.evidenceCount + second.evidenceCount
                )
                if best == nil || candidate.score > best!.score ||
                    (candidate.score == best!.score && candidate.id < best!.id) {
                    best = candidate
                }
            }
        }
        return best
    }

    private static func deduplicatedVectors(_ rawVectors: [[Float]]) -> [[Float]] {
        var seen = Set<[Float]>()
        return rawVectors.compactMap { raw in
            guard raw.allSatisfy(\.isFinite) else { return nil }
            let normalized = VoiceprintVector.l2Normalize(raw)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return nil }
            return normalized
        }
    }

    private static func centroid(_ vectors: [[Float]]) -> [Float] {
        guard let dimension = vectors.first?.count, dimension > 0 else { return [] }
        var sum = [Float](repeating: 0, count: dimension)
        for vector in vectors where vector.count == dimension {
            for index in 0..<dimension { sum[index] += vector[index] }
        }
        return VoiceprintVector.l2Normalize(sum)
    }
}
