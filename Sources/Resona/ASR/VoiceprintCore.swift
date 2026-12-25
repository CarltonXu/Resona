import Foundation

/// Pure voiceprint vector math, intra-session clustering, tag propagation,
/// and profile-merge rules. Kept Foundation-only so `scripts/run_core_tests.sh`
/// exercises it directly without AppKit or SwiftUI.
enum VoiceprintVector {
    static func l2Normalize(_ vec: [Float]) -> [Float] {
        guard !vec.isEmpty else { return [] }
        let sumSq = vec.reduce(Float(0)) { $0 + $1 * $1 }
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return [] }
        return vec.map { $0 / norm }
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i] }
        return dot
    }

    static func mergeCentroid(
        existing: [Float],
        existingCount: Int,
        newSamples: [[Float]]
    ) -> [Float] {
        guard let dim = newSamples.first?.count ?? (existing.isEmpty ? nil : existing.count) else {
            return existing
        }
        var acc = [Float](repeating: 0, count: dim)
        if existing.count == dim && existingCount > 0 {
            let w = Float(existingCount)
            for i in 0..<dim { acc[i] += existing[i] * w }
        }
        for s in newSamples where s.count == dim {
            for i in 0..<dim { acc[i] += s[i] }
        }
        return l2Normalize(acc)
    }

    static func mergeWeightedCentroids(
        first: [Float],
        firstCount: Int,
        second: [Float],
        secondCount: Int
    ) -> [Float] {
        let dim = !first.isEmpty ? first.count : second.count
        guard dim > 0 else { return [] }
        var acc = [Float](repeating: 0, count: dim)
        if first.count == dim && firstCount > 0 {
            let w1 = Float(firstCount)
            for i in 0..<dim { acc[i] += first[i] * w1 }
        }
        if second.count == dim && secondCount > 0 {
            let w2 = Float(secondCount)
            for i in 0..<dim { acc[i] += second[i] * w2 }
        }
        return l2Normalize(acc)
    }
}

enum VoiceprintPolicy {
    static let profileMatchThreshold: Float = 0.56
    static let sessionClusterThreshold: Float = 0.54
    static let similarClusterPropagationThreshold: Float = 0.52

    static func matchProfile(
        embedding: [Float],
        profiles: [SpeakerProfile],
        threshold: Float = profileMatchThreshold
    ) -> (profile: SpeakerProfile, score: Float)? {
        let norm = VoiceprintVector.l2Normalize(embedding)
        guard !norm.isEmpty else { return nil }
        var best: (SpeakerProfile, Float)?
        for profile in profiles
        where !profile.centroid.isEmpty && profile.centroid.count == norm.count {
            let score = VoiceprintVector.cosineSimilarity(norm, profile.centroid)
            if score >= threshold && (best == nil || score > best!.1) {
                best = (profile, score)
            }
        }
        return best
    }

    /// Merging two profiles combines their sample-weighted centroids and
    /// preserves non-empty metadata on the target profile.
    static func mergeProfiles(
        sourceID: String,
        targetID: String,
        in profiles: [SpeakerProfile],
        now: Date = Date()
    ) -> (profiles: [SpeakerProfile], merged: SpeakerProfile?) {
        guard sourceID != targetID,
              let srcIdx = profiles.firstIndex(where: { $0.id == sourceID }),
              let dstIdx = profiles.firstIndex(where: { $0.id == targetID })
        else { return (profiles, nil) }

        let source = profiles[srcIdx]
        var target = profiles[dstIdx]
        let combinedCount = max(0, target.sampleCount) + max(0, source.sampleCount)
        let mergedCentroid = VoiceprintVector.mergeWeightedCentroids(
            first: target.centroid,
            firstCount: max(target.sampleCount, target.centroid.isEmpty ? 0 : 1),
            second: source.centroid,
            secondCount: max(source.sampleCount, source.centroid.isEmpty ? 0 : 1)
        )
        if !mergedCentroid.isEmpty {
            target.centroid = mergedCentroid
            target.sampleCount = combinedCount
        }
        if target.role.isEmpty && !source.role.isEmpty {
            target.role = source.role
        }
        if target.relationship.isEmpty && !source.relationship.isEmpty {
            target.relationship = source.relationship
        }
        if !source.notes.isEmpty {
            if target.notes.isEmpty {
                target.notes = source.notes
            } else if !target.notes.contains(source.notes) {
                target.notes += "\n" + source.notes
            }
        }
        target.updatedAt = now

        var updated = profiles
        updated[dstIdx] = target
        updated.removeAll { $0.id == sourceID }
        return (updated, target)
    }
}

