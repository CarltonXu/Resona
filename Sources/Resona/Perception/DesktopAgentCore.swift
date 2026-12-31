import Foundation

// MARK: - Freefall-Inspired Fast Desktop Automation Core (Pure Foundation)
//
// Zero-dependency core logic for:
// 1. Instant 0-ms command & video-search routing (instant.py + open_sites.py)
// 2. Streaming line-by-line DSL parser (loop.py + LineParser)
// 3. Compact AXUIElement element-table formatting (ElementTable.swift)
// 4. Sensitive action Safety Gate + Double-Esc Kill Switch (Safety.swift)

struct DesktopElementEntry: Equatable, Identifiable {
    let id: Int
    let role: String
    let name: String
    let value: String?
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let isEnabled: Bool
    let isSecure: Bool
    let isInteractive: Bool

    var centerX: Double { x + width / 2.0 }
    var centerY: Double { y + height / 2.0 }
}

struct DesktopShotMapping: Equatable {
    let shotWidth: Int
    let shotHeight: Int
    let windowCGFrame: PetRect

    /// Maps screenshot pixel `(shotX, shotY)` (top-left origin) into Quartz global points
    /// (modeled directly after Freefall `Mapping.to_global`).
    func toGlobalCG(shotX: Double, shotY: Double) -> PetPoint {
        guard shotWidth > 0, shotHeight > 0,
              windowCGFrame.size.width > 0, windowCGFrame.size.height > 0
        else {
            return PetPoint(x: shotX, y: shotY)
        }
        let cx = min(max(shotX, 0), Double(shotWidth - 1))
        let cy = min(max(shotY, 0), Double(shotHeight - 1))
        let gx = windowCGFrame.origin.x + (cx + 0.5) * windowCGFrame.size.width / Double(shotWidth)
        let gy = windowCGFrame.origin.y + (cy + 0.5) * windowCGFrame.size.height / Double(shotHeight)
        return PetPoint(x: (gx * 10).rounded() / 10, y: (gy * 10).rounded() / 10)
    }

    /// Maps Quartz global point into screenshot pixel coordinates, or `nil` if outside `windowCGFrame`.
    func toShotPoint(globalX: Double, globalY: Double) -> PetPoint? {
        guard shotWidth > 0, shotHeight > 0,
              windowCGFrame.size.width > 0, windowCGFrame.size.height > 0
        else { return nil }
        let lx = globalX - windowCGFrame.origin.x
        let ly = globalY - windowCGFrame.origin.y
        guard lx >= 0, lx <= windowCGFrame.size.width,
              ly >= 0, ly <= windowCGFrame.size.height
        else { return nil }
        let sx = min(Double(shotWidth - 1), max(0, (lx * Double(shotWidth) / windowCGFrame.size.width).rounded()))
        let sy = min(Double(shotHeight - 1), max(0, (ly * Double(shotHeight) / windowCGFrame.size.height).rounded()))
        return PetPoint(x: sx, y: sy)
    }
}

enum DesktopElementTableFormatter {
    static let maxPromptElements = 75

    static func compactTable(
        elements: [DesktopElementEntry],
        mapping: DesktopShotMapping? = nil
    ) -> String {
        guard !elements.isEmpty else { return "" }
        var lines: [String] = []
        for el in elements.prefix(maxPromptElements) {
            let shortRole = el.role.hasPrefix("AX") ? String(el.role.dropFirst(2)).lowercased() : el.role.lowercased()
            let cleanName = el.name
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var desc = "#\(el.id) [\(shortRole)]"
            if !cleanName.isEmpty {
                desc += " \"\(String(cleanName.prefix(80)))\""
            }
            if !el.isSecure, let val = el.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !val.isEmpty, val != cleanName {
                desc += " val=\"\(String(val.prefix(40)))\""
            }
            if let mapping, let shotPt = mapping.toShotPoint(globalX: el.centerX, globalY: el.centerY) {
                desc += " @(\(Int(shotPt.x)),\(Int(shotPt.y)))"
            } else {
                desc += " @(\(Int(el.centerX.rounded())),\(Int(el.centerY.rounded())))"
            }
            lines.append(desc)
        }
        return lines.joined(separator: "\n")
    }
}

enum DesktopCommand: Equatable {
    case openURL(String)
    case openApp(String)
    case attachBrowser
    case pressElement(Int)
    case clickPoint(x: Double, y: Double)
    case doubleClickPoint(x: Double, y: Double)
    case typeElement(elementID: Int?, text: String)
    case pressKey(String)
    case scroll(direction: String, lines: Int)
    case wait(ms: Int)
    case watchVideo
    case needAgent
    case say(String)
    case confirm(String)
    case done(String)
}

