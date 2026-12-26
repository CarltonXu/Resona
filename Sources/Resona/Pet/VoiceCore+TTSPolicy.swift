import Foundation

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