/// Summary of one speaker within a single recording/session, for the
/// participants strip and tagging sheet.
struct SpeakerSummary: Identifiable, Equatable {
    /// Stable speaker key: `speakerID` when present, otherwise a track fallback.
    let id: String
    let speakerID: String?
    let track: Track
    let displayName: String
    let role: String?
    let segmentCount: Int
    let firstSegmentID: UUID
    let hasVoiceprint: Bool
    let isEnrolledProfile: Bool
}

/// Plan computed when a user tags a speaker in a recording or live session.
struct VoiceprintTagPlan: Equatable {
    /// All segment IDs that should adopt the new speaker identity.
    let matchedSegmentIDs: Set<UUID>
    /// Deduplicated, L2-normalized embeddings collected from the matched segments.
    let collectedEmbeddings: [[Float]]
    /// Number of additional segments pulled in via similarity propagation
    /// beyond exact `speakerID` match.
    let similarPropagatedCount: Int
}

enum VoiceprintTagPlanner {
    /// Decide which segments in `segments` belong to the tagged speaker.
    ///
    /// 1. Exact cluster/profile match (`speakerID == target.speakerID`) plus `target.id`.
    /// 2. When `includeSimilarClusters` is true and embeddings exist, also match
    ///    other unassigned or temporary-cluster segments on the same track whose
    ///    cluster centroid (or segment embedding) meets `threshold`.
    static func plan(
        for target: Segment,
        in segments: [Segment],
        embeddingsBySegmentID: [UUID: [Float]],
        enrolledProfileIDs: Set<String>,
        includeSimilarClusters: Bool = true,
        threshold: Float = VoiceprintPolicy.similarClusterPropagationThreshold
    ) -> VoiceprintTagPlan {
        let targetSpeakerID = target.speakerID
        var matchedIDs = Set<UUID>()

        for seg in segments {
            if seg.id == target.id || (targetSpeakerID != nil && seg.speakerID == targetSpeakerID) {
                matchedIDs.insert(seg.id)
            }
        }

        // Build target centroid from all already-matched segments that have embeddings.
        let seedEmbeddings = matchedIDs.compactMap { id -> [Float]? in
            guard let raw = embeddingsBySegmentID[id] else { return nil }
            let norm = VoiceprintVector.l2Normalize(raw)
            return norm.isEmpty ? nil : norm
        }

        var similarCount = 0
        if includeSimilarClusters, !seedEmbeddings.isEmpty {
            let targetCentroid = VoiceprintVector.mergeCentroid(
                existing: [], existingCount: 0, newSamples: seedEmbeddings
            )
            if !targetCentroid.isEmpty {
                // Group remaining same-track candidate segments by their speakerID (or per-segment when nil).
                var clusterMembers: [String: [Segment]] = [:]
                for seg in segments where !matchedIDs.contains(seg.id) && seg.track == target.track {
                    if let sid = seg.speakerID, enrolledProfileIDs.contains(sid) {
                        // Never silently steal segments already assigned to a distinct enrolled profile.
                        continue
                    }
                    let key = seg.speakerID ?? "__nil_\(seg.id.uuidString)"
                    clusterMembers[key, default: []].append(seg)
                }

                for (_, members) in clusterMembers {
                    let memberEmbs = members.compactMap { seg -> [Float]? in
                        guard let raw = embeddingsBySegmentID[seg.id] else { return nil }
                        let norm = VoiceprintVector.l2Normalize(raw)
                        return norm.isEmpty ? nil : norm
                    }
                    guard !memberEmbs.isEmpty else { continue }
                    let clusterCentroid = VoiceprintVector.mergeCentroid(
                        existing: [], existingCount: 0, newSamples: memberEmbs
                    )
                    let score = VoiceprintVector.cosineSimilarity(targetCentroid, clusterCentroid)
                    if score >= threshold {
                        for m in members {
                            matchedIDs.insert(m.id)
                            similarCount += 1
                        }
                    }
                }
            }
        }

        // Collect embeddings once per segment in deterministic transcript order.
        var collected: [[Float]] = []
        for seg in segments where matchedIDs.contains(seg.id) {
            guard let raw = embeddingsBySegmentID[seg.id] else { continue }
            let norm = VoiceprintVector.l2Normalize(raw)
            if !norm.isEmpty {
                collected.append(norm)
            }
        }

        return VoiceprintTagPlan(
            matchedSegmentIDs: matchedIDs,
            collectedEmbeddings: collected,
            similarPropagatedCount: similarCount
        )
    }

