import Foundation

/// Pure voiceprint vector math, intra-session clustering, tag propagation,
/// and profile-merge rules. Kept Foundation-only so `scripts/run_core_tests.sh`
/// exercises it directly without AppKit or SwiftUI.
enum VoiceprintVector {
    static func l2Normalize(_ vec: [Float]) -> [Float] {
        guard !vec.isEmpty, vec.allSatisfy(\.isFinite) else { return [] }
        let sumSq = vec.reduce(Float(0)) { $0 + $1 * $1 }
        let norm = sqrt(sumSq)
        guard sumSq.isFinite, norm.isFinite, norm > 1e-6 else { return [] }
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
        var seen = Set<[Float]>()
        if existing.count == dim && existingCount > 0 {
            let w = Float(existingCount)
            for i in 0..<dim { acc[i] += existing[i] * w }
        }
        for s in newSamples where s.count == dim {
            let normalized = l2Normalize(s)
            guard normalized.count == dim, seen.insert(normalized).inserted else { continue }
            for i in 0..<dim { acc[i] += normalized[i] }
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
    static let profileMatchMargin: Float = 0.06
    static let sessionClusterThreshold: Float = 0.54
    /// Slightly looser threshold when attaching short (< 1.8s) or low-text
    /// utterances so breathing/interjections don't explode into dozens of clusters.
    static let shortUtteranceAttachThreshold: Float = 0.50
    /// Mic track usually represents the local user; keep it cohesive unless clearly distinct.
    static let micClusterThreshold: Float = 0.42
    static let maxAutoSystemClusters: Int = 10
    static let maxAutoMicClusters: Int = 2
    static let fragmentConsolidationThreshold: Float = 0.46
    static let similarClusterPropagationThreshold: Float = 0.56
    private static let maxRepresentativeSamples = 8
    private static let duplicateSampleSimilarity: Float = 0.9995

    static func representativeSamples(existing: SpeakerProfile?, incoming: [[Float]]) -> [[Float]] {
        guard let retained = retainedSamples(existing) else { return [] }
        return cappedSamples(retained + uniqueSamples(incoming, excluding: retained))
    }

    static func newSamples(existing: SpeakerProfile?, incoming: [[Float]]) -> [[Float]] {
        guard let retained = retainedSamples(existing) else { return [] }
        return uniqueSamples(incoming, excluding: retained)
    }

    private static func retainedSamples(_ profile: SpeakerProfile?) -> [[Float]]? {
        guard let profile else { return [] }
        let centroid = VoiceprintVector.l2Normalize(profile.centroid)
        guard !centroid.isEmpty else { return nil }
        let stored = uniqueSamples(profile.samples ?? [], dimension: centroid.count)
        return stored.isEmpty ? [centroid] : cappedSamples(stored)
    }

    private static func cappedSamples(_ samples: [[Float]]) -> [[Float]] {
        guard samples.count > maxRepresentativeSamples, let anchor = samples.first else { return samples }
        return [anchor] + samples.suffix(maxRepresentativeSamples - 1)
    }

    private static func uniqueSamples(
        _ vectors: [[Float]], excluding retained: [[Float]] = [], dimension: Int? = nil,
        limit: Int? = nil
    ) -> [[Float]] {
        var selected = retained
        for vector in vectors {
            if let expected = dimension ?? selected.first?.count, vector.count != expected { continue }
            let normalized = VoiceprintVector.l2Normalize(vector)
            guard !normalized.isEmpty,
                  !selected.contains(where: {
                      VoiceprintVector.cosineSimilarity($0, normalized) >= duplicateSampleSimilarity
                  }) else { continue }
            selected.append(normalized)
            if let limit, selected.count == limit { break }
        }
        return Array(selected.dropFirst(retained.count))
    }

    private static func profileScore(_ profile: SpeakerProfile, embedding: [Float]) -> Float? {
        guard profile.centroid.count == embedding.count else { return nil }
        let centroid = VoiceprintVector.l2Normalize(profile.centroid)
        guard !centroid.isEmpty else { return nil }
        let centroidScore = VoiceprintVector.cosineSimilarity(embedding, centroid)
        let samples = (profile.samples ?? []).prefix(maxRepresentativeSamples).compactMap { vector -> (vector: [Float], score: Float)? in
            guard vector.count == embedding.count else { return nil }
            let normalized = VoiceprintVector.l2Normalize(vector)
            guard !normalized.isEmpty else { return nil }
            return (vector: normalized, score: VoiceprintVector.cosineSimilarity(embedding, normalized))
        }
        guard let best = samples.max(by: { $0.score < $1.score }) else { return centroidScore }
        return samples.reduce(min(centroidScore, best.score)) { score, sample in
            guard sample.score > score,
                  VoiceprintVector.cosineSimilarity(sample.vector, best.vector) < duplicateSampleSimilarity
            else { return score }
            return sample.score
        }
    }

    static func profileThreshold(for segment: Segment) -> Float {
        if segment.track == .system && max(0, segment.end - segment.start) < 1.0 {
            return 0.62
        }
        return profileMatchThreshold
    }

    enum MatchRejectionReason: Equatable {
        case invalidEmbedding
        case noUsableProfiles
        case belowThreshold
        case ambiguousMargin
    }

    struct MatchDecision: Equatable {
        let acceptedProfile: SpeakerProfile?
        let top1Profile: SpeakerProfile?
        let top1Score: Float?
        let top2Profile: SpeakerProfile?
        let top2Score: Float?
        let margin: Float?
        let validDimension: Int
        let isAnomalousVector: Bool
        let rejectionReason: MatchRejectionReason?

        var accepted: Bool { acceptedProfile != nil }
    }

    static func explainProfileMatch(
        embedding: [Float],
        profiles: [SpeakerProfile],
        threshold: Float = profileMatchThreshold,
        margin: Float = profileMatchMargin
    ) -> MatchDecision {
        let normalized = VoiceprintVector.l2Normalize(embedding)
        guard !normalized.isEmpty else {
            return MatchDecision(acceptedProfile: nil, top1Profile: nil, top1Score: nil,
                                 top2Profile: nil, top2Score: nil, margin: nil,
                                 validDimension: 0, isAnomalousVector: true,
                                 rejectionReason: .invalidEmbedding)
        }

        let candidates = profiles.compactMap { profile -> (SpeakerProfile, Float)? in
            guard let score = profileScore(profile, embedding: normalized) else { return nil }
            return (profile, score)
        }.sorted { $0.1 > $1.1 }
        guard let top1 = candidates.first else {
            return MatchDecision(acceptedProfile: nil, top1Profile: nil, top1Score: nil,
                                 top2Profile: nil, top2Score: nil, margin: nil,
                                 validDimension: normalized.count, isAnomalousVector: false,
                                 rejectionReason: .noUsableProfiles)
        }
        let top2 = candidates.dropFirst().first
        let scoreMargin = top2.map { top1.1 - $0.1 }
        let reason: MatchRejectionReason?
        if top1.1 < threshold {
            reason = .belowThreshold
        } else if scoreMargin.map({ $0 < margin }) ?? false {
            reason = .ambiguousMargin
        } else {
            reason = nil
        }
        return MatchDecision(
            acceptedProfile: reason == nil ? top1.0 : nil,
            top1Profile: top1.0, top1Score: top1.1,
            top2Profile: top2?.0, top2Score: top2?.1, margin: scoreMargin,
            validDimension: normalized.count, isAnomalousVector: false,
            rejectionReason: reason)
    }

    static func matchProfile(
        embedding: [Float],
        profiles: [SpeakerProfile],
        threshold: Float = profileMatchThreshold,
        margin: Float = profileMatchMargin
    ) -> (profile: SpeakerProfile, score: Float)? {
        guard !profiles.isEmpty else { return nil }
        let decision = explainProfileMatch(
            embedding: embedding, profiles: profiles, threshold: threshold, margin: margin
        )
        guard let profile = decision.acceptedProfile, let score = decision.top1Score else { return nil }
        return (profile, score)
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
        let targetCentroid = VoiceprintVector.l2Normalize(target.centroid)
        let sourceCentroid = VoiceprintVector.l2Normalize(source.centroid)
        guard !targetCentroid.isEmpty, targetCentroid.count == sourceCentroid.count else {
            return (profiles, nil)
        }
        let (combinedCount, overflow) = max(0, target.sampleCount)
            .addingReportingOverflow(max(0, source.sampleCount))
        guard !overflow else { return (profiles, nil) }
        let mergedCentroid = VoiceprintVector.mergeWeightedCentroids(
            first: targetCentroid,
            firstCount: max(target.sampleCount, 1),
            second: sourceCentroid,
            secondCount: max(source.sampleCount, 1)
        )
        guard !mergedCentroid.isEmpty else { return (profiles, nil) }

        let targetSamples = representativeSamples(existing: target, incoming: [])
        let sourceSamples = representativeSamples(existing: source, incoming: [])
        let anchors = uniqueSamples(Array(targetSamples.prefix(1)) + sourceSamples.prefix(1))
        let targetRecent = Array(targetSamples.dropFirst().reversed())
        let sourceRecent = Array(sourceSamples.dropFirst().reversed())
        var interleaved: [[Float]] = []
        for index in 0..<max(targetRecent.count, sourceRecent.count) {
            if index < targetRecent.count { interleaved.append(targetRecent[index]) }
            if index < sourceRecent.count { interleaved.append(sourceRecent[index]) }
        }
        let recent = uniqueSamples(interleaved, excluding: anchors, limit: maxRepresentativeSamples)
        target.samples = anchors + recent.reversed()
        target.centroid = mergedCentroid
        target.sampleCount = combinedCount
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

struct SpeakerIdentityFields: Equatable {
    let id: String?
    let name: String?
    let role: String?
    let locked: Bool

    init(id: String?, name: String?, role: String?, locked: Bool) {
        self.id = id
        self.name = name
        self.role = role
        self.locked = locked
    }

    init(_ segment: Segment) {
        self.init(
            id: segment.speakerID,
            name: segment.speakerName,
            role: segment.speakerRole,
            locked: segment.speakerLocked
        )
    }
}

struct SpeakerIdentityEdit: Equatable {
    let segmentID: UUID
    let before: SpeakerIdentityFields
    let after: SpeakerIdentityFields

    func reversed() -> SpeakerIdentityEdit {
        SpeakerIdentityEdit(segmentID: segmentID, before: after, after: before)
    }
}

enum VoiceprintEditPolicy {
    static func canReplace(_ current: SpeakerIdentityFields, expected: SpeakerIdentityFields) -> Bool {
        current == expected
    }

    static func shouldPropagate(to segment: Segment, groupID: String?, targetID: UUID) -> Bool {
        if segment.id == targetID { return true }
        guard let groupID, segment.speakerID == groupID else { return false }
        return true
    }

    static func explicitGroupIDs(
        for summary: SpeakerSummary,
        in segments: [Segment]
    ) -> Set<UUID> {
        guard let first = segments.first(where: { $0.id == summary.firstSegmentID }),
              (first.speakerID ?? "__track_\(first.track.rawValue)") == summary.id else {
            return []
        }
        guard let speakerID = summary.speakerID else { return [summary.firstSegmentID] }
        return Set(segments.filter { $0.speakerID == speakerID }.map(\.id))
    }

    static func edits(
        for ids: Set<UUID>,
        in segments: [Segment],
        id: String?,
        name: String?,
        role: String?,
        locked: Bool? = nil
    ) -> [SpeakerIdentityEdit] {
        segments.compactMap { segment -> SpeakerIdentityEdit? in
            guard ids.contains(segment.id) else { return nil }
            let after = SpeakerIdentityFields(
                id: id,
                name: name,
                role: role,
                locked: locked ?? segment.speakerLocked
            )
            let before = SpeakerIdentityFields(segment)
            guard before != after else { return nil }
            return SpeakerIdentityEdit(segmentID: segment.id, before: before, after: after)
        }
    }

    static func undoEdits(
        for segments: [Segment],
        history: [SpeakerIdentityEdit]
    ) -> [SpeakerIdentityEdit] {
        history.compactMap { edit in
            guard let segment = segments.first(where: { $0.id == edit.segmentID }),
                  SpeakerIdentityFields(segment) == edit.after
            else { return nil }
            return edit.reversed()
        }
    }

    static func applying(
        _ edits: [SpeakerIdentityEdit],
        to segments: [Segment]
    ) -> [Segment]? {
        guard !edits.isEmpty else { return nil }
        var indices: [UUID: Int] = [:]
        for (index, segment) in segments.enumerated() { indices[segment.id] = index }
        var updated = segments
        for edit in edits {
            guard let index = indices[edit.segmentID],
                  canReplace(SpeakerIdentityFields(updated[index]), expected: edit.before)
            else { return nil }
            updated[index].speakerID = edit.after.id
            updated[index].speakerName = edit.after.name
            updated[index].speakerRole = edit.after.role
            updated[index].speakerLocked = edit.after.locked
        }
        return updated
    }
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
        var matchedIDs = Set<UUID>()

        let minimumReliableDuration = 1.8
        let normalizedEmbedding: (Segment) -> [Float]? = { seg in
            guard !seg.isPartial, seg.track == target.track,
                  let raw = embeddingsBySegmentID[seg.id],
                  raw.allSatisfy(\.isFinite)
            else { return nil }
            let normalized = VoiceprintVector.l2Normalize(raw)
            return normalized.isEmpty ? nil : normalized
        }

        let targetEmbedding = normalizedEmbedding(target)
        matchedIDs.insert(target.id)

        if let targetSpeakerID = target.speakerID {
            for seg in segments where seg.id != target.id {
                guard !seg.isPartial, !seg.speakerLocked, seg.track == target.track,
                      seg.speakerID == targetSpeakerID
                else { continue }
                if let targetEmbedding, let embedding = normalizedEmbedding(seg) {
                    let score = VoiceprintVector.cosineSimilarity(targetEmbedding, embedding)
                    let isLongEnough = seg.end - seg.start >= minimumReliableDuration
                    guard score >= threshold && (isLongEnough || score >= 0.90) else { continue }
                }
                matchedIDs.insert(seg.id)
            }
        }

        guard let targetEmbedding else {
            return VoiceprintTagPlan(
                matchedSegmentIDs: matchedIDs,
                collectedEmbeddings: [],
                similarPropagatedCount: 0
            )
        }

        var similarCount = 0
        if includeSimilarClusters {
            var clusterMembers: [String: [Segment]] = [:]
            for seg in segments where !matchedIDs.contains(seg.id) && seg.track == target.track {
                guard !seg.isPartial, !seg.speakerLocked,
                      seg.end - seg.start >= minimumReliableDuration,
                      normalizedEmbedding(seg) != nil
                else { continue }
                if let sid = seg.speakerID, enrolledProfileIDs.contains(sid) {
                    continue
                }
                if let sid = seg.speakerID,
                   !sid.hasPrefix(seg.track == .mic ? "mic-" : "sys-") {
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
                let allMembersMatch = memberEmbs.allSatisfy {
                    VoiceprintVector.cosineSimilarity(targetEmbedding, $0) >= threshold
                }
                guard allMembersMatch else { continue }
                let clusterCentroid = VoiceprintVector.mergeCentroid(
                    existing: [], existingCount: 0, newSamples: memberEmbs
                )
                guard !clusterCentroid.isEmpty else { continue }
                let score = VoiceprintVector.cosineSimilarity(targetEmbedding, clusterCentroid)
                if score >= threshold {
                    for member in members {
                        matchedIDs.insert(member.id)
                        similarCount += 1
                    }
                }
            }
        }

        var collected: [[Float]] = []
        var collectedSet = Set<[Float]>()
        for seg in segments where matchedIDs.contains(seg.id) {
            guard seg.id == target.id || seg.end - seg.start >= minimumReliableDuration else { continue }
            guard let norm = normalizedEmbedding(seg) else { continue }
            if VoiceprintVector.cosineSimilarity(targetEmbedding, norm) < threshold {
                continue
            }
            if !norm.isEmpty && collectedSet.insert(norm).inserted {
                collected.append(norm)
            }
        }

        return VoiceprintTagPlan(
            matchedSegmentIDs: matchedIDs,
            collectedEmbeddings: collected,
            similarPropagatedCount: similarCount
        )
    }

    /// Consolidate tiny 1–2 utterance temporary clusters into established
    /// same-track clusters (`>= 3` utterances, or the closest cluster if above cap)
    /// to prevent single-meeting speaker fragmentation (10–20+ speakers).
    /// Enrolled profiles are never modified or stolen.
    static func consolidateFragmentClusters(
        in segments: inout [Segment],
        embeddingsBySegmentID: [UUID: [Float]],
        enrolledProfileIDs: Set<String>,
        threshold: Float = VoiceprintPolicy.fragmentConsolidationThreshold,
        protectedSegmentIDs: Set<UUID> = [],
        excludedSegmentIDs: Set<UUID> = []
    ) -> Int {
        guard !embeddingsBySegmentID.isEmpty else { return 0 }
        var changedCount = 0

        for track in Track.allCases {
            var groups: [String: [Int]] = [:]
            for idx in segments.indices {
                let seg = segments[idx]
                guard !seg.isPartial, seg.track == track, !seg.speakerLocked,
                      !protectedSegmentIDs.contains(seg.id),
                      !excludedSegmentIDs.contains(seg.id),
                      let sid = seg.speakerID,
                      !enrolledProfileIDs.contains(sid),
                      sid.hasPrefix(track == .mic ? "mic-" : "sys-")
                else { continue }
                groups[sid, default: []].append(idx)
            }
            guard groups.count > 1 else { continue }

            var centroids: [String: [Float]] = [:]
            for (sid, indices) in groups {
                let embs = indices.compactMap { idx -> [Float]? in
                    guard let raw = embeddingsBySegmentID[segments[idx].id] else { return nil }
                    let norm = VoiceprintVector.l2Normalize(raw)
                    return norm.isEmpty ? nil : norm
                }
                if !embs.isEmpty {
                    centroids[sid] = VoiceprintVector.mergeCentroid(
                        existing: [], existingCount: 0, newSamples: embs
                    )
                }
            }

            let majorIDs = groups
                .filter { $0.value.count >= 3 && centroids[$0.key] != nil }
                .sorted {
                    if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                    return $0.key < $1.key
                }
                .map(\.key)
            guard !majorIDs.isEmpty else { continue }

            let minorIDs = groups
                .filter { $0.value.count <= 2 }
                .sorted { $0.key < $1.key }
                .map(\.key)

            for minorID in minorIDs {
                guard let minorCentroid = centroids[minorID]
                else { continue }

                let rankedTargets = majorIDs.compactMap { majorID -> (id: String, score: Float)? in
                    guard majorID != minorID, let majorCentroid = centroids[majorID] else { return nil }
                    let score = VoiceprintVector.cosineSimilarity(minorCentroid, majorCentroid)
                    return score.isFinite ? (majorID, score) : nil
                }.sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.id < $1.id
                }
                if let best = rankedTargets.first,
                   best.score >= threshold,
                   rankedTargets.dropFirst().first.map({ best.score - $0.score < VoiceprintPolicy.profileMatchMargin }) == true {
                    continue
                }
                guard let best = rankedTargets.first,
                      best.score >= threshold,
                      let minorIndices = groups[minorID],
                      let repIdx = groups[best.id]?.first
                else { continue }

                let targetName = segments[repIdx].speakerName
                let targetRole = segments[repIdx].speakerRole
                for idx in minorIndices {
                    guard !segments[idx].speakerLocked,
                          !segments[idx].isPartial,
                          !protectedSegmentIDs.contains(segments[idx].id)
                    else { continue }
                    segments[idx].speakerID = best.id
                    segments[idx].speakerName = targetName
                    segments[idx].speakerRole = targetRole
                    changedCount += 1
                }
            }
        }
        return changedCount
    }

    /// Offline single-recording pass: re-matches segments against enrolled
    /// voiceprint profiles and merges similar same-track temporary clusters.
    @discardableResult
    static func reclusterRecording(
        segments: inout [Segment],
        embeddingsBySegmentID: [UUID: [Float]],
        profiles: [SpeakerProfile],
        isChinese: Bool,
        profileThreshold: Float = VoiceprintPolicy.profileMatchThreshold,
        clusterThreshold: Float = VoiceprintPolicy.sessionClusterThreshold
    ) -> Int {
        var changedCount = 0
        let usableProfiles = profiles.filter { !$0.centroid.isEmpty }
        let enrolledIDs = Set(profiles.map(\.id))
        var protectedSegmentIDs = Set<UUID>()
        var step2RewrittenSegmentIDs = Set<UUID>()

        func isTemporaryID(_ id: String?, for track: Track) -> Bool {
            guard let id else { return false }
            return id.hasPrefix(track == .mic ? "mic-" : "sys-")
        }

        // Step 1: Attach any matching enrolled profile to un-enrolled utterances.
        if !embeddingsBySegmentID.isEmpty, !usableProfiles.isEmpty {
            for idx in segments.indices {
                let seg = segments[idx]
                if seg.isPartial || seg.speakerLocked { continue }
                if let sid = seg.speakerID,
                   enrolledIDs.contains(sid) || !isTemporaryID(sid, for: seg.track) { continue }
                guard let emb = embeddingsBySegmentID[seg.id] else { continue }
                let decision = VoiceprintPolicy.explainProfileMatch(
                    embedding: emb,
                    profiles: usableProfiles,
                    threshold: max(profileThreshold, VoiceprintPolicy.profileThreshold(for: seg)))
                guard let matchProfile = decision.acceptedProfile
                else {
                    if decision.rejectionReason == .ambiguousMargin {
                        protectedSegmentIDs.insert(seg.id)
                    }
                    continue
                }
                let roleVal = matchProfile.role.isEmpty ? nil : matchProfile.role
                segments[idx].speakerID = matchProfile.id
                segments[idx].speakerName = matchProfile.name
                segments[idx].speakerRole = roleVal
                changedCount += 1
            }
        }

        // Step 2: Merge similar same-track temporary clusters by centroid similarity.
        for track in Track.allCases {
            var groups: [String: [Int]] = [:]
            for idx in segments.indices {
                let seg = segments[idx]
                guard !seg.isPartial, seg.track == track, !seg.speakerLocked,
                      !protectedSegmentIDs.contains(seg.id),
                      let sid = seg.speakerID,
                      !enrolledIDs.contains(sid),
                      isTemporaryID(sid, for: track)
                else { continue }
                groups[sid, default: []].append(idx)
            }
            let sortedIDs = groups.keys.sorted {
                let leftCount = groups[$0]?.count ?? 0
                let rightCount = groups[$1]?.count ?? 0
                if leftCount != rightCount { return leftCount > rightCount }
                return $0 < $1
            }
            guard sortedIDs.count > 1 else { continue }

            var centroids: [String: [Float]] = [:]
            for sid in sortedIDs {
                let embs = (groups[sid] ?? []).compactMap { idx -> [Float]? in
                    guard let raw = embeddingsBySegmentID[segments[idx].id] else { return nil }
                    let norm = VoiceprintVector.l2Normalize(raw)
                    return norm.isEmpty ? nil : norm
                }
                if !embs.isEmpty {
                    centroids[sid] = VoiceprintVector.mergeCentroid(
                        existing: [], existingCount: 0, newSamples: embs
                    )
                }
            }

            var mergedSources = Set<String>()
            for i in 0..<sortedIDs.count {
                let srcID = sortedIDs[i]
                guard let srcC = centroids[srcID] else { continue }
                let rankedTargets = sortedIDs[..<i].compactMap { dstID -> (id: String, score: Float)? in
                    guard !mergedSources.contains(dstID), let dstC = centroids[dstID] else { return nil }
                    let score = VoiceprintVector.cosineSimilarity(srcC, dstC)
                    return score.isFinite ? (dstID, score) : nil
                }.sorted {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.id < $1.id
                }
                if let best = rankedTargets.first,
                   best.score >= clusterThreshold,
                   rankedTargets.dropFirst().first.map({ best.score - $0.score < VoiceprintPolicy.profileMatchMargin }) == true {
                    protectedSegmentIDs.formUnion((groups[srcID] ?? []).map { segments[$0].id })
                    continue
                }
                guard let best = rankedTargets.first,
                      best.score >= clusterThreshold,
                      let repIdx = groups[best.id]?.first
                else { continue }

                let repName = segments[repIdx].speakerName
                let repRole = segments[repIdx].speakerRole
                for idx in groups[srcID] ?? [] {
                    guard !segments[idx].speakerLocked,
                          !segments[idx].isPartial,
                          !protectedSegmentIDs.contains(segments[idx].id)
                    else { continue }
                    segments[idx].speakerID = best.id
                    segments[idx].speakerName = repName
                    segments[idx].speakerRole = repRole
                    changedCount += 1
                    step2RewrittenSegmentIDs.insert(segments[idx].id)
                }
                mergedSources.insert(srcID)
            }
        }

        // Step 3: Consolidate tiny 1-2 utterance fragments into major clusters.
        changedCount += consolidateFragmentClusters(
            in: &segments,
            embeddingsBySegmentID: embeddingsBySegmentID,
            enrolledProfileIDs: enrolledIDs,
            protectedSegmentIDs: protectedSegmentIDs,
            excludedSegmentIDs: step2RewrittenSegmentIDs
        )
        // Step 4: Smooth short unassigned utterances & A->B->A sandwiches
        // on the same track without altering segment timestamps.
        changedCount += smoothSpeakerTurns(
            in: &segments,
            enrolledProfileIDs: enrolledIDs,
            embeddingsBySegmentID: embeddingsBySegmentID,
            protectedSegmentIDs: protectedSegmentIDs
        )
        return changedCount
    }

    /// Eliminate tiny same-track speaker switches without altering segment timestamps.
    @discardableResult
    static func smoothSpeakerTurns(
        in segments: inout [Segment],
        enrolledProfileIDs: Set<String>,
        embeddingsBySegmentID: [UUID: [Float]] = [:],
        protectedSegmentIDs: Set<UUID> = []
    ) -> Int {
        guard segments.count >= 2 else { return 0 }
        var changedCount = 0

        func assignSpeaker(at index: Int, from donor: Segment) {
            guard !segments[index].speakerLocked else { return }
            segments[index].speakerID = donor.speakerID
            segments[index].speakerName = donor.speakerName
            segments[index].speakerRole = donor.speakerRole
            changedCount += 1
        }

        // Phase A: adopt unassigned short segments (`speakerID == nil`) from same-track neighbors.
        for idx in segments.indices {
            let seg = segments[idx]
            guard !seg.isPartial, !seg.speakerLocked, seg.speakerID == nil,
                  !protectedSegmentIDs.contains(seg.id)
            else { continue }
            let duration = max(0, seg.end - seg.start)
            let charCount = seg.text.trimmingCharacters(in: .whitespacesAndNewlines).count
            guard duration <= 3.5 && charCount <= 20 else { continue }
            if duration <= 1.8 && charCount <= 8 { continue }

            let prevIdx = segments[..<idx].lastIndex {
                !$0.isPartial && $0.track == seg.track
            }
            let nextIdx: Int? = idx + 1 < segments.count
                ? segments[(idx + 1)..<segments.count].firstIndex {
                    !$0.isPartial && $0.track == seg.track
                }
                : nil

            let evidenceAllowsAssignment: (Segment, Segment, Segment) -> Bool = { target, left, right in
                guard let targetRaw = embeddingsBySegmentID[target.id] else { return true }
                guard let leftRaw = embeddingsBySegmentID[left.id],
                      let rightRaw = embeddingsBySegmentID[right.id]
                else { return false }
                let targetEmbedding = VoiceprintVector.l2Normalize(targetRaw)
                let leftEmbedding = VoiceprintVector.l2Normalize(leftRaw)
                let rightEmbedding = VoiceprintVector.l2Normalize(rightRaw)
                guard !targetEmbedding.isEmpty, !leftEmbedding.isEmpty, !rightEmbedding.isEmpty else {
                    return false
                }
                let threshold = VoiceprintPolicy.sessionClusterThreshold
                return VoiceprintVector.cosineSimilarity(targetEmbedding, leftEmbedding) >= threshold
                    && VoiceprintVector.cosineSimilarity(targetEmbedding, rightEmbedding) >= threshold
            }

            if let p = prevIdx, let n = nextIdx,
               let donorID = segments[p].speakerID,
               donorID == segments[n].speakerID,
               donorID.hasPrefix(seg.track == .mic ? "mic-" : "sys-"),
               !enrolledProfileIDs.contains(donorID),
               !segments[p].speakerLocked,
               !segments[n].speakerLocked,
               idx == p + 1, idx == n - 1,
               seg.start - segments[p].end <= 4.5,
               segments[n].start - seg.end <= 4.5,
               evidenceAllowsAssignment(seg, segments[p], segments[n]) {
                assignSpeaker(at: idx, from: segments[p])
                continue
            }

        }

        return changedCount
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
            if seg.speakerLocked { continue }
            if let sid = seg.speakerID, enrolledIDs.contains(sid) {
                continue
            }
            if let sid = seg.speakerID,
               !sid.hasPrefix(seg.track == .mic ? "mic-" : "sys-") {
                continue
            }
            let key = "\(seg.track.rawValue):\(seg.speakerID ?? "__nil_\(seg.id.uuidString)")"
            clusters[key, default: []].append(seg)
        }

        var assignments: [UUID: SpeakerProfile] = [:]
        for (_, members) in clusters {
            var hit: SpeakerProfile?
            var hasInvalidEvidence = false
            for member in members {
                guard let raw = embeddingsBySegmentID[member.id] else { continue }
                let memberThreshold = max(threshold, VoiceprintPolicy.profileThreshold(for: member))
                let decision = VoiceprintPolicy.explainProfileMatch(
                    embedding: raw, profiles: profiles, threshold: memberThreshold
                )
                guard let memberHit = decision.acceptedProfile else {
                    hasInvalidEvidence = true
                    break
                }
                if let hit, hit.id != memberHit.id {
                    hasInvalidEvidence = true
                    break
                }
                hit = memberHit
            }
            guard !hasInvalidEvidence, let hit else { continue }
            for seg in members {
                assignments[seg.id] = hit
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
    private var lastClusterIDByTrack: [Track: String] = [:]
    private var lastClusterEndByTrack: [Track: Double] = [:]
    private var continuityUsedByTrack: Set<Track> = []
    private let labels = ["A", "B", "C", "D", "E", "F", "G", "H"]
    private let systemThreshold: Float
    private let shortThreshold: Float

    init(
        systemThreshold: Float = VoiceprintPolicy.sessionClusterThreshold,
        shortThreshold: Float = VoiceprintPolicy.shortUtteranceAttachThreshold
    ) {
        self.systemThreshold = systemThreshold
        self.shortThreshold = shortThreshold
    }

    static func offlineSystemCalibration() -> SessionSpeakerTracker {
        SessionSpeakerTracker(systemThreshold: 0.46, shortThreshold: 0.46)
    }

    func reset() {
        clusters.removeAll()
        lastClusterIDByTrack.removeAll()
        lastClusterEndByTrack.removeAll()
        continuityUsedByTrack.removeAll()
    }

    /// Resolve a segment's speaker identity using enrolled profiles first,
    /// then falling back to intra-session clustering (`sys-1`, `mic-1`, ...).
    func resolve(
        segment: inout Segment,
        profiles: [SpeakerProfile],
        isChinese: Bool
    ) {
        if segment.speakerLocked {
            clearContinuity(for: segment.track)
            return
        }
        if segment.speakerID != nil {
            clearContinuity(for: segment.track)
            return
        }
        guard let rawEmb = segment.tempEmbedding, !rawEmb.isEmpty else { return }
        let emb = VoiceprintVector.l2Normalize(rawEmb)
        guard !emb.isEmpty else { return }

        if let hit = VoiceprintPolicy.matchProfile(
            embedding: emb,
            profiles: profiles,
            threshold: VoiceprintPolicy.profileThreshold(for: segment)
        ) {
            clearContinuity(for: segment.track)
            segment.speakerID = hit.profile.id
            segment.speakerName = hit.profile.name
            segment.speakerRole = hit.profile.role.isEmpty ? nil : hit.profile.role
            return
        }

        let prefix = segment.track == .mic ? "mic" : "sys"
        let trackIndices = clusters.indices.filter { clusters[$0].id.hasPrefix(prefix) }
        let ranked = trackIndices.map { index in
            (index: index, score: VoiceprintVector.cosineSimilarity(emb, clusters[index].centroid))
        }.filter { $0.score.isFinite }.sorted { $0.score > $1.score }
        let bestIndex = ranked.first?.index
        let bestScore = ranked.first?.score ?? -1

        let duration = max(0, segment.end - segment.start)
        let isShortUtterance = duration < 1.8 || segment.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 8
        let maxClusters = segment.track == .mic
            ? VoiceprintPolicy.maxAutoMicClusters
            : VoiceprintPolicy.maxAutoSystemClusters
        let baseThreshold = segment.track == .mic
            ? VoiceprintPolicy.micClusterThreshold
            : systemThreshold
        let shortAttachThreshold = segment.track == .mic
            ? VoiceprintPolicy.shortUtteranceAttachThreshold
            : min(systemThreshold, shortThreshold)

        let competitionThreshold = isShortUtterance
            ? shortAttachThreshold
            : baseThreshold
        let isCompetitive = segment.track == .system
            && bestScore >= competitionThreshold && ranked.count > 1
            && bestScore - ranked[1].score < VoiceprintPolicy.profileMatchMargin
        if let idx = bestIndex {
            let shouldJoinDirect = bestScore >= baseThreshold
            let shouldAttachShort = isShortUtterance && bestScore >= shortAttachThreshold

            let continuityID = lastClusterIDByTrack[segment.track]
            let continuityGap = lastClusterEndByTrack[segment.track].map { segment.start - $0 }
            let continuityCandidate = continuityID.flatMap { id in
                ranked.prefix(2).first(where: { clusters[$0.index].id == id })
            }
            let strongContinuity = isCompetitive && !continuityUsedByTrack.contains(segment.track)
                && continuityCandidate != nil
                && continuityGap.map { $0 >= 0 && $0 <= 2.5 } == true
                && (continuityCandidate?.score ?? -1) >= baseThreshold + 0.04

            if isCompetitive && !strongContinuity {
                return
            }

            if shouldJoinDirect || shouldAttachShort {
                // Only update centroid with confident, non-fragment utterances
                // so noisy 1s clips do not drift the speaker centroid.
                let resolvedIndex = strongContinuity ? (continuityCandidate?.index ?? idx) : idx
                if shouldJoinDirect && !isShortUtterance && !strongContinuity {
                    clusters[resolvedIndex].centroid = VoiceprintVector.mergeCentroid(
                        existing: clusters[resolvedIndex].centroid,
                        existingCount: clusters[resolvedIndex].count,
                        newSamples: [emb]
                    )
                }
                if !isShortUtterance && !strongContinuity {
                    clusters[resolvedIndex].count += 1
                }
                if strongContinuity {
                    continuityUsedByTrack.insert(segment.track)
                } else {
                    continuityUsedByTrack.remove(segment.track)
                }
                lastClusterIDByTrack[segment.track] = clusters[resolvedIndex].id
                lastClusterEndByTrack[segment.track] = segment.end
                segment.speakerID = clusters[resolvedIndex].id
                segment.speakerName = clusters[resolvedIndex].label
                return
            }
        }

        let sameTrackCount = trackIndices.count
        if sameTrackCount >= maxClusters { return }
        let letter = sameTrackCount < labels.count ? labels[sameTrackCount] : "\(sameTrackCount + 1)"
        let id = "\(prefix)-\(sameTrackCount + 1)"
        let label = segment.track == .mic
            ? (isChinese ? "我方 \(letter)" : "Me \(letter)")
            : (isChinese ? "说话人 \(letter)" : "Speaker \(letter)")
        clusters.append(Cluster(id: id, label: label, centroid: emb, count: 1))
        lastClusterIDByTrack[segment.track] = id
        lastClusterEndByTrack[segment.track] = segment.end
        continuityUsedByTrack.remove(segment.track)
        segment.speakerID = id
        segment.speakerName = label
    }

    private func clearContinuity(for track: Track) {
        lastClusterIDByTrack.removeValue(forKey: track)
        lastClusterEndByTrack.removeValue(forKey: track)
        continuityUsedByTrack.remove(track)
    }
}

/// Pure formatter for compact speaker avatar badges across transcript rows,
/// compact overlays, and expanded split overlays.
enum SpeakerAvatarFormatter {
    private static let systemAutoPrefixes = ["说话人 ", "Speaker "]
    private static let micAutoPrefixes = ["我方 ", "Me "]

    static func badgeText(
        speakerName: String?,
        speakerID: String?,
        track: Track,
        isChinese: Bool
    ) -> String {
        let trimmed = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            for prefix in systemAutoPrefixes where trimmed.hasPrefix(prefix) {
                let suffix = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !suffix.isEmpty {
                    return String(suffix.prefix(2))
                }
            }
            for prefix in micAutoPrefixes where trimmed.hasPrefix(prefix) {
                let suffix = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if suffix == "A" || suffix == "1" || suffix.isEmpty {
                    return isChinese ? "我" : "Me"
                }
                return isChinese ? "我\(suffix.prefix(1))" : "M\(suffix.prefix(1))"
            }
            if isDefaultTrackName(trimmed) {
                return fallbackBadge(speakerID: speakerID, track: track, isChinese: isChinese)
            }
            return humanInitials(for: trimmed)
        }
        return fallbackBadge(speakerID: speakerID, track: track, isChinese: isChinese)
    }

    static func isNamedSpeaker(
        speakerName: String?,
        speakerID: String?
    ) -> Bool {
        let trimmed = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, !isDefaultTrackName(trimmed) else { return false }
        for prefix in systemAutoPrefixes where trimmed.hasPrefix(prefix) { return false }
        for prefix in micAutoPrefixes where trimmed.hasPrefix(prefix) { return false }
        if let sid = speakerID, sid.hasPrefix("sys-") || sid.hasPrefix("mic-") {
            return false
        }
        return true
    }

    private static func isDefaultTrackName(_ name: String) -> Bool {
        name == "对方" || name == "我" || name == "System Audio" || name == "Mic"
    }

    private static func fallbackBadge(
        speakerID: String?,
        track: Track,
        isChinese: Bool
    ) -> String {
        if track == .mic {
            return isChinese ? "我" : "Me"
        }
        if let sid = speakerID, sid.hasPrefix("sys-") {
            let numStr = String(sid.dropFirst(4))
            if let num = Int(numStr), num >= 1, num <= 8 {
                let letters = ["A", "B", "C", "D", "E", "F", "G", "H"]
                return letters[num - 1]
            }
            if !numStr.isEmpty { return String(numStr.prefix(2)) }
        }
        return "S"
    }

    /// Surname first character for CJK names (`张三` -> `张`),
    /// uppercase initials for Latin names (`Alice Wang` -> `AW`, `Bob` -> `B`).
    private static func humanInitials(for name: String) -> String {
        let tokens = name.split(whereSeparator: { $0.isWhitespace || $0 == "·" || $0 == "-" })
        guard let firstToken = tokens.first, let firstChar = firstToken.first else {
            return String(name.prefix(1))
        }
        if firstChar.isASCII && firstChar.isLetter {
            if tokens.count >= 2, let secondChar = tokens[1].first, secondChar.isASCII && secondChar.isLetter {
                return "\(firstChar)\(secondChar)".uppercased()
            }
            return String(firstChar).uppercased()
        }
        return String(firstChar)
    }
}
