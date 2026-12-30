import Foundation

/// Multi-format transcript, subtitle, and Word (.docx) exporter (pure Foundation).
enum TranscriptExporter {
    static func sanitizedFilename(_ raw: String, suffix: String = "", extension ext: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let replaced = raw.unicodeScalars.map {
            (forbidden.contains($0) || $0.value < 0x20) ? "-" : Character($0)
        }
        var stem = String(replaced)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        while stem.contains("--") {
            stem = stem.replacingOccurrences(of: "--", with: "-")
        }
        if stem.isEmpty { stem = "recording" }
        if !suffix.isEmpty {
            stem += "-\(suffix)"
        }
        return "\(stem).\(ext)"
    }

    static func srt(segments: [Segment], includeTranslation: Bool = true) -> String {
        let ordered = segments.sorted { $0.start < $1.start }
        var blocks: [String] = []
        blocks.reserveCapacity(ordered.count)
        for (idx, seg) in ordered.enumerated() {
            let startStr = formatSRTTime(max(0, seg.start))
            let endSec = max(seg.end, seg.start + 0.5)
            let endStr = formatSRTTime(endSec)
            let speakerPrefix = seg.speakerName.flatMap { $0.isEmpty ? nil : "[\($0)] " } ?? ""
            var textLines = ["\(speakerPrefix)\(seg.text)"]
            if includeTranslation,
               let tr = seg.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tr.isEmpty {
                textLines.append(tr)
            }
            blocks.append("\(idx + 1)\n\(startStr) --> \(endStr)\n\(textLines.joined(separator: "\n"))")
        }
        return blocks.joined(separator: "\n\n") + (blocks.isEmpty ? "" : "\n")
    }

    static func vtt(segments: [Segment], includeTranslation: Bool = true) -> String {
        let ordered = segments.sorted { $0.start < $1.start }
        var lines: [String] = ["WEBVTT", ""]
        for (idx, seg) in ordered.enumerated() {
            let startStr = formatVTTTime(max(0, seg.start))
            let endStr = formatVTTTime(max(seg.end, seg.start + 0.5))
            let speakerPrefix = seg.speakerName.flatMap { $0.isEmpty ? nil : "<v \($0)>" } ?? ""
            var block = "\(idx + 1)\n\(startStr) --> \(endStr)\n\(speakerPrefix)\(seg.text)"
            if includeTranslation,
               let tr = seg.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tr.isEmpty {
                block += "\n\(tr)"
            }
            lines.append(block)
        }
        return lines.joined(separator: "\n\n") + "\n"
    }

