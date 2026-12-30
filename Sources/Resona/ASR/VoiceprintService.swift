import Foundation

/// Persistent local voiceprint store (`~/Library/Application Support/Resona/voiceprints.json`)
/// plus per-recording embedding sidecars. Pure math & clustering live in `VoiceprintCore.swift`.
@MainActor
final class VoiceprintStore: ObservableObject {
    @Published private(set) var profiles: [SpeakerProfile] = []

    private var fileURL: URL

    init() {
        let url = DataStoragePaths.voiceprintsURL()
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        self.fileURL = url
        load()
    }

    func reload(fromBaseDirectory baseRoot: URL) {
        let url = DataStoragePaths.voiceprintsURL(root: baseRoot)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        fileURL = url
        profiles = []
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SpeakerProfile].self, from: data)
        else { return }
        profiles = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Find the closest enrolled speaker profile above the cosine similarity threshold.
    func match(
        embedding: [Float],
        threshold: Float = VoiceprintPolicy.profileMatchThreshold
    ) -> (profile: SpeakerProfile, score: Float)? {
        VoiceprintPolicy.matchProfile(embedding: embedding, profiles: profiles, threshold: threshold)
    }

    /// Enroll a new speaker or merge/rebuild embeddings into an existing profile.
    /// Returns `nil` when creating a new profile without any valid embeddings, so
    /// empty-centroid profiles never pollute `voiceprints.json`.
    @discardableResult
    func upsertProfile(
        existingID: String? = nil,
        name: String,
        role: String,
        relationship: String,
        notes: String = "",
        embeddings: [[Float]],
        replaceCentroid: Bool = false
    ) -> SpeakerProfile? {
        let normalizedList = embeddings.map(VoiceprintVector.l2Normalize).filter { !$0.isEmpty }
        if let existingID, let idx = profiles.firstIndex(where: { $0.id == existingID }) {
            var p = profiles[idx]
            p.name = name
            p.role = role
            p.relationship = relationship
            if !notes.isEmpty { p.notes = notes }
            if !normalizedList.isEmpty {
                if replaceCentroid {
                    p.centroid = VoiceprintVector.mergeCentroid(
                        existing: [],
                        existingCount: 0,
                        newSamples: normalizedList
                    )
                    p.sampleCount = normalizedList.count
                } else {
                    p.centroid = VoiceprintVector.mergeCentroid(
                        existing: p.centroid,
                        existingCount: p.sampleCount,
                        newSamples: normalizedList
                    )
                    p.sampleCount += normalizedList.count
                }
            }
            p.updatedAt = Date()
            profiles[idx] = p
            save()
            return p
        }

        guard !normalizedList.isEmpty else { return nil }
        let centroid = VoiceprintVector.mergeCentroid(existing: [], existingCount: 0, newSamples: normalizedList)
        let profile = SpeakerProfile(
            name: name,
            role: role,
            relationship: relationship,
            notes: notes,
            centroid: centroid,
            sampleCount: normalizedList.count
        )
        profiles.insert(profile, at: 0)
        save()
        return profile
    }

    @discardableResult
    func updateMetadata(
        id: String,
        name: String,
        role: String,
        relationship: String,
        notes: String
    ) -> SpeakerProfile? {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return nil }
        profiles[idx].name = name
        profiles[idx].role = role
        profiles[idx].relationship = relationship
        profiles[idx].notes = notes
        profiles[idx].updatedAt = Date()
        let updated = profiles[idx]
        save()
        return updated
    }

    @discardableResult
    func mergeProfiles(sourceID: String, targetID: String) -> SpeakerProfile? {
        let result = VoiceprintPolicy.mergeProfiles(sourceID: sourceID, targetID: targetID, in: profiles)
        guard let merged = result.merged else { return nil }
        profiles = result.profiles
        save()
        return merged
    }

    func deleteProfile(id: String) {
        profiles.removeAll { $0.id == id }
        save()
    }

    // MARK: - Per-recording embedding sidecar (`voiceprints.json` inside recording dir)

    func saveRecordingEmbeddings(_ map: [UUID: [Float]], in directory: URL) {
        guard !map.isEmpty else { return }
        let stringMap = Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(stringMap) else { return }
        try? data.write(to: directory.appendingPathComponent("voiceprints.json"), options: .atomic)
    }

    nonisolated func loadRecordingEmbeddings(in directory: URL) -> [UUID: [Float]] {
        let url = directory.appendingPathComponent("voiceprints.json")
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: [Float]].self, from: data)
        else { return [:] }
        var out: [UUID: [Float]] = [:]
        for (k, v) in raw {
            if let uuid = UUID(uuidString: k) { out[uuid] = v }
        }
        return out
    }

    // MARK: - Vector math compatibility wrappers

    nonisolated static func l2Normalize(_ vec: [Float]) -> [Float] {
        VoiceprintVector.l2Normalize(vec)
    }

    nonisolated static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        VoiceprintVector.cosineSimilarity(a, b)
    }

    nonisolated static func mergeCentroid(
        existing: [Float],
        existingCount: Int,
        newSamples: [[Float]]
    ) -> [Float] {
        VoiceprintVector.mergeCentroid(
            existing: existing,
            existingCount: existingCount,
            newSamples: newSamples
        )
    }
}

extension SessionSpeakerTracker {
    @MainActor
    func resolve(
        segment: inout Segment,
        store: VoiceprintStore,
        isChinese: Bool
    ) {
        resolve(segment: &segment, profiles: store.profiles, isChinese: isChinese)
    }
}