enum DesktopLineParser {
    static func parse(_ rawLine: String) -> DesktopCommand? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        // Strip optional bullet numbering if an LLM adds "- " or "1. ".
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        } else if let dotRange = line.range(of: #"^\d+[\.)]\s+"#, options: .regularExpression) {
            line = String(line[dotRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty, !line.hasPrefix("```") else { return nil }

        let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard let rawVerb = parts.first else { return nil }
        let verb = rawVerb.lowercased()
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        switch verb {
        case "open_url":
            let url = unquote(arg)
            return isAllowedWebURL(url) ? .openURL(url) : nil
        case "open_app", "open":
            let target = unquote(arg)
            guard !target.isEmpty else { return nil }
            if isAllowedWebURL(target) {
                return .openURL(target)
            }
            return .openApp(target)
        case "attach_browser":
            return .attachBrowser
        case "watch_video":
            return .watchVideo
        case "need_agent":
            return .needAgent
        case "press_ax", "click", "press", "double", "double_click":
            if let num = parseElementID(arg) {
                return .pressElement(num)
            }
            let tokens = arg.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if (verb == "click" || verb == "double" || verb == "double_click"),
               tokens.count >= 2,
               let x = Double(tokens[0]), let y = Double(tokens[1]) {
                if verb == "double" || verb == "double_click" || tokens.contains("x2") {
                    return .doubleClickPoint(x: x, y: y)
                }
                return .clickPoint(x: x, y: y)
            }
            if verb == "press", !arg.isEmpty {
                return .pressKey(unquote(arg))
            }
            return nil
        case "type_ax", "type":
            if arg.hasPrefix("#") {
                let split = arg.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                if split.count == 2, let id = parseElementID(String(split[0])) {
                    return .typeElement(elementID: id, text: unescape(unquote(String(split[1]))))
                }
            }
            let clean = unescape(unquote(arg))
            return clean.isEmpty ? nil : .typeElement(elementID: nil, text: clean)
        case "scroll":
            let tokens = arg.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let dir = tokens.first?.lowercased() == "up" ? "up" : "down"
            let lines = tokens.count >= 2 ? max(1, min(30, Int(tokens[1]) ?? 5)) : 5
            return .scroll(direction: dir, lines: lines)
        case "wait":
            let ms = max(50, min(6000, Int(arg) ?? 600))
            return .wait(ms: ms)
        case "say":
            let msg = unescape(unquote(arg))
            return msg.isEmpty ? nil : .say(msg)
        case "confirm":
            let msg = unescape(unquote(arg))
            return .confirm(msg.isEmpty ? "确认执行此敏感操作？" : msg)
        case "done":
            return .done(unescape(unquote(arg)))
        default:
            return nil
        }
    }

    /// Verbs that begin structured automation lines (vs freeform conversational prose).
    static let knownVerbs: Set<String> = [
        "open_url", "open_app", "open", "attach_browser", "watch_video", "need_agent",
        "press_ax", "click", "press", "double", "double_click", "type_ax", "type",
        "scroll", "wait", "say", "confirm", "done",
    ]

    static func leadingVerb(_ rawLine: String) -> String? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        } else if let dotRange = line.range(of: #"^\d+[\.)]\s+"#, options: .regularExpression) {
            line = String(line[dotRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        guard let first = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first else {
            return nil
        }
        return first.lowercased()
    }

    static func isAllowedWebURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    private static func parseElementID(_ raw: String) -> Int? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix("#"), let id = Int(cleaned.dropFirst()), id > 0 else {
            return nil
        }
        return id
    }

    static func unquote(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.count >= 2,
           ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))) {
            return String(trimmed.dropFirst().dropLast())
        }
        // If a quote opened on the line and was truncated before closing, strip the orphan opener.
        if trimmed.hasPrefix("\"") {
            return String(trimmed.dropFirst())
        }
        if trimmed.hasPrefix("'") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func unescape(_ s: String) -> String {
        var result = ""
        result.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\\" {
                let next = s.index(after: i)
                if next < s.endIndex {
                    switch s[next] {
                    case "n":
                        result.append("\n")
                        i = s.index(after: next)
                        continue
                    case "t":
                        result.append("\t")
                        i = s.index(after: next)
                        continue
                    case "\"":
                        result.append("\"")
                        i = s.index(after: next)
                        continue
                    case "'":
                        result.append("'")
                        i = s.index(after: next)
                        continue
                    case "\\":
                        result.append("\\")
                        i = s.index(after: next)
                        continue
                    default:
                        break
                    }
                }
            }
            result.append(ch)
            i = s.index(after: i)
        }
        return result
    }
}

/// Incremental SSE streaming command & live-text extractor.
/// Supports:
/// - Line-by-line immediate command execution (`open_url`/`press`/`click`/`type`...)
/// - Multi-line quoted arguments for `say "..."`, `done "..."`, and `type "..."` so newlines inside
///   Markdown summaries never truncate or terminate the stream early
/// - Live unclosed partial text decoding for token-by-token UI streaming before the closing quote
/// - Optional fallback capture of freeform conversational prose when `allowConversationalProse` is set
final class DesktopLineStreamBuffer {
    struct Output {
        let commands: [DesktopCommand]
        let partialText: String?
    }

    private let allowConversationalProse: Bool
    private var pending = ""
    private var proseLines: [String] = []
    private var inCodeBlock = false
    private var strippedLeadingFence = false