    static func plainText(
        recording: Recording,
        segments: [Segment],
        insight: Insight? = nil,
        scratchpad: String = "",
        qas: [QAEntry] = [],
        screenTexts: [ScreenTextEntry] = [],
        isChinese: Bool = true
    ) -> String {
        var out: [String] = [recording.title, ""]
        if let summary = recording.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            out.append(summary)
            out.append("")
        }
        if let insight {
            out.append(isChinese ? "【AI 摘要】" : "[AI Summary]")
            out.append(insight.summary)
            if !insight.tags.isEmpty {
                out.append((isChinese ? "标签: " : "Tags: ") + insight.tags.joined(separator: ", "))
            }
            if !insight.todos.isEmpty {
                out.append("")
                out.append(isChinese ? "【待办事项】" : "[Action Items]")
                for todo in insight.todos {
                    out.append("- \(todo)")
                }
            }
            out.append("")
        }
        let cleanScratchpad = scratchpad.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanScratchpad.isEmpty {
            out.append(isChinese ? "【手写要点】" : "[Scratchpad]")
            out.append(cleanScratchpad)
            out.append("")
        }
        if !qas.isEmpty {
            out.append(isChinese ? "【问答记录】" : "[Q&A]")
            for qa in qas.reversed() {
                out.append("Q: \(qa.question)")
                out.append("A: \(qa.answer)")
                out.append("")
            }
        }
        if !screenTexts.isEmpty {
            out.append(isChinese ? "【画面文字】" : "[Screen Context]")
            for entry in screenTexts {
                out.append("[\(entry.sourceLabel)] \(entry.text)")
            }
            out.append("")
        }
        let ordered = segments.sorted { $0.start < $1.start }
        if !ordered.isEmpty {
            out.append(isChinese ? "【逐字稿】" : "[Transcript]")
            out.append("")
            for seg in ordered {
                let speaker = (seg.speakerName?.isEmpty == false ? seg.speakerName : nil)
                    ?? (seg.track == .mic
                        ? (isChinese ? "我" : "Me")
                        : (isChinese ? "对方" : "Speaker"))
                out.append("[\(seg.timeLabel)] \(speaker): \(seg.text)")
                if let tr = seg.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !tr.isEmpty {
                    out.append("    \(tr)")
                }
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: - OOXML (.docx) generation

    private static let docxDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    static func docxXMLParts(
        recording: Recording,
        segments: [Segment],
        insight: Insight? = nil,
        minutesMarkdown: String = "",
        scratchpad: String = "",
        qas: [QAEntry] = [],
        screenTexts: [ScreenTextEntry] = [],
        isChinese: Bool = true
    ) -> [(path: String, xml: String)] {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
          <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Title">
            <w:name w:val="Title"/>
            <w:rPr><w:b/><w:sz w:val="36"/><w:color w:val="1E293B"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading1">
            <w:name w:val="Heading 1"/>
            <w:rPr><w:b/><w:sz w:val="28"/><w:color w:val="334155"/></w:rPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="Heading2">
            <w:name w:val="Heading 2"/>
            <w:rPr><w:b/><w:sz w:val="24"/><w:color w:val="475569"/></w:rPr>
          </w:style>
        </w:styles>
        """

        var bodyParagraphs: [String] = []
        bodyParagraphs.append(docxParagraph(recording.title, style: "Title"))

        let meta = "\(Self.docxDateFormatter.string(from: recording.startedAt)) · \(recording.kind.displayName(L10n(mode: isChinese ? "zh" : "en")))"
        bodyParagraphs.append(docxParagraph(meta, colorHex: "64748B", sizeHalfPts: 20))
        if let summary = recording.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            bodyParagraphs.append(docxParagraph(summary, colorHex: "334155"))
        }

        let cleanMinutes = MinutesSourceComposer.strippingManaged(from: minutesMarkdown)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanMinutes.isEmpty {
            bodyParagraphs.append(docxParagraph(isChinese ? "智能纪要" : "Smart Minutes", style: "Heading1"))
            for rawLine in cleanMinutes.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if line.hasPrefix("### ") {
                    bodyParagraphs.append(docxParagraph(String(line.dropFirst(4)), style: "Heading2"))
                } else if line.hasPrefix("## ") {
                    bodyParagraphs.append(docxParagraph(String(line.dropFirst(3)), style: "Heading2"))
                } else if line.hasPrefix("# ") {
                    bodyParagraphs.append(docxParagraph(String(line.dropFirst(2)), style: "Heading1"))
                } else {
                    let clean = stripMarkdownSyntax(line)
                    bodyParagraphs.append(docxParagraph(clean))
                }
            }
        }
        if let insight {
            bodyParagraphs.append(docxParagraph(isChinese ? "AI 洞察" : "AI Insight", style: "Heading1"))
            bodyParagraphs.append(docxParagraph(insight.summary))
            if !insight.tags.isEmpty {
                bodyParagraphs.append(docxParagraph((isChinese ? "标签：" : "Tags: ") + insight.tags.map { "#\($0)" }.joined(separator: "  "), colorHex: "475569", sizeHalfPts: 20))
            }
            if !insight.todos.isEmpty {
                bodyParagraphs.append(docxParagraph(isChinese ? "待办事项" : "Action Items", style: "Heading2"))
                for todo in insight.todos {
                    bodyParagraphs.append(docxParagraph("• \(todo)"))
                }
            }
            if !insight.ideas.isEmpty {
                bodyParagraphs.append(docxParagraph(isChinese ? "关键决定" : "Key Decisions", style: "Heading2"))
                for idea in insight.ideas {
                    bodyParagraphs.append(docxParagraph("• \(idea)"))
                }
            }
        }
        let cleanScratchpad = scratchpad.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanScratchpad.isEmpty {
            bodyParagraphs.append(docxParagraph(isChinese ? "手写要点" : "Scratchpad Notes", style: "Heading1"))
            bodyParagraphs.append(docxParagraph(cleanScratchpad))
        }
        if !qas.isEmpty {
            bodyParagraphs.append(docxParagraph(isChinese ? "问答记录" : "Q&A History", style: "Heading1"))
            for qa in qas.reversed() {
                bodyParagraphs.append(docxMixedParagraph(prefix: "Q: ", body: qa.question))
                bodyParagraphs.append(docxParagraph(qa.answer))
            }
        }
        if !screenTexts.isEmpty {
            bodyParagraphs.append(docxParagraph(isChinese ? "画面文字 / 所见记录" : "Screen Context", style: "Heading1"))
            for entry in screenTexts {
                bodyParagraphs.append(docxMixedParagraph(prefix: "[\(Self.docxDateFormatter.string(from: entry.capturedAt))] ", body: entry.sourceLabel))
                bodyParagraphs.append(docxParagraph(entry.text))
            }
        }

        let ordered = segments.sorted { $0.start < $1.start }
        if !ordered.isEmpty {
            bodyParagraphs.append(docxParagraph(isChinese ? "逐字稿" : "Transcript", style: "Heading1"))
        }
        for seg in ordered {
            let speaker = (seg.speakerName?.isEmpty == false ? seg.speakerName : nil)
                ?? seg.track.displayName(L10n(mode: isChinese ? "zh" : "en"))
            bodyParagraphs.append(
                docxMixedParagraph(
                    prefix: "[\(seg.timeLabel)] \(speaker)  ",
                    body: seg.text
                )
            )
            if let tr = seg.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tr.isEmpty {
                bodyParagraphs.append(docxParagraph("    \(tr)", colorHex: "475569", sizeHalfPts: 20))
            }
        }

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            \(bodyParagraphs.joined(separator: "\n    "))
            <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr>
          </w:body>
        </w:document>
        """
        return [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", rootRels),
            ("word/styles.xml", styles),
            ("word/document.xml", documentXML),
        ]
    }

    static func writeDOCX(
        recording: Recording,
        segments: [Segment],
        insight: Insight? = nil,
        minutesMarkdown: String = "",
        scratchpad: String = "",
        qas: [QAEntry] = [],
        screenTexts: [ScreenTextEntry] = [],
        isChinese: Bool = true,
        to destinationURL: URL
    ) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("resona-docx-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        for part in docxXMLParts(
            recording: recording,
            segments: segments,
            insight: insight,
            minutesMarkdown: minutesMarkdown,
            scratchpad: scratchpad,
            qas: qas,
            screenTexts: screenTexts,
            isChinese: isChinese
        ) {
            let fileURL = staging.appendingPathComponent(part.path)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try part.xml.write(to: fileURL, atomically: true, encoding: .utf8)
        }

        let tmpZip = staging.appendingPathComponent("out.docx")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = staging
        proc.arguments = ["-q", "-r", tmpZip.path, "[Content_Types].xml", "_rels", "word"]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, fm.fileExists(atPath: tmpZip.path) else {
            throw NSError(domain: "Resona.DOCX", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "Failed to package Word document (.docx)"
            ])
        }
        try? fm.removeItem(at: destinationURL)
        try fm.moveItem(at: tmpZip, to: destinationURL)
    }

