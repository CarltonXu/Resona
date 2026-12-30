import Foundation

struct ReplayEnrollment {
    private struct Turn {
        let speaker: String
        let start: Double
        var end: Double
    }

    private struct Outcomes: Encodable {
        var registeredCorrect = 0
        var registeredMisidentified = 0
        var registeredRejected = 0
        var unregisteredAccepted = 0
        var unregisteredRejected = 0

        mutating func record(expected: String, registered: Bool, matched: String?) {
            if registered {
                if matched == expected {
                    registeredCorrect += 1
                } else if matched == nil {
                    registeredRejected += 1
                } else {
                    registeredMisidentified += 1
                }
            } else if matched == nil {
                unregisteredRejected += 1
            } else {
                unregisteredAccepted += 1
            }
        }
    }

    private struct Report: Encodable {
        let enrollmentSeconds: Double
        let registeredSpeakers: Int
        let enrollmentSamples: Int
        let registeredEvaluationWindows: Int
        let unregisteredEvaluationWindows: Int
        let baseline: Outcomes
        let candidate: Outcomes
    }

    private struct InvalidEnrollment: LocalizedError {
        let message: String
        var errorDescription: String? { "enrollment: \(message)" }
    }

    private let split: Double
    private let turns: [Turn]

    init?(environment: [String: String]) throws {
        guard let path = environment["RESONA_ENROLLMENT_RTTM"] else { return nil }
        guard !path.isEmpty else { throw InvalidEnrollment(message: "RESONA_ENROLLMENT_RTTM is empty") }
        guard let seconds = Double(environment["RESONA_ENROLLMENT_SECONDS"] ?? "120"),
              seconds.isFinite, seconds > 0 else {
            throw InvalidEnrollment(message: "RESONA_ENROLLMENT_SECONDS must be a finite positive number")
        }
        split = seconds
        let rttm = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
        turns = try Self.parseTurns(rttm)
    }

    private static func parseTurns(_ rttm: String) throws -> [Turn] {
        let locale = Locale(identifier: "en_US_POSIX")
        var recording: Substring?
        var bySpeaker: [String: [Turn]] = [:]
        for (index, line) in rttm.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.first == "SPEAKER" else { continue }
            guard fields.count >= 8,
                  let start = Double(fields[3]), start.isFinite, start >= 0,
                  let duration = Double(fields[4]), duration.isFinite, duration > 0,
                  let decimalStart = Decimal(string: String(fields[3]), locale: locale),
                  let decimalDuration = Decimal(string: String(fields[4]), locale: locale) else {
                throw InvalidEnrollment(message: "invalid SPEAKER row at RTTM line \(index + 1)")
            }
            guard let end = Double((decimalStart + decimalDuration).description), end.isFinite, end > start else {
                throw InvalidEnrollment(message: "invalid SPEAKER interval at RTTM line \(index + 1)")
            }
            guard recording == nil || recording == fields[1] else {
                throw InvalidEnrollment(message: "RTTM must describe a single recording")
            }
            recording = fields[1]
            let speaker = String(fields[7])
            bySpeaker[speaker, default: []].append(Turn(speaker: speaker, start: start, end: end))
        }
        guard !bySpeaker.isEmpty else {
            throw InvalidEnrollment(message: "RTTM contains no SPEAKER rows")
        }
        return bySpeaker.values.flatMap { speakerTurns -> [Turn] in
            var merged: [Turn] = []
            for turn in speakerTurns.sorted(by: { $0.start < $1.start }) {
                if let last = merged.last, turn.start <= last.end {
                    merged[merged.count - 1].end = max(last.end, turn.end)
                } else {
                    merged.append(turn)
                }
            }
            return merged
        }.sorted { $0.start < $1.start }
    }

    private func label(_ window: SpeakerWindow, overlapping turns: [Turn]) -> String? {
        var speaker: String?
        var covered = 0.0
        for turn in turns {
            let overlap = min(turn.end, window.end) - max(turn.start, window.start)
            guard overlap > 0 else { continue }
            if let speaker, speaker != turn.speaker { return nil }
            speaker = turn.speaker
            covered += overlap
        }
        let roundingTolerance = 4 * max(window.start.ulp, window.end.ulp)
        return covered + roundingTolerance >= 0.70 * (window.end - window.start) ? speaker : nil
    }

    func writeReport(windows: [SpeakerWindow], to url: URL) throws {
        var enrollment: [String: [SpeakerWindow]] = [:]
        var evaluation: [(speaker: String, window: SpeakerWindow)] = []
        var nextTurn = 0
        var active: [Turn] = []
        for window in windows.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            guard window.end <= split || window.start >= split else { continue }
            while nextTurn < turns.count, turns[nextTurn].start < window.end {
                active.append(turns[nextTurn])
                nextTurn += 1
            }
            active.removeAll { $0.end <= window.start }
            guard let speaker = label(window, overlapping: active) else { continue }
            if window.end <= split {
                let samples = enrollment[speaker] ?? []
                guard samples.count < 8,
                      samples.last.map({ $0.end <= window.start && $0.embedding.count == window.embedding.count }) ?? true,
                      !VoiceprintVector.l2Normalize(window.embedding).isEmpty else { continue }
                enrollment[speaker, default: []].append(window)
            } else {
                evaluation.append((speaker, window))
            }
        }

        var baseline: [SpeakerProfile] = []
        var candidate: [SpeakerProfile] = []
        for speaker in enrollment.keys.sorted() {
            guard let windows = enrollment[speaker], windows.count >= 2 else { continue }
            let vectors = windows.map(\.embedding)
            let centroid = VoiceprintVector.mergeCentroid(existing: [], existingCount: 0, newSamples: vectors)
            guard !centroid.isEmpty else { continue }
            var profile = SpeakerProfile(
                id: speaker, name: "", role: "", relationship: "", notes: "",
                centroid: centroid, sampleCount: vectors.count
            )
            baseline.append(profile)
            profile.samples = VoiceprintPolicy.representativeSamples(existing: nil, incoming: vectors)
            candidate.append(profile)
        }
        guard !baseline.isEmpty else {
            throw InvalidEnrollment(message: "no valid enrollment: no speaker has two usable non-overlapping samples")
        }
        guard !evaluation.isEmpty else {
            throw InvalidEnrollment(message: "no valid evaluation windows at or after the split")
        }

        let registered = Set(baseline.map(\.id))
        var registeredEvaluationWindows = 0
        var baselineOutcomes = Outcomes()
        var candidateOutcomes = Outcomes()
        for (speaker, window) in evaluation {
            let isRegistered = registered.contains(speaker)
            if isRegistered { registeredEvaluationWindows += 1 }
            let baselineMatch = VoiceprintPolicy.matchProfile(embedding: window.embedding, profiles: baseline)
            let candidateMatch = VoiceprintPolicy.matchProfile(embedding: window.embedding, profiles: candidate)
            baselineOutcomes.record(expected: speaker, registered: isRegistered, matched: baselineMatch?.profile.id)
            candidateOutcomes.record(expected: speaker, registered: isRegistered, matched: candidateMatch?.profile.id)
        }
        let report = Report(
            enrollmentSeconds: split,
            registeredSpeakers: baseline.count,
            enrollmentSamples: baseline.reduce(0) { $0 + $1.sampleCount },
            registeredEvaluationWindows: registeredEvaluationWindows,
            unregisteredEvaluationWindows: evaluation.count - registeredEvaluationWindows,
            baseline: baselineOutcomes,
            candidate: candidateOutcomes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: url, options: .atomic)
    }
}
