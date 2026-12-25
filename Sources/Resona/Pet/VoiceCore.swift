import Foundation

// Pet voice domain — pure logic (Foundation only, core-tested).
//
// Domain boundary (Carlton 2026-12-25 architecture note): the
// pet's name, wake phrase, fast-command routing, transcript
// wake-word stripping, listening state machine and speech
// policy live here as pure decisions. Platform pieces sit
// behind them: WakeWordService (sherpa-onnx KWS + pinyin),
// SpeechOutput (AVSpeechSynthesizer), PetVoiceStore (state
// owner + microphone + orchestration). Existing surfaces
// (OctopusPet / AppState / Views) only wire into the store;
// no voice logic accumulates there.
//
// Dependency direction: VoiceCore <- services/store <- wiring.
// This file references no other domain.

/// Tuning constants for wake listening. The doubled name
/// ("小鸣小鸣", four syllables) is itself the main false-trigger
/// guard; score/threshold stay conservative on top of it, and
/// a cooldown after every interaction swallows echoes of the
/// pet's own spoken reply.
enum WakeTuning {
    /// Carlton real-device 2026-12-25: normal speaking volume
    /// never woke the pet at score 2.0 / threshold 0.25 — the
    /// four-syllable doubled phrase must clear the threshold
    /// on every syllable, so the shipped pair was far more
    /// conservative than sherpa's single-keyword examples.
    /// Score up (stronger keyword boosting) + threshold down;
    /// the doubled name + cooldown remain the false-trigger
    /// guard, and WakeGainPolicy lifts quiet mics first.
    /// Carlton follow-up same day: it does wake, accuracy is
    /// the issue — so threshold settles at 0.15 (not the
    /// loosest 0.12) and recall is bought with preprocessing
    /// instead (smoothed gain, DC removal, VAD gate with
    /// pre-roll so the first syllable is never clipped),
    /// which lifts true hits without loosening the gate
    /// against everyday speech.
    static let keywordsScore: Float = 3.0
    static let keywordsThreshold: Float = 0.15
    /// Seconds wake triggers are ignored after an interaction.
    static let cooldownSeconds: TimeInterval = 3
    /// Seconds the pet listens for a command after waking /
    /// after a click-voice gesture before giving up quietly.
    static let commandTimeoutSeconds: TimeInterval = 7
    /// Generous per-turn listening timeout while in continuous voice mode.
    static let continuousTimeoutSeconds: TimeInterval = 18
}

/// Adaptive gain for the wake path only. Built-in mics at
/// arm's length deliver RMS ~0.01–0.03 for normal speech;
/// the KWS model was trained on close-mic levels, so quiet
/// frames are lifted toward a target RMS before spotting.
/// Silence is not boosted (gain 1 below the noise floor, so
/// room noise is not amplified into false triggers) and the
/// gain is capped so a loud shout cannot clip into mush.
enum WakeGainPolicy {
    static let targetRMS: Double = 0.08
    static let noiseFloorRMS: Double = 0.004
    static let maxGain: Double = 8

    static func gain(rms: Double) -> Double {
        guard rms >= noiseFloorRMS else { return 1 }
        return min(maxGain, max(1, targetRMS / rms))
    }

    /// Scale PCM16 samples by `gain`, hard-clamped to Int16.
    static func scaled(_ samples: [Int16], gain: Double)
        -> [Int16] {
        guard gain != 1 else { return samples }
        return samples.map {
            Int16(clamping: Int((Double($0) * gain).rounded()))
        }
    }
}

/// Voice-activity gate for the wake path: silence frames are
/// not fed to the spotter (less stream drift, fewer chances
/// for room noise to assemble a false keyword), but a
/// pre-roll of recent frames is flushed on onset so the
/// first syllable's attack is never clipped, and a hangover
/// keeps the tail of the phrase flowing after level drops.
struct WakeVADGate: Equatable {
    static let onsetRMS: Double = 0.006
    static let hangoverSeconds: TimeInterval = 0.6
    static let preRollSeconds: TimeInterval = 0.35
    private(set) var lastVoiceAt: TimeInterval = -.infinity

    /// True when this frame should reach the spotter.
    mutating func shouldFeed(rms: Double, now: TimeInterval)
        -> Bool {
        if rms >= Self.onsetRMS {
            lastVoiceAt = now
            return true
        }
        return now - lastVoiceAt <= Self.hangoverSeconds
    }

    var isOpen: Bool { lastVoiceAt > -.infinity }
}

/// Smoothed AGC: per-frame gain jumps pump and distort the
/// very syllables the spotter must match. Attack fast
/// (quiet onset lifted at once), release slow.
struct WakeGainSmoother: Equatable {
    private(set) var current: Double = 1
    mutating func next(rms: Double) -> Double {
        let target = WakeGainPolicy.gain(rms: rms)
        let alpha = target > current ? 0.7 : 0.15
        current += (target - current) * alpha
        return current
    }
}

/// One spotted wake hit, for the settings diagnosis row.
/// The sherpa C API exposes no trigger score, so tokens +
/// phrase duration + peak mic level are the honest proxies:
/// a hit whose tokens are exactly the doubled name over
/// ~0.8–1.5 s at a healthy level is a clean hit; stretched
/// durations or odd tokens point at threshold/preprocessing.
struct WakeHit: Equatable {
    var tokens: String
    var durationSeconds: Double
    var peakLevel: Double
    var at: Date
}

// MARK: - Name

enum PetNamePolicy {
    /// Default name. The English UI shows "Xiaoming" (the
    /// pinyin of 小鸣) so the spoken wake phrase is the same
    /// in both languages; renaming replaces both the display
    /// name and the wake phrase.
    static let defaultNameChinese = "小鸣"
    static let defaultNameEnglish = "Xiaoming"
    static let maxNameLength = 8

    static func defaultName(isChinese: Bool) -> String {
        isChinese ? defaultNameChinese : defaultNameEnglish
    }

