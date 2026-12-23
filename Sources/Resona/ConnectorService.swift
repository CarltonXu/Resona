import Foundation

/// A single snippet returned by any external or local data source connector.
struct SourceHit: Identifiable, Equatable {
    let id = UUID()
    let sourceName: String
    let title: String
    let snippet: String
    let url: URL?
}

/// Pluggable data-source protocol ("Tentacle" source): Resona History, Notion,
/// Feishu, or future connectors (WeChat exports, local docs, MCP, etc.) all
/// implement this interface.
protocol KnowledgeSource: Sendable {
    var id: String { get }
    var displayName: String { get }
    func search(query: String, limit: Int) async -> [SourceHit]
}

/// Searches Resona's own recorded meetings, memos, summaries, and minutes.
struct ResonaHistorySource: KnowledgeSource, @unchecked Sendable {
    let id = "resona-history"
    let displayName = "Resona 历史记录"
    private let store: RecordingStore
    private let excludeRecordingID: String?

    init(store: RecordingStore, excludeRecordingID: String? = nil) {
        self.store = store
        self.excludeRecordingID = excludeRecordingID
    }

    func search(query: String, limit: Int) async -> [SourceHit] {
        // Same tokenization as library search (P1-7): Chinese terms
        // match by substring/subsequence, single CJK characters count.
        let keywords = LibrarySearch.terms(from: query)
        guard !keywords.isEmpty else { return [] }

        let recordings = store.list()
        var scored: [(score: Int, hit: SourceHit)] = []
        for rec in recordings where rec.id != excludeRecordingID {
            let dir = store.directory(for: rec)
            let minutes = store.loadMinutesMarkdown(in: dir)
            let segments = store.loadSegments(in: dir)
            let transcriptText = segments.map { $0.text }.joined(separator: " ")
            let haystack = "\(rec.title)\n\(rec.summary ?? "")\n\(minutes)\n\(transcriptText)".lowercased()

            let hitsCount = LibrarySearch.matchCount(indexText: haystack, terms: keywords)
            guard hitsCount > 0 else { continue }

            let snippetSource = !minutes.isEmpty ? minutes : (!rec.summary.isNilOrEmpty ? rec.summary! : transcriptText)
            let snippet = Self.extractSnippet(from: snippetSource, keywords: keywords, maxLength: 260)
            scored.append((hitsCount, SourceHit(
                sourceName: displayName,
                title: rec.title,
                snippet: snippet,
                url: nil
            )))
        }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map(\.hit)
    }

