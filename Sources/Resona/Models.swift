import Foundation

enum Track: String, Codable, CaseIterable {
    case system
    case mic

    var frameID: UInt8 {
        switch self {
        case .system: return 0
        case .mic: return 1
        }
    }

    func displayName(_ l: L10n) -> String {
        l.t(self == .system ? "track.system" : "track.mic")
    }
}

struct Segment: Identifiable, Codable, Equatable {
    var id = UUID()
    var track: Track
    var start: Double
    var end: Double
    var language: String
    var rawText: String
    var text: String
    var translation: String?
    var translationError: String?
    /// Streaming preview of the in-progress utterance. Never persisted;
    /// replaced in place as decoding progresses, then by the final segment.
    var isPartial: Bool = false

    init(id: UUID = UUID(), track: Track, start: Double, end: Double,
         language: String, rawText: String, text: String,
         translation: String? = nil, translationError: String? = nil,
         isPartial: Bool = false) {
        self.id = id
        self.track = track
        self.start = start
        self.end = end
        self.language = language
        self.rawText = rawText
        self.text = text
        self.translation = translation
        self.translationError = translationError
        self.isPartial = isPartial
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        track = try c.decode(Track.self, forKey: .track)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? ""
        rawText = try c.decodeIfPresent(String.self, forKey: .rawText) ?? ""
        text = try c.decode(String.self, forKey: .text)
        translation = try c.decodeIfPresent(String.self, forKey: .translation)
        translationError = try c.decodeIfPresent(String.self, forKey: .translationError)
        isPartial = try c.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
    }

    var timeLabel: String {
        let total = Int(start)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// What a recording is for. Meeting and memo share one capture/ASR/storage
/// pipeline; kind only changes which tracks are captured and which
/// post-processing (translation vs. insight) runs.
enum RecordingKind: String, Codable, CaseIterable {
    case meeting
    case memo

    func displayName(_ l: L10n) -> String {
        l.t(self == .meeting ? "library.meeting" : "library.memo")
    }

    var systemImage: String {
        switch self {
        case .meeting: return "person.2.wave.2.fill"
        case .memo: return "waveform.badge.mic"
        }
    }
}

/// One captured session (meeting or voice memo). Persisted as
/// recording.json inside its folder; legacy meeting.json files written by
/// v0.3 decode into this type with kind defaulting to .meeting.
struct Recording: Identifiable, Codable {
    var id: String
    var kind: RecordingKind
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var directoryName: String
    var isFavorite: Bool = false
    var summary: String?

    init(id: String, kind: RecordingKind, title: String,
         startedAt: Date, endedAt: Date?, directoryName: String,
         summary: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.directoryName = directoryName
        self.summary = summary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(RecordingKind.self, forKey: .kind) ?? .meeting
        title = try container.decode(String.self, forKey: .title)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        directoryName = try container.decode(String.self, forKey: .directoryName)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
    }
}

/// One persisted Q&A turn over a recording's transcript.
struct QAEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var question: String
    var answer: String
    var createdAt: Date
    var model: String
}

/// Feishu-style structured Smart Minutes ("智能纪要") for one recording.
struct MinutesTopic: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var timeRange: String
    var summary: String
    var bullets: [String]
}

struct Minutes: Codable, Equatable {
    var overview: String
    var topics: [MinutesTopic]
    var decisions: [String]
    var todos: [String]
    var generatedAt: Date
    var model: String
}

/// Structured output of the insight layer for one recording: what sprouts
/// from the raw transcript once an LLM has read it.
struct Insight: Codable, Equatable {
    var title: String?
    var summary: String
    var todos: [String]
    var tags: [String]
    var ideas: [String]
    var generatedAt: Date
    var model: String
}

/// Library list filter (全部 / 会议 / 速记).
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case meeting
    case memo

    var id: String { rawValue }

    func displayName(_ l: L10n) -> String {
        switch self {
        case .all: return l.t("library.all")
        case .meeting: return l.t("library.meeting")
        case .memo: return l.t("library.memo")
        }
    }

    func matches(_ kind: RecordingKind) -> Bool {
        switch self {
        case .all: return true
        case .meeting: return kind == .meeting
        case .memo: return kind == .memo
        }
    }
}

enum SessionState: Equatable {
    case idle
    case starting
    case recording
    case paused
    case stopping
    case error(String)

    func label(_ l: L10n) -> String {
        switch self {
        case .idle: return l.t("session.idle")
        case .starting: return l.t("session.starting")
        case .recording: return l.t("session.recording")
        case .paused: return l.t("session.paused")
        case .stopping: return l.t("session.stopping")
        case .error(let message): return l.tf("session.error", message)
        }
    }
}
