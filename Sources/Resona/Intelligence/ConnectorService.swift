import Foundation

/// A single snippet returned by any external or local data source connector.
struct SourceHit: Identifiable, Equatable {
    let id = UUID()
    let sourceName: String
    let title: String
    let snippet: String
    let url: URL?
}

/// Pluggable data-source protocol: Resona History, Notion, Feishu, or
/// a custom HTTP search endpoint all implement this interface.
/// Search returns a distinguishable outcome — hits, empty, or
/// failed(reason) — never a silent empty array (P1-6).
protocol KnowledgeSource: Sendable {
    var id: String { get }
    var displayName: String { get }
    func search(query: String, limit: Int) async -> SourceSearchOutcome<SourceHit>
}

/// Searches Resona's own recorded meetings, memos, summaries, and
/// minutes through the library's in-memory history index. Bounded:
/// one index scan, at most `limit` hits, no per-query disk reads.
struct ResonaHistorySource: KnowledgeSource, @unchecked Sendable {
    let id = "resona-history"
    let displayName = "Resona 历史记录"
    private let queryIndex: @MainActor (String, String?, Int) -> [(title: String, snippet: String)]
    private let excludeRecordingID: String?

    init(
        queryIndex: @escaping @MainActor (String, String?, Int) -> [(title: String, snippet: String)],
        excludeRecordingID: String? = nil
    ) {
        self.queryIndex = queryIndex
        self.excludeRecordingID = excludeRecordingID
    }

    func search(query: String, limit: Int) async -> SourceSearchOutcome<SourceHit> {
        let found = await queryIndex(query, excludeRecordingID, limit)
        guard !found.isEmpty else { return .empty }
        return .hits(found.map {
            SourceHit(sourceName: displayName, title: $0.title, snippet: $0.snippet, url: nil)
        })
    }
}

/// Notion Integration search connector (`POST https://api.notion.com/v1/search`).
struct NotionKnowledgeSource: KnowledgeSource {
    let id = "notion"
    let displayName = "Notion"
    let token: String

