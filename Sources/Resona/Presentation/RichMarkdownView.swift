import SwiftUI

/// Lightweight block-level Markdown renderer tailored for Resona Smart Minutes,
/// insights, Q&A answers, sprouts, and pet chat bubbles.
struct RichMarkdownView: View {
    struct Style: Equatable {
        let isCompact: Bool
        let primaryText: Color
        let secondaryText: Color
        let accent: Color
        let quoteFill: Color
        let codeFill: Color
        let tableHeaderFill: Color
        let tableStripeFill: Color
        let dividerColor: Color
        let blockSpacing: CGFloat

        static let document = Style(
            isCompact: false,
            primaryText: .primary,
            secondaryText: .secondary,
            accent: Theme.accent,
            quoteFill: Theme.accentTint,
            codeFill: Theme.subtleFill,
            tableHeaderFill: Theme.accentTint,
            tableStripeFill: Theme.subtleFill,
            dividerColor: Theme.hairline,
            blockSpacing: 10
        )

        static func compact(
            primaryText: Color = .primary,
            secondaryText: Color = .secondary,
            accent: Color = Theme.accent,
            surfaceTint: Color = Theme.subtleFill,
            hairline: Color = Theme.hairline
        ) -> Style {
            Style(
                isCompact: true,
                primaryText: primaryText,
                secondaryText: secondaryText,
                accent: accent,
                quoteFill: accent.opacity(0.10),
                codeFill: surfaceTint,
                tableHeaderFill: accent.opacity(0.12),
                tableStripeFill: surfaceTint,
                dividerColor: hairline,
                blockSpacing: 5
            )
        }
    }

    let markdown: String
    let style: Style
    let searchQuery: String
    var onToggleTodo: ((Int, String) -> Void)?

    /// Parsed blocks, cached across body evaluations. Parsing used
    /// to run inline in `body` (and every block built an
    /// AttributedString) inside a non-lazy VStack: a daily 所见
    /// record is ~300 OCR entries / hundreds of KB, so any
    /// @Published change anywhere re-parsed and re-laid-out the
    /// whole document on the main thread — the page-switch freeze.
    /// Now: parse once per markdown change, off-main when large,
    /// render lazy — and the parse survives view recreation in a
    /// small shared cache, resolved in init, so switching back
    /// to a viewed document renders blocks in the first frame
    /// instead of flashing the plain-text prefix while an async
    /// re-parse runs (Carlton, 2026-12-25). 所见 documents take
    /// the SeenTimelineView path and never reach here whole.
    @State private var blocks: [Block]
    @State private var parsedMarkdown: String

