//
//  TxtBookParser.swift
//  Aidoku
//

import CoreFoundation
import Foundation
import NaturalLanguage

/// Decodes multi-encoding TXT / Markdown novels (UTF-8, UTF-16, GB18030/GBK, Big5, Shift-JIS, EUC-JP),
/// normalizes Aozora Bunko furigana/bouten annotations, and automatically splits chapters.
enum TxtBookParser {
    private static let maxFallbackChunkCharacters = 14_000
    private static let maxSingleChapterCharacters = 45_000

    private static let chapterHeadingPatterns: [NSRegularExpression] = {
        let patterns = [
            // Markdown headings (# Title, ## Title)
            #"^#{1,3}\s+(.{1,70})$"#,
            // Chinese numbered chapters/volumes: 第1章 / 第一百二十三章 / 正文 第一卷 ...
            #"^\s*(?:正文[\s　]*)?(第[零〇一二两三四五六七八九十百千万0-9０-９]{1,10}[章回卷节集部篇幕话話](?:[\s　:：、.\-—―].{0,55})?)\s*$"#,
            // Japanese light novel / web novel headings: 第1話 / 第一章 / プロローグ / 幕間 / あとがき
            #"^\s*((?:第[〇一二三四五六七八九十百千0-9０-９]{1,8}[話章巻節幕篇]|プロローグ|エピローグ|幕間|序章|終章|断章|あとがき|番外編)(?:[\s　:：\-―].{0,55})?)\s*$"#,
            // Chinese prologue/epilogue/extras
            #"^\s*((?:楔子|序言|序章|前言|引子|尾声|番外|后记|完本感言)(?:[\s　:：\-—].{0,50})?)\s*$"#,
            // English / numeric headings
            #"^\s*((?:Chapter|CHAPTER|Episode|Part|Book|Volume|Prologue|Epilogue)\s*[0-9IVXLCDM]*[\s:.\-]*.*)\s*$"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    static func parse(url: URL) -> ParsedNovelBook? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return nil
        }
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension.lowercased()
        if fileExtension == "xtx" {
            guard let text = decodeText(from: data), !text.unicodeScalars.contains(where: {
                (0...8).contains($0.value) || (14...31).contains($0.value) || $0.value == 127
            }) else { return nil }
            return parse(text: text, fallbackTitle: fallbackTitle)
        }
        let isMarkdown = fileExtension == "md" || fileExtension == "markdown"
        return parse(data: data, fallbackTitle: fallbackTitle, isMarkdown: isMarkdown)
    }

    static func parse(
        data: Data,
        fallbackTitle: String,
        isMarkdown: Bool = false
    ) -> ParsedNovelBook? {
        guard let rawText = decodeText(from: data) else {
            return nil
        }
        return parse(text: rawText, fallbackTitle: fallbackTitle, isMarkdown: isMarkdown)
    }

