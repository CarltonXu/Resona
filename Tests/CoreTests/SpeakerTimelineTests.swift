import Foundation

func runSpeakerTimelineTests() {
    let first = SpeakerProfile(id: "first", name: "同名", role: "", relationship: "", notes: "", centroid: [1, 0], sampleCount: 2)
    let second = SpeakerProfile(id: "second", name: "同名", role: "", relationship: "", notes: "", centroid: [0, 1], sampleCount: 2)
    let source = Segment(track: .system, start: 0, end: 6, language: "zh", rawText: "源", text: "源")
    let windows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 3, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 3, end: 4.5, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 4.5, end: 6, embedding: [0, 1])
    ]
    var attributedSource = source
    attributedSource.speakerWindows = windows
    var sentences = [
        Segment(track: .system, start: 0, end: 3, language: "zh", rawText: "甲", text: "甲"),
        Segment(track: .system, start: 3, end: 6, language: "zh", rawText: "乙", text: "乙")
    ]
    var embeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: attributedSource, sentences: &sentences, embeddings: &embeddings,
                              tracker: SessionSpeakerTracker(), profiles: [first, second], isChinese: true)
    check(sentences[0].speakerID == "first" && sentences[1].speakerID == "second", "timeline: stable change")

    var noisy = source
    noisy.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1, end: 1.5, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 1.5, end: 3, embedding: [1, 0])
    ]
    var noiseSentences = [Segment(track: .system, start: 0, end: 3, language: "zh", rawText: "噪声", text: "噪声")]
    SpeakerTimeline.attribute(source: noisy, sentences: &noiseSentences, embeddings: &embeddings,
                              tracker: SessionSpeakerTracker(), profiles: [first, second], isChinese: true)
    check(noiseSentences[0].speakerID == "first", "timeline: isolated noise")

    var registeredShort = source
    registeredShort.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 2, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 2, end: 3.5, embedding: [1, 0])
    ]
    var registeredSentences = [
        Segment(track: .system, start: 0, end: 1.5, language: "zh", rawText: "甲", text: "甲"),
        Segment(track: .system, start: 1.5, end: 2, language: "zh", rawText: "短", text: "短"),
        Segment(track: .system, start: 2, end: 3.5, language: "zh", rawText: "乙", text: "乙")
    ]
    var registeredEmbeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: registeredShort, sentences: &registeredSentences,
                              embeddings: &registeredEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [first, second], isChinese: true)
    check(registeredSentences[1].speakerID == "second", "timeline: registered short answer survives smoothing")

    var changeSource = source
    changeSource.end = 8.5
    changeSource.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 2, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 0.875, end: 2.875, embedding: [0.98, 0.2]),
        SpeakerWindow(track: .system, start: 1.75, end: 3.75, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 2.625, end: 4.625, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 3.5, end: 5.5, embedding: [0.1, 0.99]),
        SpeakerWindow(track: .system, start: 4.375, end: 6.375, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 5.25, end: 7.25, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 6.125, end: 8.125, embedding: [0.98, 0.2])
    ]
    let points = SpeakerTimeline.changePoints(source: changeSource)
    check(points.count == 2, "timeline: stable A-B-A change count")
    check(points.first.map { abs($0 - 3.1875) < 0.001 } == true,
          "timeline: first change point uses window centers")
    check(points.last.map { abs($0 - 5.8125) < 0.001 } == true,
          "timeline: second change point uses window centers")

    var locked = sentences
    locked[0].speakerLocked = true
    locked[0].speakerID = "manual"
    SpeakerTimeline.attribute(source: attributedSource, sentences: &locked, embeddings: &embeddings,
                              tracker: SessionSpeakerTracker(), profiles: [first, second], isChinese: true)
    check(locked[0].speakerID == "manual", "timeline: lock")

    var fallback = [Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "回退", text: "回退")]
    var fallbackSource = source
    fallbackSource.tempEmbedding = [1, 0]
    SpeakerTimeline.attribute(source: fallbackSource, sentences: &fallback, embeddings: &embeddings,
                              tracker: SessionSpeakerTracker(), profiles: [first], isChinese: true)
    check(fallback[0].speakerID == "first", "timeline: no-window fallback")

    let nearA = SpeakerProfile(id: "near-a", name: "同名", role: "", relationship: "", notes: "", centroid: [1, 0], sampleCount: 1)
    let nearB = SpeakerProfile(id: "near-b", name: "同名", role: "", relationship: "", notes: "", centroid: [0.99, 0.1], sampleCount: 1)
    check(VoiceprintPolicy.matchProfile(embedding: [1, 0], profiles: [nearA, nearB]) == nil, "timeline: near profile rejection")
    check(VoiceprintPolicy.matchProfile(embedding: [0, 0], profiles: [first]) == nil, "timeline: invalid embedding")

    var ambiguous = source
    ambiguous.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 3, embedding: [1, 0])
    ]
    var ambiguousSentences = [Segment(track: .system, start: 0, end: 3, language: "zh", rawText: "不确定", text: "不确定")]
    var ambiguousEmbeddings: [UUID: [Float]] = [:]
    let closeFirst = SpeakerProfile(id: "close-first", name: "同名", role: "", relationship: "", notes: "", centroid: [1, 0], sampleCount: 1)
    let closeSecond = SpeakerProfile(id: "close-second", name: "同名", role: "", relationship: "", notes: "", centroid: [0.99, 0.1], sampleCount: 1)
    SpeakerTimeline.attribute(source: ambiguous, sentences: &ambiguousSentences,
                              embeddings: &ambiguousEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [closeFirst, closeSecond], isChinese: true)
    check(ambiguousEmbeddings[ambiguousSentences[0].id]?.count == 2,
          "timeline: ambiguous speaker evidence retained")

    var conflicting = source
    conflicting.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 3, embedding: [0, 1])
    ]
    var conflictingSentences = [Segment(track: .system, start: 0, end: 3, language: "zh", rawText: "冲突", text: "冲突")]
    var conflictingEmbeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: conflicting, sentences: &conflictingSentences,
                              embeddings: &conflictingEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [], isChinese: true)
    check(conflictingSentences[0].speakerID == nil && conflictingEmbeddings.isEmpty,
          "timeline: conflicting speakers do not cross-contaminate")

    let fragmentID = UUID()
    var refined = [
        Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "一", text: "一", speakerID: "cluster-a", speakerName: "A"),
        Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "二", text: "二", speakerID: "cluster-a", speakerName: "A"),
        Segment(id: fragmentID, track: .system, start: 4, end: 4.5, language: "zh", rawText: "短", text: "短", speakerID: "cluster-b", speakerName: "B")
    ]
    var refineEmbeddings: [UUID: [Float]] = [:]
    refineEmbeddings[refined[0].id] = [1, 0]
    refineEmbeddings[refined[1].id] = [1, 0]
    refineEmbeddings[fragmentID] = [0.99, 0.01]
    SpeakerTimeline.refine(segments: &refined, embeddings: refineEmbeddings, profiles: [], isChinese: true)
    check(refined[2].speakerID == "cluster-a", "timeline: global fragment refinement")

    let defaultTracker = SessionSpeakerTracker()
    var defaultFirst = Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "长句", text: "长句",
                               tempEmbedding: [1, 0])
    var defaultSecond = Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "相近", text: "相近",
                                tempEmbedding: [0.55, 0.835])
    defaultTracker.resolve(segment: &defaultFirst, profiles: [], isChinese: true)
    defaultTracker.resolve(segment: &defaultSecond, profiles: [], isChinese: true)
    check(defaultSecond.speakerID == "sys-1", "timeline: default system threshold preserved")

    let calibratedTracker = SessionSpeakerTracker.offlineSystemCalibration()
    var calibratedFirst = Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "长句", text: "长句",
                                 tempEmbedding: [1, 0])
    var calibratedSecond = Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "相近", text: "相近",
                                   tempEmbedding: [0.48, 0.877])
    calibratedTracker.resolve(segment: &calibratedFirst, profiles: [], isChinese: true)
    calibratedTracker.resolve(segment: &calibratedSecond, profiles: [], isChinese: true)
    check(calibratedSecond.speakerID == "sys-1", "timeline: offline factory lowers system threshold")

    let defaultMicTracker = SessionSpeakerTracker()
    let calibratedMicTracker = SessionSpeakerTracker.offlineSystemCalibration()
    var defaultMicFirst = Segment(track: .mic, start: 0, end: 2, language: "zh", rawText: "麦克风长句", text: "麦克风长句",
                                  tempEmbedding: [1, 0])
    var defaultMicSecond = Segment(track: .mic, start: 2, end: 4, language: "zh", rawText: "麦克风相近", text: "麦克风相近",
                                   tempEmbedding: [0.48, 0.877])
    var calibratedMicFirst = defaultMicFirst
    var calibratedMicSecond = defaultMicSecond
    defaultMicTracker.resolve(segment: &defaultMicFirst, profiles: [], isChinese: true)
    defaultMicTracker.resolve(segment: &defaultMicSecond, profiles: [], isChinese: true)
    calibratedMicTracker.resolve(segment: &calibratedMicFirst, profiles: [], isChinese: true)
    calibratedMicTracker.resolve(segment: &calibratedMicSecond, profiles: [], isChinese: true)
    check(defaultMicSecond.speakerID == calibratedMicSecond.speakerID && calibratedMicSecond.speakerID == "mic-1",
          "timeline: offline factory keeps microphone threshold unchanged")

    var lockedRefinement = [
        Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "一", text: "一",
                speakerID: "cluster-a", speakerName: "A"),
        Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "二", text: "二",
                speakerID: "cluster-b", speakerName: "B", speakerLocked: true)
    ]
    let lockedRefinementEmbeddings: [UUID: [Float]] = [
        lockedRefinement[0].id: [1, 0],
        lockedRefinement[1].id: [0.99, 0.01]
    ]
    SpeakerTimeline.refine(segments: &lockedRefinement, embeddings: lockedRefinementEmbeddings,
                           profiles: [], isChinese: true, fragmentThreshold: 0.50)
    check(lockedRefinement[1].speakerID == "cluster-b" && lockedRefinement[1].speakerLocked,
          "timeline: refine preserves manual lock")

    var duplicateWindows = source
    duplicateWindows.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1, end: 2, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 2, end: 3, embedding: [1, 0])
    ]
    check(SpeakerTimeline.changePoints(source: duplicateWindows).isEmpty,
          "timeline: duplicate window is not matched twice")

    var conflictingDuplicateWindows = source
    conflictingDuplicateWindows.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 1, end: 2, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 2, end: 3, embedding: [1, 0])
    ]
    check(SpeakerTimeline.changePoints(source: conflictingDuplicateWindows).isEmpty,
          "timeline: conflicting same-time windows are not arbitrarily deduplicated")

    var explicitChange = source
    explicitChange.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 1.9, embedding: [0, 1]),
        SpeakerWindow(track: .system, start: 1.9, end: 3.4, embedding: [1, 0])
    ]
    var explicitChangeSentences = [
        Segment(track: .system, start: 0, end: 1.5, language: "zh", rawText: "甲", text: "甲"),
        Segment(track: .system, start: 1.5, end: 1.9, language: "zh", rawText: "短换人", text: "短换人"),
        Segment(track: .system, start: 1.9, end: 3.4, language: "zh", rawText: "乙", text: "乙")
    ]
    var explicitChangeEmbeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: explicitChange, sentences: &explicitChangeSentences,
                              embeddings: &explicitChangeEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [], isChinese: true)
    check(explicitChangeSentences[1].speakerID != nil
              && explicitChangeSentences[1].speakerID != explicitChangeSentences[0].speakerID
              && explicitChangeSentences[1].speakerID != explicitChangeSentences[2].speakerID,
          "timeline: explicit short change is not smoothed away")

    var ambiguousFragments = [
        Segment(track: .system, start: 0, end: 2, language: "zh", rawText: "主一", text: "主一", speakerID: "main"),
        Segment(track: .system, start: 2, end: 4, language: "zh", rawText: "主二", text: "主二", speakerID: "main"),
        Segment(track: .system, start: 4, end: 6, language: "zh", rawText: "甲一", text: "甲一", speakerID: "near-a"),
        Segment(track: .system, start: 6, end: 8, language: "zh", rawText: "甲二", text: "甲二", speakerID: "near-a"),
        Segment(track: .system, start: 8, end: 8.5, language: "zh", rawText: "乙", text: "乙", speakerID: "near-b")
    ]
    let ambiguousFragmentEmbeddings: [UUID: [Float]] = [
        ambiguousFragments[0].id: [1, 0],
        ambiguousFragments[1].id: [1, 0],
        ambiguousFragments[2].id: [0, 1],
        ambiguousFragments[3].id: [0, 1],
        ambiguousFragments[4].id: [0.707, 0.707]
    ]
    SpeakerTimeline.refine(segments: &ambiguousFragments, embeddings: ambiguousFragmentEmbeddings,
                           profiles: [], isChinese: true, fragmentThreshold: 0.50)
    check(ambiguousFragments[4].speakerID == "near-b",
          "timeline: fragment merge protects close top-two candidates")

    var anonymousEdgeSource = source
    anonymousEdgeSource.end = 2
    anonymousEdgeSource.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1, end: 2, embedding: [0, 1])
    ]
    var anonymousEdgeSentences = [
        Segment(track: .system, start: 0, end: 1, language: "zh", rawText: "边", text: "边"),
        Segment(track: .system, start: 1, end: 2, language: "zh", rawText: "尾", text: "尾")
    ]
    var anonymousEdgeEmbeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: anonymousEdgeSource, sentences: &anonymousEdgeSentences,
                              embeddings: &anonymousEdgeEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [], isChinese: true)
    check(anonymousEdgeSentences.allSatisfy { $0.speakerID == nil },
          "timeline: short leading and trailing anonymous runs remain unlabeled")

    var longAnonymousEdgeSource = source
    longAnonymousEdgeSource.end = 3
    longAnonymousEdgeSource.speakerWindows = [
        SpeakerWindow(track: .system, start: 0, end: 1.5, embedding: [1, 0]),
        SpeakerWindow(track: .system, start: 1.5, end: 3, embedding: [0, 1])
    ]
    var longAnonymousEdgeSentences = [
        Segment(track: .system, start: 0, end: 1.5, language: "zh", rawText: "长边", text: "长边"),
        Segment(track: .system, start: 1.5, end: 3, language: "zh", rawText: "长尾", text: "长尾")
    ]
    var longAnonymousEdgeEmbeddings: [UUID: [Float]] = [:]
    SpeakerTimeline.attribute(source: longAnonymousEdgeSource, sentences: &longAnonymousEdgeSentences,
                              embeddings: &longAnonymousEdgeEmbeddings, tracker: SessionSpeakerTracker(),
                              profiles: [], isChinese: true)
    check(longAnonymousEdgeSentences.allSatisfy { $0.speakerID?.hasPrefix("sys-") == true },
          "timeline: long leading and trailing anonymous runs retain labels")
}
