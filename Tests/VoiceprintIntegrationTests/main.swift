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