    init(allowConversationalProse: Bool = false) {
        self.allowConversationalProse = allowConversationalProse
    }

    func push(delta: String) -> [DesktopCommand] {
        consume(delta: delta).commands
    }

    func consume(delta: String) -> Output {
        pending.append(delta)
        return drain(isFinal: false)
    }

    private func drain(isFinal: Bool) -> Output {
        var parsed: [DesktopCommand] = []

        while true {
            // 1. Check if the buffer starts with a quoted `say`, `done`, or `confirm` where
            //    multiline strings may span across newlines until the matching closing quote.
            if let multiline = extractCompleteMultilineQuotedCommand(isFinal: isFinal) {
                if let cmd = multiline {
                    parsed.append(cmd)
                }
                continue
            }
            if !isFinal && isInsideOpenQuotedTextCommand(isFinal: false) {
                break
            }
            guard let newlineIdx = pending.firstIndex(of: "\n") else {
                break
            }
            let line = String(pending[..<newlineIdx])
            pending.removeSubrange(...newlineIdx)

            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") {
                if !inCodeBlock && proseLines.isEmpty && !strippedLeadingFence {
                    // Outer opening ``` wrapper before DSL or prose: strip cleanly.
                    strippedLeadingFence = true
                } else if !inCodeBlock && strippedLeadingFence {
                    // Matching outer closing ``` wrapper: strip cleanly without entering code block.
                    strippedLeadingFence = false
                } else if !proseLines.isEmpty {
                    inCodeBlock.toggle()
                    if allowConversationalProse {
                        proseLines.append(line)
                    }
                }
                continue
            }
            if inCodeBlock && allowConversationalProse {
                proseLines.append(line)
                continue
            }

            if let cmd = DesktopLineParser.parse(line) {
                parsed.append(cmd)
            } else if allowConversationalProse {
                let isKnownIncompleteVerb = DesktopLineParser.leadingVerb(line).map {
                    DesktopLineParser.knownVerbs.contains($0)
                } ?? false
                if !isKnownIncompleteVerb && (!trimmed.isEmpty || !proseLines.isEmpty) {
                    proseLines.append(line)
                }
            }
        }

