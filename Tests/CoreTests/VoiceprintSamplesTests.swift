import Foundation

func runVoiceprintSamplesTests() {
    func profile(_ id: String, centroid: [Float], samples: [[Float]]? = nil, count: Int = 1) -> SpeakerProfile {
        SpeakerProfile(id: id, name: id, role: "", relationship: "", notes: "",
                       centroid: centroid, sampleCount: count, samples: samples)
    }

    let first: [Float] = [1, 0, 0]
    let second: [Float] = [0, 1, 0]
    let legacyJSON = Data("""
        {"id":"legacy","name":"legacy","role":"","relationship":"","notes":"",
         "centroid":[1,0,0],"sampleCount":1,"createdAt":0,"updatedAt":0}
        """.utf8)
    if let legacy = try? JSONDecoder().decode(SpeakerProfile.self, from: legacyJSON) {
        checkEqual(legacy.samples, nil, "voiceprint samples: legacy JSON omits samples")
        checkEqual(VoiceprintPolicy.matchProfile(embedding: first, profiles: [legacy])?.profile.id,
                   legacy.id, "voiceprint samples: legacy centroid-only matching")
        var enrolled = legacy
        enrolled.samples = [first, second]
        let encoded = try? JSONEncoder().encode(enrolled)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(SpeakerProfile.self, from: $0) }
        checkEqual(decoded, enrolled, "voiceprint samples: representative embeddings round trip")
        checkEqual(VoiceprintPolicy.representativeSamples(existing: legacy, incoming: [second]),
                   [first, second], "voiceprint samples: append seeds legacy centroid")
        checkEqual(VoiceprintPolicy.representativeSamples(existing: nil, incoming: [second]),
                   [second], "voiceprint samples: rebuild excludes old centroid and samples")
    } else {
        check(false, "voiceprint samples: legacy JSON decodes")
    }

    let badSamples: [[Float]] = [[], [0, 0, 0], [.nan, 0, 0], [.infinity, 0, 0], [1e-9, 0, 0]]
    let filtered = VoiceprintPolicy.representativeSamples(
        existing: nil, incoming: badSamples + [[4, 0, 0], [1, 0.001, 0], [3, 0, 0], [1, 0], [0, 2, 0]])
    checkEqual(filtered, [first, second], "voiceprint samples: filters invalid, mismatched and duplicate vectors")
    checkEqual(VoiceprintPolicy.representativeSamples(existing: nil, incoming: badSamples),
               [], "voiceprint samples: all-invalid rebuild has no representatives")
    checkEqual(VoiceprintPolicy.representativeSamples(
        existing: profile("append", centroid: first, samples: [second]), incoming: [[2, 0]]),
        [second], "voiceprint samples: mismatched append leaves stored sample intact")

    let outlier = profile("outlier", centroid: first, samples: [first, second, [0, 3, 0.001]])
    checkEqual(VoiceprintPolicy.explainProfileMatch(embedding: second, profiles: [outlier]).rejectionReason,
               .belowThreshold, "voiceprint samples: a repeated outlier cannot self-corroborate")
    let trueSpeaker = profile("true", centroid: [0.6, 0.8, 0])
    checkEqual(VoiceprintPolicy.matchProfile(embedding: second, profiles: [outlier, trueSpeaker])?.profile.id,
               trueSpeaker.id, "voiceprint samples: outlier cannot steal another identity")
    let multi = profile("multi", centroid: first, samples: [first, second, [0, 0.96, 0.28]])
    checkEqual(VoiceprintPolicy.matchProfile(embedding: second, profiles: [multi])?.profile.id,
               multi.id, "voiceprint samples: two distinct samples support a secondary center")
    let competitor = profile("competitor", centroid: [0.28, 0.96, 0])
    let ambiguous = VoiceprintPolicy.explainProfileMatch(embedding: second, profiles: [multi, competitor])
    checkEqual(ambiguous.rejectionReason, .ambiguousMargin,
               "voiceprint samples: corroborated modes still require profile margin")
    let corroborated = profile("corroborated", centroid: first, samples: [[0.96, 0.28, 0]])
    checkEqual(VoiceprintPolicy.matchProfile(embedding: first, profiles: [corroborated])?.profile.id,
               corroborated.id, "voiceprint samples: centroid and one sample can agree")
    let unusable = profile("unusable", centroid: [0, 0, 0], samples: [second, [0, 0.96, 0.28]])
    checkEqual(VoiceprintPolicy.explainProfileMatch(embedding: second, profiles: [unusable]).rejectionReason,
               .noUsableProfiles, "voiceprint samples: an invalid centroid cannot be bypassed")
    let malformed = profile("malformed", centroid: first, samples: badSamples + [[1, 0]])
    checkEqual(VoiceprintPolicy.matchProfile(embedding: first, profiles: [malformed])?.profile.id,
               malformed.id, "voiceprint samples: unusable samples fall back to the valid centroid")

    let basis: [[Float]] = (0..<16).map { index in
        (0..<16).map { coordinate in coordinate == index ? 1 : 0 }
    }
    let target = profile("target", centroid: basis[0], samples: Array(basis.prefix(8)), count: 12)
    let source = profile("source", centroid: basis[8], samples: Array(basis.suffix(8)), count: 4)
    checkEqual(VoiceprintPolicy.representativeSamples(existing: nil, incoming: basis),
               [basis[0]] + basis.suffix(7), "voiceprint samples: rebuild retains anchor and latest seven")
    checkEqual(VoiceprintPolicy.representativeSamples(existing: target, incoming: [basis[8], basis[9]]),
               [basis[0]] + basis[3...9], "voiceprint samples: full archive rotates old non-anchor samples")
    let additions = VoiceprintPolicy.newSamples(existing: target, incoming: basis + [basis[8], [0]])
    checkEqual(additions, Array(basis.suffix(8)), "voiceprint samples: additions exclude old and incoming duplicates")
    checkEqual(VoiceprintPolicy.newSamples(existing: nil, incoming: basis + [basis[15]]), basis,
               "voiceprint samples: additions are not truncated at capacity")
    let merged = VoiceprintPolicy.mergeProfiles(sourceID: source.id, targetID: target.id, in: [source, target])
    checkEqual(merged.merged?.samples?.count, 8, "voiceprint samples: explicit merge respects the cap")
    checkEqual(merged.merged?.samples.map(Set.init), Set([basis[0], basis[8], basis[5], basis[13], basis[6], basis[14], basis[7], basis[15]]),
               "voiceprint samples: full explicit merge preserves representatives from both profiles")
    let legacySource = profile("legacySource", centroid: second)
    let legacyTarget = profile("legacyTarget", centroid: first)
    let legacyMerge = VoiceprintPolicy.mergeProfiles(sourceID: legacySource.id, targetID: legacyTarget.id,
                                                   in: [legacySource, legacyTarget])
    checkEqual(legacyMerge.merged?.samples, [first, second],
               "voiceprint samples: merging legacy profiles preserves both centroid representatives")
    let duplicate = profile("duplicate", centroid: [4, 0, 0], samples: [[3, 0, 0]])
    let duplicateMerge = VoiceprintPolicy.mergeProfiles(sourceID: duplicate.id, targetID: legacyTarget.id,
                                                      in: [duplicate, legacyTarget])
    checkEqual(duplicateMerge.merged?.samples, [first], "voiceprint samples: merge deduplicates across profiles")

    let invalidSources = [unusable, profile("wrongDimension", centroid: [1, 0]),
                          profile("cancels", centroid: [-1, 0, 0]),
                          profile("overflow", centroid: first, count: Int.max)]
    for invalidSource in invalidSources {
        let original = [legacyTarget, invalidSource]
        let rejected = VoiceprintPolicy.mergeProfiles(sourceID: invalidSource.id, targetID: legacyTarget.id, in: original)
        checkEqual(rejected.merged, nil, "voiceprint samples: rejects unsafe merge (\(invalidSource.id))")
        checkEqual(rejected.profiles, original, "voiceprint samples: rejected merge leaves both profiles intact (\(invalidSource.id))")
    }

    runSyntheticSpeakerTimelineStressTest()
}

