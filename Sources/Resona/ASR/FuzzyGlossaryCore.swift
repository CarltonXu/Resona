import Foundation

/// Pure Foundation fuzzy Chinese pinyin + exact glossary matcher.
///
/// Exact `(wrong, right)` pairs apply first. Then, for multi-character CJK
/// target terms (`right` containing 2–8 Han characters), any equal-length
/// contiguous CJK window in the transcript whose normalized fuzzy-pinyin
/// syllables match `right` is rewritten to `right`. That lets user-taught
/// names/jargon (e.g. `张三`, `容灾`, `百炼`) automatically fix unseen
/// homophone or accent slips (`张山`, `融灾`, `白练`).
enum FuzzyGlossaryMatcher {
    private static let toneStripLocale = Locale(identifier: "zh_CN")

    static func apply(_ pairs: [(String, String)], to text: String) -> String {
        guard !pairs.isEmpty, !text.isEmpty else { return text }
        var result = pairs.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }

        let fuzzyTargets: [(right: String, syllables: [String])] = pairs.compactMap { _, right in
            let trimmed = right.trimmingCharacters(in: .whitespacesAndNewlines)
            let chars = Array(trimmed)
            guard (2...8).contains(chars.count),
                  chars.allSatisfy(isCJK)
            else { return nil }
            let syllables = chars.compactMap(normalizedPinyin(for:))
            guard syllables.count == chars.count else { return nil }
            return (trimmed, syllables)
        }
        guard !fuzzyTargets.isEmpty else { return result }

        // Deduplicate by target term preserving latest user override, longest first.
        var deduped: [(right: String, syllables: [String])] = []
        var seen = Set<String>()
        for item in fuzzyTargets.reversed() {
            if seen.insert(item.right).inserted {
                deduped.append(item)
            }
        }
        deduped.sort { $0.syllables.count > $1.syllables.count }

        for target in deduped {
            result = replaceFuzzyCJKMatches(in: result, target: target.right, targetSyllables: target.syllables)
        }
        return result
    }

    static func normalizedPinyin(for char: Character) -> String? {
        guard isCJK(char) else { return nil }
        let mutable = NSMutableString(string: String(char))
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        var py = String(mutable)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !py.isEmpty else { return nil }

        // Normalize common Mandarin flat/retroflex and nasal confusions so
        // real ASR homophone errors match cleanly without loosening single chars.
        if py.hasPrefix("zh") {
            py = "z" + py.dropFirst(2)
        } else if py.hasPrefix("ch") {
            py = "c" + py.dropFirst(2)
        } else if py.hasPrefix("sh") {
            py = "s" + py.dropFirst(2)
        } else if py.hasPrefix("n") && py != "n" {
            py = "l" + py.dropFirst(1)
        }

        for (nasal, plain) in [("iang", "ian"), ("uang", "uan"), ("eng", "en"), ("ing", "in"), ("ang", "an")] {
            if py.hasSuffix(nasal) {
                py = String(py.dropLast(nasal.count)) + plain
                break
            }
        }
        return py
    }

    static func isCJK(_ char: Character) -> Bool {
        char.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
        }
    }

    private static func replaceFuzzyCJKMatches(
        in text: String,
        target: String,
        targetSyllables: [String]
    ) -> String {
        let chars = Array(text)
        let n = targetSyllables.count
        guard chars.count >= n else { return text }

        let syllables: [String?] = chars.map { normalizedPinyin(for: $0) }
        var out = ""
        out.reserveCapacity(text.count)
        var i = 0
        while i < chars.count {
            if i + n <= chars.count {
                var matched = true
                for k in 0..<n {
                    guard let s = syllables[i + k], s == targetSyllables[k] else {
                        matched = false
                        break
                    }
                }
                if matched {
                    let existing = String(chars[i..<(i + n)])
                    if existing != target {
                        out.append(target)
                        i += n
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }
}