    /// Trim, collapse inner whitespace, cap length. Empty
    /// input falls back to the default so the pet always has
    /// a name (and a wake phrase).
    static func normalized(_ raw: String, isChinese: Bool) -> String {
        let collapsed = raw
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else {
            return defaultName(isChinese: isChinese)
        }
        return String(collapsed.prefix(maxNameLength))
    }

    /// A wakeable name needs at least two significant
    /// characters: a single syllable doubled is too close to
    /// everyday speech to spot reliably.
    static func isWakeable(_ name: String) -> Bool {
        significant(name).count >= 2
    }

    /// The spoken wake phrase: the name said twice.
    static func wakePhrase(name: String) -> String {
        let base = significant(name)
        return base + base
    }

    /// Name with spaces/punctuation removed — the form ASR
    /// transcripts and keyword surfaces are compared in.
    static func significant(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !$0.isPunctuation }
    }
}

// MARK: - Keyword construction (pinyin tokens)

/// Builds sherpa-onnx keyword lines from pinyin syllables.
/// The wenetspeech KWS model tokenizes each syllable as
/// initial + final ("xiǎo" -> "x iǎo", "míng" -> "m íng");
/// vowel-initial syllables stay whole ("ài", "ér"). The
/// syllables themselves come from the platform transliterator
/// in WakeWordService; the split + line format is pure.
enum PinyinKeyword {
    private static let initials = [
        "zh", "ch", "sh", "b", "p", "m", "f", "d", "t", "n",
        "l", "g", "k", "h", "j", "q", "x", "r", "z", "c",
        "s", "y", "w",
    ]

    static func tokens(forSyllable syllable: String) -> [String] {
        let s = syllable.lowercased()
            .trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return [] }
        for initial in initials where s.hasPrefix(initial) {
            let rest = String(s.dropFirst(initial.count))
            if !rest.isEmpty { return [initial, rest] }
            return [s]
        }
        return [s]
    }

    /// One keyword line: space-separated tokens, then
    /// "@surface". Returns nil when any syllable is empty.
    static func keywordLine(syllables: [String],
                            surface: String) -> String? {
        let parts = syllables.flatMap { tokens(forSyllable: $0) }
        guard parts.count >= 2 else { return nil }
        return parts.joined(separator: " ") + " @" + surface
    }

    /// Latin names spot as spelled letters (the model carries
    /// A–Z tokens): "Reso" -> "R E S O @RESO". Only pure
    /// ASCII-letter names qualify.
    static func latinKeywordLine(name: String) -> String? {
        let letters = PetNamePolicy.significant(name)
        guard letters.count >= 2,
              letters.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return nil }
        let upper = letters.uppercased()
        let doubled = upper + upper
        return doubled.map(String.init).joined(separator: " ")
            + " @" + doubled
    }
}

// MARK: - Wake-word stripping (transcript hygiene)

/// Removes the wake phrase (and, when the whole utterance is
/// a routed fast command, the command itself) from mic
/// transcript segments while recording, so "小鸣小鸣，结束录制"
/// never pollutes the minutes. Comparison ignores spaces and
/// punctuation; the remainder keeps its original wording.
enum WakeStripper {
    /// Common ASR homophones for the default name's second
    /// character, so "小明小明" is stripped too. Deliberately
    /// tiny — only the shipped default gets variants.
    private static let homophones: [Character: [Character]] = [
        "鸣": ["明", "名"],
    ]

    static func phrases(forName name: String) -> [String] {
        let base = PetNamePolicy.significant(name)
        var out = [base + base]
        for (index, char) in base.enumerated() {
            for alt in homophones[char] ?? [] {
                var variant = Array(base)
                variant[index] = alt
                let v = String(variant)
                out.append(v + v)
            }
        }
        return out
    }

