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
    static let keywordsScore: Float = 2.0
    static let keywordsThreshold: Float = 0.25
    /// Seconds wake triggers are ignored after an interaction.
    static let cooldownSeconds: TimeInterval = 3
    /// Seconds the pet listens for a command after waking /
    /// after a click-voice gesture before giving up quietly.
    static let commandTimeoutSeconds: TimeInterval = 7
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
    mutating func beginCommand(now: TimeInterval) -> Bool {
        guard !isCommandListening else { return false }
        state = .commandListening(
            deadline: now + WakeTuning.commandTimeoutSeconds)
        return true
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
        var cleaned = text
        for marker in ["**", "__", "`", "#", "> "] {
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
