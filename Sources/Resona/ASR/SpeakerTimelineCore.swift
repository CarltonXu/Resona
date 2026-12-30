import Foundation

enum SpeakerTimeline {
    static func changePoints(source: Segment) -> [Double] {
        let windows = uniqueWindows(source.speakerWindows, track: source.track, start: source.start, end: source.end)
        guard windows.count >= 4 else { return [] }
        let normalized = windows.map { VoiceprintVector.l2Normalize($0.embedding) }
        var points: [Double] = []
        for boundary in 2..<(windows.count - 1) {
            let left = Array(normalized[(boundary - 2)..<boundary])
            let right = Array(normalized[boundary..<(boundary + 2)])
            guard left.count == 2, right.count == 2,
                  let leftCenter = center(left), let rightCenter = center(right),
                  VoiceprintVector.cosineSimilarity(left[0], left[1]) >= 0.70,
                  VoiceprintVector.cosineSimilarity(right[0], right[1]) >= 0.70,
                  VoiceprintVector.cosineSimilarity(leftCenter, rightCenter) < 0.55 else { continue }
            let leftWindow = windows[boundary - 1]
            let rightWindow = windows[boundary]
            let point = (leftWindow.start + leftWindow.end + rightWindow.start + rightWindow.end) / 4
            if points.last.map({ point - $0 < 0.5 }) != true {
                points.append(point)
            }
        }
        return points
    }

    static func attribute(
        source: Segment,
        sentences: inout [Segment],
        embeddings: inout [UUID: [Float]],
        tracker: SessionSpeakerTracker,
        profiles: [SpeakerProfile],
        isChinese: Bool
    ) {
        let windows = uniqueWindows(source.speakerWindows, track: source.track, start: source.start, end: source.end)
        if windows.isEmpty {
            guard let raw = source.tempEmbedding,
                  !VoiceprintVector.l2Normalize(raw).isEmpty else { return }
            var fallback = source
            fallback.tempEmbedding = raw
            tracker.resolve(segment: &fallback, profiles: profiles, isChinese: isChinese)
            for index in sentences.indices where sentences[index].track == source.track {
                guard overlap(sentences[index].start, sentences[index].end, source.start, source.end) != nil else { continue }
                if !sentences[index].speakerLocked {
                    apply(SpeakerIdentityFields(fallback), to: &sentences[index])
                }
                embeddings[sentences[index].id] = raw
            }
            return
        }

        var labels: [String?] = []
        var identities: [SpeakerIdentityFields?] = []
        for window in windows {
            var resolved = Segment(
                id: UUID(), track: window.track, start: window.start, end: window.end,
                language: source.language, rawText: source.rawText,
                text: source.text.isEmpty ? "voiceprint" : source.text,
                tempEmbedding: window.embedding
            )
            tracker.resolve(segment: &resolved, profiles: profiles, isChinese: isChinese)
            labels.append(resolved.speakerID)
            identities.append(resolved.speakerID == nil ? nil : SpeakerIdentityFields(resolved))
        }
        let originalLabels = labels
        stabilize(labels: &labels, identities: &identities, windows: windows,
                  protectedIDs: Set(profiles.map(\.id)))

        for index in sentences.indices {
            guard sentences[index].track == source.track else { continue }
            var scores: [String: Double] = [:]
            var candidates: [String: SpeakerIdentityFields] = [:]
            var samples: [String: [[Float]]] = [:]
            for windowIndex in windows.indices {
                guard let label = labels[windowIndex],
                      let identity = identities[windowIndex],
                      let overlap = overlap(sentences[index].start, sentences[index].end,
                                            windows[windowIndex].start, windows[windowIndex].end),
                      overlap > 0 else { continue }
                scores[label, default: 0] += overlap
                candidates[label] = identity
                if originalLabels[windowIndex] == label {
                    samples[label, default: []].append(windows[windowIndex].embedding)
                }
            }
            let ordered = scores.sorted { $0.value > $1.value }
            guard let winner = ordered.first,
                  let identity = candidates[winner.key],
                  ordered.dropFirst().first.map({ winner.value - $0.value < max(0.25, winner.value * 0.2) }) != true else {
                let unlabeled = windows.indices.compactMap { windowIndex -> [Float]? in
                    guard labels[windowIndex] == nil,
                          overlap(sentences[index].start, sentences[index].end,
                                  windows[windowIndex].start, windows[windowIndex].end) != nil else { return nil }
                    return windows[windowIndex].embedding
                }
                if let stableEvidence = stableEvidence(unlabeled) {
                    embeddings[sentences[index].id] = stableEvidence
                }
                continue
            }
            if !sentences[index].speakerLocked {
                apply(identity, to: &sentences[index])
            }
            let evidence = VoiceprintVector.mergeCentroid(
                existing: [], existingCount: 0, newSamples: samples[winner.key] ?? []
            )
            if !evidence.isEmpty {
                embeddings[sentences[index].id] = evidence
            }
        }
    }