    /// Strip a leading wake phrase from `text`. Returns nil
    /// when nothing but the wake phrase (or a dropped command
    /// utterance) remains — the segment should be discarded.
    /// `dropPhrases` are full utterances (recent routed fast
    /// commands) that must not reach the transcript at all,
    /// with or without the wake phrase in front.
    static func strip(_ text: String, wakePhrases: [String],
                      dropPhrases: [String] = []) -> String? {
        let significantText = PetNamePolicy.significant(text)
        guard !significantText.isEmpty else { return nil }
        for drop in dropPhrases {
            let d = PetNamePolicy.significant(drop)
            guard !d.isEmpty else { continue }
            if significantText == d { return nil }
            for wake in wakePhrases
            where significantText
                == PetNamePolicy.significant(wake) + d {
                return nil
            }
        }
        var remainder = text
        // Repeatedly peel a leading wake phrase ("小鸣小鸣小鸣小鸣"
        // said in excitement) until none matches.
        while let peeled = peelLeading(remainder,
                                       phrases: wakePhrases) {
            remainder = peeled
            if PetNamePolicy.significant(remainder).isEmpty {
                return nil
            }
        }
        let trimmed = remainder.trimmingCharacters(
            in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// If `text` starts (ignoring spaces/punctuation) with one
    /// of `phrases`, return the original text minus that
    /// prefix and any following punctuation/space.
    private static func peelLeading(_ text: String,
                                    phrases: [String]) -> String? {
        let sorted = phrases
            .map { PetNamePolicy.significant($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        let chars = Array(text)
        // Indices of significant characters, in order.
        let significantIndices = chars.indices.filter {
            !chars[$0].isWhitespace && !chars[$0].isPunctuation
        }
        let significant = significantIndices.map { chars[$0] }
        for phrase in sorted {
            let p = Array(phrase)
            guard significant.count >= p.count,
                  Array(significant.prefix(p.count)) == p
            else { continue }
            let cut = significantIndices[p.count - 1] + 1
            var rest = Array(chars[cut...])
            while let first = rest.first,
                  first.isWhitespace || first.isPunctuation {
                rest.removeFirst()
            }
            return String(rest)
        }
        return nil
    }
}

// MARK: - Fast commands

/// Locally executed voice commands (layer 1). Anything that
/// is not one of these is an open question for the existing
/// Copilot / 问问它 path (layer 2, suggestion only).
enum PetCommand: String, Equatable, CaseIterable {
    case startMeeting
    case stopRecording
    case startMemo
    case pauseRecording
    case resumeRecording
    case goPlay
    case comeBack
    case hidePet
    case showPet
    case detach
    case attachHint
    case pauseWatching
    case resumeWatching
    case lookOnce
    case openMain
    case viewScreenRecord
    case askPet
    case stopSpeaking
    case endContinuousVoice
    case disableWake
    case enableWake
}

struct CommandRoute: Equatable {
    var command: PetCommand?
    /// The utterance with the wake phrase removed — the
    /// question text when `command` is nil.
    var question: String
}

/// Rule matcher for fast commands, Chinese first (Carlton's
/// language) with English equivalents. A command only fires
/// when the utterance is short and command-shaped: a long
/// question that merely mentions "结束录制" stays a question.
enum CommandRouter {
    /// (command, phrases) in priority order: specific phrases
    /// before the generic ones they contain （暂停看画面 before
    /// 暂停， 别说了 before 停止）.
    private static let table: [(PetCommand, [String])] = [
        (.stopSpeaking, ["别说了", "不要说了", "安静一下",
                         "stop talking", "be quiet"]),
        (.endContinuousVoice, ["结束对话", "退出对话", "结束聊天",
                               "不用聊了", "stop chatting",
                               "end conversation"]),
        (.disableWake, ["关掉唤醒", "关闭唤醒", "别听了",
                        "不要听了", "turn off wake"]),
        (.enableWake, ["打开唤醒", "开启唤醒", "turn on wake"]),
        (.pauseWatching, ["暂停看画面", "别看了", "不要看了",
                          "暂停观看", "stop watching"]),
        (.resumeWatching, ["继续看画面", "恢复看画面",
                           "继续观看", "resume watching"]),
        (.viewScreenRecord, ["查看所见", "所见记录", "看所见",
                             "screen record"]),
        (.lookOnce, ["看一眼", "看一下画面", "刷新画面",
                     "look once"]),
        (.detach, ["摘下来", "摘下", "取下来", "解除吸附",
                   "detach"]),
        (.attachHint, ["吸附", "贴上去", "attach"]),
        (.stopRecording, ["结束录制", "停止录制", "结束录音",
                          "停止录音", "别录了", "结束会议",
                          "stop recording"]),
        (.startMemo, ["开始速记", "速记一下", "记一下",
                      "start memo"]),
        (.startMeeting, ["开始录制", "开始录音", "开始会议",
                         "录制会议", "start recording",
                         "start meeting"]),
        (.pauseRecording, ["暂停录制", "暂停录音", "暂停",
                           "pause recording", "pause"]),
        (.resumeRecording, ["继续录制", "继续录音", "恢复录制",
                            "继续", "resume recording",
                            "resume"]),
        (.goPlay, ["去玩吧", "去玩", "自己玩", "go play"]),
        (.comeBack, ["回来吧", "回来", "别玩了", "come back"]),
        (.hidePet, ["躲起来", "藏起来", "消失", "hide"]),
        (.showPet, ["出来吧", "出来", "现身", "show yourself"]),
        (.openMain, ["打开主窗口", "打开主界面", "打开resona",
                     "open main window", "open resona"]),
        (.askPet, ["问问你", "我有个问题", "ask you"]),
    ]

    private static let politePrefixes = [
        "请帮我", "麻烦你", "帮我", "请你", "请", "你能不能",
        "能不能", "可以", "please",
    ]

    /// Lowercase, drop spaces and punctuation — the comparison
    /// form for both utterances and table phrases.
    static func normalized(_ text: String) -> String {
        PetNamePolicy.significant(text).lowercased()
    }

    static func route(_ raw: String, petName: String) -> CommandRoute {
        let question = WakeStripper.strip(
            raw, wakePhrases: WakeStripper.phrases(forName: petName)
                + [PetNamePolicy.significant(petName)]) ?? ""
        var body = normalized(question)
        for prefix in politePrefixes {
            let p = normalized(prefix)
            if body.hasPrefix(p) {
                body = String(body.dropFirst(p.count))
                break
            }
        }
        guard !body.isEmpty else {
            return CommandRoute(command: nil, question: question)
        }
        for (command, phrases) in table {
            for phrase in phrases {
                let p = normalized(phrase)
                // Exact, or contained in a short utterance
                // (allows "…吧" / "…一下" tails) — never in a
                // long question that mentions the phrase.
                if body == p
                    || (body.contains(p) && body.count <= p.count + 4) {
                    return CommandRoute(command: command,
                                        question: question)
                }
            }
        }
        return CommandRoute(command: nil, question: question)
    }
}

// MARK: - Listening state machine

/// Wake/command listening lifecycle. Pure transitions with an
/// injected clock; PetVoiceStore executes the side effects
/// (microphone, ASR, bubble, TTS) each transition implies.
///
/// off --enable--> wakeListening --wake/click--> commandListening
/// commandListening --routed/timeout/cancel--> cooldown --> wake
struct VoiceInteractionMachine: Equatable {
    enum State: Equatable {
        case off
        case wakeListening
        case commandListening(deadline: TimeInterval)
        case cooldown(until: TimeInterval)
    }

    private(set) var state: State = .off

    var isCommandListening: Bool {
        if case .commandListening = state { return true }
        return false
    }

    mutating func enable() {
        if state == .off { state = .wakeListening }
    }

    mutating func disable() {
        state = .off
    }

    /// Wake phrase spotted. Only counts from wakeListening —
    /// during command listening or cooldown it is ignored
    /// (echo of the pet's own reply, repeated shouting).
    mutating func wakeDetected(now: TimeInterval) -> Bool {
        guard state == .wakeListening else { return false }
        state = .commandListening(
            deadline: now + WakeTuning.commandTimeoutSeconds)
        return true
    }

    /// Click-voice / menu / chat mic: same command window,
    /// reachable even when wake listening is off.
    mutating func beginCommand(
        now: TimeInterval,
        timeout: TimeInterval = WakeTuning.commandTimeoutSeconds
    ) -> Bool {
        guard !isCommandListening else { return false }
        state = .commandListening(deadline: now + timeout)
        return true
    }

    /// Push the deadline forward while the user is actively speaking partials,
    /// so longer multi-clause turns aren't clipped mid-sentence.
    mutating func extendCommand(
        now: TimeInterval,
        minRemaining: TimeInterval = 5.0
    ) {
        guard case .commandListening(let deadline) = state else { return }
        let target = now + minRemaining
        if deadline < target {
            state = .commandListening(deadline: target)
        }
    }

    /// Command routed, timed out, or cancelled: cool down
    /// before the wake phrase can trigger again. With wake
    /// listening disabled the machine parks in cooldown and
    /// tick() returns it to off.
    mutating func finishCommand(now: TimeInterval,
                                wakeEnabled: Bool) {
        guard isCommandListening else { return }
        state = wakeEnabled
            ? .cooldown(until: now + WakeTuning.cooldownSeconds)
            : .off
    }

    /// Advance time-based transitions. Returns true when the
    /// command window just timed out (caller closes the mic
    /// command capture and tells the user quietly).
    @discardableResult
    mutating func tick(now: TimeInterval,
                       wakeEnabled: Bool) -> Bool {
        switch state {
        case .commandListening(let deadline) where now >= deadline:
            finishCommand(now: now, wakeEnabled: wakeEnabled)
            return true
        case .cooldown(let until) where now >= until:
            state = wakeEnabled ? .wakeListening : .off
        default:
            break
        }
        return false
    }
}

// MARK: - Speech output policy

enum SpeechPolicy {
    /// Never speak into a live recording by default: the TTS
    /// voice would land in the transcript (echo) and in the
    /// room. Bubble text still shows. Finalizing counts as
    /// recording — the tail is still being captured.
    static func shouldSpeak(enabled: Bool, isRecording: Bool,
                            isFinalizing: Bool) -> Bool {
        enabled && !isRecording && !isFinalizing
    }

    /// Text fit to read aloud: markdown stripped, capped at a
    /// sentence boundary so a long Copilot answer speaks its
    /// gist and the bubble/chat carries the rest.
    static func spokenText(_ text: String,
                           maxChars: Int = 140) -> String {
        spokenReplyText(text, maxChars: maxChars)
    }

    /// Strips Markdown syntax (bold, headings, code spans, blockquotes, links,
    /// bullet prefixes) and caps cleanly at a sentence boundary. Pet chat /
    /// voice answers use `maxChars = 900` by default so long replies aren't chopped
    /// off mid-thought after ~15 seconds.
    static func spokenReplyText(_ text: String,
                                maxChars: Int = 900) -> String {
        var cleaned = text
        if let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#) {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "$1")
        }
        for marker in ["**", "__", "`", "#", "> ", "- ", "* "] {
            cleaned = cleaned.replacingOccurrences(
                of: marker, with: "")
        }
        cleaned = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxChars else { return cleaned }
        let head = String(cleaned.prefix(maxChars))
        if let cut = head.lastIndex(where: {
            "。！？.!?；;".contains($0)
        }) {
            return String(head[...cut])
        }
        return head + "…"
    }
}

// MARK: - Tako-parity adaptive VoiceMeter & Listening transcript clipper

/// Adaptive room-noise floor & rolling peak meter (ported from JoeSangAI/Tako `VoiceMeter`).
/// Computes normalized `[0, 1]` intensity for the 5-bar waveform and detects active voice.
struct PetVoiceMeter: Equatable {
    private var floor: Double?
    private var peak: Double = -200

    mutating func reset() {
        floor = nil
        peak = -200
    }

    mutating func hear(rms: Double) -> (level: Double, voice: Bool) {
        let db = 20.0 * log10(max(rms, 1e-6))
        floor = min(db, (floor ?? db) + 0.05)
        peak = max(db, peak - 0.10)
        let low = floor ?? db
        let span = max(14.0, peak - low)
        let level = min(1.0, max(0.0, (db - low - 3.0) / (span - 3.0)))
        return (level, db > low + 8.0)
    }
}

/// Tail-keeping line clipper for live command transcript inside the fixed listening bubble.
enum PetVoiceTranscriptClipper {
    /// Keep the trailing portion when long utterances exceed `maxChars` so the user
    /// always sees what they are currently speaking instead of stale opening words.
    static func tailDisplay(_ text: String, maxChars: Int = 110) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > maxChars else { return clean }
        return "…" + String(clean.suffix(max(1, maxChars - 1)))
    }
}

// MARK: - TTS provider policy

/// Spoken-reply provider choice:
/// - `system`: AVSpeechSynthesizer (offline default)
/// - `mimo`: Xiaomi MiMo TTS (`POST /chat/completions` + `audio` payload)
/// - `openai`: OpenAI `/audio/speech` and compatible services (SiliconFlow, Kokoro, Edge-TTS bridge)
/// - `elevenlabs`: ElevenLabs `POST /text-to-speech/{voice_id}`
/// - `qwen`: Alibaba DashScope Qwen-TTS / CosyVoice compatible endpoint
/// - `minimax`: MiniMax T2A v2
/// - `sherpa`: local sherpa-onnx VITS model folder (offline)
enum TTSProvider: String, Equatable, CaseIterable {
    case system
    case mimo
    case openai
    case elevenlabs
    case qwen
    case minimax
    case sherpa

    static func from(_ raw: String) -> TTSProvider {
        TTSProvider(rawValue: raw) ?? .system
    }

    var isRemote: Bool {
        switch self {
        case .mimo, .openai, .elevenlabs, .qwen, .minimax: return true
        case .system, .sherpa: return false
        }
    }

    var supportsLLMReuse: Bool {
        self == .openai
    }

    var defaultBaseURL: String {
        switch self {
        case .mimo: return "https://api.xiaomimimo.com/v1"
        case .openai: return "https://api.openai.com/v1"
        case .elevenlabs: return "https://api.elevenlabs.io/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/api/v1"
        case .minimax: return "https://api.minimaxi.com/v1"
        case .system, .sherpa: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .mimo: return "mimo-v2.5-tts"
        case .openai: return "tts-1"
        case .elevenlabs: return "eleven_multilingual_v2"
        case .qwen: return "qwen-tts"
        case .minimax: return "speech-02-hd"
        case .system, .sherpa: return ""
        }
    }

    var defaultVoice: String {
        switch self {
        case .mimo: return "冰糖"
        case .openai: return "alloy"
        case .elevenlabs: return "21m00Tcm4TlvDq8ikWAM"
        case .qwen: return "Cherry"
        case .minimax: return "female-tianmei"
        case .system, .sherpa: return ""
        }
    }

    var presetVoices: [String] {
        switch self {
        case .mimo:
            return ["冰糖", "茉莉", "苏打", "白桦", "mimo_default", "Mia", "Chloe", "Milo", "Dean"]
        case .openai:
            return ["alloy", "ash", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer"]
        case .elevenlabs:
            return ["21m00Tcm4TlvDq8ikWAM", "EXAVITQu4vr4xnSDxMaL", "ErXwobaYiN019PkySvjV", "MF3mGyEYCl7XYWbV9V6O"]
        case .qwen:
            return ["Cherry", "Serena", "Ethan", "Chelsie"]
        case .minimax:
            return ["female-tianmei", "female-yujie", "male-qn-qingse", "audiobook_female_1"]
        case .system, .sherpa:
            return []
        }
    }
}

enum TTSResponseMode: Equatable {
    case rawAudio
    case mimoChatAudioJSON
    case dashscopeAudioJSON
    case minimaxAudioJSON
}

struct TTSRequestSpec {
    let url: String
    let headers: [String: String]
    let body: [String: Any]
    let responseMode: TTSResponseMode
}

enum TTSPolicy {
    static let defaultModel = "tts-1"
    static let defaultVoice = "alloy"

    /// Effective remote config: the dedicated TTS fields, or
    /// the LLM (translation) base URL + key when reusing LLM
    /// on an OpenAI-compatible TTS endpoint.
    static func remoteConfig(
        provider: TTSProvider = .openai,
        reuseLLM: Bool, ttsBaseURL: String, ttsAPIKey: String,
        llmBaseURL: String, llmAPIKey: String,
        model: String, voice: String
    ) -> (baseURL: String, apiKey: String, model: String,
          voice: String)? {
        let canReuse = reuseLLM && provider.supportsLLMReuse
        let rawBase = (canReuse ? llmBaseURL : ttsBaseURL)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let effectiveBase = rawBase.isEmpty && provider != .openai
            ? provider.defaultBaseURL : rawBase
        guard !effectiveBase.isEmpty,
              URL(string: effectiveBase)?.scheme != nil else { return nil }
        let key = canReuse ? llmAPIKey : ttsAPIKey
        let m = model.trimmingCharacters(in: .whitespaces)
        let v = voice.trimmingCharacters(in: .whitespaces)
        let fallbackModel = provider.defaultModel.isEmpty ? defaultModel : provider.defaultModel
        let fallbackVoice = provider.defaultVoice.isEmpty ? defaultVoice : provider.defaultVoice
        return (effectiveBase, key,
                m.isEmpty ? fallbackModel : m,
                v.isEmpty ? fallbackVoice : v)
    }

    /// OpenAI-compatible speech endpoint for a base URL that
    /// may already end in /v1 (the common shape) or in the
    /// full /audio/speech path (pasted whole).
    static func speechEndpoint(baseURL: String) -> String {
        let base = baseURL.trimmingCharacters(
            in: CharacterSet(charactersIn: "/ "))
        if base.hasSuffix("/audio/speech") { return base }
        return base + "/audio/speech"
    }

    static func mimoEndpoint(baseURL: String) -> String {
        let base = baseURL.trimmingCharacters(
            in: CharacterSet(charactersIn: "/ "))
        if base.hasSuffix("/chat/completions") { return base }
        return base + "/chat/completions"
    }

    static func elevenLabsEndpoint(baseURL: String, voiceID: String) -> String {
        let base = baseURL.trimmingCharacters(
            in: CharacterSet(charactersIn: "/ "))
        if base.contains("/text-to-speech/") { return base }
        let encodedVoice = voiceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? voiceID
        return base + "/text-to-speech/\(encodedVoice)"
    }

    static func qwenEndpoint(baseURL: String) -> String {
        let base = baseURL.trimmingCharacters(
            in: CharacterSet(charactersIn: "/ "))
        if base.hasSuffix("/generation") { return base }
        return base + "/services/aigc/multimodal-generation/generation"
    }

    static func minimaxEndpoint(baseURL: String, groupID: String) -> String {
        let base = baseURL.trimmingCharacters(
            in: CharacterSet(charactersIn: "/ "))
        let endpoint = base.hasSuffix("/t2a_v2") ? base : base + "/t2a_v2"
        let trimmedGroup = groupID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedGroup.isEmpty, !endpoint.contains("GroupId=") else { return endpoint }
        let sep = endpoint.contains("?") ? "&" : "?"
        let enc = trimmedGroup.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmedGroup
        return endpoint + "\(sep)GroupId=\(enc)"
    }

    /// JSON body for POST /audio/speech.
    static func speechBody(text: String, model: String,
                           voice: String) -> [String: String] {
        ["model": model, "input": text, "voice": voice,
         "response_format": "mp3"]
    }

    static func buildRequestSpec(
        provider: TTSProvider,
        baseURL: String,
        apiKey: String,
        model: String,
        voice: String,
        text: String,
        styleInstruction: String = "",
        speed: Double = 1.0,
        groupID: String = ""
    ) -> TTSRequestSpec? {
        let clampedSpeed = min(max(speed, 0.5), 2.0)
        let style = styleInstruction.trimmingCharacters(in: .whitespacesAndNewlines)

        switch provider {
        case .system, .sherpa:
            return nil

        case .openai:
            var headers = ["Content-Type": "application/json"]
            if !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
            var body: [String: Any] = [
                "model": model,
                "input": text,
                "voice": voice,
                "response_format": "mp3",
            ]
            if abs(clampedSpeed - 1.0) > 0.01 {
                body["speed"] = clampedSpeed
            }
            if !style.isEmpty {
                body["instructions"] = style
            }
            return TTSRequestSpec(
                url: speechEndpoint(baseURL: baseURL),
                headers: headers,
                body: body,
                responseMode: .rawAudio
            )

        case .mimo:
            var headers = ["Content-Type": "application/json"]
            if !apiKey.isEmpty {
                headers["Authorization"] = "Bearer \(apiKey)"
                headers["api-key"] = apiKey
            }
            var messages: [[String: String]] = []
            if !style.isEmpty {
                messages.append(["role": "user", "content": style])
            }
            messages.append(["role": "assistant", "content": text])
            let body: [String: Any] = [
                "model": model,
                "messages": messages,
                "audio": [
                    "format": "wav",
                    "voice": voice,
                ],
                "stream": false,
            ]
            return TTSRequestSpec(
                url: mimoEndpoint(baseURL: baseURL),
                headers: headers,
                body: body,
                responseMode: .mimoChatAudioJSON
            )

        case .elevenlabs:
            var headers = [
                "Content-Type": "application/json",
                "Accept": "audio/mpeg",
            ]
            if !apiKey.isEmpty { headers["xi-api-key"] = apiKey }
            var body: [String: Any] = [
                "text": text,
                "model_id": model,
            ]
            if abs(clampedSpeed - 1.0) > 0.01 {
                body["voice_settings"] = ["speed": clampedSpeed]
            }
            return TTSRequestSpec(
                url: elevenLabsEndpoint(baseURL: baseURL, voiceID: voice),
                headers: headers,
                body: body,
                responseMode: .rawAudio
            )

        case .qwen:
            var headers = ["Content-Type": "application/json"]
            if !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
            let body: [String: Any] = [
                "model": model,
                "input": [
                    "text": text,
                    "voice": voice,
                ],
            ]
            return TTSRequestSpec(
                url: qwenEndpoint(baseURL: baseURL),
                headers: headers,
                body: body,
                responseMode: .dashscopeAudioJSON
            )

        case .minimax:
            var headers = ["Content-Type": "application/json"]
            if !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
            let body: [String: Any] = [
                "model": model,
                "text": text,
                "stream": false,
                "voice_setting": [
                    "voice_id": voice,
                    "speed": clampedSpeed,
                ],
                "audio_setting": [
                    "format": "mp3",
                ],
            ]
            return TTSRequestSpec(
                url: minimaxEndpoint(baseURL: baseURL, groupID: groupID),
                headers: headers,
                body: body,
                responseMode: .minimaxAudioJSON
            )
        }
    }

    static func decodeAudioResponse(
        data: Data,
        mode: TTSResponseMode
    ) -> (audio: Data?, remoteURL: URL?, errorMessage: String?) {
        switch mode {
        case .rawAudio:
            if data.count > 512 {
                return (data, nil, nil)
            }
            if let err = extractJSONErrorMessage(from: data) {
                return (nil, nil, err)
            }
            return (nil, nil, "Audio payload too small (\(data.count) bytes)")

        case .mimoChatAudioJSON:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (nil, nil, "Invalid JSON from MiMo TTS")
            }
            if let err = extractJSONErrorMessage(from: json) {
                return (nil, nil, err)
            }
            guard let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let audio = message["audio"] as? [String: Any],
                  let b64 = audio["data"] as? String,
                  let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  decoded.count > 64
            else {
                return (nil, nil, "Missing choices[0].message.audio.data in MiMo response")
            }
            return (decoded, nil, nil)

        case .dashscopeAudioJSON:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (nil, nil, "Invalid JSON from Qwen TTS")
            }
            if let err = extractJSONErrorMessage(from: json) {
                return (nil, nil, err)
            }
            if let output = json["output"] as? [String: Any],
               let audio = output["audio"] as? [String: Any] {
                if let b64 = audio["data"] as? String,
                   let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                   decoded.count > 64 {
                    return (decoded, nil, nil)
                }
                if let urlStr = audio["url"] as? String,
                   let url = URL(string: urlStr) {
                    return (nil, url, nil)
                }
            }
            return (nil, nil, "Missing output.audio in Qwen TTS response")

        case .minimaxAudioJSON:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (nil, nil, "Invalid JSON from MiniMax TTS")
            }
            if let baseResp = json["base_resp"] as? [String: Any],
               let statusCode = baseResp["status_code"] as? Int,
               statusCode != 0 {
                let msg = (baseResp["status_msg"] as? String) ?? "MiniMax status \(statusCode)"
                return (nil, nil, msg)
            }
            if let dataObj = json["data"] as? [String: Any],
               let audioStr = dataObj["audio"] as? String,
               !audioStr.isEmpty {
                if let hexData = decodeHexString(audioStr), hexData.count > 64 {
                    return (hexData, nil, nil)
                }
                if let b64Data = Data(base64Encoded: audioStr, options: .ignoreUnknownCharacters),
                   b64Data.count > 64 {
                    return (b64Data, nil, nil)
                }
            }
            return (nil, nil, "Missing data.audio in MiniMax response")
        }
    }