        return Output(commands: parsed, partialText: currentPartialReply())
    }

    func finish() -> [DesktopCommand] {
        var parsed = drain(isFinal: true).commands
        let tail = pending
        pending = ""
        let trimmedTail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTail.isEmpty && !trimmedTail.hasPrefix("```") {
            if let cmd = DesktopLineParser.parse(tail) {
                if proseLines.isEmpty {
                    parsed.append(cmd)
                } else {
                    if case .done(let summary) = cmd {
                        let joinedProse = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        proseLines.removeAll()
                        let combined = [joinedProse, summary].filter { !$0.isEmpty }.joined(separator: "\n\n")
                        if !combined.isEmpty { parsed.append(.done(combined)) }
                    } else {
                        parsed.append(cmd)
                    }
                }
            } else if allowConversationalProse {
                proseLines.append(tail)
            }
        }
        if !proseLines.isEmpty {
            let text = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            proseLines.removeAll()
            if !text.isEmpty && !parsed.contains(where: { if case .done = $0 { return true }; return false }) {
                parsed.append(.done(text))
            }
        }
        return parsed
    }

    /// Extracts live partial text for `say "..."` or `done "..."` while streaming tokens,
    /// or accumulated freeform conversational prose if emitted directly.
    func currentPartialReply() -> String? {
        if let active = extractActiveOpenTextArgument() {
            return active
        }
        if !proseLines.isEmpty {
            var preview = proseLines.joined(separator: "\n")
            let tailTrim = pending.trimmingCharacters(in: .whitespaces)
            let tailIsVerb = DesktopLineParser.leadingVerb(tailTrim).map {
                DesktopLineParser.knownVerbs.contains($0)
            } ?? false
            if !tailTrim.isEmpty && !tailIsVerb && !tailTrim.hasPrefix("```") {
                preview += "\n" + pending
            }
            let cleaned = preview.trimmingCharacters(in: .newlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        let trimmed = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowConversationalProse && !trimmed.isEmpty {
            if let firstWord = DesktopLineParser.leadingVerb(trimmed) {
                // Wait while typing a potential command verb prefix ("d", "do", "don", "say", etc.)
                let couldBeVerbPrefix = DesktopLineParser.knownVerbs.contains(where: {
                    $0.hasPrefix(firstWord) || firstWord.hasPrefix($0)
                })
                if couldBeVerbPrefix {
                    return nil
                }
            }
            return trimmed
        }
        return nil
    }

    private func parseTextCommandHeader(_ source: String) -> (verb: String, quoteChar: Character, bodyStart: String.Index)? {
        var idx = source.startIndex
        while idx < source.endIndex && (source[idx].isWhitespace || source[idx] == "\n") {
            idx = source.index(after: idx)
        }
        guard idx < source.endIndex else { return nil }
        // Strip optional "- " / "* " / "1. "
        let rest = String(source[idx...])
        var skip = 0
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
            skip = 2
        } else if let r = rest.range(of: #"^\d+[\.)]\s+"#, options: .regularExpression) {
            skip = rest.distance(from: rest.startIndex, to: r.upperBound)
        }
        idx = source.index(idx, offsetBy: skip)
        while idx < source.endIndex && (source[idx] == " " || source[idx] == "\t") {
            idx = source.index(after: idx)
        }
        let afterPrefix = source[idx...]
        for verb in ["done", "say", "confirm"] {
            if afterPrefix.lowercased().hasPrefix(verb) {
                let afterVerb = source.index(idx, offsetBy: verb.count)
                guard afterVerb < source.endIndex else { continue }
                // Must be followed by whitespace before the opening quote
                guard source[afterVerb] == " " || source[afterVerb] == "\t" else { continue }
                var qIdx = afterVerb
                while qIdx < source.endIndex && (source[qIdx] == " " || source[qIdx] == "\t") {
                    qIdx = source.index(after: qIdx)
                }
                if qIdx < source.endIndex, source[qIdx] == "\"" || source[qIdx] == "'" {
                    return (verb, source[qIdx], source.index(after: qIdx))
                }
            }
        }
        return nil
    }

    /// Finds the closing quote delimiter for a quoted text command.
    /// Requires the quote to sit at the end of a line (`\n`/`\r`) or at EOF when `isFinal` is true,
    /// so unescaped internal quotes like `done "项目 \"Foo\" 总结"` or `done "项目 "Foo" 总结"`
    /// never truncate the streamed message prematurely.
    private func findClosingQuote(in source: String, from start: String.Index, quote: Character, isFinal: Bool) -> String.Index? {
        var i = start
        var escaped = false
        while i < source.endIndex {
            let ch = source[i]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == quote {
                var probe = source.index(after: i)
                while probe < source.endIndex && (source[probe] == " " || source[probe] == "\t") {
                    probe = source.index(after: probe)
                }
                if probe == source.endIndex {
                    if isFinal { return i }
                } else if source[probe] == "\n" || source[probe] == "\r" {
                    return i
                }
            }
            i = source.index(after: i)
        }
        return nil
    }

    private func isInsideOpenQuotedTextCommand(isFinal: Bool) -> Bool {
        guard let header = parseTextCommandHeader(pending) else { return false }
        return findClosingQuote(in: pending, from: header.bodyStart, quote: header.quoteChar, isFinal: isFinal) == nil
    }

    private func extractActiveOpenTextArgument() -> String? {
        guard let header = parseTextCommandHeader(pending),
              header.verb == "say" || header.verb == "done" else { return nil }
        let endIdx = findClosingQuote(in: pending, from: header.bodyStart, quote: header.quoteChar, isFinal: false)
            ?? pending.endIndex
        var raw = String(pending[header.bodyStart..<endIdx])
        // Avoid trailing closing quote flickering during last token if quote sits right at endIndex
        if endIdx == pending.endIndex && raw.hasSuffix(String(header.quoteChar)) && !raw.hasSuffix("\\\(header.quoteChar)") {
            raw.removeLast()
        }
        // Drop a trailing single backslash while still escaping (\n, \")
        if endIdx == pending.endIndex && raw.hasSuffix("\\") && !raw.hasSuffix("\\\\") {
            raw.removeLast()
        }
        let decoded = DesktopLineParser.unescape(raw)
        return decoded.isEmpty ? nil : decoded
    }

    private func extractCompleteMultilineQuotedCommand(isFinal: Bool) -> DesktopCommand?? {
        guard let header = parseTextCommandHeader(pending),
              let closeIdx = findClosingQuote(in: pending, from: header.bodyStart, quote: header.quoteChar, isFinal: isFinal)
        else { return nil }
        var tailIdx = pending.index(after: closeIdx)
        while tailIdx < pending.endIndex && (pending[tailIdx] == " " || pending[tailIdx] == "\t" || pending[tailIdx] == "\n" || pending[tailIdx] == "\r") {
            tailIdx = pending.index(after: tailIdx)
        }
        let rawBody = String(pending[header.bodyStart..<closeIdx])
        pending.removeSubrange(..<tailIdx)
        let decoded = DesktopLineParser.unescape(rawBody)
            .trimmingCharacters(in: .newlines)
        switch header.verb {
        case "say":
            return .some(decoded.isEmpty ? nil : .say(decoded))
        case "confirm":
            return .some(.confirm(decoded.isEmpty ? "确认执行此敏感操作？" : decoded))
        case "done":
            return .some(.done(decoded))
        default:
            return .some(nil)
        }
    }

    /// Best-effort cleanup if a conversational SSE stream returned raw text without a parsed `done`/`say` command.
    static func extractFallbackProse(from rawText: String) -> String? {
        let buf = DesktopLineStreamBuffer(allowConversationalProse: true)
        let cmds = buf.push(delta: rawText + "\n") + buf.finish()
        for cmd in cmds.reversed() {
            if case .done(let text) = cmd {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
            if case .say(let text) = cmd {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }
}

// MARK: - Instant 0-ms Router & Video Search Planner

enum DesktopVideoPlatform: String, Equatable {
    case bilibili
    case youtube
}

struct VideoSearchPlan: Equatable {
    let platform: DesktopVideoPlatform
    let query: String
    let searchURL: String
    let wantsWatchAndSummarize: Bool
    let followUpPrompt: String?

    init(
        platform: DesktopVideoPlatform,
        query: String,
        searchURL: String,
        wantsWatchAndSummarize: Bool,
        followUpPrompt: String? = nil
    ) {
        self.platform = platform
        self.query = query
        self.searchURL = searchURL
        self.wantsWatchAndSummarize = wantsWatchAndSummarize
        self.followUpPrompt = followUpPrompt
    }
}

enum InstantDesktopRouter {
    /// 0-ms deterministic fast path (Freefall `instant.py` parity): returns `true` ONLY for
    /// unambiguous instant shortcuts (video search+watch or fixed short commands like `刷新`/`向下滚`).
    /// Everything else goes straight to the LLM brain instead of brittle keyword gating.
    static func canHandleWithoutLLM(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return routeVideoSearchAndWatch(trimmed) != nil || routeInstantCommand(trimmed) != nil
    }
    private static let knownSites: [String: String] = [
        "bilibili": "https://www.bilibili.com",
        "b站": "https://www.bilibili.com",
        "哔哩哔哩": "https://www.bilibili.com",
        "youtube": "https://www.youtube.com",
        "油管": "https://www.youtube.com",
        "github": "https://github.com",
        "google": "https://www.google.com",
        "谷歌": "https://www.google.com",
        "百度": "https://www.baidu.com",
        "知乎": "https://www.zhihu.com",
        "notion": "https://www.notion.so",
    ]

    private static let knownApps: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "谷歌浏览器": "Google Chrome",
        "safari": "Safari",
        "浏览器": "Google Chrome",
        "arc": "Arc",
        "edge": "Microsoft Edge",
        "firefox": "Firefox",
        "finder": "Finder",
        "访达": "Finder",
        "飞书": "Feishu",
        "feishu": "Feishu",
        "lark": "Lark",
        "微信": "WeChat",
        "wechat": "WeChat",
        "终端": "Terminal",
        "terminal": "Terminal",
        "备忘录": "Notes",
        "notes": "Notes",
        "系统设置": "System Settings",
        "设置": "System Settings",
        "settings": "System Settings",
        "日历": "Calendar",
        "calendar": "Calendar",
        "邮件": "Mail",
        "mail": "Mail",
        "提醒事项": "Reminders",
        "reminders": "Reminders",
        "vscode": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "cursor": "Cursor",
        "xcode": "Xcode",
        "钉钉": "DingTalk",
        "dingtalk": "DingTalk",
        "slack": "Slack",
        "音乐": "Music",
        "music": "Music",
    ]

    /// Matches requests like:
    /// - "帮我搜索一个关于 Rust 异步的视频，自己观看并帮我总结"
    /// - "去B站搜一下 SwiftUI 教程看完告诉我重点"
    /// - "帮我找一个 关于神经网络的学习视频，然后汇总下神经网络的技术部分，应该如何学习。"
    /// - "search youtube for Swift concurrency video and summarize"
    static func routeVideoSearchAndWatch(_ raw: String) -> VideoSearchPlan? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard !lower.isEmpty else { return nil }

        let mentionsVideo = lower.contains("视频") || lower.contains("b站")
            || lower.contains("bilibili") || lower.contains("youtube")
            || lower.contains("油管") || lower.contains("video")
        let mentionsSearch = lower.contains("搜") || lower.contains("找")
            || lower.contains("查一个") || lower.contains("search")
        guard mentionsVideo && mentionsSearch else { return nil }

        let platform: DesktopVideoPlatform
        if lower.contains("youtube") || lower.contains("油管") {
            platform = .youtube
        } else if lower.contains("b站") || lower.contains("bilibili") || lower.contains("哔哩") {
            platform = .bilibili
        } else {
            let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            platform = hasCJK ? .bilibili : .youtube
        }

        let (videoHead, rawTail) = splitVideoRequestAndTail(trimmed)
        let followUpPrompt = extractSubstantiveFollowUp(from: rawTail)

        let explicitWatchVerb = lower.contains("看完") || lower.contains("自己看")
            || lower.contains("看一遍") || lower.contains("看这个视频")
            || lower.contains("watch")
        let wantsWatch: Bool
        if followUpPrompt != nil {
            wantsWatch = explicitWatchVerb
        } else {
            wantsWatch = lower.contains("看") || lower.contains("总结") || lower.contains("分析")
                || lower.contains("归纳") || lower.contains("汇总") || lower.contains("梳理")
                || lower.contains("watch") || lower.contains("summarize")
        }

        var query = cleanVideoSearchQuery(videoHead)
        if query.isEmpty {
            query = cleanVideoSearchQuery(trimmed)
        }
        guard !query.isEmpty else { return nil }
        if query.count > 80 {
            query = String(query.prefix(80))
        }

        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let searchURL: String = switch platform {
        case .bilibili: "https://search.bilibili.com/all?keyword=\(encoded)"
        case .youtube: "https://www.youtube.com/results?search_query=\(encoded)"
        }
        return VideoSearchPlan(
            platform: platform,
            query: query,
            searchURL: searchURL,
            wantsWatchAndSummarize: wantsWatch,
            followUpPrompt: followUpPrompt
        )
    }

    private static func splitVideoRequestAndTail(_ raw: String) -> (head: String, tail: String) {
        if let range = raw.range(of: #"(?:教学|学习|讲解)?(?:视频|\bvideos?\b)"#, options: [.regularExpression, .caseInsensitive]) {
            return (String(raw[..<range.upperBound]), String(raw[range.upperBound...]))
        }
        if let range = raw.range(
            of: #"(?:[,，。;；]|\s*(?:然后|并|并且|再|接着|顺便|另外|看完|\band\b|\bthen\b))"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            return (String(raw[..<range.lowerBound]), String(raw[range.lowerBound...]))
        }
        return (raw, "")
    }

    private static func extractSubstantiveFollowUp(from rawTail: String) -> String? {
        var cleaned = rawTail
            .trimmingCharacters(in: CharacterSet(charactersIn: ",，。;；:： \t\n"))
        guard !cleaned.isEmpty else { return nil }

        let leadingConnectors = #"^(?:然后|并|并且|再|接着|顺便|另外|而且|\band\b|\bthen\b)\s*"#
        if let regex = try? NSRegularExpression(pattern: leadingConnectors, options: [.caseInsensitive]) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: ",，。;；:： \t\n"))
        }
        guard !cleaned.isEmpty else { return nil }

        var probe = cleaned
        let watchOnlyPattern = #"(?:请|麻烦|帮我|给我|为我|自己|自动|点开|打开|点击|播放|选一个|选|一个|第一个|这个|它|看完|看一遍|看看|看一下|看|完之后|完了|之后|结束后|并且|然后|并|再|做个|做|生成|输出|告诉我|总结|摘要|纪要|分析|归纳|重点|内容|一下|下|吧|\bfor me\b|\bopen\b|\bplay\b|\bwatch\b|\band\b|\bthen\b|\bit\b|\bsummarize\b|\bsummary\b|[,，。;；\s])"#
        if let regex = try? NSRegularExpression(pattern: watchOnlyPattern, options: [.caseInsensitive]) {
            let range = NSRange(probe.startIndex..<probe.endIndex, in: probe)
            probe = regex.stringByReplacingMatches(in: probe, range: range, withTemplate: "")
        }
        guard probe.count >= 3 else { return nil }
        return cleaned
    }

    /// 0-ms deterministic router for common UI/browser/watch commands.
    static func routeInstantCommand(_ raw: String) -> [DesktopCommand]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Strip common Chinese/English polite wrappers only for short command routing.
        var body = trimmed
        for prefix in ["请帮我", "麻烦帮我", "麻烦你", "帮我", "请你", "你能不能", "能不能", "可以", "please ", "can you "] {
            if body.lowercased().hasPrefix(prefix) {
                body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let cleanLower = body.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()

        // Instant Watch Video / Attach Browser
        if ["看这个视频", "自动看这个视频", "看当前视频", "帮我看这个视频并总结", "watch this video", "watch video"]
            .contains(cleanLower) {
            return [.attachBrowser, .watchVideo]
        }
        if ["吸附浏览器", "吸附当前浏览器", "attach browser"].contains(cleanLower) {
            return [.attachBrowser, .done("已吸附到当前浏览器窗口")]
        }

        // Scroll
        if ["向下滚", "往下滑", "往下滚", "向下滚动", "scroll down"].contains(cleanLower) {
            return [.scroll(direction: "down", lines: 6), .done("")]
        }
        if ["向上滚", "往上滑", "往上滚", "向上滚动", "scroll up"].contains(cleanLower) {
            return [.scroll(direction: "up", lines: 6), .done("")]
        }
        if ["下一页", "向下翻页", "page down"].contains(cleanLower) {
            return [.scroll(direction: "down", lines: 16), .done("")]
        }
        if ["上一页", "向上翻页", "page up"].contains(cleanLower) {
            return [.scroll(direction: "up", lines: 16), .done("")]
        }

        // Browser navigation shortcuts
        if ["刷新", "刷新页面", "刷新一下", "reload", "refresh"].contains(cleanLower) {
            return [.pressKey("cmd+r"), .done("")]
        }
        if ["后退", "返回上一页", "go back"].contains(cleanLower) {
            return [.pressKey("cmd+["), .done("")]
        }
        if ["前进", "go forward"].contains(cleanLower) {
            return [.pressKey("cmd+]"), .done("")]
        }
        if ["新建标签页", "开个新标签", "new tab"].contains(cleanLower) {
            return [.pressKey("cmd+t"), .done("")]
        }
        if ["下一个标签页", "切到下个标签", "next tab"].contains(cleanLower) {
            return [.pressKey("control+tab"), .done("")]
        }
        if ["上一个标签页", "切到上个标签", "previous tab"].contains(cleanLower) {
            return [.pressKey("control+shift+tab"), .done("")]
        }

        // Open known site or app directly (reject questions or multi-step clauses).
        let looksLikeQuestion = trimmed.hasSuffix("?") || trimmed.hasSuffix("？")
            || cleanLower.contains("怎么") || cleanLower.contains("为什么")
            || cleanLower.contains("什么") || cleanLower.hasSuffix("吗") || cleanLower.hasSuffix("呢")
        let isSimpleOpen = cleanLower.hasPrefix("打开") || cleanLower.hasPrefix("open ")
        if isSimpleOpen && !looksLikeQuestion && !cleanLower.contains("搜") && !cleanLower.contains("并") && !cleanLower.contains("然后") {
            let target = cleanLower
                .replacingOccurrences(of: #"^(打开|open\s+)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            if let siteURL = knownSites[target] {
                return [.openURL(siteURL), .wait(ms: 1000), .attachBrowser, .done("已打开 \(target)")]
            }
            if let appName = knownApps[target] {
                return [.openApp(appName), .done("已打开 \(appName)")]
            }
        }
        return nil
    }

    private static func cleanVideoSearchQuery(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let regexRemovals = [
            #"^(?:请|麻烦|请帮我|麻烦帮我|帮我|你能|能不能|你可以|给我)?\s*(?:去|到|上|在)?\s*(?:b站|bilibili|哔哩哔哩|youtube|油管)?\s*(?:上|里)?\s*(?:帮我)?(?:搜索|搜一下|搜|找一个|找个|找一下|找|search)(?:\s+(?:on\s+)?(?:youtube|bilibili))?(?:\s+for)?\s*(?:一个|一下|个|有关|关于)?"#,
            #"(?:[,，。]?\s*(?:的)?\s*(?:学习|教学|教程|讲解|入门|实战)?\s*(?:视频|\bvideos?\b))?(?:[,，。]?\s*(?:然后|并|并且|再|接着|顺便|另外|\band\b|\bthen\b))?\s*(?:自己|自动)?\s*(?:点击|点开|打开|播放|\bopen\b|\bplay\b)?\s*(?:一个|第一个|这个|它|\bit\b)?\s*(?:自己|自动)?\s*(?:观看|看完|看一遍|看看|看一下|看|\bwatch\b)?\s*(?:[,，]?\s*(?:并|然后|完之后|完了|之后|结束后|\band\b|\bthen\b))?\s*(?:帮我|给我|为我|for\s+me)?\s*(?:做个|做|生成|输出|告诉我)?\s*(?:总结|汇总|梳理|摘要|纪要|分析|归纳|重点|\bsummarize\b).*$"#,
            #"(?:的)?\s*(?:学习|教学|教程|讲解)?\s*(?:视频|\bvideos?\b)$"#,
        ]
        for pattern in regexRemovals {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
            }
        }
        // Strip leading "关于" / trailing "的学习视频" leftover phrases cleanly.
        text = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        for prefix in ["关于", "一个", "个", "有关"] {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
            }
        }
        for suffix in ["的学习视频", "的教学视频", "的视频", "视频", "的教程", "的学习", "的讲解"] {
            if text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
            }
        }
        return text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
    }
}