    static func summarizeSpeakers(
        in segments: [Segment],
        embeddingsBySegmentID: [UUID: [Float]],
        profiles: [SpeakerProfile],
        isChinese: Bool
    ) -> [SpeakerSummary] {
        let profileIDs = Set(profiles.map(\.id))
        let l = L10n(mode: isChinese ? "zh" : "en")
        struct Acc {
            let key: String
            let speakerID: String?
            let track: Track
            var displayName: String
            var role: String?
            var count: Int
            let firstID: UUID
            var hasVoiceprint: Bool
            let isEnrolled: Bool
        }
        var order: [String] = []
        var map: [String: Acc] = [:]

        for seg in segments where !seg.isPartial {
            let key = seg.speakerID ?? "__track_\(seg.track.rawValue)"
            let hasEmb = embeddingsBySegmentID[seg.id].map { !$0.isEmpty } ?? false
            if var existing = map[key] {
                existing.count += 1
                if !existing.hasVoiceprint && hasEmb {
                    existing.hasVoiceprint = true
                }
                map[key] = existing
            } else {
                let fallbackName = seg.track.displayName(l)
                let name = (seg.speakerName?.isEmpty == false ? seg.speakerName : nil) ?? fallbackName
                let enrolled = seg.speakerID.map { profileIDs.contains($0) } ?? false
                order.append(key)
                map[key] = Acc(
                    key: key,
                    speakerID: seg.speakerID,
                    track: seg.track,
                    displayName: name,
                    role: seg.speakerRole,
                    count: 1,
                    firstID: seg.id,
                    hasVoiceprint: hasEmb,
                    isEnrolled: enrolled
                )
            }
        }

        return order.compactMap { key -> SpeakerSummary? in
            guard let a = map[key] else { return nil }
            return SpeakerSummary(
                id: a.key,
                speakerID: a.speakerID,
                track: a.track,
                displayName: a.displayName,
                role: a.role,
                segmentCount: a.count,
                firstSegmentID: a.firstID,
                hasVoiceprint: a.hasVoiceprint,
                isEnrolledProfile: a.isEnrolled
            )
        }.sorted { $0.segmentCount > $1.segmentCount }
    }
}