    static func parse(
        text rawText: String,
        fallbackTitle: String,
        isMarkdown: Bool = false
    ) -> ParsedNovelBook? {
        let normalized = normalizeLineEndingsAndAnnotations(rawText)
        let trimmedAll = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAll.isEmpty else { return nil }

        let detectedLanguage = detectLanguage(sample: String(trimmedAll.prefix(2000)))
        let (extractedAuthor, extractedDesc) = extractHeaderMetadata(from: trimmedAll)

        let rawLines = normalized.components(separatedBy: "\n")
        var sections: [(title: String, lines: [String])] = []
        var preambleLines: [String] = []
        var currentTitle: String?
        var currentLines: [String] = []

        for line in rawLines {
            if let heading = matchChapterHeading(in: line) {
                if let activeTitle = currentTitle {
                    sections.append((activeTitle, currentLines))
                } else if !preambleLines.isEmpty {
                    preambleLines = trimEmptyLines(preambleLines)
                }
                currentTitle = heading
                currentLines = []
            } else {
                if currentTitle == nil {
                    preambleLines.append(line)
                } else {
                    currentLines.append(line)
                }
            }
        }
        if let activeTitle = currentTitle {
            sections.append((activeTitle, currentLines))
        }

        var chapters: [ParsedNovelChapter] = []

        if sections.isEmpty {
            // No explicit headings found: chunk gracefully if very long, otherwise single chapter
            let chunks = splitLongBody(trimmedAll, maxChars: maxFallbackChunkCharacters)
            for (idx, chunk) in chunks.enumerated() {
                let num = Float(idx + 1)
                let title = chunks.count == 1
                    ? fallbackTitle
                    : String(format: NSLocalizedString("CHAPTER_X"), num)
                chapters.append(ParsedNovelChapter(
                    title: title,
                    chapterNumber: num,
                    volumeNumber: nil,
                    markdown: formatBodyToMarkdown(chunk, heading: chunks.count == 1 ? nil : title, isMarkdown: isMarkdown)
                ))
            }
        } else {
            // Include substantial preamble before Chapter 1 as Prologue/Preface
            let preambleBody = preambleLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if preambleBody.count > 120 {
                let prologueTitle = detectedLanguage == "ja" ? "序" : (detectedLanguage?.hasPrefix("zh") == true ? "前言" : "Preface")
                chapters.append(ParsedNovelChapter(
                    title: prologueTitle,
                    chapterNumber: 0,
                    volumeNumber: nil,
                    markdown: formatBodyToMarkdown(preambleBody, heading: prologueTitle, isMarkdown: isMarkdown)
                ))
            }

            var chapterCounter = 1
            for section in sections {
                let body = trimEmptyLines(section.lines).joined(separator: "\n")
                if body.isEmpty && sections.count > 1 {
                    // Volume divider line with no body text; attach or skip empty shell
                    continue
                }
                if body.count > maxSingleChapterCharacters {
                    let subChunks = splitLongBody(body, maxChars: maxFallbackChunkCharacters)
                    for (subIdx, chunk) in subChunks.enumerated() {
                        let subTitle = subChunks.count > 1 ? "\(section.title) (\(subIdx + 1))" : section.title
                        chapters.append(ParsedNovelChapter(
                            title: subTitle,
                            chapterNumber: Float(chapterCounter),
                            volumeNumber: nil,
                            markdown: formatBodyToMarkdown(chunk, heading: subTitle, isMarkdown: isMarkdown)
                        ))
                        chapterCounter += 1
                    }
                } else {
                    chapters.append(ParsedNovelChapter(
                        title: section.title,
                        chapterNumber: Float(chapterCounter),
                        volumeNumber: nil,
                        markdown: formatBodyToMarkdown(body, heading: section.title, isMarkdown: isMarkdown)
                    ))
                    chapterCounter += 1
                }
            }
        }

        guard !chapters.isEmpty else { return nil }

        return ParsedNovelBook(
            title: fallbackTitle,
            authors: extractedAuthor.map { [$0] } ?? [],
            description: extractedDesc,
            language: detectedLanguage,
            tags: [NSLocalizedString("NOVEL")],
            isVerticalPreferred: false,
            chapters: chapters
        )
    }

    // MARK: - Multi-Encoding Decoder