    private static func formatSRTTime(_ seconds: Double) -> String {
        formatSubtitleTime(seconds, decimalSeparator: ",")
    }

    private static func formatVTTTime(_ seconds: Double) -> String {
        formatSubtitleTime(seconds, decimalSeparator: ".")
    }

    private static func formatSubtitleTime(_ seconds: Double, decimalSeparator: String) -> String {
        let clamped = max(0, seconds)
        let totalMillis = Int((clamped * 1000.0).rounded())
        let ms = totalMillis % 1000
        let totalSeconds = totalMillis / 1000
        let s = totalSeconds % 60
        let m = (totalSeconds / 60) % 60
        let h = totalSeconds / 3600
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, decimalSeparator, ms)
    }

    private static func stripMarkdownSyntax(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        // Convert markdown links `[label](url)` -> `label`
        let pattern = #"\[([^\]]+)\]\([^)]+\)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "$1")
        }
        return out
    }

    private static func docxParagraph(
        _ text: String,
        style: String? = nil,
        colorHex: String? = nil,
        sizeHalfPts: Int? = nil
    ) -> String {
        let pPr = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        var rPrParts: [String] = []
        if let colorHex { rPrParts.append("<w:color w:val=\"\(colorHex)\"/>") }
        if let sizeHalfPts { rPrParts.append("<w:sz w:val=\"\(sizeHalfPts)\"/>") }
        let rPr = rPrParts.isEmpty ? "" : "<w:rPr>\(rPrParts.joined())</w:rPr>"
        return "<w:p>\(pPr)<w:r>\(rPr)<w:t xml:space=\"preserve\">\(xmlEscaped(text))</w:t></w:r></w:p>"
    }

    private static func docxMixedParagraph(prefix: String, body: String) -> String {
        """
        <w:p><w:r><w:rPr><w:b/><w:color w:val="4F46E5"/></w:rPr><w:t xml:space="preserve">\(xmlEscaped(prefix))</w:t></w:r><w:r><w:t xml:space="preserve">\(xmlEscaped(body))</w:t></w:r></w:p>
        """
    }

    private static func xmlEscaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