    static func extractJSONErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return extractJSONErrorMessage(from: json)
    }

    private static func extractJSONErrorMessage(from json: [String: Any]) -> String? {
        if let err = json["error"] as? [String: Any],
           let msg = err["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let msg = json["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let msg = json["msg"] as? String, !msg.isEmpty {
            return msg
        }
        return nil
    }

    static func decodeHexString(_ hex: String) -> Data? {
        let chars = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard chars.count >= 2, chars.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            case 65...70: return c - 55
            default: return nil
            }
        }
        for idx in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = nibble(chars[idx]), let lo = nibble(chars[idx + 1]) else { return nil }
            bytes.append((hi << 4) | lo)
        }
        return Data(bytes)
    }
}

// MARK: - Wake model files

/// File picking for a KWS Zipformer model directory (the
/// downloaded archive or a user-imported folder). int8
/// encoder/joiner preferred — that is the ~13 MB mobile set.
enum WakeModelFiles {
    static func pick(names: [String])
        -> (encoder: String, decoder: String, joiner: String,
            tokens: String)? {
        func first(_ predicate: (String) -> Bool) -> String? {
            names.sorted().first(where: predicate)
        }
        let encoder = first {
            $0.hasPrefix("encoder") && $0.hasSuffix(".int8.onnx")
        } ?? first {
            $0.hasPrefix("encoder") && $0.hasSuffix(".onnx")
        }
        let decoder = first {
            $0.hasPrefix("decoder") && $0.hasSuffix(".onnx")
        }
        let joiner = first {
            $0.hasPrefix("joiner") && $0.hasSuffix(".int8.onnx")
        } ?? first {
            $0.hasPrefix("joiner") && $0.hasSuffix(".onnx")
        }
        let tokens = names.first { $0 == "tokens.txt" }
        guard let encoder, let decoder, let joiner, let tokens
        else { return nil }
        return (encoder, decoder, joiner, tokens)
    }
}