// MARK: - Safety Gate & Double-Esc Kill Switch (Freefall Safety.swift)

struct DesktopKillSwitch: Equatable {
    let windowSeconds: Double
    private(set) var lastEscapeAt: Double?
    private(set) var stopped = false

    init(windowSeconds: Double = 1.0) {
        self.windowSeconds = windowSeconds
    }

    mutating func onEscape(at now: Double) -> Bool {
        if let prev = lastEscapeAt, now >= prev, (now - prev) <= windowSeconds {
            stopped = true
            lastEscapeAt = nil
            return true
        }
        lastEscapeAt = now
        return false
    }

    mutating func reset() {
        lastEscapeAt = nil
        stopped = false
    }
}

enum DesktopSafetyGate {
    private static let riskyKeywords = [
        "删除", "清空", "移除", "注销", "付款", "支付", "转账", "下单", "购买",
        "发送邮件", "确认提交", "授权登录",
        "delete", "remove", "erase", "pay", "checkout", "purchase", "transfer", "submit order",
    ]

    private static let destructiveKeyChords: Set<String> = [
        "cmd+q", "cmd+w", "cmd+shift+w",
        "cmd+delete", "cmd+backspace",
        "cmd+shift+delete", "cmd+shift+backspace",
    ]

    static func requiresConfirmation(
        command: DesktopCommand,
        targetElement: DesktopElementEntry?,
        secureRects: [PetRect] = [],
        elements: [DesktopElementEntry] = [],
        targetGlobalPoint: PetPoint? = nil
    ) -> String? {
        if case .confirm(let reason) = command {
            return reason
        }
        if let targetElement {
            if targetElement.isSecure {
                return "目标为密码/安全输入框，出于安全保护已暂停输入，请手动完成。"
            }
            let combined = "\(targetElement.name) \(targetElement.value ?? "")".lowercased()
            if riskyKeywords.contains(where: { combined.contains($0) }) {
                return "即将点击敏感控件「\(targetElement.name)」，是否确认执行？"
            }
        }
        switch command {
        case .typeElement(let id, _):
            if id == nil && targetElement == nil && !secureRects.isEmpty {
                return "当前窗口包含密码/安全输入区域且未锁定具体控件，请确认是否继续键入文本。"
            }
        case .clickPoint, .doubleClickPoint:
            if let pt = targetGlobalPoint {
                if secureRects.contains(where: {
                    pt.x >= $0.origin.x && pt.x <= $0.origin.x + $0.size.width
                        && pt.y >= $0.origin.y && pt.y <= $0.origin.y + $0.size.height
                }) {
                    return "目标点击区域位于密码/安全输入框内，是否确认执行？"
                }
                let hit = elements
                    .filter {
                        pt.x >= $0.x && pt.x <= $0.x + $0.width
                            && pt.y >= $0.y && pt.y <= $0.y + $0.height
                    }
                    .min { ($0.width * $0.height) < ($1.width * $1.height) }
                if let hit {
                    if hit.isSecure {
                        return "目标位置为密码/安全输入框，出于安全保护请确认后再操作。"
                    }
                    let combined = "\(hit.name) \(hit.value ?? "")".lowercased()
                    if riskyKeywords.contains(where: { combined.contains($0) }) {
                        return "即将点击敏感控件「\(hit.name)」，是否确认执行？"
                    }
                }
            }
        case .pressKey(let chord):
            let normalized = chord
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            if destructiveKeyChords.contains(normalized) {
                return "即将发送快捷键「\(chord)」（可能关闭窗口或执行删除），是否确认？"
            }
        default:
            break
        }
        return nil
    }
}

