import Foundation

func runReclusterTests() {
    func segment(
        _ id: String,
        start: Double,
        end: Double? = nil,
        speakerID: String?,
        track: Track = .system,
        partial: Bool = false,
        locked: Bool = false,
        name: String? = nil
    ) -> Segment {
        Segment(
            track: track, start: start, end: end ?? start + 2, language: "zh",
            rawText: id, text: id, isPartial: partial,
            speakerID: speakerID, speakerName: name, speakerLocked: locked)
    }

    func embedding(_ firstComponent: Float, _ secondComponent: Float = 0) -> [Float] {
        [firstComponent, secondComponent, 0, 0]
    }

    func profile(_ id: String, _ vector: [Float]) -> SpeakerProfile {
        SpeakerProfile(id: id, name: id, role: "", relationship: "", notes: "",
                       centroid: vector, sampleCount: 1)
    }

    do {
        var segments = [
            segment("major-a", start: 0, speakerID: "sys-a", name: "A"),
            segment("major-a-2", start: 3, speakerID: "sys-a", name: "A"),
            segment("major-a-3", start: 6, speakerID: "sys-a", name: "A"),
            segment("major-b", start: 9, speakerID: "sys-b", name: "B"),
            segment("major-b-2", start: 12, speakerID: "sys-b", name: "B"),
            segment("major-b-3", start: 15, speakerID: "sys-b", name: "B"),
            segment("fragment", start: 18, speakerID: "sys-fragment", name: "F")
        ]
        let embeddings = [
            segments[0].id: embedding(1),
            segments[1].id: embedding(1),
            segments[2].id: embedding(1),
            segments[3].id: embedding(1),
            segments[4].id: embedding(1),
            segments[5].id: embedding(1),
            segments[6].id: embedding(1)
        ]
        let changed = VoiceprintTagPlanner.consolidateFragmentClusters(
            in: &segments, embeddingsBySegmentID: embeddings, enrolledProfileIDs: [])
        checkEqual(changed, 0, "recluster: close top two fragment targets stay unresolved")
        checkEqual(segments[6].speakerID, "sys-fragment",
                   "recluster: fragment does not take the first qualifying target")
    }

    do {
        var segments = [
            segment("a1", start: 0, speakerID: "sys-z", name: "Z"),
            segment("a2", start: 3, speakerID: "sys-z", name: "Z"),
            segment("a3", start: 6, speakerID: "sys-z", name: "Z"),
            segment("b1", start: 9, speakerID: "sys-a", name: "A"),
            segment("b2", start: 12, speakerID: "sys-a", name: "A"),
            segment("c1", start: 15, speakerID: "sys-m", name: "M"),
            segment("c2", start: 18, speakerID: "sys-m", name: "M")
        ]
        let embeddings = Dictionary(uniqueKeysWithValues: segments.map { segmentValue in
            let vector: [Float]
            switch segmentValue.speakerID {
            case "sys-z": vector = embedding(1)
            case "sys-a": vector = embedding(0.866, 0.5)
            default: vector = embedding(0.342, 0.94)
            }
            return (segmentValue.id, vector)
        })
        _ = VoiceprintTagPlanner.reclusterRecording(
            segments: &segments, embeddingsBySegmentID: embeddings, profiles: [], isChinese: true)
        check(segments.filter { $0.speakerID == "sys-z" }.count == 5,
              "recluster: deterministic ordering preserves the largest cluster")
        check(segments.filter { $0.speakerID == "sys-a" }.isEmpty,
              "recluster: B is absorbed into the deterministic sys-z root")
        check(segments.filter { $0.speakerID == "sys-m" }.count == 2,
              "recluster: separated C cluster remains independent")
    }

    do {
        var segments = [
            segment("named", start: 0, speakerID: "legacy-person", name: "Named"),
            segment("temp", start: 3, speakerID: "sys-temp", name: "Temp")
        ]
        let embeddings = [segments[0].id: embedding(1), segments[1].id: embedding(1)]
        _ = VoiceprintTagPlanner.reclusterRecording(
            segments: &segments,
            embeddingsBySegmentID: embeddings,
            profiles: [profile("person", embedding(1))],
            isChinese: true)
        checkEqual(segments[0].speakerID, "legacy-person",
                   "recluster: non-temporary IDs are never rewritten")
        checkEqual(segments[1].speakerID, "person",
                   "recluster: temporary IDs retain explicit profile matching")
    }

    do {
        let partial = segment("partial", start: 0, speakerID: "sys-temp", partial: true)
        let locked = segment("locked", start: 3, speakerID: "sys-temp", locked: true)
        let enrolled = segment("enrolled", start: 6, speakerID: "person", name: "Person")
        let normal = segment("normal", start: 9, speakerID: "sys-temp")
        var segments = [partial, locked, enrolled, normal]
        let embeddings = Dictionary(uniqueKeysWithValues: segments.map { ($0.id, embedding(1)) })
        _ = VoiceprintTagPlanner.reclusterRecording(
            segments: &segments,
            embeddingsBySegmentID: embeddings,
            profiles: [profile("person", embedding(1))],
            isChinese: true)
        checkEqual(segments[0].speakerID, "sys-temp", "recluster: partial segment is protected")
        checkEqual(segments[1].speakerID, "sys-temp", "recluster: locked segment is protected")
        checkEqual(segments[2].speakerID, "person", "recluster: enrolled identity is protected")
        checkEqual(segments[3].speakerID, "person", "recluster: final temporary segment can match profile")
    }

    do {
        var segments = [segment("rejected", start: 0, speakerID: "sys-rejected"),
                        segment("other", start: 3, speakerID: "sys-other"),
                        segment("other-2", start: 6, speakerID: "sys-other")]
        let rejectedID = segments[0].id
        let embeddings = [
            rejectedID: embedding(1),
            segments[1].id: embedding(0, 1),
            segments[2].id: embedding(0, 1)
        ]
        _ = VoiceprintTagPlanner.reclusterRecording(
            segments: &segments,
            embeddingsBySegmentID: embeddings,
            profiles: [profile("different", embedding(0.5, 0.866))],
            isChinese: true)
        checkEqual(segments[0].speakerID, "sys-rejected",
                   "recluster: below-threshold profile keeps its temporary identity")
        checkEqual(segments[1].speakerID, "different",
                   "recluster: below-threshold one does not block other profile matches")
    }

    do {
        var segments = [segment("ambiguous", start: 0, speakerID: "sys-ambiguous")]
        _ = VoiceprintTagPlanner.reclusterRecording(
            segments: &segments,
            embeddingsBySegmentID: [segments[0].id: embedding(1)],
            profiles: [profile("first", embedding(1)), profile("second", embedding(0.99, 0.1))],
            isChinese: true)
        checkEqual(segments[0].speakerID, "sys-ambiguous",
                   "recluster: close top two profiles are rejected and protected")
    }

    do {
        var segments = [
            segment("left", start: 0, speakerID: "sys-a"),
            segment("unknown", start: 3, speakerID: nil),
            segment("conflict", start: 6, speakerID: "sys-b"),
            segment("right", start: 9, speakerID: "sys-a")
        ]
        let changed = VoiceprintTagPlanner.smoothSpeakerTurns(
            in: &segments, enrolledProfileIDs: [])
        checkEqual(changed, 0, "recluster: smoothing does not cross conflicting evidence")
        checkEqual(segments[1].speakerID, nil,
                   "recluster: unknown speaker remains unknown with conflicting neighbors")
    }
}