    private static func extractSnippet(from text: String, keywords: [String], maxLength: Int) -> String {
        let lower = text.lowercased()
        for kw in keywords {
            let needle = lower.contains(kw) ? kw : String(kw.prefix(1))
            if let range = lower.range(of: needle) {
                let idx = text.distance(from: text.startIndex, to: range.lowerBound)
                let startOffset = max(0, idx - 60)
                let start = text.index(text.startIndex, offsetBy: startOffset)
                let end = text.index(start, offsetBy: min(maxLength, text.distance(from: start, to: text.endIndex)))
                return String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
    }
}

/// Notion Integration search connector (`POST https://api.notion.com/v1/search`).
struct NotionKnowledgeSource: KnowledgeSource {
    let id = "notion"
    let displayName = "Notion"
    let token: String

    func search(query: String, limit: Int) async -> [SourceHit] {
        guard !token.isEmpty else { return [] }
        guard let url = URL(string: "https://api.notion.com/v1/search") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["query": query, "page_size": max(1, min(limit, 10))]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]]
        else { return [] }

        let topItems = Array(results.prefix(limit))
        return await withTaskGroup(of: (Int, SourceHit?).self) { group in
            for (idx, item) in topItems.enumerated() {
                group.addTask {
                    let title = Self.extractTitle(from: item) ?? "Notion Page"
                    let urlStr = item["url"] as? String
                    let objectType = (item["object"] as? String) ?? "page"
                    let edited = (item["last_edited_time"] as? String)?.prefix(10) ?? ""
                    let pageID = item["id"] as? String

                    var snippet = "[\(objectType)] \(edited)"
                    if idx < 2, objectType == "page", let pageID {
                        let body = await Self.fetchPageContent(pageID: pageID, token: token)
                        if !body.isEmpty { snippet = body }
                    }
                    return (idx, SourceHit(
                        sourceName: "Notion",
                        title: title,
                        snippet: snippet,
                        url: urlStr.flatMap(URL.init(string:))
                    ))
                }
            }
            var collected: [(Int, SourceHit)] = []
            for await (idx, hit) in group {
                if let hit { collected.append((idx, hit)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func fetchPageContent(pageID: String, token: String) async -> String {
        guard let url = URL(string: "https://api.notion.com/v1/blocks/\(pageID)/children?page_size=25") else {
            return ""
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let blocks = obj["results"] as? [[String: Any]]
        else { return "" }

        var lines: [String] = []
        for block in blocks {
            guard let type = block["type"] as? String,
                  let inner = block[type] as? [String: Any],
                  let rich = inner["rich_text"] as? [[String: Any]]
            else { continue }
            let text = rich.compactMap { $0["plain_text"] as? String }.joined()
            if !text.isEmpty { lines.append(text) }
        }
        return String(lines.joined(separator: " ").prefix(900))
    }

    static func testConnection(token: String) async -> (Bool, String) {
        guard !token.isEmpty, let url = URL(string: "https://api.notion.com/v1/users/me") else {
            return (false, "Token empty")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return code == 200 ? (true, "Notion Connected") : (false, "HTTP \(code)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private static func extractTitle(from item: [String: Any]) -> String? {
        if let props = item["properties"] as? [String: Any] {
            for (_, val) in props {
                if let prop = val as? [String: Any],
                   let titleArr = prop["title"] as? [[String: Any]] {
                    let joined = titleArr.compactMap { $0["plain_text"] as? String }.joined()
                    if !joined.isEmpty { return joined }
                }
            }
        }
        if let titleArr = item["title"] as? [[String: Any]] {
            let joined = titleArr.compactMap { $0["plain_text"] as? String }.joined()
            if !joined.isEmpty { return joined }
        }
        return nil
    }
}

/// Feishu / Lark Open Platform document search connector.
struct FeishuKnowledgeSource: KnowledgeSource {
    let id = "feishu"
    let displayName = "飞书文档"
    let appID: String
    let appSecret: String

    func search(query: String, limit: Int) async -> [SourceHit] {
        guard let token = await Self.fetchTenantToken(appID: appID, appSecret: appSecret),
              let url = URL(string: "https://open.feishu.cn/open-apis/suite/docs-api/search/object")
        else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["search_key": query, "count": max(1, min(limit, 10)), "offset": 0]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let docs = dataObj["docs_entities"] as? [[String: Any]]
        else { return [] }

        let topDocs = Array(docs.prefix(limit))
        return await withTaskGroup(of: (Int, SourceHit?).self) { group in
            for (idx, doc) in topDocs.enumerated() {
                group.addTask {
                    let title = (doc["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "飞书文档"
                    let docType = (doc["docs_type"] as? String) ?? "doc"
                    let docToken = (doc["docs_token"] as? String) ?? ""
                    let docURL = docToken.isEmpty ? nil : URL(string: "https://feishu.cn/\(docType)/\(docToken)")
                    var snippet = "[\(docType)] \(title)"
                    if idx < 2, !docToken.isEmpty, (docType == "docx" || docType == "doc") {
                        let body = await Self.fetchDocContent(docType: docType, docToken: docToken, tenantToken: token)
                        if !body.isEmpty { snippet = body }
                    }
                    return (idx, SourceHit(
                        sourceName: "飞书",
                        title: title,
                        snippet: snippet,
                        url: docURL
                    ))
                }
            }
            var collected: [(Int, SourceHit)] = []
            for await (idx, hit) in group {
                if let hit { collected.append((idx, hit)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func fetchDocContent(docType: String, docToken: String, tenantToken: String) async -> String {
        let endpoint = docType == "docx"
            ? "https://open.feishu.cn/open-apis/docx/v1/documents/\(docToken)/raw_content"
            : "https://open.feishu.cn/open-apis/doc/v2/\(docToken)/raw_content"
        guard let url = URL(string: endpoint) else { return "" }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Bearer \(tenantToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["code"] as? Int) == 0,
              let dataObj = obj["data"] as? [String: Any],
              let content = dataObj["content"] as? String
        else { return "" }
        return String(content.replacingOccurrences(of: "\n", with: " ").prefix(900))
    }

    static func testConnection(appID: String, appSecret: String) async -> (Bool, String) {
        if let token = await fetchTenantToken(appID: appID, appSecret: appSecret), !token.isEmpty {
            return (true, "Feishu Connected")
        }
        return (false, "Auth Failed")
    }

    private static func fetchTenantToken(appID: String, appSecret: String) async -> String? {
        guard !appID.isEmpty, !appSecret.isEmpty,
              let url = URL(string: "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal")
        else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["app_id": appID, "app_secret": appSecret])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["code"] as? Int) == 0
        else { return nil }
        return obj["tenant_access_token"] as? String
    }
}

/// Generic HTTP / MCP-bridge / external Agent search connector.
/// POSTs `{"query": "...", "limit": N}` and reads `hits` or `results`.
struct CustomHTTPKnowledgeSource: KnowledgeSource {
    let id = "custom-mcp"
    let displayName: String
    let endpoint: String
    let token: String

    func search(query: String, limit: Int) async -> [SourceHit] {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return []
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "limit": limit])

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (obj["hits"] as? [[String: Any]]) ?? (obj["results"] as? [[String: Any]])
        else { return [] }

        return list.prefix(limit).compactMap { item in
            let title = (item["title"] as? String) ?? displayName
            let snippet = (item["snippet"] as? String) ?? (item["content"] as? String) ?? ""
            guard !snippet.isEmpty || !title.isEmpty else { return nil }
            let urlStr = item["url"] as? String
            return SourceHit(
                sourceName: displayName,
                title: title,
                snippet: snippet,
                url: urlStr.flatMap(URL.init(string:))
            )
        }
    }

    static func testConnection(endpoint: String, token: String) async -> (Bool, String) {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return (false, "Invalid URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": "ping", "limit": 1])
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return (200..<300).contains(code) ? (true, "Custom Connected") : (false, "HTTP \(code)")
        } catch {
            return (false, error.localizedDescription)
        }
    }
}

/// Aggregates all configured data sources and runs parallel queries.
@MainActor
final class ConnectorRegistry {
    func activeSources(settings: AppSettings, store: RecordingStore, currentRecordingID: String?) -> [KnowledgeSource] {
        var sources: [KnowledgeSource] = []
        if settings.historySourceEnabled {
            sources.append(ResonaHistorySource(store: store, excludeRecordingID: currentRecordingID))
        }
        if settings.notionEnabled && !settings.notionToken.isEmpty {
            sources.append(NotionKnowledgeSource(token: settings.notionToken))
        }
        if settings.feishuEnabled && !settings.feishuAppID.isEmpty && !settings.feishuAppSecret.isEmpty {
            sources.append(FeishuKnowledgeSource(appID: settings.feishuAppID, appSecret: settings.feishuAppSecret))
        }
        if settings.customConnectorEnabled && !settings.customConnectorURL.isEmpty {
            let name = settings.customConnectorName.trimmingCharacters(in: .whitespacesAndNewlines)
            sources.append(CustomHTTPKnowledgeSource(
                displayName: name.isEmpty ? "MCP / Agent" : name,
                endpoint: settings.customConnectorURL,
                token: settings.customConnectorToken
            ))
        }
        return sources
    }

    func searchAll(
        query: String,
        settings: AppSettings,
        store: RecordingStore,
        currentRecordingID: String?,
        perSourceLimit: Int = 3
    ) async -> [SourceHit] {
        let sources = activeSources(settings: settings, store: store, currentRecordingID: currentRecordingID)
        guard !sources.isEmpty else { return [] }
        return await withTaskGroup(of: [SourceHit].self) { group in
            for source in sources {
                group.addTask {
                    await source.search(query: query, limit: perSourceLimit)
                }
            }
            var all: [SourceHit] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            return all
        }
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        self?.isEmpty ?? true
    }
}