// MARK: - Barge-in & Self-Echo Guard

/// User-facing interruption preference during continuous or wake-enabled TTS replies.
enum VoiceBargeInMode: String, Codable, CaseIterable, Equatable {
    /// Automatically adapts to output device: headphones cut immediately,
    /// speakers calibrate echo baseline and run a quick Duck-and-Verify probe.
    case auto
    /// Only explicit wake words or UI buttons interrupt playback; ignores mic RMS while speaking.
    case wakeOnly

    static func from(_ raw: String) -> VoiceBargeInMode {
        VoiceBargeInMode(rawValue: raw) ?? .auto
    }
}

enum BargeInEnvironment: Equatable {
    /// Wired/Bluetooth headphones: negligible speaker bleed into mic, cut fast.
    case headphones
    /// Speakers with verified same-engine hardware AEC active.
    case speakerAEC
    /// Speakers without hardware AEC reference (Mac mini, system AVSpeechSynthesizer, etc.).
    case speakerNoAEC
}

enum BargeInPhase: Equatable {
    /// Waiting for playback to begin or not speaking.
    case idle
    /// Calibrating live speaker bleed right after TTS actually begins outputting audio.
    case calibrating
    /// Normal monitoring above adaptive speaker bleed gate.
    case monitoring
    /// TTS output paused/ducked to confirm whether mic energy drops (echo) or persists (human).
    case verifyingDuck
}