    func search(query: String, limit: Int) async -> SourceSearchOutcome<SourceHit> {
        guard !token.isEmpty else { return .failed(.notConfigured) }
        guard let url = URL(string: "https://api.notion.com/v1/search") else {
            return .failed(.invalidResponse)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["query": query, "page_size": max(1, min(limit, 10))]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        do {
            let (body, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else { return .failed(.http(code)) }
            data = body
        } catch {
            return .failed(.network(error.localizedDescription))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]]
        else { return .failed(.invalidResponse) }
        guard !results.isEmpty else { return .empty }

        let topItems = Array(results.prefix(limit))
        let hits = await withTaskGroup(of: (Int, SourceHit?).self) { group in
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
        return hits.isEmpty ? .empty : .hits(hits)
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

    func search(query: String, limit: Int) async -> SourceSearchOutcome<SourceHit> {
        guard !appID.isEmpty, !appSecret.isEmpty else { return .failed(.notConfigured) }
        guard let token = await Self.fetchTenantToken(appID: appID, appSecret: appSecret) else {
            return .failed(.network("Feishu auth failed"))
        }
        guard let url = URL(string: "https://open.feishu.cn/open-apis/suite/docs-api/search/object")
        else { return .failed(.invalidResponse) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["search_key": query, "count": max(1, min(limit, 10)), "offset": 0]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        do {
            let (body, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else { return .failed(.http(code)) }
            data = body
        } catch {
            return .failed(.network(error.localizedDescription))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = obj["data"] as? [String: Any],
              let docs = dataObj["docs_entities"] as? [[String: Any]]
        else { return .failed(.invalidResponse) }
        guard !docs.isEmpty else { return .empty }

        let topDocs = Array(docs.prefix(limit))
        let hits = await withTaskGroup(of: (Int, SourceHit?).self) { group in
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
        return hits.isEmpty ? .empty : .hits(hits)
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

    private actor TenantTokenCache {
        private struct Entry {
            let token: String
            let expiresAt: Date
        }
        private var cache: [String: Entry] = [:]

        func token(for appID: String) -> String? {
            guard let entry = cache[appID], Date() < entry.expiresAt else {
                cache.removeValue(forKey: appID)
                return nil
            }
            return entry.token
        }

        func store(_ token: String, appID: String, ttlSeconds: TimeInterval) {
            let effectiveTTL = max(60, ttlSeconds - 120)
            cache[appID] = Entry(token: token, expiresAt: Date().addingTimeInterval(effectiveTTL))
        }

        func invalidate(appID: String) {
            cache.removeValue(forKey: appID)
        }
    }

    private static let tokenCache = TenantTokenCache()

    private static func fetchTenantToken(appID: String, appSecret: String, forceRefresh: Bool = false) async -> String? {
        guard !appID.isEmpty, !appSecret.isEmpty,
              let url = URL(string: "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal")
        else { return nil }
        let cacheKey = "\(appID):\(appSecret.hashValue)"
        if !forceRefresh, let cached = await tokenCache.token(for: cacheKey) {
            return cached
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["app_id": appID, "app_secret": appSecret])
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["code"] as? Int) == 0,
              let token = obj["tenant_access_token"] as? String
        else {
            await tokenCache.invalidate(appID: cacheKey)
            return nil
        }
        let expire = (obj["expire"] as? Double) ?? 7200
        await tokenCache.store(token, appID: cacheKey, ttlSeconds: expire)
        return token
    }
}

/// Generic custom HTTP search endpoint (webhook-style bridge; this
/// is plain HTTP POST, *not* the MCP protocol — naming corrected in
/// the intelligence slice, preference keys unchanged).
/// POSTs `{"query": "...", "limit": N}` and reads `hits` or `results`.
struct CustomHTTPKnowledgeSource: KnowledgeSource {
    let id = "custom-http"
    let displayName: String
    let endpoint: String
    let token: String

    func search(query: String, limit: Int) async -> SourceSearchOutcome<SourceHit> {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "http" || url.scheme == "https"
        else { return .failed(.notConfigured) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "limit": limit])

        let data: Data
        do {
            let (body, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else { return .failed(.http(code)) }
            data = body
        } catch {
            return .failed(.network(error.localizedDescription))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (obj["hits"] as? [[String: Any]]) ?? (obj["results"] as? [[String: Any]])
        else { return .failed(.invalidResponse) }

        let hits = list.prefix(limit).compactMap { item -> SourceHit? in
            let title = (item["title"] as? String) ?? displayName
            // Cap like Notion/Feishu snippets: an endpoint must not
            // stuff unbounded content into the LLM prompt.
            let snippet = String(((item["snippet"] as? String)
                ?? (item["content"] as? String) ?? "").prefix(900))
            guard !snippet.isEmpty || !title.isEmpty else { return nil }
            let urlStr = item["url"] as? String
            return SourceHit(
                sourceName: displayName,
                title: title,
                snippet: snippet,
                url: urlStr.flatMap(URL.init(string:))
            )
        }
        return hits.isEmpty ? .empty : .hits(hits)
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

/// One registered connector (blueprint §3.1). Adding a connector =
/// a `KnowledgeSource` implementation + one descriptor line here;
/// assembly, timeout, and failure aggregation are registry concerns,
/// and neither Scout/Copilot nor the store gain a branch. Settings
/// fields are still hand-rendered per connector in the settings tab
/// (generic field rendering is presentation-slice work).
struct ConnectorDescriptor {
    let id: String
    /// Build the source when enabled + configured, nil otherwise.
    let make: (AppSettings, ConnectorContext) -> KnowledgeSource?
    /// Connection test for the settings tab, nil when not applicable.
    var test: ((AppSettings) async -> (Bool, String))? = nil
}

/// Narrow context handed to connector factories: the library history
/// index query. Connectors never see the store or the selection.
struct ConnectorContext {
    let historyQuery: @MainActor (String, String?, Int) -> [(title: String, snippet: String)]
    let currentRecordingID: String?
}

enum ConnectorDescriptors {
    static let all: [ConnectorDescriptor] = [
        ConnectorDescriptor(
            id: "resona-history",
            make: { settings, context in
                guard settings.historySourceEnabled else { return nil }
                return ResonaHistorySource(
                    queryIndex: context.historyQuery,
                    excludeRecordingID: context.currentRecordingID)
            }),
        ConnectorDescriptor(
            id: "notion",
            make: { settings, _ in
                guard settings.notionEnabled, !settings.notionToken.isEmpty else { return nil }
                return NotionKnowledgeSource(token: settings.notionToken)
            },
            test: { settings in
                await NotionKnowledgeSource.testConnection(token: settings.notionToken)
            }),
        ConnectorDescriptor(
            id: "feishu",
            make: { settings, _ in
                guard settings.feishuEnabled,
                      !settings.feishuAppID.isEmpty,
                      !settings.feishuAppSecret.isEmpty else { return nil }
                return FeishuKnowledgeSource(
                    appID: settings.feishuAppID, appSecret: settings.feishuAppSecret)
            },
            test: { settings in
                await FeishuKnowledgeSource.testConnection(
                    appID: settings.feishuAppID, appSecret: settings.feishuAppSecret)
            }),
        ConnectorDescriptor(
            id: "custom-http",
            make: { settings, _ in
                guard settings.customConnectorEnabled,
                      !settings.customConnectorURL.isEmpty else { return nil }
                let name = settings.customConnectorName
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return CustomHTTPKnowledgeSource(
                    displayName: name.isEmpty ? "自定义 HTTP 接口" : name,
                    endpoint: settings.customConnectorURL,
                    token: settings.customConnectorToken)
            },
            test: { settings in
                await CustomHTTPKnowledgeSource.testConnection(
                    endpoint: settings.customConnectorURL,
                    token: settings.customConnectorToken)
            }),
    ]

    static func descriptor(id: String) -> ConnectorDescriptor? {
        all.first { $0.id == id }
    }
}

/// Aggregates all configured data sources and runs parallel queries
/// with a uniform per-source timeout: one slow or failing source
/// neither blocks nor silently empties the rest (failure isolation).
@MainActor
final class ConnectorRegistry {
    /// Per-source ceiling; sources also set their own request
    /// timeouts, this bounds the whole search incl. content fetches.
    static let sourceTimeoutSeconds: Double = 15

    func activeSources(
        settings: AppSettings,
        context: ConnectorContext,
        excluding excludingIDs: Set<String> = []
    ) -> [KnowledgeSource] {
        ConnectorDescriptors.all
            .filter { !excludingIDs.contains($0.id) }
            .compactMap { $0.make(settings, context) }
    }

    func searchAll(
        query: String,
        settings: AppSettings,
        context: ConnectorContext,
        perSourceLimit: Int = 3,
        excluding excludingIDs: Set<String> = []
    ) async -> ConnectorSearchReport<SourceHit> {
        let sources = activeSources(settings: settings, context: context, excluding: excludingIDs)
        guard !sources.isEmpty else { return ConnectorSearchReport() }
        let results = await withTaskGroup(
            of: (Int, String, String, SourceSearchOutcome<SourceHit>).self
        ) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    let outcome = await Self.withTimeout(seconds: Self.sourceTimeoutSeconds) {
                        await source.search(query: query, limit: perSourceLimit)
                    }
                    return (index, source.id, source.displayName, outcome)
                }
            }
            var collected: [(Int, String, String, SourceSearchOutcome<SourceHit>)] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }
        }
        return ConnectorAggregation.report(results.map {
            (sourceID: $0.1, sourceName: $0.2, outcome: $0.3)
        })
    }

    /// Race the search against a deadline; on timeout the source is
    /// reported failed(.timeout) and its task is cancelled.
    private static func withTimeout(
        seconds: Double,
        _ operation: @escaping @Sendable () async -> SourceSearchOutcome<SourceHit>
    ) async -> SourceSearchOutcome<SourceHit> {
        await withTaskGroup(of: SourceSearchOutcome<SourceHit>?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failed(.timeout)
        }
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        self?.isEmpty ?? true
    }
}


enum MinutesPushService {
    /// Create a Feishu Docx document with the recording title (returns document URL).
    static func pushMinutesToFeishu(
        title: String,
        markdown: String,
        appID: String,
        appSecret: String
    ) async throws -> URL {
        guard !appID.isEmpty, !appSecret.isEmpty else {
            throw NSError(domain: "ConnectorService", code: 401, userInfo: [NSLocalizedDescriptionKey: "Feishu credentials missing"])
        }
        guard let tokenURL = URL(string: "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal") else {
            throw URLError(.badURL)
        }
        var tokenReq = URLRequest(url: tokenURL)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = try JSONSerialization.data(withJSONObject: ["app_id": appID, "app_secret": appSecret])
        let (tData, _) = try await URLSession.shared.data(for: tokenReq)
        guard let tJson = try JSONSerialization.jsonObject(with: tData) as? [String: Any],
              let tenantToken = tJson["tenant_access_token"] as? String,
              !tenantToken.isEmpty
        else {
            throw NSError(domain: "ConnectorService", code: 401, userInfo: [NSLocalizedDescriptionKey: "Failed to obtain Feishu tenant token"])
        }

        guard let createURL = URL(string: "https://open.feishu.cn/open-apis/docx/v1/documents") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: createURL)
        req.httpMethod = "POST"
        req.setValue("Bearer \(tenantToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["title": title.isEmpty ? "Resona Minutes" : title])
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docData = json["data"] as? [String: Any],
              let doc = docData["document"] as? [String: Any],
              let docID = doc["document_id"] as? String,
              let docURL = URL(string: "https://feishu.cn/docx/\(docID)")
        else {
            throw NSError(domain: "ConnectorService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Feishu document creation failed"])
        }
        _ = markdown
        return docURL
    }

    /// Create a Notion page under the first accessible parent page.
    static func pushMinutesToNotion(
        title: String,
        markdown: String,
        token: String
    ) async throws -> URL {
        guard !token.isEmpty else {
            throw NSError(domain: "ConnectorService", code: 401, userInfo: [NSLocalizedDescriptionKey: "Notion token missing"])
        }
        guard let searchURL = URL(string: "https://api.notion.com/v1/search") else { throw URLError(.badURL) }
        var searchReq = URLRequest(url: searchURL)
        searchReq.httpMethod = "POST"
        searchReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        searchReq.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        searchReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        searchReq.httpBody = try JSONSerialization.data(withJSONObject: ["filter": ["value": "page", "property": "object"], "page_size": 1])
        let (sData, _) = try await URLSession.shared.data(for: searchReq)
        guard let sJson = try JSONSerialization.jsonObject(with: sData) as? [String: Any],
              let results = sJson["results"] as? [[String: Any]],
              let parentID = results.first?["id"] as? String,
              let pageURL = URL(string: "https://api.notion.com/v1/pages")
        else {
            throw NSError(domain: "ConnectorService", code: 404, userInfo: [NSLocalizedDescriptionKey: "No accessible Notion parent page found"])
        }
        let paragraphs = markdown
            .split(separator: "\n")
            .prefix(40)
            .map { line -> [String: Any] in
                [
                    "object": "block",
                    "type": "paragraph",
                    "paragraph": [
                        "rich_text": [["type": "text", "text": ["content": String(line.prefix(1800))]]]
                    ]
                ]
            }
        var createReq = URLRequest(url: pageURL)
        createReq.httpMethod = "POST"
        createReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        createReq.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        createReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        createReq.httpBody = try JSONSerialization.data(withJSONObject: [
            "parent": ["page_id": parentID],
            "properties": ["title": ["title": [["text": ["content": title.isEmpty ? "Resona Minutes" : title]]]]],
            "children": paragraphs
        ])
        let (cData, _) = try await URLSession.shared.data(for: createReq)
        guard let cJson = try JSONSerialization.jsonObject(with: cData) as? [String: Any],
              let urlStr = cJson["url"] as? String,
              let outURL = URL(string: urlStr)
        else {
            throw NSError(domain: "ConnectorService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Notion page creation failed"])
        }
        return outURL
    }
}