/// Pure cross-recording voiceprint scanner: matches unlabelled or temporary-cluster
/// segments (grouped by cluster) against enrolled `SpeakerProfile`s without touching
/// segments already bound to a distinct enrolled profile.
enum VoiceprintLibraryScanner {
    static func scanRecording(
        segments: [Segment],
        embeddingsBySegmentID: [UUID: [Float]],
        profiles: [SpeakerProfile],
        threshold: Float = VoiceprintPolicy.profileMatchThreshold
    ) -> [UUID: SpeakerProfile] {
        guard !profiles.isEmpty, !embeddingsBySegmentID.isEmpty else { return [:] }
        let enrolledIDs = Set(profiles.map(\.id))

        var clusters: [String: [Segment]] = [:]
        for seg in segments where !seg.isPartial {
            if let sid = seg.speakerID, enrolledIDs.contains(sid) {
                continue
            }
            let key = seg.speakerID ?? "__nil_\(seg.id.uuidString)"
            clusters[key, default: []].append(seg)
        }

        var assignments: [UUID: SpeakerProfile] = [:]
        for (_, members) in clusters {
            let embs = members.compactMap { seg -> [Float]? in
                guard let raw = embeddingsBySegmentID[seg.id] else { return nil }
                let norm = VoiceprintVector.l2Normalize(raw)
                return norm.isEmpty ? nil : norm
            }
            guard !embs.isEmpty else { continue }
            let centroid = VoiceprintVector.mergeCentroid(
                existing: [], existingCount: 0, newSamples: embs
            )
            guard let hit = VoiceprintPolicy.matchProfile(
                embedding: centroid, profiles: profiles, threshold: threshold
            ) else { continue }
            for seg in members {
                assignments[seg.id] = hit.profile
            }
        }
        return assignments
    }
}

/// Online clustering for unknown speakers within a single session/import.
final class SessionSpeakerTracker {
    private struct Cluster {
        let id: String
        let label: String
        var centroid: [Float]
        var count: Int
    }

    private var clusters: [Cluster] = []
    private let labels = ["A", "B", "C", "D", "E", "F", "G", "H"]

    func reset() {
        clusters.removeAll()
    }

    /// Resolve a segment's speaker identity using enrolled profiles first,
    /// then falling back to intra-session clustering (`sys-1`, `mic-1`, ...).
    func resolve(
        segment: inout Segment,
        profiles: [SpeakerProfile],
        isChinese: Bool
    ) {
        guard let rawEmb = segment.tempEmbedding, !rawEmb.isEmpty else { return }
        let emb = VoiceprintVector.l2Normalize(rawEmb)
        guard !emb.isEmpty else { return }

        if let hit = VoiceprintPolicy.matchProfile(embedding: emb, profiles: profiles) {
            segment.speakerID = hit.profile.id
            segment.speakerName = hit.profile.name
            segment.speakerRole = hit.profile.role.isEmpty ? nil : hit.profile.role
            return
        }

        let prefix = segment.track == .mic ? "mic" : "sys"
        var bestIndex: Int?
        var bestScore: Float = 0
        for idx in clusters.indices where clusters[idx].id.hasPrefix(prefix) {
            let score = VoiceprintVector.cosineSimilarity(emb, clusters[idx].centroid)
            if score >= VoiceprintPolicy.sessionClusterThreshold && score > bestScore {
                bestScore = score
                bestIndex = idx
            }
        }

        if let idx = bestIndex {
            clusters[idx].centroid = VoiceprintVector.mergeCentroid(
                existing: clusters[idx].centroid,
                existingCount: clusters[idx].count,
                newSamples: [emb]
            )
            clusters[idx].count += 1
            segment.speakerID = clusters[idx].id
            segment.speakerName = clusters[idx].label
        } else {
            let sameTrackCount = clusters.filter { $0.id.hasPrefix(prefix) }.count
            let letter = sameTrackCount < labels.count ? labels[sameTrackCount] : "\(sameTrackCount + 1)"
            let id = "\(prefix)-\(sameTrackCount + 1)"
            let label = segment.track == .mic
                ? (isChinese ? "我方 \(letter)" : "Me \(letter)")
                : (isChinese ? "说话人 \(letter)" : "Speaker \(letter)")
            clusters.append(Cluster(id: id, label: label, centroid: emb, count: 1))
            segment.speakerID = id
            segment.speakerName = label
        }
    }
}
