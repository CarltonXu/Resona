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
}