    static func refine(
        segments: inout [Segment],
        embeddings: [UUID: [Float]],
        profiles: [SpeakerProfile],
        isChinese: Bool,
        fragmentThreshold: Float = 0.70
    ) {
        let enrolledIDs = Set(profiles.map(\.id))
        for index in segments.indices {
            guard !segments[index].isPartial, !segments[index].speakerLocked,
                  let raw = embeddings[segments[index].id],
                  !VoiceprintVector.l2Normalize(raw).isEmpty else { continue }
            let decision = VoiceprintPolicy.explainProfileMatch(
                embedding: raw,
                profiles: profiles,
                threshold: VoiceprintPolicy.profileThreshold(for: segments[index])
            )
            guard let match = decision.acceptedProfile else { continue }
            if let existing = segments[index].speakerID, enrolledIDs.contains(existing), existing != match.id {
                continue
            }
            segments[index].speakerID = match.id
            segments[index].speakerName = match.name
            segments[index].speakerRole = match.role.isEmpty ? nil : match.role
        }

        for track in Track.allCases {
            var groups: [String: [Int]] = [:]
            for index in segments.indices {
                let segment = segments[index]
                guard !segment.isPartial, !segment.speakerLocked, segment.track == track,
                      let speakerID = segment.speakerID, !enrolledIDs.contains(speakerID),
                      embeddings[segment.id].map({ !VoiceprintVector.l2Normalize($0).isEmpty }) == true else { continue }
                groups[speakerID, default: []].append(index)
            }
            let ordered = groups.keys.sorted {
                let leftCount = groups[$0]?.count ?? 0
                let rightCount = groups[$1]?.count ?? 0
                return leftCount == rightCount ? $0 < $1 : leftCount > rightCount
            }
            var centroids: [String: [Float]] = [:]
            for id in ordered {
                let samples = (groups[id] ?? []).compactMap { embeddings[segments[$0].id] }
                let centroid = VoiceprintVector.mergeCentroid(existing: [], existingCount: 0, newSamples: samples)
                if !centroid.isEmpty { centroids[id] = centroid }
            }
            var mergedSourceIDs: Set<String> = []
            for sourceID in ordered.dropFirst() {
                guard !mergedSourceIDs.contains(sourceID),
                      let sourceIndexes = groups[sourceID], sourceIndexes.count <= 2,
                      let sourceCentroid = centroids[sourceID] else { continue }
                var targetScores: [(id: String, score: Float)] = []
                for target in ordered where target != sourceID {
                    guard let targetCentroid = centroids[target],
                          (groups[target]?.count ?? 0) > sourceIndexes.count,
                          !mergedSourceIDs.contains(target) else { continue }
                    let baseScore = VoiceprintVector.cosineSimilarity(sourceCentroid, targetCentroid)
                    let nearNeighbor = sourceIndexes.contains { sourceIndex in
                        groups[target, default: []].contains { targetIndex in
                            let sourceSegment = segments[sourceIndex]
                            let targetSegment = segments[targetIndex]
                            let gap = max(targetSegment.start - sourceSegment.end,
                                          sourceSegment.start - targetSegment.end)
                            return gap <= 1.0
                        }
                    }
                    targetScores.append((target, baseScore + (nearNeighbor ? 0.03 : 0)))
                }
                let orderedTargets = targetScores.sorted { $0.score > $1.score }
                guard let best = orderedTargets.first,
                      best.score > fragmentThreshold,
                      orderedTargets.dropFirst().first.map({
                          best.score - $0.score < max(0.06, best.score * 0.08)
                      }) != true else { continue }
                let targetID = best.id
                guard let targetIndex = groups[targetID]?.first else { continue }
                let targetSegment = segments[targetIndex]
                for index in sourceIndexes where !segments[index].speakerLocked {
                    segments[index].speakerID = targetID
                    segments[index].speakerName = targetSegment.speakerName
                    segments[index].speakerRole = targetSegment.speakerRole
                }
                mergedSourceIDs.insert(sourceID)
            }
        }
        _ = isChinese
    }