    static func decodeText(from data: Data) -> String? {
        guard !data.isEmpty else { return "" }

        // 1. Check explicit BOMs
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            if let str = String(data: data.dropFirst(3), encoding: .utf8) {
                return str
            }
        }
        if data.starts(with: [0xFF, 0xFE]) {
            if let str = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
                return str
            }
        }
        if data.starts(with: [0xFE, 0xFF]) {
            if let str = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
                return str
            }
        }

        // 2. Strict UTF-8 check
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }

        // 3. Score common CJK legacy encodings on a sample prefix
        let candidateCFEncodings: [CFStringEncodings] = [
            .GB_18030_2000,
            .shiftJIS,
            .dosJapanese,
            .big5_HKSCS_1999,
            .big5,
            .EUC_JP
        ]

        var bestString: String?
        var bestScore = Int.min

        for cfEnc in candidateCFEncodings {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
            let encoding = String.Encoding(rawValue: nsEnc)
            guard let decoded = String(data: data, encoding: encoding) else { continue }
            let score = scoreDecodedCJKText(String(decoded.prefix(4000)))
            if score > bestScore {
                bestScore = score
                bestString = decoded
            }
        }

        if let bestString {
            return bestString
        }

        return String(data: data, encoding: .isoLatin1)
    }

    private static func scoreDecodedCJKText(_ sample: String) -> Int {
        var score = 0
        for scalar in sample.unicodeScalars {
            let v = scalar.value
            switch v {
                case 0xFFFD, 0x0000...0x0008, 0x000E...0x001F:
                    score -= 20
                case 0x3040...0x309F, 0x30A0...0x30FF: // Hiragana & Katakana
                    score += 4
                case 0x4E00...0x9FFF: // Common CJK Ideographs
                    score += 3
                case 0x3000...0x303F, 0xFF01...0xFF5E: // CJK Punctuation & Fullwidth
                    score += 2
                case 0x0020...0x007E, 0x0009, 0x000A, 0x000D:
                    score += 1
                case 0xE000...0xF8FF: // Private Use Area (often mojibake)
                    score -= 10
                default:
                    break
            }
        }
        return score
    }

    // MARK: - Formatting & Splitting Helpers

    private static func normalizeLineEndingsAndAnnotations(_ input: String) -> String {
        var text = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Convert Aozora Bunko bouten notes: XXX［＃「XXX」に傍点］ -> per-char bouten ruby
        if text.contains("［＃") {
            if let boutenRegex = try? NSRegularExpression(pattern: #"(.{1,20}?)［＃「\1」に(?:傍点|白ゴマ傍点|丸傍点)］"#) {
                let nsText = text as NSString
                let matches = boutenRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                if !matches.isEmpty {
                    let mutable = NSMutableString(string: text)
                    for match in matches.reversed() {
                        let targetWord = nsText.substring(with: match.range(at: 1))
                        let converted = targetWord.map { "｜\($0)《﹅》" }.joined()
                        mutable.replaceCharacters(in: match.range, with: converted)
                    }
                    text = mutable as String
                }
            }
            // Strip remaining Aozora layout directives like ［＃改ページ］, ［＃ここから２字下げ］
            text = text.replacingOccurrences(
                of: #"［＃[^］]{1,60}］"#,
                with: "",
                options: .regularExpression
            )
        }

        // Convert implicit Aozora Kanji ruby (e.g. 漢字《かんじ》 without leading ｜) into explicit ｜漢字《かんじ》
        if text.contains("《"),
            let implicitRuby = try? NSRegularExpression(pattern: #"(?<![｜|])([\p{Han}々〆ヵヶ]{1,12})《([ぁ-んァ-ヶー・]{1,24})》"#)
        {
            text = implicitRuby.stringByReplacingMatches(
                in: text,
                range: NSRange(location: 0, length: (text as NSString).length),
                withTemplate: "｜$1《$2》"
            )
        }

        return text
    }

    private static func matchChapterHeading(in rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 72 else { return nil }
        let nsLine = trimmed as NSString
        let range = NSRange(location: 0, length: nsLine.length)
        for regex in chapterHeadingPatterns {
            if let match = regex.firstMatch(in: trimmed, range: range), match.numberOfRanges >= 2 {
                let captured = nsLine.substring(with: match.range(at: 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !captured.isEmpty {
                    return captured
                }
            }
        }
        return nil
    }

    private static func formatBodyToMarkdown(_ body: String, heading: String?, isMarkdown: Bool) -> String {
        if isMarkdown {
            if let heading, !body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") {
                return "## \(heading)\n\n\(body)"
            }
            return body
        }

        let paragraphs = body
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        var parts: [String] = []
        if let heading, !heading.isEmpty {
            parts.append("## \(heading)")
        }
        parts.append(contentsOf: paragraphs)
        return parts.joined(separator: "\n\n")
    }

    private static func splitLongBody(_ body: String, maxChars: Int) -> [String] {
        guard body.count > maxChars else { return [body] }
        let paragraphs = body.components(separatedBy: "\n")
        var chunks: [String] = []
        var buffer = ""

        for paragraph in paragraphs {
            if !buffer.isEmpty && (buffer.count + paragraph.count + 1) > maxChars {
                chunks.append(buffer)
                buffer = paragraph
            } else {
                if !buffer.isEmpty {
                    buffer += "\n"
                }
                buffer += paragraph
            }
        }
        if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.append(buffer)
        }
        return chunks.isEmpty ? [body] : chunks
    }

    private static func trimEmptyLines(_ lines: [String]) -> [String] {
        var result = lines
        while result.first?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            result.removeFirst()
        }
        while result.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            result.removeLast()
        }
        return result
    }

    private static func extractHeaderMetadata(from text: String) -> (author: String?, description: String?) {
        let headerLines = text.components(separatedBy: "\n").prefix(25)
        var author: String?
        var descLines: [String] = []
        var inDesc = false

        for line in headerLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if matchChapterHeading(in: trimmed) != nil {
                break
            }
            if author == nil,
                let range = trimmed.range(
                    of: #"^(?:作者|著者|Author)[\s　]*[:：][\s　]*(.+)$"#,
                    options: .regularExpression
                )
            {
                let raw = String(trimmed[range])
                if let sep = raw.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                    let val = raw[raw.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                    if !val.isEmpty && val.count <= 40 {
                        author = val
                    }
                }
                continue
            }
            if trimmed.range(of: #"^(?:简介|内容简介|文案|あらすじ|Synopsis)[\s　]*[:：]?$"#, options: .regularExpression) != nil {
                inDesc = true
                continue
            }
            if inDesc && !trimmed.isEmpty {
                descLines.append(trimmed)
            }
        }

        let desc = descLines.isEmpty ? nil : descLines.joined(separator: "\n")
        return (author, desc)
    }

    private static func detectLanguage(sample: String) -> String? {
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        return recognizer.dominantLanguage?.rawValue
    }
}