// MARK: - Freefall Aggressive Intent & Cursor HUD Geometry Policies

enum DesktopIntentPolicy {
    private static let uiActionOrScreenMarkers = [
        "点击", "点一下", "点开", "按下", "勾选", "取消勾选", "选择", "打开", "关闭",
        "输入", "填写", "写入", "填一下", "搜索", "搜一下", "查找", "滚动", "滑动", "翻页",
        "切换", "设置", "弹窗", "窗口", "页面", "屏幕", "截图", "画面", "上面", "这里",
        "按钮", "菜单", "开关", "标签页", "输入框", "发送框", "播放", "暂停", "关闭它",
        "click", "tap", "press", "open", "close", "type", "fill", "enter", "search",
        "scroll", "switch", "toggle", "button", "menu", "tab", "window", "screen", "popup",
    ]

    /// True when an unattached request expresses GUI/screen intent so Turn 0 immediately
    /// inspects the frontmost/browser window instead of burning an extra empty turn.
    static func shouldCaptureScreenOnTurnZero(goal: String) -> Bool {
        let lower = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return uiActionOrScreenMarkers.contains { lower.contains($0) }
    }
}

enum DesktopCursorGeometryPolicy {
    static let margin: Double = 10
    static let horizontalOffset: Double = 24
    static let verticalOffset: Double = 20