enum BargeInDecision: Equatable {
    case none
    case beginDuckProbe
    case cancelDuckProbe
    case confirmBargeIn
}

/// Industry-standard adaptive barge-in detector with:
/// 1) Pre-playback silence handling (remote/local TTS synthesis wait never eats echo grace),
/// 2) Post-playback-start echo-floor calibration (adapts automatically to OS speaker volume),
/// 3) Two-stage Duck-and-Verify acoustic echo probe on uncancelled speakers.
struct BargeInDetector: Equatable {
    static let defaultEchoGraceSeconds: TimeInterval = 0.55
    static let defaultThresholdRMS: Double = 0.045
    static let defaultHoldSeconds: TimeInterval = 0.22
    static let defaultMaxGapSeconds: TimeInterval = 0.12

    let calibrationSeconds: TimeInterval
    let maxGapSeconds: TimeInterval

    private(set) var phase: BargeInPhase = .idle
    private(set) var environment: BargeInEnvironment = .speakerNoAEC
    private(set) var playbackStartedAt: TimeInterval?
    private(set) var echoFloorRMS: Double = 0
    private(set) var duckStartedAt: TimeInterval?
    private(set) var duckActiveSeconds: TimeInterval = 0
    private(set) var duckPeakRMS: Double = 0

    private var loudSince: TimeInterval?
    private var lastLoudAt: TimeInterval?
    private var lastSampleAt: TimeInterval?
    private var reDuckCooldownUntil: TimeInterval = -.infinity

