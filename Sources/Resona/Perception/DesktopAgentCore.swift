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
            let msg = unquote(arg)
            return msg.isEmpty ? nil : .say(msg)
        case "confirm":
            let msg = unquote(arg)
            return .confirm(msg.isEmpty ? "确认执行此敏感操作？" : msg)
        case "done":
            return .done(unquote(arg))
        default:
            return nil
        }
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

    private static func unquote(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n")
         .replacingOccurrences(of: "\\t", with: "\t")
    }
}

/// Incremental SSE newline-delimited command extractor so each action starts
/// running while the fast planner is still streaming subsequent lines.
final class DesktopLineStreamBuffer {
    private var pending = ""

    func push(delta: String) -> [DesktopCommand] {
        pending.append(delta)
        var parsed: [DesktopCommand] = []
        while let newlineIdx = pending.firstIndex(of: "\n") {
            let line = String(pending[..<newlineIdx])
            pending.removeSubrange(...newlineIdx)
            if let cmd = DesktopLineParser.parse(line) {
                parsed.append(cmd)
            }
        }
        return parsed
    }

    func finish() -> [DesktopCommand] {
        let tail = pending
        pending = ""
        if let cmd = DesktopLineParser.parse(tail) {
            return [cmd]
        }
        return []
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
}

enum DesktopIntentClassifier {
    private static let explicitActionMarkers = [
        "打开", "搜一下", "搜索", "找一个", "找个", "帮我搜", "帮我找",
        "去搜", "去打开", "自己看", "看完并总结", "看完总结", "看完帮我总结",
        "点开", "点击", "点击第", "点一下", "点这个", "点那个", "点进", "帮我点", "按一下", "按下",
        "选中", "选一下", "选择", "勾选", "取消勾选", "进入", "切换", "切换到", "切到",
        "开启", "关闭", "关掉", "调大", "调小", "调高", "调低",
        "向下滚", "向上滚", "往下翻", "往上翻", "往下", "往上", "向下", "向上", "滚动", "滑动", "滚到底", "回到顶部",
        "刷新页面", "刷新", "新建标签", "下一个标签", "上一个标签", "返回上一页", "后退", "前进",
        "吸附浏览器", "自动看", "播放", "暂停", "全屏", "点赞", "收藏", "关注",
        "在微信", "在飞书", "在访达", "在终端", "在备忘录", "在系统设置",
        "发消息", "发给", "发送", "输入", "填写", "填入", "新建", "帮我操作", "帮我开启", "帮我关",
        "open ", "search ", "youtube", "bilibili", "click ", "tap ", "press ",
        "select ", "switch to ", "turn on ", "turn off ", "toggle ", "scroll ", "type ", "fill ", "close ",
    ]

    private static let strongPassiveQuestionMarkers = [
        "讲了什么", "说了什么", "聊什么", "什么意思", "怎么回复", "回复他", "回复她",
        "起草", "拟一个", "拟条", "帮我回", "为什么", "为何", "是谁", "负责人", "解释一下",
    ]

    private static let strongUIImperativeMarkers = [
        "点开", "点击", "点一下", "点这个", "点进", "帮我点", "按一下", "按下",
        "打开", "关闭", "关掉", "开启", "切换", "切到", "勾选", "取消勾选", "选中",
        "输入", "填写", "填入", "滚动", "滑动", "往下", "往上", "刷新", "播放", "暂停",
        "click ", "tap ", "press ", "toggle ", "turn on ", "turn off ", "switch to ", "scroll ", "type ", "fill ",
    ]

    /// True when the spoken/typed utterance requests desktop/browser action or video search+watch
    /// rather than passive Q&A over history/transcripts.
    static func shouldHandleWithDesktopAgent(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if InstantDesktopRouter.routeVideoSearchAndWatch(trimmed) != nil { return true }
        if InstantDesktopRouter.routeInstantCommand(trimmed) != nil { return true }

        let hasStrongUIImperative = strongUIImperativeMarkers.contains { lower.contains($0) }
        if !hasStrongUIImperative && strongPassiveQuestionMarkers.contains(where: { lower.contains($0) }) {
            return false
        }
        if explicitActionMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        if trimmed.range(
            of: #"(把|将).{1,24}?(打开|关闭|关掉|关了|开启|开了|勾选|选上|点开|点击|切换|调大|调小|调高|调低|删掉|删除)"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if trimmed.range(
            of: #"^(点|按|选|搜|找|填|关|开|切|刷|播|停|发)"#,
            options: .regularExpression
        ) != nil && !trimmed.hasSuffix("?") && !trimmed.hasSuffix("？") {
            return true
        }
        return false
    }
}

enum InstantDesktopRouter {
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
    /// - "search youtube for Swift concurrency video and summarize"
    static func routeVideoSearchAndWatch(_ raw: String) -> VideoSearchPlan? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
            let hasCJK = raw.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            platform = hasCJK ? .bilibili : .youtube
        }

        let wantsWatch = lower.contains("看") || lower.contains("总结") || lower.contains("分析")
            || lower.contains("归纳") || lower.contains("watch") || lower.contains("summarize")

        var query = cleanVideoSearchQuery(raw)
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
            wantsWatchAndSummarize: wantsWatch
        )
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

        // Open known site or app directly (reject multi-step sentences containing extra instructions).
        let isSimpleOpen = cleanLower.hasPrefix("打开") || cleanLower.hasPrefix("open ")
        if isSimpleOpen && !cleanLower.contains("搜") && !cleanLower.contains("并") && !cleanLower.contains("然后") {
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
            #"(?:[,，。]?\s*(?:的)?\s*(?:教学|教程|讲解)?\s*(?:视频|\bvideos?\b))?(?:[,，。]?\s*(?:然后|并|并且|再|接着|\band\b|\bthen\b))?\s*(?:自己|自动)?\s*(?:点击|点开|打开|播放|\bopen\b|\bplay\b)?\s*(?:一个|第一个|这个|它|\bit\b)?\s*(?:自己|自动)?\s*(?:观看|看完|看一遍|看看|看一下|看|\bwatch\b)?\s*(?:[,，]?\s*(?:并|然后|完之后|完了|之后|结束后|\band\b|\bthen\b))?\s*(?:帮我|给我|为我|for\s+me)?\s*(?:做个|做|生成|输出|告诉我)?\s*(?:总结|摘要|纪要|分析|归纳|重点|\bsummarize\b).*$"#,
            #"(?:的)?\s*(?:教学|教程|讲解)?\s*(?:视频|\bvideos?\b)$"#,
        ]
        for pattern in regexRemovals {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
            }
        }
        // Strip leading "关于" / trailing "的视频" leftover phrases cleanly.
        text = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        for prefix in ["关于", "一个", "个", "有关"] {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
            }
        }
        for suffix in ["的视频", "视频", "的教程"] {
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

    static func requiresConfirmation(command: DesktopCommand, targetElement: DesktopElementEntry?) -> String? {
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
        return nil
    }
}