    init(
        markdown: String,
        style: Style = .document,
        searchQuery: String = "",
        onToggleTodo: ((Int, String) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.style = style
        self.searchQuery = searchQuery
        self.onToggleTodo = onToggleTodo
        if let cached = Self.cachedBlocks(for: markdown) {
            _blocks = State(initialValue: cached)
            _parsedMarkdown = State(initialValue: markdown)
        } else if markdown.count < 20_000 {
            let parsed = Self.parseBlocks(markdown)
            Self.storeBlocks(parsed, for: markdown)
            _blocks = State(initialValue: parsed)
            _parsedMarkdown = State(initialValue: markdown)
        } else {
            _blocks = State(initialValue: [])
            _parsedMarkdown = State(initialValue: "")
        }
    }

    /// Last-few parsed documents. Exact-string keyed with a
    /// count pre-check, like MinutesTimelineCache; lock-guarded
    /// because view init is not main-actor annotated.
    private static let blockCacheLock = NSLock()
    private nonisolated(unsafe) static var blockCache:
        [(markdown: String, blocks: [Block])] = []

    private static func cachedBlocks(
        for markdown: String) -> [Block]? {
        blockCacheLock.lock()
        defer { blockCacheLock.unlock() }
        guard let hit = blockCache.firstIndex(where: {
            $0.markdown.utf8.count == markdown.utf8.count
                && $0.markdown.utf8.elementsEqual(markdown.utf8)
        }) else { return nil }
        let found = blockCache.remove(at: hit)
        blockCache.append(found)
        return found.blocks
    }

    private static func storeBlocks(
        _ blocks: [Block], for markdown: String) {
        blockCacheLock.lock()
        defer { blockCacheLock.unlock() }
        blockCache.removeAll {
            $0.markdown.utf8.count == markdown.utf8.count
                && $0.markdown.utf8.elementsEqual(markdown.utf8)
        }
        blockCache.append((markdown, blocks))
        while blockCache.count > 6 { blockCache.removeFirst() }
    }

    private enum Block: Identifiable, Sendable {
        case heading(id: Int, level: Int, text: String)
        case quote(id: Int, text: String)
        case todo(id: Int, lineIndex: Int, checked: Bool, text: String)
        case bullet(id: Int, indent: Int, text: String)
        case ordered(id: Int, indent: Int, marker: String, text: String)
        case paragraph(id: Int, text: String)
        case table(id: Int, headers: [String], rows: [[String]])
        case mermaid(id: Int, code: String)
        case code(id: Int, lang: String, code: String)
        case divider(id: Int)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .quote(let id, _),
                 .todo(let id, _, _, _),
                 .bullet(let id, _, _),
                 .ordered(let id, _, _, _),
                 .paragraph(let id, _),
                 .table(let id, _, _),
                 .mermaid(let id, _),
                 .code(let id, _, _),
                 .divider(let id):
                return id
            }
        }
    }

    /// Parse once per markdown change. Deliberately not
    /// `.task(id:)`: SwiftUI cancels that task whenever the
    /// view identity churns (frequent @Published updates from
    /// the pet/session), which could leave blocks empty and
    /// the minutes page blank forever. Small documents parse
    /// synchronously; large ones off-main, landing only if
    /// still current.
    private func parseIfNeeded() {
        guard parsedMarkdown != markdown else { return }
        let source = markdown
        // Viewed before: swap in the same beat, no placeholder.
        if let cached = Self.cachedBlocks(for: source) {
            blocks = cached
            parsedMarkdown = source
            return
        }
        if source.count < 20_000 {
            blocks = Self.parseBlocks(source)
            parsedMarkdown = source
            Self.storeBlocks(blocks, for: source)
            return
        }
        // First sight of a large document: keep the previous
        // blocks on screen (or the plain-text prefix when there
        // are none) until the off-main parse lands in one beat.
        Task { @MainActor in
            let parsed = await Task.detached(
                priority: .userInitiated) {
                Self.parseBlocks(source)
            }.value
            Self.storeBlocks(parsed, for: source)
            guard markdown == source else { return }
            blocks = parsed
            parsedMarkdown = source
        }
    }

    var body: some View {
        Group {
            if style.isCompact {
                VStack(alignment: .leading, spacing: style.blockSpacing) {
                    blockList
                }
            } else {
                LazyVStack(alignment: .leading, spacing: style.blockSpacing) {
                    blockList
                }
            }
        }
        .onAppear { parseIfNeeded() }
        .onChange(of: markdown) { parseIfNeeded() }
    }

    @ViewBuilder
    private var blockList: some View {
        // Never blank: while a large document parses (or if
        // parsing ever yields nothing), show plain text.
        if blocks.isEmpty,
           markdown.contains(where: { !$0.isWhitespace }) {
            Text(String(markdown.prefix(4_000)))
                .font(bodyFont)
                .foregroundStyle(style.primaryText)
                .lineSpacing(style.isCompact ? 2.5 : 3.5)
                .textSelection(.enabled)
        }
        ForEach(blocks) { block in
            switch block {
            case .heading(_, let level, let text):
                VStack(alignment: .leading, spacing: 4) {
                    inlineMarkdown(text)
                        .font(headingFont(level: level))
                        .foregroundStyle(style.primaryText)
                        .textSelection(.enabled)
                }
                .padding(.top, style.isCompact ? 2 : (level <= 2 ? 6 : 2))

            case .quote(_, let text):
                HStack(spacing: style.isCompact ? 8 : 10) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(style.accent)
                        .frame(width: 3)
                    inlineMarkdown(text)
                        .font(bodyFont)
                        .foregroundStyle(style.primaryText)
                        .lineSpacing(style.isCompact ? 2.5 : 3.5)
                        .textSelection(.enabled)
                }
                .padding(style.isCompact ? 8 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.quoteFill,
                            in: RoundedRectangle(cornerRadius: style.isCompact ? 8 : 10,
                                                 style: .continuous))

            case .todo(_, let lineIndex, let checked, let text):
                HStack(alignment: .top, spacing: 8) {
                    if let onToggleTodo {
                        Button {
                            onToggleTodo(lineIndex, text)
                        } label: {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(bodyFont)
                                .foregroundStyle(checked ? Theme.memoAccent : style.accent)
                                .padding(.top, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(bodyFont)
                            .foregroundStyle(checked ? Theme.memoAccent : style.accent)
                            .padding(.top, 2)
                    }
                    inlineMarkdown(text)
                        .font(bodyFont)
                        .strikethrough(checked, color: style.secondaryText)
                        .foregroundStyle(checked ? style.secondaryText : style.primaryText)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                }

            case .bullet(_, let indent, let text):
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(indent == 0 ? style.accent : style.secondaryText)
                        .frame(width: indent == 0 ? 5 : 4, height: indent == 0 ? 5 : 4)
                        .padding(.top, 7)
                    inlineMarkdown(text)
                        .font(bodyFont)
                        .foregroundStyle(style.primaryText)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                }
                .padding(.leading, CGFloat(indent) * 14)

            case .ordered(_, let indent, let marker, let text):
                HStack(alignment: .top, spacing: 6) {
                    Text(marker)
                        .font(bodyFont.monospacedDigit().weight(.semibold))
                        .foregroundStyle(style.accent)
                    inlineMarkdown(text)
                        .font(bodyFont)
                        .foregroundStyle(style.primaryText)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                }
                .padding(.leading, CGFloat(indent) * 14)

            case .paragraph(_, let text):
                inlineMarkdown(text)
                    .font(bodyFont)
                    .foregroundStyle(style.primaryText)
                    .lineSpacing(style.isCompact ? 2.5 : 3.5)
                    .textSelection(.enabled)

            case .table(_, let headers, let rows):
                tableView(headers: headers, rows: rows)

            case .mermaid(_, let code):
                mermaidFlowCard(code: code)

            case .code(_, let lang, let code):
                VStack(alignment: .leading, spacing: 4) {
                    if !lang.isEmpty {
                        Text(lang.uppercased())
                            .font(Theme.TypeScale.metaCaptionSemibold)
                            .foregroundStyle(style.secondaryText)
                    }
                    Text(code)
                        .font(Theme.TypeScale.codeBlock)
                        .foregroundStyle(style.primaryText)
                        .textSelection(.enabled)
                }
                .padding(style.isCompact ? 9 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(style.codeFill,
                            in: RoundedRectangle(cornerRadius: style.isCompact ? 8 : 10,
                                                 style: .continuous))

            case .divider:
                Divider().opacity(0.6).padding(.vertical, style.isCompact ? 2 : 4)
            }
        }
    }

    private var bodyFont: Font {
        style.isCompact ? Theme.TypeScale.compactReading : Theme.TypeScale.readingBody
    }

    private func headingFont(level: Int) -> Font {
        if style.isCompact {
            switch level {
            case 1: return Theme.TypeScale.sectionTitle
            case 2: return Theme.TypeScale.listTitleSemibold
            default: return Theme.TypeScale.uiControlSemibold
            }
        }
        switch level {
        case 1: return Theme.TypeScale.docH1
        case 2: return Theme.TypeScale.docH2
        default: return Theme.TypeScale.sectionTitle
        }
    }

    /// Inline-markdown results cached by text: the same lines
    /// re-render on every scroll/state change, and
    /// AttributedString(markdown:) is a full parse per line.
    private static let inlineCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 2000
        return cache
    }()

    static func inlineText(_ text: String, searchQuery: String = "") -> Text {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty, let cached = inlineCache.object(forKey: text as NSString) {
            return Text(AttributedString(cached))
        }
        let processed = TimestampCitationPolicy.linkifyTimestamps(in: text)
        let opts = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        var attr = (try? AttributedString(markdown: processed, options: opts))
            ?? AttributedString(text)
        if q.isEmpty {
            inlineCache.setObject(NSAttributedString(attr), forKey: text as NSString)
            return Text(attr)
        }
        let plain = String(attr.characters)
        var cursor = plain.startIndex
        let lowerPlain = plain.lowercased()
        let lowerQ = q.lowercased()
        while let range = lowerPlain.range(of: lowerQ, range: cursor..<lowerPlain.endIndex) {
            let startOffset = plain.distance(from: plain.startIndex, to: range.lowerBound)
            let len = plain.distance(from: range.lowerBound, to: range.upperBound)
            let aStart = attr.index(attr.startIndex, offsetByCharacters: startOffset)
            let aEnd = attr.index(aStart, offsetByCharacters: len)
            attr[aStart..<aEnd].backgroundColor = Color.yellow.opacity(0.42)
            attr[aStart..<aEnd].foregroundColor = .primary
            cursor = range.upperBound
        }
        return Text(attr)
    }

    private func inlineMarkdown(_ text: String) -> Text {
        Self.inlineText(text, searchQuery: searchQuery)
    }

    private func tableView(headers: [String], rows: [[String]]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                    inlineMarkdown(header)
                        .font(Theme.TypeScale.tableHeader)
                        .foregroundStyle(style.primaryText)
                        .padding(.horizontal, style.isCompact ? 8 : 10)
                        .padding(.vertical, style.isCompact ? 6 : 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(style.tableHeaderFill)

            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                Divider().opacity(0.45)
                HStack(spacing: 0) {
                    ForEach(0..<headers.count, id: \.self) { cIdx in
                        let cell = cIdx < row.count ? row[cIdx] : ""
                        inlineMarkdown(cell)
                            .font(Theme.TypeScale.tableCell)
                            .foregroundStyle(style.secondaryText)
                            .padding(.horizontal, style.isCompact ? 8 : 10)
                            .padding(.vertical, style.isCompact ? 5 : 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(rIdx % 2 == 1 ? style.tableStripeFill : Color.clear)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(style.dividerColor, lineWidth: 1)
        )
    }

    private struct MermaidEdge: Identifiable {
        let id: Int
        let from: String
        let label: String?
        let to: String
    }

    private func mermaidFlowCard(code: String) -> some View {
        let graph = parseMermaidGraph(code)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(Theme.accent)
                Text("Flowchart")
                    .font(Theme.TypeScale.toolbarActionSemibold)
                    .foregroundStyle(Theme.accent)
            }

            if !graph.isBranching, !graph.linearSteps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(graph.linearSteps.enumerated()), id: \.offset) { idx, label in
                            mermaidNodePill(label)
                            if idx < graph.linearSteps.count - 1 {
                                Image(systemName: "arrow.right")
                                    .font(Theme.TypeScale.metaCaptionSemibold)
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else if !graph.edges.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(graph.edges) { edge in
                        HStack(spacing: 6) {
                            mermaidNodePill(edge.from)
                            if let lbl = edge.label, !lbl.isEmpty {
                                Text(lbl)
                                    .font(Theme.TypeScale.metaCaptionMedium)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Theme.subtleFill, in: Capsule())
                            }
                            Image(systemName: "arrow.right")
                                .font(Theme.TypeScale.metaCaptionSemibold)
                                .foregroundStyle(Theme.accent)
                            mermaidNodePill(edge.to)
                        }
                    }
                }
            } else {
                Text(code)
                    .font(Theme.TypeScale.codeBlock)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.subtleAccentGradient,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.accentBorder, lineWidth: 1)
        )
    }

    private func mermaidNodePill(_ label: String) -> some View {
        Text(label)
            .font(Theme.TypeScale.toolbarAction)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Theme.surface,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Theme.accentBorder, lineWidth: 1)
            )
    }

    private func parseMermaidGraph(_ code: String) -> (edges: [MermaidEdge], linearSteps: [String], isBranching: Bool) {
        var edges: [MermaidEdge] = []
        var labels: [String: String] = [:]
        var outDegrees: [String: Int] = [:]
        var inDegrees: [String: Int] = [:]
        var nextID = 0

        for rawLine in code.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("flowchart") || line.hasPrefix("graph")
                || line.hasPrefix("%%") || line.hasPrefix("subgraph") || line == "end" {
                continue
            }
            let parts = line.components(separatedBy: "-->")
            guard parts.count > 1 else { continue }
            var chainNodes: [(name: String, incomingLabel: String?)] = []
            for (idx, rawPart) in parts.enumerated() {
                let (clean, edgeLabel) = cleanMermaidNode(rawPart, labels: &labels, hasEdgePrefix: idx > 0)
                if !clean.isEmpty {
                    chainNodes.append((clean, edgeLabel))
                }
            }
            for i in 0..<(max(0, chainNodes.count - 1)) {
                let from = chainNodes[i].name
                let to = chainNodes[i + 1].name
                let label = chainNodes[i + 1].incomingLabel
                edges.append(MermaidEdge(id: nextID, from: from, label: label, to: to))
                nextID += 1
                outDegrees[from, default: 0] += 1
                inDegrees[to, default: 0] += 1
            }
        }
        let isBranching = outDegrees.values.contains(where: { $0 > 1 })
            || inDegrees.values.contains(where: { $0 > 1 })
            || edges.contains(where: { $0.label != nil })
        var linear: [String] = []
        if !isBranching {
            for edge in edges {
                if !linear.contains(edge.from) { linear.append(edge.from) }
                if !linear.contains(edge.to) { linear.append(edge.to) }
            }
        }
        return (edges, linear, isBranching)
    }

    private func cleanMermaidNode(_ raw: String, labels: inout [String: String], hasEdgePrefix: Bool) -> (String, String?) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        var edgeLabel: String?
        if hasEdgePrefix, s.hasPrefix("|") {
            let afterFirst = s.dropFirst()
            if let endPipe = afterFirst.firstIndex(of: "|") {
                edgeLabel = String(afterFirst[..<endPipe]).trimmingCharacters(in: .whitespaces)
                s = String(afterFirst[afterFirst.index(after: endPipe)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        for (open, close) in [("[", "]"), ("(", ")"), ("{", "}")] {
            if let o = s.firstIndex(of: Character(open)),
               let c = s.lastIndex(of: Character(close)), o < c {
                let id = String(s[..<o]).trimmingCharacters(in: .whitespaces)
                let label = String(s[s.index(after: o)..<c])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' [](){}"))
                if !id.isEmpty && !label.isEmpty { labels[id] = label }
                return (label.isEmpty ? id : label, edgeLabel)
            }
        }
        return (labels[s] ?? s, edgeLabel)
    }

    // Pure text parsing, run in a detached task: nonisolated
    // so the Swift 6 language mode accepts the call.
    private nonisolated static func parseBlocks(
        _ md: String) -> [Block] {
        let lines = md.components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0
        var nextID = 0
        func allocID() -> Int { defer { nextID += 1 }; return nextID }

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            // Fenced code / mermaid block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased()
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                i += 1
                let code = codeLines.joined(separator: "\n")
                if lang == "mermaid" {
                    blocks.append(.mermaid(id: allocID(), code: code))
                } else {
                    blocks.append(.code(id: allocID(), lang: lang, code: code))
                }
                continue
            }

            // Divider
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.divider(id: allocID()))
                i += 1
                continue
            }

            // Headings
            if trimmed.hasPrefix("#### ") {
                blocks.append(.heading(id: allocID(), level: 4, text: String(trimmed.dropFirst(5))))
                i += 1; continue
            }
            if trimmed.hasPrefix("### ") {
                blocks.append(.heading(id: allocID(), level: 3, text: String(trimmed.dropFirst(4))))
                i += 1; continue
            }
            if trimmed.hasPrefix("## ") {
                blocks.append(.heading(id: allocID(), level: 2, text: String(trimmed.dropFirst(3))))
                i += 1; continue
            }
            if trimmed.hasPrefix("# ") {
                blocks.append(.heading(id: allocID(), level: 1, text: String(trimmed.dropFirst(2))))
                i += 1; continue
            }

            // Blockquote
            if trimmed.hasPrefix("> ") {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("> ") {
                    quoteLines.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst(2)))
                    i += 1
                }
                blocks.append(.quote(id: allocID(), text: quoteLines.joined(separator: "\n")))
                continue
            }

            // Markdown table
            if trimmed.hasPrefix("|") && i + 1 < lines.count
                && isTableSeparatorLine(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(splitTableRow(lines[i]))
                    i += 1
                }
                blocks.append(.table(id: allocID(), headers: headers, rows: rows))
                continue
            }

            let leadingSpaces = lines[i].prefix(while: { $0 == " " }).count
            let indentLevel = min(3, leadingSpaces / 2)

            // Checklist
            if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                let checked = !trimmed.hasPrefix("- [ ] ")
                blocks.append(.todo(id: allocID(), lineIndex: i, checked: checked, text: String(trimmed.dropFirst(6))))
                i += 1; continue
            }

            // Bullet
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                blocks.append(.bullet(id: allocID(), indent: indentLevel, text: String(trimmed.dropFirst(2))))
                i += 1; continue
            }

            // Ordered list (`1. ...`, `2) ...`)
            if let dot = parseOrderedListPrefix(trimmed) {
                blocks.append(.ordered(id: allocID(), indent: indentLevel, marker: dot.marker, text: dot.body))
                i += 1; continue
            }

            blocks.append(.paragraph(id: allocID(), text: trimmed))
            i += 1
        }
        return blocks
    }

    private nonisolated static func isTableSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("---") else { return false }
        let cells = splitTableRow(trimmed)
        return !cells.isEmpty && cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "")
                .trimmingCharacters(in: .whitespaces)
            return stripped.count >= 3 && stripped.allSatisfy({ $0 == "-" })
        }
    }

    private nonisolated static func parseOrderedListPrefix(_ line: String) -> (marker: String, body: String)? {
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex, idx < line.endIndex else { return nil }
        let sep = line[idx]
        guard sep == "." || sep == ")" else { return nil }
        let afterSep = line.index(after: idx)
        guard afterSep < line.endIndex, line[afterSep] == " " else { return nil }
        let marker = "\(line[..<idx])."
        let body = String(line[line.index(after: afterSep)...])
        return (marker, body)
    }

    private nonisolated static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