    init(
        calibrationSeconds: TimeInterval = Self.defaultEchoGraceSeconds,
        maxGapSeconds: TimeInterval = Self.defaultMaxGapSeconds
    ) {
        self.calibrationSeconds = calibrationSeconds
        self.maxGapSeconds = maxGapSeconds
    }

    mutating func reset() {
        phase = .idle
        playbackStartedAt = nil
        echoFloorRMS = 0
        duckStartedAt = nil
        duckActiveSeconds = 0
        duckPeakRMS = 0
        loudSince = nil
        lastLoudAt = nil
        lastSampleAt = nil
        reDuckCooldownUntil = -.infinity
    }

    /// Call only once audio actually begins playing through the output device.
    mutating func noteSpeechStarted(
        at now: TimeInterval,
        environment: BargeInEnvironment = .speakerNoAEC
    ) {
        reset()
        self.environment = environment
        self.playbackStartedAt = now
        self.phase = (environment == .speakerNoAEC) ? .calibrating : .monitoring
    }

    /// Backward-compatible single-decision wrapper for tests and headphone/AEC fast paths.
    mutating func shouldInterrupt(rms: Double, now: TimeInterval) -> Bool {
        evaluate(rms: rms, now: now, isOutputPausedDuringProbe: true) == .confirmBargeIn
    }

