import Foundation

/// Persistent local voiceprint store (`~/Library/Application Support/Resona/voiceprints.json`)
/// plus in-session online speaker clustering.
@MainActor
final class VoiceprintStore: ObservableObject {
    @Published private(set) var profiles: [SpeakerProfile] = []

    private let fileURL: URL

    init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first!
        let dir = support.appendingPathComponent("Resona", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("voiceprints.json")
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
    func match(embedding: [Float], threshold: Float = 0.56) -> (profile: SpeakerProfile, score: Float)? {
        let norm = Self.l2Normalize(embedding)
        guard !norm.isEmpty else { return nil }
        var best: (SpeakerProfile, Float)?
        for profile in profiles where profile.centroid.count == norm.count {
            let score = Self.cosineSimilarity(norm, profile.centroid)
            if score >= threshold && (best == nil || score > best!.1) {
                best = (profile, score)
            }
        }
        return best
    }

    /// Enroll a new speaker or merge additional embeddings into an existing profile.
    @discardableResult
    func upsertProfile(
        existingID: String? = nil,
        name: String,
        role: String,
        relationship: String,
        notes: String = "",
        embeddings: [[Float]]
    ) -> SpeakerProfile {
        let normalizedList = embeddings.map(Self.l2Normalize).filter { !$0.isEmpty }
        if let existingID, let idx = profiles.firstIndex(where: { $0.id == existingID }) {
            var p = profiles[idx]
            p.name = name
            p.role = role
            p.relationship = relationship
            if !notes.isEmpty { p.notes = notes }
            if !normalizedList.isEmpty {
                p.centroid = Self.mergeCentroid(
                    existing: p.centroid,
                    existingCount: p.sampleCount,
                    newSamples: normalizedList
                )
                p.sampleCount += normalizedList.count
            }
            p.updatedAt = Date()
            profiles[idx] = p
            save()
            return p
        }

        let centroid = Self.mergeCentroid(existing: [], existingCount: 0, newSamples: normalizedList)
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

    func updateMetadata(id: String, name: String, role: String, relationship: String, notes: String) {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[idx].name = name
        profiles[idx].role = role
        profiles[idx].relationship = relationship
        profiles[idx].notes = notes
        profiles[idx].updatedAt = Date()
        save()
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

    func loadRecordingEmbeddings(in directory: URL) -> [UUID: [Float]] {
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

    // MARK: - Vector math

    nonisolated static func l2Normalize(_ vec: [Float]) -> [Float] {
        guard !vec.isEmpty else { return [] }
        let sumSq = vec.reduce(Float(0)) { $0 + $1 * $1 }
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return [] }
        return vec.map { $0 / norm }
    }

    nonisolated static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i] }
        return dot
    }

    nonisolated static func mergeCentroid(
        existing: [Float],
        existingCount: Int,
        newSamples: [[Float]]
    ) -> [Float] {
        guard let dim = newSamples.first?.count ?? (existing.isEmpty ? nil : existing.count) else {
            return existing
        }
        var acc = [Float](repeating: 0, count: dim)
        if existing.count == dim && existingCount > 0 {
            let w = Float(existingCount)
            for i in 0..<dim { acc[i] += existing[i] * w }
        }
        for s in newSamples where s.count == dim {
            for i in 0..<dim { acc[i] += s[i] }
        }
        return l2Normalize(acc)
    }
}

/// Online clustering for unknown speakers within a single session/import.
@MainActor
final class SessionSpeakerTracker {
    private struct Cluster {
        let id: String
        let label: String
        var centroid: [Float]
        var count: Int
    }

    private var clusters: [Cluster] = []
    private let labels = ["A", "B", "C", "D", "E", "F", "G", "H"]

    func reset() {
        clusters.removeAll()
    }

    /// Resolve a segment's speaker identity using enrolled profiles first,
    /// then falling back to intra-session clustering (`spk-1`, `spk-2`, ...).
    func resolve(
        segment: inout Segment,
        store: VoiceprintStore,
        isChinese: Bool
    ) {
        guard let rawEmb = segment.tempEmbedding, !rawEmb.isEmpty else { return }
        let emb = VoiceprintStore.l2Normalize(rawEmb)
        guard !emb.isEmpty else { return }

        if let hit = store.match(embedding: emb) {
            segment.speakerID = hit.profile.id
            segment.speakerName = hit.profile.name
            segment.speakerRole = hit.profile.role.isEmpty ? nil : hit.profile.role
            return
        }

        // Intra-session clustering (separate clusters per track or shared).
        let prefix = segment.track == .mic ? "mic" : "sys"
        var bestIndex: Int?
        var bestScore: Float = 0
        for idx in clusters.indices where clusters[idx].id.hasPrefix(prefix) {
            let score = VoiceprintStore.cosineSimilarity(emb, clusters[idx].centroid)
            if score >= 0.54 && score > bestScore {
                bestScore = score
                bestIndex = idx
            }
        }

        if let idx = bestIndex {
            clusters[idx].centroid = VoiceprintStore.mergeCentroid(
                existing: clusters[idx].centroid,
                existingCount: clusters[idx].count,
                newSamples: [emb]
            )
            clusters[idx].count += 1
            segment.speakerID = clusters[idx].id
            segment.speakerName = clusters[idx].label
        } else {
            let sameTrackCount = clusters.filter { $0.id.hasPrefix(prefix) }.count
            let letter = sameTrackCount < labels.count ? labels[sameTrackCount] : "\(sameTrackCount + 1)"
            let id = "\(prefix)-\(sameTrackCount + 1)"
            let label = segment.track == .mic
                ? (isChinese ? "我方 \(letter)" : "Me \(letter)")
                : (isChinese ? "说话人 \(letter)" : "Speaker \(letter)")
            clusters.append(Cluster(id: id, label: label, centroid: emb, count: 1))
            segment.speakerID = id
            segment.speakerName = label
        }
    }
}
