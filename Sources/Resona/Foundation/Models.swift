import Foundation

enum Track: String, Codable, CaseIterable, Sendable {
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

struct SpeakerWindow: Equatable, Sendable {
    let track: Track
    let start: Double
    let end: Double
    let embedding: [Float]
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
    /// Speaker identity fields populated by voiceprint matching / clustering.
    var speakerID: String?
    var speakerName: String?
    var speakerRole: String?
    var speakerLocked: Bool = false
    /// Transient voiceprint embedding extracted during ASR (not encoded to segments.json).
    var tempEmbedding: [Float]? = nil
    var speakerWindows: [SpeakerWindow] = []

    enum CodingKeys: String, CodingKey {
        case id, track, start, end, language, rawText, text, translation, translationError, isPartial
        case speakerID, speakerName, speakerRole, speakerLocked
    }

    init(id: UUID = UUID(), track: Track, start: Double, end: Double,
         language: String, rawText: String, text: String,
         translation: String? = nil, translationError: String? = nil,
         isPartial: Bool = false,
         speakerID: String? = nil, speakerName: String? = nil, speakerRole: String? = nil,
         speakerLocked: Bool = false,
         tempEmbedding: [Float]? = nil,
         speakerWindows: [SpeakerWindow] = []) {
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
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.speakerRole = speakerRole
        self.speakerLocked = speakerLocked
        self.tempEmbedding = tempEmbedding
        self.speakerWindows = speakerWindows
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
        speakerID = try c.decodeIfPresent(String.self, forKey: .speakerID)
        speakerName = try c.decodeIfPresent(String.self, forKey: .speakerName)
        speakerRole = try c.decodeIfPresent(String.self, forKey: .speakerRole)
        speakerLocked = try c.decodeIfPresent(Bool.self, forKey: .speakerLocked) ?? false
        tempEmbedding = nil
    }

    var timeLabel: String {
        let total = Int(start)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// What a recording is for. Meeting and memo share one capture/ASR/storage
/// pipeline; kind only changes which tracks are captured and which
/// post-processing (translation vs. insight) runs.
struct SpeakerProfile: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var role: String
    var relationship: String
    var notes: String
    var centroid: [Float]
    var sampleCount: Int
    var samples: [[Float]]? = nil
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

enum RecordingKind: String, Codable, CaseIterable {
    case meeting
    case memo
    /// Imported audio/video file (blueprint §2.1): a session with no
    /// live capture. Imports used to masquerade as `.meeting`;
    /// records written before this case existed keep their stored
    /// kind — there is no migration.
    case imported
    /// Daily 所见 record: screen text collected while attached
    /// but not recording, one per local day (PerceptionCore
    /// ScreenWatchDailyPolicy). No audio, no segments; the
    /// payload is screen-text.json + the 画面文字 minutes
    /// section. Library-visible and deletable like a recording.
    case screenWatch

    /// Kinds that run the live capture pipeline. `.imported` and
    /// `.screenWatch` never start a capture session.
    var isLiveCaptureKind: Bool {
        self == .meeting || self == .memo
    }

    func displayName(_ l: L10n) -> String {
        switch self {
        case .meeting: return l.t("library.meeting")
        case .memo: return l.t("library.memo")
        case .imported: return l.t("library.imported")
        case .screenWatch: return l.t("library.screenWatch")
        }
    }

    var systemImage: String {
        switch self {
        case .meeting: return "person.2.wave.2.fill"
        case .memo: return "waveform.badge.mic"
        case .imported: return "tray.and.arrow.down.fill"
        case .screenWatch: return "eye.fill"
        }
    }
}

extension VideoKeyframeNote {
    var timeLabel: String {
        let total = max(0, Int(offsetSeconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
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
    /// Per-recording Smart Minutes output language override (e.g. "auto", "zh-Hans", "en").
    var summaryLanguage: String?
    /// Per-recording Smart Minutes template ID override (e.g. "weekly", "custom:...").
    var minutesTemplate: String?
    /// Window the pet was attached to for this recording
    /// (blueprint §2.9). Optional: records written before the
    /// perception prototype decode as nil, and older builds ignore
    /// the unknown field.
    var sourceContext: AttachedWindowContext?

    init(id: String, kind: RecordingKind, title: String,
         startedAt: Date, endedAt: Date?, directoryName: String,
         summary: String? = nil,
         summaryLanguage: String? = nil,
         minutesTemplate: String? = nil,
         sourceContext: AttachedWindowContext? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.directoryName = directoryName
        self.summary = summary
        self.summaryLanguage = summaryLanguage
        self.minutesTemplate = minutesTemplate
        self.sourceContext = sourceContext
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        // Unknown/future kind values fall back to .meeting instead of
        // failing the whole record decode (blueprint §6 compat).
        let kindRaw = try container.decodeIfPresent(String.self, forKey: .kind)
        kind = kindRaw.flatMap(RecordingKind.init(rawValue:)) ?? .meeting
        title = try container.decode(String.self, forKey: .title)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Date.self, forKey: .endedAt)
        directoryName = try container.decode(String.self, forKey: .directoryName)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        summaryLanguage = try container.decodeIfPresent(String.self, forKey: .summaryLanguage)
        minutesTemplate = try container.decodeIfPresent(String.self, forKey: .minutesTemplate)
        sourceContext = try container.decodeIfPresent(
            AttachedWindowContext.self, forKey: .sourceContext)
    }
}

/// Archived snapshot of Smart Minutes prior to a regeneration or manual edit.
struct MinutesRevision: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var markdown: String
    var createdAt: Date = Date()
    var templateID: String?
    var language: String?
    var note: String?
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

/// Library list filter (全部 / 会议 / 速记 / 导入).
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case meeting
    case memo
    case imported
    case screenWatch

    var id: String { rawValue }

    func displayName(_ l: L10n) -> String {
        switch self {
        case .all: return l.t("library.all")
        case .meeting: return l.t("library.meeting")
        case .memo: return l.t("library.memo")
        case .imported: return l.t("library.imported")
        case .screenWatch: return l.t("library.screenWatch")
        }
    }

    func matches(_ kind: RecordingKind) -> Bool {
        switch self {
        case .all: return true
        case .meeting: return kind == .meeting
        case .memo: return kind == .memo
        case .imported: return kind == .imported
        case .screenWatch: return kind == .screenWatch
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
