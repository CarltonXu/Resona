import Foundation

/// Scenario presets for Smart Minutes generation.
/// Default remains the high-signal executive summary; templates focus attention
/// without bloating output.
enum MinutesTemplate: String, CaseIterable, Identifiable, Equatable {
    case `default`
    case weekly
    case customer
    case interview
    case memoDigest

    var id: String { rawValue }

    static func from(_ raw: String) -> MinutesTemplate {
        MinutesTemplate(rawValue: raw) ?? .default
    }

    var titleKey: String {
        switch self {
        case .default: return "minutes.tpl.default"
        case .weekly: return "minutes.tpl.weekly"
        case .customer: return "minutes.tpl.customer"
        case .interview: return "minutes.tpl.interview"
        case .memoDigest: return "minutes.tpl.memoDigest"
        }
    }

    var promptGuidance: String {
        switch self {
        case .default:
            return ""
        case .weekly:
            return "模板聚焦（周会对齐）：重点提炼『本周进展/达成』『下周计划与目标』『阻塞风险与需协调项』。"
        case .customer:
            return "模板聚焦（客户沟通）：重点提炼『客户核心诉求与痛点』『产品/方案回应与承诺』『推进阶段、下一步 Action 与跟进截止点』。"
        case .interview:
            return "模板聚焦（面试/1v1 沟通）：重点提炼『候选人核心亮点与项目深挖』『待确认疑点或短板』『综合评估与建议结论』。"
        case .memoDigest:
            return "模板聚焦（速记整理）：快速去口癖并提炼『核心灵感/记录主题』『可执行待办清单』『关联思考』，篇幅精简。"
        }
    }
}

enum ResonaDeepLink: Equatable {
    case seek(Double)
    case recording(id: String, seconds: Double?)
}

/// Converts bracketed `[mm:ss]` / `[hh:mm:ss]` timestamps in Markdown output
/// into clickable `resona://seek/<seconds>` links and parses internal jump URLs.
enum TimestampCitationPolicy {
    static func parseSeconds(_ token: String) -> Double? {
        let parts = token.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2 where (0...59).contains(parts[1]) && parts[0] >= 0:
            return Double(parts[0] * 60 + parts[1])
        case 3 where (0...59).contains(parts[1]) && (0...59).contains(parts[2]) && parts[0] >= 0:
            return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
        default:
            return nil
        }
    }

    static func linkifyTimestamps(in text: String) -> String {
        guard text.contains("[") && text.contains(":") else { return text }
        let pattern = #"\[(\d{1,2}:\d{2}(?::\d{2})?)\](?!\()"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let inner = ns.substring(with: match.range(at: 1))
            guard let seconds = parseSeconds(inner) else { continue }
            let secInt = Int(seconds.rounded())
            result.replaceCharacters(in: match.range, with: "[⏱ \(inner)](resona://seek/\(secInt))")
        }
        return result as String
    }

    static func parseDeepLink(_ url: URL) -> ResonaDeepLink? {
        guard url.scheme == "resona" else { return nil }
        switch url.host {
        case "seek":
            let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let sec = Double(raw), sec >= 0 {
                return .seek(sec)
            }
            return nil
        case "recording":
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty else { return nil }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let sec = comps?.queryItems?.first(where: { $0.name == "t" })?.value.flatMap(Double.init)
            return .recording(id: id, seconds: sec)
        default:
            return nil
        }
    }

    /// Resolves the best transcript segment matching a clicked timestamp (seconds),
    /// preferring committed segments over partials and working identically during live
    /// capture or without an audio playback track.
    static func findNearestSegmentID(at seconds: Double, in segments: [Segment]) -> UUID? {
        guard !segments.isEmpty else { return nil }
        let committed = segments.filter { !$0.isPartial }
        let candidates = (committed.isEmpty ? segments : committed).sorted { $0.start < $1.start }

        let covering = candidates.filter { seg in
            let segEnd = max(seg.end, seg.start)
            return seconds >= seg.start - 0.35 && seconds <= segEnd + 0.35
        }
        if let bestCover = covering.min(by: { lhs, rhs in
            let lhsMid = (lhs.start + max(lhs.end, lhs.start)) / 2.0
            let rhsMid = (rhs.start + max(rhs.end, rhs.start)) / 2.0
            return abs(lhsMid - seconds) < abs(rhsMid - seconds)
        }) {
            return bestCover.id
        }

        return candidates.min(by: { lhs, rhs in
            let lhsEnd = max(lhs.end, lhs.start)
            let rhsEnd = max(rhs.end, rhs.start)
            let lhsDist = max(0.0, max(lhs.start - seconds, seconds - lhsEnd))
            let rhsDist = max(0.0, max(rhs.start - seconds, seconds - rhsEnd))
            if abs(lhsDist - rhsDist) > 0.01 {
                return lhsDist < rhsDist
            }
            return lhs.start < rhs.start
        })?.id
    }
}

