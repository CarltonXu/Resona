import Foundation

/// A scored, timestamped evidence chunk extracted from a single recording
/// for cross-library Q&A retrieval.
struct LibraryEvidenceChunk: Equatable {
    let recordingID: String
    let title: String
    let startedAt: Date
    let timestampLabel: String
    let timestampSeconds: Double?
    let excerpt: String
    let score: Int
}

/// Pure Foundation retrieval & citation formatting for cross-meeting Q&A.
enum LibrarySearchScorer {
    static let maxRecordings = 5
    static let maxSegmentsPerRecording = 6
    static let maxCharBudget = 9000

    static func selectEvidence(
        question: String,
        candidates: [(recording: Recording, segments: [Segment], insight: Insight?, minutes: String)]
    ) -> [LibraryEvidenceChunk] {
        let valid = candidates.filter {
            $0.recording.kind != .screenWatch
                && (!$0.segments.isEmpty || !$0.minutes.isEmpty || $0.insight != nil)
        }
        guard !valid.isEmpty else { return [] }

        let terms = LibrarySearch.terms(from: question)
        struct ScoredRec {
            let entry: (recording: Recording, segments: [Segment], insight: Insight?, minutes: String)
            let score: Int
        }

        let scored: [ScoredRec] = valid.map { item in
            let textPool = [
                item.recording.title,
                item.insight?.summary ?? "",
                item.insight?.todos.joined(separator: " ") ?? "",
                item.minutes,
                item.segments.map(\.text).joined(separator: " "),
            ].joined(separator: " ").lowercased()
            let idx = LibrarySearch.IndexEntry(text: textPool)
            let termScore = terms.isEmpty ? 0 : LibrarySearch.matchCount(index: idx, terms: terms)
            return ScoredRec(entry: item, score: termScore)
        }

        let sorted = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.recording.startedAt > rhs.entry.recording.startedAt
        }

        let matched = terms.isEmpty ? sorted : sorted.filter { $0.score > 0 }
        let chosen = matched.prefix(maxRecordings)
        guard !chosen.isEmpty else { return [] }
        var chunks: [LibraryEvidenceChunk] = []
        var usedChars = 0

        for picked in chosen {
            guard usedChars < maxCharBudget else { break }
            let rec = picked.entry.recording
            let segs = picked.entry.segments.sorted { $0.start < $1.start }

            var hitIndices: [(idx: Int, score: Int)] = []
            if !terms.isEmpty {
                for (i, seg) in segs.enumerated() {
                    let sIdx = LibrarySearch.IndexEntry(text: seg.text.lowercased())
                    let sc = LibrarySearch.matchCount(index: sIdx, terms: terms)
                    if sc > 0 { hitIndices.append((i, sc)) }
                }
            }
            hitIndices.sort { $0.score > $1.score }

            var pickedSegs: [Segment] = []
            if hitIndices.isEmpty {
                if let insight = picked.entry.insight, !insight.summary.isEmpty {
                    let chunk = LibraryEvidenceChunk(
                        recordingID: rec.id,
                        title: rec.title,
                        startedAt: rec.startedAt,
                        timestampLabel: "00:00",
                        timestampSeconds: segs.first?.start ?? 0,
                        excerpt: insight.summary,
                        score: picked.score
                    )
                    chunks.append(chunk)
                    usedChars += chunk.excerpt.count
                    continue
                }
                pickedSegs = Array(segs.prefix(maxSegmentsPerRecording))
            } else {
                var selectedSet = Set<Int>()
                for hit in hitIndices.prefix(maxSegmentsPerRecording) {
                    selectedSet.insert(hit.idx)
                }
                pickedSegs = selectedSet.sorted().map { segs[$0] }
            }

            if let summary = picked.entry.insight?.summary, !summary.isEmpty {
                let sChunk = LibraryEvidenceChunk(
                    recordingID: rec.id,
                    title: rec.title,
                    startedAt: rec.startedAt,
                    timestampLabel: "00:00",
                    timestampSeconds: segs.first?.start ?? 0,
                    excerpt: summary,
                    score: picked.score + 1
                )
                chunks.append(sChunk)
                usedChars += summary.count
            }

            let minutesBody = MinutesSourceComposer.strippingManaged(from: picked.entry.minutes)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !minutesBody.isEmpty, usedChars < maxCharBudget {
                let paras = minutesBody
                    .components(separatedBy: "\n\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let relevantParas: [String]
                if terms.isEmpty {
                    relevantParas = Array(paras.prefix(2))
                } else {
                    let scoredParas = paras.compactMap { p -> (String, Int)? in
                        let sc = LibrarySearch.matchCount(
                            index: LibrarySearch.IndexEntry(text: p.lowercased()),
                            terms: terms
                        )
                        return sc > 0 ? (p, sc) : nil
                    }.sorted { $0.1 > $1.1 }
                    relevantParas = scoredParas.isEmpty
                        ? Array(paras.prefix(1))
                        : Array(scoredParas.prefix(3).map(\.0))
                }
                for para in relevantParas {
                    guard usedChars < maxCharBudget else { break }
                    let snippet = String(para.prefix(650))
                    chunks.append(LibraryEvidenceChunk(
                        recordingID: rec.id,
                        title: rec.title,
                        startedAt: rec.startedAt,
                        timestampLabel: "00:00",
                        timestampSeconds: segs.first?.start ?? 0,
                        excerpt: "【纪要摘要】\(snippet)",
                        score: picked.score + 1
                    ))
                    usedChars += snippet.count
                }
            }

            for seg in pickedSegs {
                guard usedChars < maxCharBudget else { break }
                let speaker = seg.speakerName.flatMap { $0.isEmpty ? nil : $0 }
                    ?? (seg.track == .mic ? "我" : "对方")
                let excerpt = "\(speaker): \(seg.text)"
                chunks.append(
                    LibraryEvidenceChunk(
                        recordingID: rec.id,
                        title: rec.title,
                        startedAt: rec.startedAt,
                        timestampLabel: seg.timeLabel,
                        timestampSeconds: seg.start,
                        excerpt: excerpt,
                        score: picked.score
                    )
                )
                usedChars += excerpt.count
            }
        }
        return chunks
    }

    static func formatPromptContext(chunks: [LibraryEvidenceChunk]) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return chunks.map { chunk in
            let sec = Int((chunk.timestampSeconds ?? 0).rounded())
            return "[\(chunk.recordingID) | \(chunk.title) (\(df.string(from: chunk.startedAt))) | \(chunk.timestampLabel) (t=\(sec))] \(chunk.excerpt)"
        }.joined(separator: "\n")
    }
}
