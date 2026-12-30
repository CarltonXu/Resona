import Foundation

func runTranscriptEvidenceTests() {
    func partialEvidence(_ text: String, start: Double = 0, end: Double = 8) -> Segment {
        Segment(track: .mic, start: start, end: end, language: "zh",
                rawText: text, text: text, isPartial: true)
    }

    let tracker = PartialCommitTracker()
    _ = tracker.processPartial(partialEvidence("第一句完成。第二句继续"))
    let early = tracker.processPartial(partialEvidence("第一句完成。第二句继续"))
    checkEqual(early.newlyCommitted.map(\.text), ["第一句完成。"],
               "evidence: early commit keeps first sentence")
    let finalID = UUID()
    let final = Segment(id: finalID, track: .mic, start: 0, end: 8, language: "zh",
                        rawText: "第一句完成。第二句继续。", text: "第一句完成。第二句继续。",
                        isPartial: false, tempEmbedding: [1, 0, 0])
    let tail = tracker.processFinal(final)
    let evidenceIDs = tracker.takeFinalEvidenceSegmentIDs(for: .mic)
    var surviving = early.newlyCommitted + tail
    var embeddings: [UUID: [Float]] = [:]
    TranscriptEvidenceBackfill.apply(
        embedding: [1, 0, 0], speakerID: "mic-1", speakerName: "A", speakerRole: nil,
        segments: &surviving, embeddingsBySegmentID: &embeddings)
    check(evidenceIDs == [early.newlyCommitted.first?.id].compactMap { $0 },
          "evidence: final embedding maps to early UUID")
    check(surviving.allSatisfy { embeddings[$0.id] == [1, 0, 0] },
          "evidence: every early and tail ID has final embedding")
    checkEqual(surviving.map(\.text), ["第一句完成。", "第二句继续。"],
               "evidence: early plus tail preserves all text")
    check(surviving.allSatisfy { $0.speakerID == "mic-1" },
          "evidence: one final resolve fans identity to surviving fragments")

    let noTailTracker = PartialCommitTracker()
    _ = noTailTracker.processPartial(partialEvidence("完整早句。尾"))
    let noTailEarly = noTailTracker.processPartial(partialEvidence("完整早句。尾"))
    let noTailFinal = noTailTracker.processFinal(
        Segment(track: .mic, start: 0, end: 8, language: "zh",
                rawText: "完整早句。", text: "完整早句。",
                tempEmbedding: [0, 0, 1]))
    let noTailEvidenceIDs = noTailTracker.takeFinalEvidenceSegmentIDs(for: .mic)
    check(noTailFinal.isEmpty, "evidence: final with no tail still exposes evidence")
    var noTailSegments = noTailEarly.newlyCommitted
    var noTailEmbeddings: [UUID: [Float]] = [:]
    TranscriptEvidenceBackfill.apply(
        embedding: [0, 0, 1], speakerID: "mic-2", speakerName: "B", speakerRole: nil,
        segments: &noTailSegments, embeddingsBySegmentID: &noTailEmbeddings)
    check(noTailEvidenceIDs == [noTailSegments.first?.id].compactMap { $0 }
            && noTailSegments.count == 1,
          "evidence: early sentence survives no-tail backfill")
    check(noTailEmbeddings[noTailSegments[0].id] == [0, 0, 1],
          "evidence: no-tail early ID has final embedding")
    check(noTailSegments.allSatisfy { $0.speakerID == "mic-2" },
          "evidence: every same-source sentence receives shared identity")

    let duplicateTracker = PartialCommitTracker()
    _ = duplicateTracker.processPartial(partialEvidence("同轨首句。尾句"))
    let firstRound = duplicateTracker.processPartial(partialEvidence("同轨首句。尾句"))
    let firstFinal = duplicateTracker.processFinal(
        Segment(track: .mic, start: 0, end: 5, language: "zh",
                rawText: "同轨首句。尾句", text: "同轨首句。尾句"))
    checkEqual((firstRound.newlyCommitted + firstFinal).map(\.text), ["同轨首句。", "尾句"],
               "evidence: same-track sentence is committed once")

    var locked = Segment(track: .mic, start: 0, end: 1, language: "zh",
                         rawText: "手工标注", text: "手工标注")
    locked.speakerID = "manual"
    locked.speakerName = "手工"
    locked.speakerLocked = true
    let unlocked = Segment(track: .mic, start: 1, end: 2, language: "zh",
                           rawText: "同源尾句", text: "同源尾句")
    let lockedID = locked.id
    var lockCheck = [locked, unlocked]
    var lockEmbeddings: [UUID: [Float]] = [:]
    TranscriptEvidenceBackfill.apply(
        embedding: [0, 1, 0], speakerID: "auto", speakerName: "自动", speakerRole: nil,
        segments: &lockCheck, embeddingsBySegmentID: &lockEmbeddings)
    checkEqual(lockCheck[0].speakerID, "manual", "evidence: manual lock is protected")
    checkEqual(lockCheck[1].speakerID, "auto", "evidence: unlocked sibling receives identity")
    check(lockEmbeddings[lockedID] == [0, 1, 0]
            && lockEmbeddings[unlocked.id] == [0, 1, 0],
          "evidence: locked and unlocked IDs both retain evidence")
}
