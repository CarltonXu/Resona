import Foundation

@main
struct VoiceprintIntegrationTests {
    @MainActor
    static func main() {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("resona-voiceprint-integration-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            try runStoreChecks(root: root)
            try runSpeakerTimelineStoreChecks(root: root)
            runMeetingIsolationChecks()
            print("All voiceprint integration checks passed.")
        } catch {
            fputs("Voiceprint integration checks failed: \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor
    private static func runStoreChecks(root: URL) throws {
        let store = VoiceprintStore(baseRoot: root)
        let first = [Float](arrayLiteral: 1, 0, 0, 0)
        let duplicate = [Float](arrayLiteral: 2, 0, 0, 0)
        let second = [Float](arrayLiteral: 0, 1, 0, 0)

        let profile = store.upsertProfile(
            name: "Alice",
            role: "Host",
            relationship: "Team",
            embeddings: [first, duplicate, second]
        )
        check(profile != nil, "upsert creates a profile from valid samples")
        check(profile?.sampleCount == 2, "upsert deduplicates equivalent normalized samples")
        check(profile?.centroid.count == 4, "upsert stores a normalized centroid")
        check(abs((profile?.centroid[0] ?? 0) - 0.70710677) < 0.0001, "centroid uses both unique samples")

        let profileURL = DataStoragePaths.voiceprintsURL(root: root)
        check(fileManagerExists(profileURL), "profile store uses voiceprints.json")
        check(!fileManagerExists(root.appendingPathComponent("voiceprint-embeddings.json")), "profile store does not use legacy filename")

        let reloaded = VoiceprintStore(baseRoot: root)
        check(reloaded.profiles == store.profiles, "a new store reloads persisted profiles")

        let recordingDirectory = root.appendingPathComponent("recordings/meeting-1", isDirectory: true)
        try FileManager.default.createDirectory(at: recordingDirectory, withIntermediateDirectories: true)
        let segmentID = UUID()
        let saved = reloaded.saveRecordingEmbeddings(
            [segmentID: [0.25, 0.75, 0, 0]],
            in: recordingDirectory
        )
        check(saved, "recording embeddings save successfully")
        let sidecarURL = recordingDirectory.appendingPathComponent("voiceprints.json")
        check(fileManagerExists(sidecarURL), "recording embeddings use voiceprints.json")
        check(reloaded.loadRecordingEmbeddings(in: recordingDirectory)[segmentID] != nil, "recording embeddings reload by UUID")

        let failingParent = root.appendingPathComponent("not-a-directory")
        try Data("file".utf8).write(to: failingParent)
        let failed = reloaded.saveRecordingEmbeddings(
            [UUID(): [1, 0, 0, 0]],
            in: failingParent
        )
        check(!failed, "recording embeddings report write failures")

        let failedProfileRoot = root.appendingPathComponent("profile-write-failure", isDirectory: true)
        try FileManager.default.createDirectory(at: failedProfileRoot, withIntermediateDirectories: true)
        let blockedProfileURL = DataStoragePaths.voiceprintsURL(root: failedProfileRoot)
        try FileManager.default.createDirectory(at: blockedProfileURL, withIntermediateDirectories: true)
        let blockedStore = VoiceprintStore(baseRoot: failedProfileRoot)
        let blockedProfile = blockedStore.upsertProfile(
            name: "Blocked", role: "", relationship: "",
            embeddings: [[1, 0, 0, 0]]
        )
        check(blockedProfile == nil, "profile upsert reports archive write failure")
        check(blockedStore.profiles.isEmpty, "profile upsert rolls back in-memory archive on write failure")

        let stable = reloaded.profiles.first
        let failedRebuild = reloaded.upsertProfile(
            existingID: stable?.id, name: "Changed", role: "", relationship: "",
            embeddings: [[1, 0, 0, 0], [-1, 0, 0, 0]], replaceCentroid: true
        )
        check(failedRebuild == nil, "opposite rebuild samples are rejected")
        check(reloaded.profiles.first == stable, "rejected rebuild preserves the existing archive")
    }

    private static func runMeetingIsolationChecks() {
        let targetID = UUID()
        let lockedID = UUID()
        let target = Segment(
            id: targetID, track: .system, start: 0, end: 1,
            language: "en", rawText: "target", text: "target",
            speakerID: "temporary-a", tempEmbedding: [1, 0, 0, 0]
        )
        let locked = Segment(
            id: lockedID, track: .system, start: 1, end: 2,
            language: "en", rawText: "locked", text: "locked",
            speakerID: "temporary-b", speakerName: "Manual", speakerLocked: true,
            tempEmbedding: [1, 0, 0, 0]
        )
        let embeddings = [targetID: [Float](arrayLiteral: 1, 0, 0, 0), lockedID: [1, 0, 0, 0]]
        let plan = VoiceprintTagPlanner.plan(
            for: target,
            in: [target, locked],
            embeddingsBySegmentID: embeddings,
            enrolledProfileIDs: [],
            includeSimilarClusters: true,
            threshold: 0.56
        )
        check(plan.matchedSegmentIDs == [targetID], "meeting tagging does not propagate into locked annotations")
        check(plan.collectedEmbeddings.count == 1, "meeting tagging collects one deduplicated sample")

        check(locked.speakerID == "temporary-b" && locked.speakerLocked, "meeting annotation remains manually locked")

        let outlierID = UUID()
        let shortID = UUID()
        let wrongTrackID = UUID()
        let partialID = UUID()
        let outlier = Segment(
            id: outlierID, track: .system, start: 2, end: 4,
            language: "en", rawText: "outlier", text: "outlier", speakerID: "temporary-a"
        )
        let short = Segment(
            id: shortID, track: .system, start: 4, end: 4.5,
            language: "en", rawText: "short", text: "short", speakerID: "temporary-a"
        )
        let wrongTrack = Segment(
            id: wrongTrackID, track: .mic, start: 2, end: 4,
            language: "en", rawText: "mic", text: "mic", speakerID: "temporary-a"
        )
        let partial = Segment(
            id: partialID, track: .system, start: 4, end: 6,
            language: "en", rawText: "partial", text: "partial", isPartial: true,
            speakerID: "temporary-a"
        )
        let contaminated = [target, outlier, short, wrongTrack, partial]
        let contaminatedPlan = VoiceprintTagPlanner.plan(
            for: target,
            in: contaminated,
            embeddingsBySegmentID: [
                targetID: [1, 0, 0, 0], outlierID: [0, 1, 0, 0],
                shortID: [0, 1, 0, 0], wrongTrackID: [1, 0, 0, 0], partialID: [1, 0, 0, 0]
            ],
            enrolledProfileIDs: [], includeSimilarClusters: false
        )
        check(contaminatedPlan.matchedSegmentIDs == [targetID], "tag planner anchors an exact group to the selected target")
        check(contaminatedPlan.collectedEmbeddings == [[1, 0, 0, 0]], "tag planner excludes outlier, short, partial, and wrong-track samples")

        let shortSameID = UUID()
        let shortSame = Segment(
            id: shortSameID, track: .system, start: 2, end: 2.5,
            language: "en", rawText: "short same", text: "short same", speakerID: "temporary-a"
        )
        let shortPlan = VoiceprintTagPlanner.plan(
            for: target, in: [target, shortSame],
            embeddingsBySegmentID: [targetID: [1, 0, 0, 0], shortSameID: [1, 0, 0, 0]],
            enrolledProfileIDs: [], includeSimilarClusters: false
        )
        check(shortPlan.matchedSegmentIDs.contains(shortSameID), "short same-group segments remain annotatable")
        check(shortPlan.collectedEmbeddings == [[1, 0, 0, 0]], "short non-target segments are excluded from training")

        let mixedID = UUID()
        let mixed = Segment(
            id: mixedID, track: .system, start: 6, end: 8,
            language: "en", rawText: "mixed", text: "mixed", speakerID: "sys-mixed"
        )
        let protectedPlan = VoiceprintTagPlanner.plan(
            for: target, in: [target, mixed], embeddingsBySegmentID: [
                targetID: [1, 0, 0, 0], mixedID: [0.48, 0.877, 0, 0]
            ], enrolledProfileIDs: [], includeSimilarClusters: true, threshold: 0.56
        )
        check(!protectedPlan.matchedSegmentIDs.contains(mixedID), "similar propagation keeps a clearly different temporary speaker separate")

        let noAnchorTargetID = UUID()
        let noAnchorAliceID = UUID()
        let noAnchorBobID = UUID()
        let noAnchorTarget = Segment(
            id: noAnchorTargetID, track: .system, start: 0, end: 2,
            language: "en", rawText: "no anchor", text: "no anchor", speakerID: "sys-no-anchor"
        )
        let noAnchorAlice = Segment(
            id: noAnchorAliceID, track: .system, start: 2, end: 4,
            language: "en", rawText: "alice", text: "alice", speakerID: "sys-no-anchor"
        )
        let noAnchorBob = Segment(
            id: noAnchorBobID, track: .system, start: 4, end: 6,
            language: "en", rawText: "bob", text: "bob", speakerID: "sys-no-anchor"
        )
        let noAnchorPlan = VoiceprintTagPlanner.plan(
            for: noAnchorTarget,
            in: [noAnchorTarget, noAnchorAlice, noAnchorBob],
            embeddingsBySegmentID: [
                noAnchorAliceID: [1, 0, 0, 0], noAnchorBobID: [0, 1, 0, 0]
            ],
            enrolledProfileIDs: [], includeSimilarClusters: true
        )
        check(noAnchorPlan.matchedSegmentIDs == [noAnchorTargetID, noAnchorAliceID, noAnchorBobID],
              "no-anchor tagging keeps the selected same-track group for annotation")
        check(noAnchorPlan.collectedEmbeddings.isEmpty,
              "no-anchor tagging never learns mutually conflicting group samples")

        let alice = SpeakerProfile(
            id: "alice", name: "Alice", role: "", relationship: "", notes: "",
            centroid: [1, 0, 0, 0], sampleCount: 2
        )
        let bob = SpeakerProfile(
            id: "bob", name: "Bob", role: "", relationship: "", notes: "",
            centroid: [0, 1, 0, 0], sampleCount: 2
        )
        let consistentID = UUID()
        let conflictID = UUID()
        let noEvidenceID = UUID()
        let conflictSiblingID = UUID()
        let manualID = UUID()
        let lockedScanID = UUID()
        let scanSegments = [
            Segment(id: consistentID, track: .system, start: 0, end: 2,
                    language: "en", rawText: "known", text: "known", speakerID: "sys-a"),
            Segment(id: noEvidenceID, track: .system, start: 2, end: 4,
                    language: "en", rawText: "sibling", text: "sibling", speakerID: "sys-a"),
            Segment(id: conflictID, track: .system, start: 4, end: 6,
                    language: "en", rawText: "conflict", text: "conflict", speakerID: "sys-conflict"),
            Segment(id: conflictSiblingID, track: .system, start: 6, end: 8,
                    language: "en", rawText: "conflict sibling", text: "conflict sibling", speakerID: "sys-conflict"),
            Segment(id: manualID, track: .system, start: 8, end: 10,
                    language: "en", rawText: "manual", text: "manual", speakerID: "manual"),
            Segment(id: lockedScanID, track: .system, start: 10, end: 12,
                    language: "en", rawText: "locked", text: "locked", speakerID: "sys-b",
                    speakerLocked: true)
        ]
        let scanAssignments = VoiceprintLibraryScanner.scanRecording(
            segments: scanSegments,
            embeddingsBySegmentID: [
                consistentID: [1, 0, 0, 0],
                conflictID: [0, 1, 0, 0],
                conflictSiblingID: [1, 0, 0, 0]
            ],
            profiles: [alice, bob]
        )
        check(scanAssignments[consistentID]?.id == "alice", "scanner matches a consistent temporary cluster by track")
        check(scanAssignments[noEvidenceID]?.id == "alice", "scanner propagates to an embedding-less consistent sibling")
        check(scanAssignments[conflictID] == nil && scanAssignments[conflictSiblingID] == nil,
              "scanner blocks a conflicting cluster from propagating to evidence-less siblings")
        check(scanAssignments[manualID] == nil && scanAssignments[lockedScanID] == nil,
              "scanner preserves manual and locked identities")
    }

    @MainActor
    private static func runSpeakerTimelineStoreChecks(root: URL) throws {
        let recordingsRoot = root.appendingPathComponent("recordings", isDirectory: true)
        let legacyRoot = root.appendingPathComponent("meetings", isDirectory: true)
        let recordingStore = RecordingStore(rootURL: recordingsRoot, legacyRootURL: legacyRoot)
        let voiceprintStore = VoiceprintStore(baseRoot: root)
        let aliceEmbedding = [Float](arrayLiteral: 1, 0, 0, 0)
        let bobEmbedding = [Float](arrayLiteral: 0, 1, 0, 0)
        let alice = voiceprintStore.upsertProfile(
            name: "Alice", role: "Host", relationship: "Team",
            embeddings: [aliceEmbedding]
        )
        let bob = voiceprintStore.upsertProfile(
            name: "Bob", role: "Guest", relationship: "Team",
            embeddings: [bobEmbedding]
        )
        check(alice != nil && bob != nil, "timeline: production profiles persist")

        let recording = try recordingStore.create(kind: .meeting, title: "timeline boundary")
        let source = Segment(
            track: .system, start: 0, end: 4, language: "zh",
            rawText: "甲句。乙句。", text: "甲句。乙句。",
            speakerWindows: [
                SpeakerWindow(track: .system, start: 0, end: 2, embedding: aliceEmbedding),
                SpeakerWindow(track: .system, start: 2, end: 4, embedding: bobEmbedding)
            ]
        )
        let firstID = UUID()
        let secondID = UUID()
        var sentences = [
            Segment(id: firstID, track: .system, start: 0, end: 2, language: "zh",
                    rawText: "甲句。", text: "甲句。"),
            Segment(id: secondID, track: .system, start: 2, end: 4, language: "zh",
                    rawText: "乙句。", text: "乙句。")
        ]
        var embeddings: [UUID: [Float]] = [:]
        let tracker = SessionSpeakerTracker()
        SpeakerTimeline.attribute(
            source: source, sentences: &sentences, embeddings: &embeddings,
            tracker: tracker, profiles: voiceprintStore.profiles, isChinese: true
        )
        check(embeddings[firstID] == aliceEmbedding && embeddings[secondID] == bobEmbedding,
              "timeline: attribute emits UUID evidence")
        check(sentences.map(\.speakerName) == [alice?.name, bob?.name],
              "timeline: attribute emits speaker names")
        SpeakerTimeline.refine(
            segments: &sentences, embeddings: embeddings,
            profiles: voiceprintStore.profiles, isChinese: true
        )
        check(sentences.map(\.speakerID) == [alice?.id, bob?.id],
              "timeline: source windows resolve sentence identities")
        check(embeddings[firstID] == aliceEmbedding && embeddings[secondID] == bobEmbedding,
              "timeline: evidence remains keyed by sentence UUID")

        var locked = sentences[0]
        locked.speakerID = "manual"
        locked.speakerName = "Manual"
        locked.speakerLocked = true
        var lockedSentences = [locked, sentences[1]]
        SpeakerTimeline.refine(
            segments: &lockedSentences, embeddings: embeddings,
            profiles: voiceprintStore.profiles, isChinese: true
        )
        check(lockedSentences[0].speakerID == "manual" && lockedSentences[0].speakerLocked,
              "timeline: locked identity is preserved")

        var persistedSegments = lockedSentences
        persistedSegments[1].speakerWindows = source.speakerWindows
        try recordingStore.save(
            recording: recording.recording, segments: persistedSegments,
            in: recording.directory, includeMarkdown: false
        )
        let voiceprintsSaved = voiceprintStore.saveRecordingEmbeddings(
            embeddings, in: recording.directory
        )
        check(voiceprintsSaved, "timeline: production stores save the recording boundary")
        let segmentsData = try Data(contentsOf: recording.directory.appendingPathComponent("segments.json"))
        let segmentsObject = try JSONSerialization.jsonObject(with: segmentsData) as? [[String: Any]]
        check(segmentsObject?.allSatisfy { $0["speakerWindows"] == nil } == true,
              "timeline: speaker windows are transient")
        let reloadedSegments = recordingStore.loadSegments(in: recording.directory)
        let reloadedEvidence = VoiceprintStore(baseRoot: root).loadRecordingEmbeddings(in: recording.directory)
        check(reloadedSegments.map(\.speakerID) == ["manual", bob?.id],
              "timeline: RecordingStore reads identities back")
        check(reloadedEvidence == embeddings,
              "timeline: VoiceprintStore reads UUID evidence back")

        let legacySegmentID = UUID()
        let legacy = """
        [{"id":"\(legacySegmentID.uuidString)","track":"system","start":0,"end":1,"language":"zh","rawText":"旧","text":"旧"}]
        """
        try Data(legacy.utf8).write(to: recording.directory.appendingPathComponent("segments.json"))
        let legacySegments = recordingStore.loadSegments(in: recording.directory)
        check(legacySegments.count == 1 && legacySegments[0].speakerWindows.isEmpty,
              "timeline: legacy segments default empty speaker windows")

        let englishText = "Our next product release is scheduled for Friday morning, I will send the final financial report to the team tomorrow, please confirm the schedule and check the project status."
        let englishSource = Segment(
            track: .system, start: 0, end: 10, language: "en",
            rawText: englishText, text: englishText,
            speakerWindows: zip((0..<10).map { Double($0) * 0.875 }, [
                aliceEmbedding, aliceEmbedding, aliceEmbedding,
                bobEmbedding, bobEmbedding, bobEmbedding, bobEmbedding,
                aliceEmbedding, aliceEmbedding, aliceEmbedding
            ]).map { start, embedding in
                SpeakerWindow(track: .system, start: start, end: start + 2, embedding: embedding)
            }
        )
        var englishSentences = TranscriptSplitter.splitAtSpeakerChanges(
            TranscriptSplitter.splitSentences(from: englishSource), source: englishSource
        )
        var englishEvidence: [UUID: [Float]] = [:]
        SpeakerTimeline.attribute(
            source: englishSource, sentences: &englishSentences, embeddings: &englishEvidence,
            tracker: SessionSpeakerTracker(), profiles: voiceprintStore.profiles, isChinese: false
        )
        check(englishSentences.map(\.speakerID) == [alice?.id, bob?.id, alice?.id],
              "timeline: overlapping windows produce A-B-A identities")
        check(Set(englishSentences.map(\.id)).count == englishSentences.count,
              "timeline: split sentence UUIDs are unique")
        check(englishSentences.map(\.text).joined() == englishText,
              "timeline: speaker split preserves English text")

        let chineseText = "我们明天确认计划，然后同步项目状态。"
        let chineseSource = Segment(
            track: .system, start: 0, end: 10, language: "zh",
            rawText: chineseText, text: chineseText,
            speakerWindows: (0..<10).map { index in
                let start = Double(index) * 0.875
                return SpeakerWindow(track: .system, start: start, end: start + 2, embedding: aliceEmbedding)
            }
        )
        let chineseSplit = TranscriptSplitter.splitAtSpeakerChanges(
            TranscriptSplitter.splitSentences(from: chineseSource), source: chineseSource
        )
        check(chineseSplit.count == 1 && chineseSplit[0].text == chineseText,
              "timeline: Chinese comma by one speaker does not split")

        guard let firstChangePoint = SpeakerTimeline.changePoints(source: englishSource).first else {
            check(false, "timeline: English source exposes a change point for Chinese regression")
            return
        }
        let boundaryStart = firstChangePoint - 0.01
        let shortChinese = Segment(
            track: .system, start: boundaryStart, end: boundaryStart + 0.5,
            language: "zh", rawText: "好的，请明天确认。", text: "好的，请明天确认。"
        )
        let shortChineseSplit = TranscriptSplitter.splitAtSpeakerChanges(
            [shortChinese], source: englishSource
        )
        check(shortChineseSplit.count == 1 && shortChineseSplit[0].text == shortChinese.text,
              "timeline: Chinese change at subtitle head does not split 0.01 seconds")
        check(shortChineseSplit.allSatisfy { $0.end - $0.start > 0.02 },
              "timeline: Chinese subtitle avoids a 0.01 second fragment")

        let numericStart = firstChangePoint - 1
        let numericEnd = firstChangePoint + 1
        let thousands = Segment(
            track: .system, start: numericStart, end: numericEnd,
            language: "zh", rawText: "1,000", text: "1,000"
        )
        let clockTime = Segment(
            track: .system, start: numericStart, end: numericEnd,
            language: "zh", rawText: "10:30", text: "10:30"
        )
        let ordinaryComma = Segment(
            track: .system, start: numericStart, end: numericEnd,
            language: "zh", rawText: "好的，请确认", text: "好的，请确认"
        )
        check(TranscriptSplitter.splitAtSpeakerChanges([thousands], source: englishSource).count == 1,
              "timeline: thousands separator does not split")
        check(TranscriptSplitter.splitAtSpeakerChanges([clockTime], source: englishSource).count == 1,
              "timeline: clock colon does not split")
        let ordinaryCommaSplit = TranscriptSplitter.splitAtSpeakerChanges(
            [ordinaryComma], source: englishSource
        )
        check(ordinaryCommaSplit.count == 2 && ordinaryCommaSplit.map(\.text).joined() == ordinaryComma.text,
              "timeline: ordinary comma splits as contrast")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fatalError("FAIL: \(message)")
        }
        print("PASS: \(message)")
    }

    private static func fileManagerExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}
