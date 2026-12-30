import Foundation

/// Persistent local voiceprint store (`~/Library/Application Support/Resona/voiceprints.json`)
/// plus per-recording embedding sidecars. Pure math & clustering live in `VoiceprintCore.swift`.
@MainActor
final class VoiceprintStore: ObservableObject {
    @Published private(set) var profiles: [SpeakerProfile] = []
    @Published private(set) var lastPersistenceError: String?

    private var fileURL: URL
    private var recoveryError: Error?
    private var archiveReadError: Error?

    @MainActor var archiveURL: URL { fileURL }

    private enum ArchiveError: LocalizedError {
        case invalidArchive
        case archiveChanged

        var errorDescription: String? {
            switch self {
            case .invalidArchive: "invalid voiceprint archive"
            case .archiveChanged: "voiceprint archive changed on disk; reload before writing"
            }
        }
    }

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
        do {
            try VoiceprintTransaction.recover(archiveURL: fileURL)
            recoveryError = nil
        } catch {
            recoveryError = error
            lastPersistenceError = error.localizedDescription
            return
        }
        try? readIntoMemory()
    }

    func refreshAfterRecovery() throws {
        try readIntoMemory()
    }

    private func readIntoMemory() throws {
        do {
            profiles = try readArchive()
            archiveReadError = nil
            lastPersistenceError = recoveryError?.localizedDescription
        } catch {
            archiveReadError = error
            lastPersistenceError = error.localizedDescription
            throw error
        }
    }

    private func readArchive() throws -> [SpeakerProfile] {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return []
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw ArchiveError.invalidArchive
        }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder().decode([SpeakerProfile].self, from: data)
        try validateArchive(decoded)
        return decoded
    }

    private func validateArchive(_ snapshot: [SpeakerProfile]) throws {
        var ids = Set<String>()
        for profile in snapshot {
            guard !profile.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(profile.id).inserted,
                  profile.sampleCount > 0,
                  profile.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  profile.updatedAt.timeIntervalSinceReferenceDate.isFinite,
                  !VoiceprintVector.l2Normalize(profile.centroid).isEmpty
            else { throw ArchiveError.invalidArchive }
            if let samples = profile.samples {
                guard !samples.isEmpty, samples.count <= 8, samples.count <= profile.sampleCount,
                      samples.allSatisfy({
                          $0.count == profile.centroid.count && !VoiceprintVector.l2Normalize($0).isEmpty
                      }) else { throw ArchiveError.invalidArchive }
            }
        }
    }

    func restoreProfiles(_ snapshot: [SpeakerProfile]) throws {
        do {
            if let blocked = recoveryError ?? archiveReadError { throw blocked }
            guard try readArchive() == profiles else { throw ArchiveError.archiveChanged }
            try validateArchive(snapshot)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
            profiles = snapshot
            lastPersistenceError = nil
        } catch {
            lastPersistenceError = error.localizedDescription
            throw error
        }
    }

    private func save(_ snapshot: [SpeakerProfile]) -> Bool {
        do {
            try restoreProfiles(snapshot)
            return true
        } catch {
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
        let dimensions = Set(embeddings.filter { !$0.isEmpty }.map(\.count))
        guard dimensions.count <= 1,
              embeddings.allSatisfy({ $0.allSatisfy(\.isFinite) })
        else {
            lastPersistenceError = "invalid voiceprint embedding"
            return nil
        }
        let index = existingID.flatMap { id in profiles.firstIndex(where: { $0.id == id }) }
        if index == nil && (existingID != nil || replaceCentroid) {
            lastPersistenceError = "voiceprint profile not found"
            return nil
        }
        let existing = index.map { profiles[$0] }
        if let existing, let dimension = dimensions.first, existing.centroid.count != dimension {
            lastPersistenceError = "voiceprint embedding dimension mismatch"
            return nil
        }

        let prior = replaceCentroid ? nil : existing
        let additions = VoiceprintPolicy.newSamples(existing: prior, incoming: embeddings)
        if prior == nil && additions.isEmpty {
            lastPersistenceError = "no valid voiceprint embeddings"
            return nil
        }
        var profile = existing ?? SpeakerProfile(
            name: name, role: role, relationship: relationship, notes: notes,
            centroid: [], sampleCount: 0
        )
        if !additions.isEmpty {
            let previousCount = prior?.sampleCount ?? 0
            let (sampleCount, overflow) = previousCount.addingReportingOverflow(additions.count)
            let centroid = VoiceprintVector.mergeCentroid(
                existing: prior?.centroid ?? [], existingCount: previousCount, newSamples: additions
            )
            guard !overflow, !centroid.isEmpty else {
                lastPersistenceError = "invalid voiceprint centroid or sample count"
                return nil
            }
            profile.centroid = centroid
            profile.sampleCount = sampleCount
            profile.samples = VoiceprintPolicy.representativeSamples(existing: prior, incoming: embeddings)
        }
        profile.name = name
        profile.role = role
        profile.relationship = relationship
        if !notes.isEmpty { profile.notes = notes }
        profile.updatedAt = Date()
        var snapshot = profiles
        if let index {
            snapshot[index] = profile
        } else {
            snapshot.insert(profile, at: 0)
        }
        return save(snapshot) ? profile : nil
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
        var snapshot = profiles
        snapshot[idx].name = name
        snapshot[idx].role = role
        snapshot[idx].relationship = relationship
        snapshot[idx].notes = notes
        snapshot[idx].updatedAt = Date()
        return save(snapshot) ? snapshot[idx] : nil
    }

    @discardableResult
    func mergeProfiles(sourceID: String, targetID: String) -> SpeakerProfile? {
        let result = VoiceprintPolicy.mergeProfiles(sourceID: sourceID, targetID: targetID, in: profiles)
        guard let merged = result.merged else { return nil }
        return save(result.profiles) ? merged : nil
    }

    @discardableResult
    func deleteProfile(id: String) -> Bool {
        save(profiles.filter { $0.id != id })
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