    /// Places the floating progress/result card right beside the cursor (`+24, -20` default),
    /// flipping cleanly left/above near screen edges so the cursor tip & aura remain visible.
    static func hudOrigin(
        cursorAppKitPoint: PetPoint,
        panelSize: PetSize,
        visibleFrame: PetRect
    ) -> PetPoint {
        let minX = visibleFrame.origin.x + margin
        let maxX = max(minX, visibleFrame.origin.x + visibleFrame.size.width - panelSize.width - margin)
        let minY = visibleFrame.origin.y + margin
        let maxY = max(minY, visibleFrame.origin.y + visibleFrame.size.height - panelSize.height - margin)

        let rightX = cursorAppKitPoint.x + horizontalOffset
        let leftX = cursorAppKitPoint.x - horizontalOffset - panelSize.width
        let candidateX: Double = (rightX <= maxX || leftX < minX) ? rightX : leftX

        let belowY = cursorAppKitPoint.y - verticalOffset - panelSize.height
        let aboveY = cursorAppKitPoint.y + verticalOffset
        let candidateY: Double = (belowY >= minY || aboveY > maxY) ? belowY : aboveY

        let clampedX = min(max(minX, candidateX), maxX).rounded()
        let clampedY = min(max(minY, candidateY), maxY).rounded()
        return PetPoint(x: clampedX, y: clampedY)
    }
}

enum DesktopHUDFormatter {
    static func cleanResultPreview(_ raw: String, maxChars: Int = 120) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                while s.hasPrefix("#") {
                    s.removeFirst()
                }
                for prefix in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "> ", "• "] {
                    if s.hasPrefix(prefix) {
                        s = String(s.dropFirst(prefix.count))
                        break
                    }
                }
                return s.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty && !$0.hasPrefix("---") }
        cleaned = lines.joined(separator: " · ")
        for token in ["**", "__", "`"] {
            cleaned = cleaned.replacingOccurrences(of: token, with: "")
        }
        cleaned = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxChars else { return cleaned }
        return String(cleaned.prefix(maxChars - 1)) + "…"
    }
}
