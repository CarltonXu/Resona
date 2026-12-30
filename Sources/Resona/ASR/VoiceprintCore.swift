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

    static func matchProfile(
        embedding: [Float],
        profiles: [SpeakerProfile],
        threshold: Float = profileMatchThreshold,
        margin: Float = profileMatchMargin
    ) -> (profile: SpeakerProfile, score: Float)? {
        let norm = VoiceprintVector.l2Normalize(embedding)
        guard !norm.isEmpty else { return nil }
        let candidates = profiles.compactMap { profile -> (SpeakerProfile, Float)? in
            let centroid = VoiceprintVector.l2Normalize(profile.centroid)
            guard centroid.count == norm.count else { return nil }
            let score = VoiceprintVector.cosineSimilarity(norm, centroid)
            return score.isFinite ? (profile, score) : nil
        }.sorted { $0.1 > $1.1 }
        guard let best = candidates.first, best.1 >= threshold else { return nil }
        if let second = candidates.dropFirst().first, best.1 - second.1 < margin {
            return nil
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
                    if seg.speakerLocked { continue }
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

        var collected: [[Float]] = []
        var collectedSet = Set<[Float]>()
        for seg in segments where matchedIDs.contains(seg.id) {
            guard let raw = embeddingsBySegmentID[seg.id] else { continue }
            let norm = VoiceprintVector.l2Normalize(raw)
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
        threshold: Float = VoiceprintPolicy.fragmentConsolidationThreshold
    ) -> Int {
        guard !embeddingsBySegmentID.isEmpty else { return 0 }
        var changedCount = 0

        for track in Track.allCases {
            var groups: [String: [Int]] = [:]
            for idx in segments.indices {
                let seg = segments[idx]
                guard !seg.isPartial, seg.track == track, !seg.speakerLocked,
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
                .sorted { $0.value.count > $1.value.count }
                .map(\.key)
            guard !majorIDs.isEmpty else { continue }

            let minorIDs = groups
                .filter { $0.value.count <= 2 }
                .map(\.key)

            for minorID in minorIDs {
                guard let minorCentroid = centroids[minorID],
                      let minorIndices = groups[minorID]
                else { continue }

                var bestTarget: String?
                var bestScore: Float = -1
                for majorID in majorIDs where majorID != minorID {
                    guard let majorCentroid = centroids[majorID] else { continue }
                    let score = VoiceprintVector.cosineSimilarity(minorCentroid, majorCentroid)
                    if score > bestScore {
                        bestScore = score
                        bestTarget = majorID
                    }
                }
                guard let targetID = bestTarget,
                      bestScore >= threshold,
                      let repIdx = groups[targetID]?.first
                else { continue }

                let targetName = segments[repIdx].speakerName
                let targetRole = segments[repIdx].speakerRole
                for idx in minorIndices {
                    guard !segments[idx].speakerLocked else { continue }
                    segments[idx].speakerID = targetID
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

        // Step 1: Attach any matching enrolled profile to un-enrolled utterances.
        if !embeddingsBySegmentID.isEmpty, !usableProfiles.isEmpty {
            for idx in segments.indices {
                let seg = segments[idx]
                if seg.speakerLocked { continue }
                if let sid = seg.speakerID,
                   !sid.hasPrefix("sys-"), !sid.hasPrefix("mic-") {
                    continue
                }
                guard let emb = embeddingsBySegmentID[seg.id],
                      let match = VoiceprintPolicy.matchProfile(
                        embedding: emb, profiles: usableProfiles, threshold: profileThreshold)
                else { continue }
                let roleVal = match.profile.role.isEmpty ? nil : match.profile.role
                segments[idx].speakerID = match.profile.id
                segments[idx].speakerName = match.profile.name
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
                      let sid = seg.speakerID,
                      !enrolledIDs.contains(sid)
                else { continue }
                groups[sid, default: []].append(idx)
            }
            let sortedIDs = groups.keys.sorted {
                (groups[$0]?.count ?? 0) > (groups[$1]?.count ?? 0)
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

            var mergedInto: [String: String] = [:]
            for i in 0..<sortedIDs.count {
                let srcID = sortedIDs[i]
                guard mergedInto[srcID] == nil, let srcC = centroids[srcID] else { continue }
                for j in 0..<i {
                    let dstID = sortedIDs[j]
                    let rootDst = mergedInto[dstID] ?? dstID
                    guard let dstC = centroids[rootDst] else { continue }
                    if VoiceprintVector.cosineSimilarity(srcC, dstC) >= clusterThreshold {
                        mergedInto[srcID] = rootDst
                        let repIdx = groups[rootDst]?.first
                        let repName = repIdx.flatMap { segments[$0].speakerName }
                        let repRole = repIdx.flatMap { segments[$0].speakerRole }
                        for idx in groups[srcID] ?? [] {
                            guard !segments[idx].speakerLocked else { continue }
                            segments[idx].speakerID = rootDst
                            segments[idx].speakerName = repName
                            segments[idx].speakerRole = repRole
                            changedCount += 1
                        }
                        break
                    }
                }
            }
        }

        // Step 3: Consolidate tiny 1-2 utterance fragments into major clusters.
        changedCount += consolidateFragmentClusters(
            in: &segments,
            embeddingsBySegmentID: embeddingsBySegmentID,
            enrolledProfileIDs: enrolledIDs
        )
        // Step 4: Smooth short unassigned utterances & A->B->A sandwiches
        // on the same track without altering segment timestamps.
        changedCount += smoothSpeakerTurns(
            in: &segments,
            enrolledProfileIDs: enrolledIDs
        )
        return changedCount
    }

    /// Eliminate tiny same-track speaker switches without altering segment timestamps.
    @discardableResult
    static func smoothSpeakerTurns(
        in segments: inout [Segment],
        enrolledProfileIDs _: Set<String>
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
            guard !seg.isPartial, !seg.speakerLocked, seg.speakerID == nil else { continue }
            let duration = max(0, seg.end - seg.start)
            let charCount = seg.text.trimmingCharacters(in: .whitespacesAndNewlines).count
            guard duration <= 3.5 && charCount <= 20 else { continue }
            if duration <= 1.8 && charCount <= 8 { continue }

            let prevIdx = segments[..<idx].lastIndex {
                !$0.isPartial && $0.track == seg.track && $0.speakerID != nil
            }
            let nextIdx = segments[segments.index(after: idx)...].firstIndex {
                !$0.isPartial && $0.track == seg.track && $0.speakerID != nil
            }

            if let p = prevIdx, let n = nextIdx,
               segments[p].speakerID == segments[n].speakerID,
               seg.start - segments[p].end <= 4.5,
               segments[n].start - seg.end <= 4.5 {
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
    }

    /// Resolve a segment's speaker identity using enrolled profiles first,
    /// then falling back to intra-session clustering (`sys-1`, `mic-1`, ...).
    func resolve(
        segment: inout Segment,
        profiles: [SpeakerProfile],
        isChinese: Bool
    ) {
        guard !segment.speakerLocked else { return }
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
        let trackIndices = clusters.indices.filter { clusters[$0].id.hasPrefix(prefix) }
        var bestIndex: Int?
        var bestScore: Float = -1
        for idx in trackIndices {
            let score = VoiceprintVector.cosineSimilarity(emb, clusters[idx].centroid)
            if score > bestScore {
                bestScore = score
                bestIndex = idx
            }
        }

        let duration = max(0, segment.end - segment.start)
        let isShortUtterance = duration < 1.8 || segment.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 8
        let maxClusters = segment.track == .mic
            ? VoiceprintPolicy.maxAutoMicClusters
            : VoiceprintPolicy.maxAutoSystemClusters
        let baseThreshold = segment.track == .mic
            ? VoiceprintPolicy.micClusterThreshold
            : systemThreshold

        if let idx = bestIndex {
            let shouldJoinDirect = bestScore >= baseThreshold
            let shortAttachThreshold = segment.track == .mic
                ? VoiceprintPolicy.shortUtteranceAttachThreshold
                : min(systemThreshold, shortThreshold)
            let shouldAttachShort = isShortUtterance && bestScore >= shortAttachThreshold

            if shouldJoinDirect || shouldAttachShort {
                // Only update centroid with confident, non-fragment utterances
                // so noisy 1s clips do not drift the speaker centroid.
                if shouldJoinDirect && !isShortUtterance {
                    clusters[idx].centroid = VoiceprintVector.mergeCentroid(
                        existing: clusters[idx].centroid,
                        existingCount: clusters[idx].count,
                        newSamples: [emb]
                    )
                }
                clusters[idx].count += 1
                segment.speakerID = clusters[idx].id
                segment.speakerName = clusters[idx].label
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
        segment.speakerID = id
        segment.speakerName = label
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