    private static func uniqueWindows(_ source: [SpeakerWindow], track: Track, start: Double, end: Double) -> [SpeakerWindow] {
        var result: [SpeakerWindow] = []
        let epsilon = 0.001
        for window in source where window.track == track && window.start >= start - epsilon && window.end <= end + epsilon && window.start.isFinite && window.end.isFinite && window.end > window.start {
            guard !VoiceprintVector.l2Normalize(window.embedding).isEmpty else { continue }
            guard !result.contains(where: {
                $0.track == window.track && $0.start == window.start && $0.end == window.end
                    && $0.embedding == window.embedding
            }) else { continue }
            result.append(window)
        }
        return result.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
    }

    private static func center(_ vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first else { return nil }
        var sum = [Float](repeating: 0, count: first.count)
        for vector in vectors where vector.count == sum.count {
            for index in sum.indices { sum[index] += vector[index] }
        }
        return VoiceprintVector.l2Normalize(sum)
    }

    private static func stableEvidence(_ vectors: [[Float]]) -> [Float]? {
        guard vectors.count >= 2, let result = center(vectors) else { return nil }
        for first in vectors.indices {
            for second in vectors.indices where second > first {
                let left = VoiceprintVector.l2Normalize(vectors[first])
                let right = VoiceprintVector.l2Normalize(vectors[second])
                guard left.count == right.count,
                      VoiceprintVector.cosineSimilarity(left, right) >= 0.75 else { return nil }
            }
        }
        return result
    }

    private static func stabilize(
        labels: inout [String?],
        identities: inout [SpeakerIdentityFields?],
        windows: [SpeakerWindow],
        protectedIDs: Set<String>
    ) {
        guard labels.count > 1 else { return }
        var start = 0
        while start < labels.count {
            let label = labels[start]
            var end = start + 1
            while end < labels.count && labels[end] == label { end += 1 }
            let duration = windows[start..<end].reduce(0) { $0 + max(0, $1.end - $1.start) }
            let protected = identities[start..<end].contains { identity in
                identity?.id.map { protectedIDs.contains($0) } == true
            }
            let donor: String? = {
                guard start > 0, end < labels.count,
                      let candidate = labels[start - 1], candidate == labels[end],
                      !protectedIDs.contains(candidate) else { return nil }
                return candidate
            }()
            let canSmooth = donor != nil && !protected
            if end - start == 1 {
                if canSmooth,
                   closeEnough(windows[start - 1], windows[start]),
                   closeEnough(windows[start], windows[end]) {
                    let leftSimilarity = VoiceprintVector.cosineSimilarity(
                        VoiceprintVector.l2Normalize(windows[start].embedding),
                        VoiceprintVector.l2Normalize(windows[start - 1].embedding))
                    let rightSimilarity = VoiceprintVector.cosineSimilarity(
                        VoiceprintVector.l2Normalize(windows[start].embedding),
                        VoiceprintVector.l2Normalize(windows[end].embedding))
                    if min(leftSimilarity, rightSimilarity) >= 0.70 {
                        labels[start] = labels[start - 1]
                        identities[start] = identities[start - 1]
                    }
                } else if duration < 1.2 && !protected {
                    labels[start] = nil
                    identities[start] = nil
                }
            } else if duration < 1.0, duration > 0, canSmooth,
                      closeEnough(windows[start - 1], windows[start]),
                      closeEnough(windows[end - 1], windows[end]) {
                let leftSimilarity = VoiceprintVector.cosineSimilarity(
                    VoiceprintVector.l2Normalize(windows[start].embedding),
                    VoiceprintVector.l2Normalize(windows[start - 1].embedding))
                let rightSimilarity = VoiceprintVector.cosineSimilarity(
                    VoiceprintVector.l2Normalize(windows[end - 1].embedding),
                    VoiceprintVector.l2Normalize(windows[end].embedding))
                if min(leftSimilarity, rightSimilarity) >= 0.70 {
                    labels.replaceSubrange(start..<end, with: repeatElement(labels[start - 1], count: end - start))
                    identities.replaceSubrange(start..<end, with: repeatElement(identities[start - 1], count: end - start))
                }
            }
            start = end
        }
    }

    private static func overlap(_ firstStart: Double, _ firstEnd: Double, _ secondStart: Double, _ secondEnd: Double) -> Double? {
        let value = min(firstEnd, secondEnd) - max(firstStart, secondStart)
        return value > 0 ? value : nil
    }

    private static func closeEnough(_ first: SpeakerWindow, _ second: SpeakerWindow) -> Bool {
        max(second.start - first.end, first.start - second.end) <= 1.0
    }

    private static func apply(_ identity: SpeakerIdentityFields, to segment: inout Segment) {
        segment.speakerID = identity.id
        segment.speakerName = identity.name
        segment.speakerRole = identity.role
    }
}