    /// Evaluate one microphone RMS sample while TTS is active (either synthesizing or playing).
    mutating func evaluate(
        rms: Double,
        now: TimeInterval,
        isOutputPausedDuringProbe: Bool
    ) -> BargeInDecision {
        let dt = lastSampleAt.map { min(0.15, max(0, now - $0)) } ?? 0.04
        lastSampleAt = now

        switch phase {
        case .idle:
            // Synthesizing silently before any audio hits speakers: allow crisp user cut.
            return trackSustained(rms: rms, threshold: 0.035, hold: 0.24, now: now)
                ? .confirmBargeIn : .none

        case .calibrating:
            echoFloorRMS = max(echoFloorRMS * 0.96, rms)
            guard let started = playbackStartedAt,
                  now - started >= calibrationSeconds else {
                return .none
            }
            phase = .monitoring
            loudSince = nil
            lastLoudAt = nil
            return .none

        case .monitoring:
            if environment == .headphones {
                let grace = 0.20
                if let started = playbackStartedAt, now - started < grace { return .none }
                return trackSustained(rms: rms, threshold: 0.028, hold: 0.20, now: now)
                    ? .confirmBargeIn : .none
            }

            if environment == .speakerAEC {
                let grace = 0.35
                if let started = playbackStartedAt, now - started < grace { return .none }
                return trackSustained(rms: rms, threshold: 0.055, hold: 0.25, now: now)
                    ? .confirmBargeIn : .none
            }

            // `.speakerNoAEC`: adapt upward slowly within existing ceiling without swallowing sudden barge-in.
            if now < reDuckCooldownUntil {
                echoFloorRMS = max(echoFloorRMS * 0.985, min(rms, max(echoFloorRMS, 0.06) * 1.15))
                return .none
            }
            let triggerGate = min(0.26, max(0.105, echoFloorRMS * 1.65))
            if rms < triggerGate {
                echoFloorRMS = max(echoFloorRMS * 0.99, min(rms, triggerGate * 0.92))
            }
            if trackSustained(rms: rms, threshold: triggerGate, hold: 0.16, now: now) {
                phase = .verifyingDuck
                duckStartedAt = now
                duckActiveSeconds = 0
                duckPeakRMS = rms
                loudSince = nil
                lastLoudAt = nil
                return .beginDuckProbe
            }
            return .none

        case .verifyingDuck:
            duckPeakRMS = max(duckPeakRMS, rms)
            guard let duckStart = duckStartedAt else {
                phase = .monitoring
                return .cancelDuckProbe
            }
            let elapsed = now - duckStart
            // Ignore first 90ms after pausing/ducking so room reverb from the speaker decays cleanly.
            if elapsed < 0.09 {
                return .none
            }
            // During duck: paused system TTS drops speaker bleed to ~0; 2% AVAudioPlayer cuts bleed ~98%.
            let humanSpeechFloor = isOutputPausedDuringProbe
                ? 0.018
                : max(0.032, echoFloorRMS * 0.25)
            if rms >= humanSpeechFloor {
                duckActiveSeconds += dt
                if duckActiveSeconds >= 0.10 {
                    reset()
                    return .confirmBargeIn
                }
            }
            if elapsed >= 0.34 {
                // Mic energy collapsed once TTS ducked/paused -> confirmed speaker echo false positive!
                // Bump floor moderately (capped) so brief loud bursts cannot lock out real human speech.
                echoFloorRMS = max(echoFloorRMS, min(0.16, duckPeakRMS * 0.75))
                reDuckCooldownUntil = now + 0.45
                phase = .monitoring
                duckStartedAt = nil
                duckActiveSeconds = 0
                duckPeakRMS = 0
                return .cancelDuckProbe
            }
            return .none
        }
    }

    private mutating func trackSustained(
        rms: Double,
        threshold: Double,
        hold: TimeInterval,
        now: TimeInterval
    ) -> Bool {
        guard rms >= threshold else {
            if let last = lastLoudAt, now - last > maxGapSeconds {
                loudSince = nil
                lastLoudAt = nil
            }
            return false
        }
        if loudSince == nil {
            loudSince = now
        }
        lastLoudAt = now
        guard let start = loudSince else { return false }
        if now - start >= hold {
            loudSince = nil
            lastLoudAt = nil
            return true
        }
        return false
    }
}

/// Drops ASR transcripts that match what Resona itself just finished speaking,
/// guarding against room reverb tails leaking into the post-speech listening window.
enum TTSOutputEchoMatcher {
    static func isSelfEcho(heard: String, spokenUtterances: [String]) -> Bool {
        let hNorm = normalized(heard)
        guard hNorm.count >= 5 else { return false }
        for spoken in spokenUtterances {
            let sNorm = normalized(spoken)
            guard !sNorm.isEmpty else { continue }
            if sNorm.contains(hNorm) {
                return true
            }
            if hNorm.count >= 8 && hNorm.contains(sNorm) {
                return true
            }
            if diceSimilarity(hNorm, sNorm) >= 0.58 {
                return true
            }
        }
        return false
    }

    static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func diceSimilarity(_ a: String, _ b: String) -> Double {
        let ca = Array(a)
        let cb = Array(b)
        guard ca.count >= 2, cb.count >= 2 else { return a == b ? 1 : 0 }
        var bagA: [String: Int] = [:]
        for i in 0..<(ca.count - 1) {
            let bg = String([ca[i], ca[i + 1]])
            bagA[bg, default: 0] += 1
        }
        var overlap = 0
        for i in 0..<(cb.count - 1) {
            let bg = String([cb[i], cb[i + 1]])
            if let rem = bagA[bg], rem > 0 {
                overlap += 1
                bagA[bg] = rem - 1
            }
        }
        return Double(2 * overlap) / Double((ca.count - 1) + (cb.count - 1))
    }
}