// MARK: - Custom JSON Prompt Templates & Language Translation Cache (Meetily-inspired)

enum TemplateSectionFormat: String, Codable, Equatable {
    case paragraph
    case list
    case table
}

struct CustomTemplateSection: Codable, Equatable {
    var title: String
    var instruction: String
    var format: TemplateSectionFormat
    var itemFormat: String?
}

struct CustomTemplateSpec: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var description: String
    var sections: [CustomTemplateSection]

    var promptGuidance: String {
        var lines: [String] = ["模板「\(name)」：\(description)"]
        for section in sections {
            var entry = "- 章节『\(section.title)』(\(section.format.rawValue))：\(section.instruction)"
            if let item = section.itemFormat?.trimmingCharacters(in: .whitespacesAndNewlines),
               !item.isEmpty {
                entry += "\n  格式示范：\n  \(item)"
            }
            lines.append(entry)
        }
        return lines.joined(separator: "\n")
    }
}

enum CustomTemplateStore {
    static func loadValidated(from directory: URL) -> (templates: [CustomTemplateSpec], errors: [String]) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }
        var loaded: [CustomTemplateSpec] = []
        var errors: [String] = []
        for url in urls.filter({ $0.pathExtension.lowercased() == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                let data = try Data(contentsOf: url)
                let spec = try decodeAndValidate(data: data, fallbackID: url.deletingPathExtension().lastPathComponent)
                loaded.append(spec)
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (loaded, errors)
    }

    static func decodeAndValidate(data: Data, fallbackID: String = "custom") throws -> CustomTemplateSpec {
        struct RawSpec: Codable {
            var id: String?
            var name: String
            var description: String?
            var sections: [RawSection]
        }
        struct RawSection: Codable {
            var title: String
            var instruction: String
            var format: String?
            var itemFormat: String?
            var item_format: String?
        }

        let raw = try JSONDecoder().decode(RawSpec.self, from: data)
        let name = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw NSError(domain: "CustomTemplateStore", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Template 'name' must not be empty"])
        }
        guard !raw.sections.isEmpty else {
            throw NSError(domain: "CustomTemplateStore", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Template '\(name)' must define at least one section"])
        }
        let sections: [CustomTemplateSection] = try raw.sections.map { s in
            let title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let instr = s.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !instr.isEmpty else {
                throw NSError(domain: "CustomTemplateStore", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Every section requires non-empty 'title' and 'instruction'"])
            }
            let fmt = TemplateSectionFormat(rawValue: (s.format ?? "paragraph").lowercased()) ?? .paragraph
            let itemFmt = s.itemFormat ?? s.item_format
            return CustomTemplateSection(title: title, instruction: instr, format: fmt, itemFormat: itemFmt)
        }
        let resolvedID = (raw.id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "custom:\(fallbackID)"
        return CustomTemplateSpec(
            id: resolvedID,
            name: name,
            description: (raw.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            sections: sections
        )
    }

    static func sampleTemplateJSON() -> String {
        """
        {
          "id": "custom:architecture-review",
          "name": "技术方案评审",
          "description": "面向架构评审与技术方案讨论，输出结构化结论与行动项表。",
          "sections": [
            {
              "title": "背景与目标",
              "instruction": "简明概括核心技术问题、约束条件与评审目标。",
              "format": "paragraph"
            },
            {
              "title": "关键技术决策",
              "instruction": "列出已拍板的架构选型、原因与取舍依据。",
              "format": "list"
            },
            {
              "title": "行动项排期",
              "instruction": "列出负责人、具体改动与预期完成时间。",
              "format": "table",
              "item_format": "| 负责人 | 事项 | 截止时间 | 时间点 |\\n| --- | --- | --- | --- |"
            }
          ]
        }
        """
    }
}

/// Persisted base summary + translated variants per output language so switching
/// output language translates cached markdown rather than re-summarizing.
struct MinutesTranslationCache: Codable, Equatable {
    var sourceFingerprint: String
    var baseLanguage: String
    var baseMarkdown: String
    var translations: [String: String] = [:]

    static func fingerprint(
        transcript: String,
        templateID: String,
        focusPrompt: String,
        model: String,
        extraContext: String = ""
    ) -> String {
        // Stable FNV-1a 64-bit fingerprint (deterministic across launches).
        var hash: UInt64 = 14_695_981_039_346_656_037
        let mix = { (s: String) in
            for b in s.utf8 {
                hash ^= UInt64(b)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0xFF
            hash &*= 1_099_511_628_211
        }
        mix(transcript)
        mix(templateID)
        mix(focusPrompt)
        mix(model)
        if !extraContext.isEmpty {
            mix(extraContext)
        }
        return String(hash, radix: 16)
    }
}