private func runSyntheticSpeakerTimelineStressTest() {
    let duration = 3 * 60 * 60
    let turnCount = duration / 3
    let batchSize = 30
    let basis: [[Float]] = (0..<9).map { axis in
        (0..<9).map { coordinate in coordinate == axis ? 1 : 0 }
    }
    let profiles = (0..<4).map { index in
        let centroid = basis[index]
        let secondary = basis[index + 4]
        var support = secondary.map { $0 * 0.96 }
        support[index] = 0.28
        return SpeakerProfile(id: "speaker-\(index)", name: "Speaker \(index)", role: "Participant",
                              relationship: "", notes: "", centroid: centroid, sampleCount: 3,
                              samples: [centroid, secondary, support])
    }
    let tracker = SessionSpeakerTracker()
    let unknownText = "Synthetic unknown utterance"
    var cursor = 0
    var segments: [Segment] = []
    var expectedIDs: [String?] = []
    var lockedIdentities: [UUID: SpeakerIdentityFields] = [:]
    var embeddings: [UUID: [Float]] = [:]

    for offset in stride(from: 0, to: turnCount, by: batchSize) {
        var sentences: [Segment] = []
        var windows: [SpeakerWindow] = []
        for turn in offset..<min(offset + batchSize, turnCount) {
            let speaker = turn % (profiles.count + 1)
            let isUnknown = speaker == profiles.count
            let start = Double(cursor)
            cursor += 2 + turn % 3
            let end = Double(cursor)
            let middle = (start + end) / 2
            let text = isUnknown ? unknownText : "Synthetic utterance \(turn)"
            let alternate = (turn / (profiles.count + 1)) % 2 == 1
            let embedding = isUnknown ? basis[8] : basis[speaker + (alternate ? 4 : 0)]
            var sentence = Segment(track: .system, start: start, end: end, language: "en", rawText: text, text: text)
            var expectedID = isUnknown ? nil : profiles[speaker].id
            if !isUnknown && turn > 0 && turn % 97 == 0 {
                let manual = profiles[(speaker + 1) % profiles.count]
                sentence.speakerID = manual.id
                sentence.speakerName = "Manually selected \(manual.name)"
                sentence.speakerRole = "Manual role"
                sentence.speakerLocked = true
                lockedIdentities[sentence.id] = SpeakerIdentityFields(sentence)
                expectedID = manual.id
            }
            expectedIDs.append(expectedID)
            sentences.append(sentence)
            windows.append(SpeakerWindow(track: .system, start: start, end: middle, embedding: embedding))
            windows.append(SpeakerWindow(track: .system, start: middle, end: end, embedding: embedding))
        }
        guard let first = sentences.first, let last = sentences.last else { continue }
        let source = Segment(track: .system, start: first.start, end: last.end, language: "en",
                             rawText: "Synthetic batch", text: "Synthetic batch", speakerWindows: windows)
        SpeakerTimeline.attribute(source: source, sentences: &sentences, embeddings: &embeddings,
                                  tracker: tracker, profiles: profiles, isChinese: false)
        segments.append(contentsOf: sentences)
    }

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "resona-synthetic-timeline-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = RecordingStore(rootURL: directory, legacyRootURL: directory)
    do {
        try store.saveSegmentsOnly(segments, in: directory)
    } catch {
        check(false, "synthetic timeline: save failed (\(error))")
        return
    }
    var restored = store.loadSegments(in: directory)
    check(restored == segments, "synthetic timeline: all segments and identity fields survive disk round trip")
    SpeakerTimeline.refine(segments: &restored, embeddings: embeddings, profiles: profiles, isChinese: false)
    checkEqual(restored.count, turnCount, "synthetic timeline: 3600 turns")
    check(restored.first?.start == 0 && restored.last?.end == Double(duration),
          "synthetic timeline: exact three-hour timestamp span")
    check(restored.enumerated().allSatisfy { index, segment in
        segment.end - segment.start == Double(2 + index % 3)
            && (index == 0 || restored[index - 1].end == segment.start)
    }, "synthetic timeline: ordered, contiguous 2–4 second turns after reload and refinement")
    checkEqual(Set(restored.map(\.id)), Set(embeddings.keys), "synthetic timeline: one evidence entry per segment ID")
    let restoredLocks = restored.filter(\.speakerLocked)
    check(!lockedIdentities.isEmpty && restoredLocks.count == lockedIdentities.count
        && restoredLocks.allSatisfy { lockedIdentities[$0.id] == SpeakerIdentityFields($0) },
          "synthetic timeline: conflicting manual identities and lock flags survive attribution, reload and refinement")

    let enrolledIDs = Set(profiles.map(\.id))
    let unknownID = restored.first(where: { $0.text == unknownText })?.speakerID
    check(unknownID.map { !enrolledIDs.contains($0) } == true,
          "synthetic timeline: unknown speaker stays anonymous")
    let expected = expectedIDs.map { $0 ?? unknownID }
    check(restored.map(\.speakerID) == expected, "synthetic timeline: every turn retains its expected speaker in order")
    let summaries = VoiceprintTagPlanner.summarizeSpeakers(
        in: restored, embeddingsBySegmentID: embeddings, profiles: profiles, isChinese: false)
    let expectedCounts = expected.compactMap { $0 }.reduce(into: [String: Int]()) { counts, id in
        counts[id, default: 0] += 1
    }
    check(summaries.count == profiles.count + 1 && summaries.allSatisfy { summary in
        summary.segmentCount == expectedCounts[summary.id] && summary.hasVoiceprint
            && summary.isEnrolledProfile == enrolledIDs.contains(summary.id)
            && summary.firstSegmentID == restored.first(where: { $0.speakerID == summary.id })?.id
    }, "synthetic timeline: four enrolled speakers and one unknown have consistent counts and first segments")
}
