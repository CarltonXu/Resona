import Foundation

/// Persistent local voiceprint store (`~/Library/Application Support/Resona/voiceprints.json`)
/// plus per-recording embedding sidecars. Pure math & clustering live in `VoiceprintCore.swift`.
@MainActor
final class VoiceprintStore: ObservableObject {
    @Published private(set) var profiles: [SpeakerProfile] = []
    @Published private(set) var lastPersistenceError: String?

    private var fileURL: URL

    init(baseRoot: URL? = nil) {
        let url = baseRoot.map { DataStoragePaths.voiceprintsURL(root: $0) }
            ?? DataStoragePaths.voiceprintsURL()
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

    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(profiles) else {
            lastPersistenceError = "voiceprint profile encoding failed"
            return false
        }
        do {
            try data.write(to: fileURL, options: .atomic)
            lastPersistenceError = nil
            return true
        } catch {
            lastPersistenceError = error.localizedDescription
            return false
        }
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
        let previousProfiles = profiles
        let dimensions = Set(embeddings.filter { !$0.isEmpty }.map(\.count))
        guard dimensions.count <= 1,
              embeddings.allSatisfy({ $0.allSatisfy(\.isFinite) })
        else {
            lastPersistenceError = "invalid voiceprint embedding"
            return nil
        }
        let normalizedList = deduplicatedEmbeddings(embeddings)
        if replaceCentroid && normalizedList.isEmpty {
            lastPersistenceError = "no valid voiceprint embeddings for rebuild"
            return nil
        }
        if let existingID, let idx = profiles.firstIndex(where: { $0.id == existingID }) {
            var p = profiles[idx]
            if let dimension = dimensions.first,
               !p.centroid.isEmpty,
               p.centroid.count != dimension {
                lastPersistenceError = "voiceprint embedding dimension mismatch"
                return nil
            }
            p.name = name
            p.role = role
            p.relationship = relationship
            if !notes.isEmpty { p.notes = notes }
            if !normalizedList.isEmpty {
                if replaceCentroid {
                    let rebuiltCentroid = VoiceprintVector.mergeCentroid(
                        existing: [],
                        existingCount: 0,
                        newSamples: normalizedList
                    )
                    guard !rebuiltCentroid.isEmpty else {
                        lastPersistenceError = "voiceprint rebuild produced an empty centroid"
                        return nil
                    }
                    p.centroid = rebuiltCentroid
                    p.sampleCount = normalizedList.count
                } else {
                    let mergedCentroid = VoiceprintVector.mergeCentroid(
                        existing: p.centroid,
                        existingCount: p.sampleCount,
                        newSamples: normalizedList
                    )
                    guard !mergedCentroid.isEmpty else {
                        lastPersistenceError = "voiceprint merge produced an empty centroid"
                        return nil
                    }
                    p.centroid = mergedCentroid
                    p.sampleCount += normalizedList.count
                }
            }
            p.updatedAt = Date()
            profiles[idx] = p
            guard save() else {
                profiles = previousProfiles
                return nil
            }
            return p
        }

        guard !normalizedList.isEmpty else { return nil }
        let centroid = VoiceprintVector.mergeCentroid(existing: [], existingCount: 0, newSamples: normalizedList)
        guard !centroid.isEmpty else {
            lastPersistenceError = "voiceprint creation produced an empty centroid"
            return nil
        }
        let profile = SpeakerProfile(
            name: name,
            role: role,
            relationship: relationship,
            notes: notes,
            centroid: centroid,
            sampleCount: normalizedList.count
        )
        profiles.insert(profile, at: 0)
        guard save() else {
            profiles = previousProfiles
            return nil
        }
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
        let previousProfiles = profiles
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return nil }
        profiles[idx].name = name
        profiles[idx].role = role
        profiles[idx].relationship = relationship
        profiles[idx].notes = notes
        profiles[idx].updatedAt = Date()
        let updated = profiles[idx]
        guard save() else {
            profiles = previousProfiles
            return nil
        }
        return updated
    }

    @discardableResult
    func mergeProfiles(sourceID: String, targetID: String) -> SpeakerProfile? {
        let previousProfiles = profiles
        let result = VoiceprintPolicy.mergeProfiles(sourceID: sourceID, targetID: targetID, in: profiles)
        guard let merged = result.merged else { return nil }
        profiles = result.profiles
        guard save() else {
            profiles = previousProfiles
            return nil
        }
        return merged
    }

    @discardableResult
    func deleteProfile(id: String) -> Bool {
        let previousProfiles = profiles
        profiles.removeAll { $0.id == id }
        if !save() {
            profiles = previousProfiles
            return false
        }
        return true
    }

    // MARK: - Per-recording embedding sidecar (`voiceprints.json` inside recording dir)

    @discardableResult
    func saveRecordingEmbeddings(_ map: [UUID: [Float]], in directory: URL) -> Bool {
        guard !map.isEmpty else { return true }
        let dimensions = Set(map.values.filter { !$0.isEmpty }.map(\.count))
        guard dimensions.count <= 1,
              map.values.allSatisfy({ $0.allSatisfy(\.isFinite) })
        else { return false }
        let stringMap = Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(stringMap) else { return false }
        do {
            try data.write(to: directory.appendingPathComponent("voiceprints.json"), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func deduplicatedEmbeddings(_ embeddings: [[Float]]) -> [[Float]] {
        var rawSeen = Set<[Float]>()
        var normalizedSeen = Set<[Float]>()
        var result: [[Float]] = []
        for embedding in embeddings {
            guard !embedding.isEmpty,
                  embedding.allSatisfy(\.isFinite),
                  rawSeen.insert(embedding).inserted
            else { continue }
            let normalized = VoiceprintVector.l2Normalize(embedding)
            guard !normalized.isEmpty,
                  normalized.allSatisfy(\.isFinite),
                  normalizedSeen.insert(normalized).inserted
            else { continue }
            result.append(normalized)
        }
        return result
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
