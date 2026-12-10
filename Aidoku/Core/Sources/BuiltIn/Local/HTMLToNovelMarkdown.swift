//
//  HTMLToNovelMarkdown.swift
//  Aidoku
//

import Foundation
import SwiftSoup

/// Converts EPUB XHTML / Kavita Book HTML / online novel HTML chapters into
/// clean Markdown while preserving Japanese `<ruby>` Furigana annotations,
/// emphasis dots (`bouten`), and inline illustrations.
enum HTMLToNovelMarkdown {
    static func convert(
        html: String,
        resolveImageURL: ((String) -> String?)? = nil
    ) -> String {
        guard let doc = try? SwiftSoup.parse(html) else {
            return stripFallbackTags(html)
        }

        // Remove non-visible elements
        _ = try? doc.select("head, script, style, noscript, meta, link").remove()

        guard let body = doc.body() else {
            return (try? doc.text()) ?? ""
        }

        var lines: [String] = []
        renderBlockChildren(of: body, into: &lines, resolveImageURL: resolveImageURL)

        // Collapse excessive blank lines while preserving paragraph breaks
        var cleaned: [String] = []
        var blankRun = 0
        for rawLine in lines {
            let trimmedRight = rawLine.replacingOccurrences(
                of: "[ \\t]+$",
                with: "",
                options: .regularExpression
            )
            if trimmedRight.trimmingCharacters(in: .whitespaces).isEmpty {
                blankRun += 1
                if blankRun <= 1 && !cleaned.isEmpty {
                    cleaned.append("")
                }
            } else {
                blankRun = 0
                cleaned.append(trimmedRight)
            }
        }
        while cleaned.last?.isEmpty == true {
            cleaned.removeLast()
        }
        return cleaned.joined(separator: "\n")
    }

    private static func renderBlockChildren(
        of parent: Element,
        into lines: inout [String],
        resolveImageURL: ((String) -> String?)?
    ) {
        var inlineBuffer = ""

        func flushInline() {
            let trimmed = inlineBuffer.trimmingCharacters(in: .newlines)
            if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(trimmed)
                lines.append("")
            }
            inlineBuffer = ""
        }

        for node in parent.getChildNodes() {
            if let textNode = node as? TextNode {
                let text = normalizeInlineWhitespace(textNode.getWholeText())
                if !text.isEmpty {
                    inlineBuffer += text
                }
                continue
            }

            guard let element = node as? Element else { continue }
            let tag = element.tagName().lowercased()

            switch tag {
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    flushInline()
                    let level = Int(tag.dropFirst()) ?? 2
                    let prefix = String(repeating: "#", count: min(max(1, level), 6))
                    let headingText = renderInline(element, resolveImageURL: resolveImageURL)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !headingText.isEmpty {
                        lines.append("\(prefix) \(headingText)")
                        lines.append("")
                    }

                case "p":
                    flushInline()
                    let content = renderInline(element, resolveImageURL: resolveImageURL)
                        .trimmingCharacters(in: .newlines)
                    if !content.trimmingCharacters(in: .whitespaces).isEmpty {
                        lines.append(content)
                        lines.append("")
                    }

                case "blockquote":
                    flushInline()
                    var subLines: [String] = []
                    renderBlockChildren(of: element, into: &subLines, resolveImageURL: resolveImageURL)
                    for sub in subLines where !sub.isEmpty {
                        lines.append("> \(sub)")
                    }
                    lines.append("")

                case "ul", "ol":
                    flushInline()
                    let ordered = tag == "ol"
                    var index = 1
                    for child in element.children() where child.tagName().lowercased() == "li" {
                        let itemText = renderInline(child, resolveImageURL: resolveImageURL)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !itemText.isEmpty {
                            lines.append(ordered ? "\(index). \(itemText)" : "- \(itemText)")
                            index += 1
                        }
                    }
                    lines.append("")

                case "hr":
                    flushInline()
                    lines.append("---")
                    lines.append("")

                case "br":
                    inlineBuffer += "\n"

                case "img", "image", "svg":
                    flushInline()
                    if let imgMarkdown = extractImageMarkdown(from: element, resolveImageURL: resolveImageURL) {
                        lines.append(imgMarkdown)
                        lines.append("")
                    }

                case "div", "section", "article", "main", "aside", "figure", "header", "footer":
                    flushInline()
                    renderBlockChildren(of: element, into: &lines, resolveImageURL: resolveImageURL)

                default:
                    inlineBuffer += renderInline(element, resolveImageURL: resolveImageURL)
            }
        }

        flushInline()
    }

    private static func renderInline(
        _ element: Element,
        resolveImageURL: ((String) -> String?)?
    ) -> String {
        let tag = element.tagName().lowercased()

        if tag == "br" {
            return "\n"
        }

        if tag == "img" || tag == "image" || tag == "svg" {
            if let imgMarkdown = extractImageMarkdown(from: element, resolveImageURL: resolveImageURL) {
                return "\n\n\(imgMarkdown)\n\n"
            }
            return ""
        }

        // Preserve Japanese/Chinese Ruby Furigana in Aozora-compatible unambiguous token: ｜漢字《かんじ》
        if tag == "ruby" {
            return extractRubyToken(from: element)
        }

        var inner = ""
        for node in element.getChildNodes() {
            if let textNode = node as? TextNode {
                inner += normalizeInlineWhitespace(textNode.getWholeText())
            } else if let childElement = node as? Element {
                inner += renderInline(childElement, resolveImageURL: resolveImageURL)
            }
        }

        guard !inner.isEmpty else { return "" }

        switch tag {
            case "strong", "b":
                return "**\(inner)**"
            case "em", "i":
                let className = ((try? element.className()) ?? "").lowercased()
                if className.contains("bouten") || className.contains("sesame") || className.contains("kenten") {
                    // Convert Japanese bouten emphasis into per-character dot ruby
                    return inner.map { char in
                        char.isWhitespace ? String(char) : "｜\(char)《﹅》"
                    }.joined()
                }
                return "*\(inner)*"
            case "code":
                return "`\(inner)`"
            case "del", "s", "strike":
                return "~~\(inner)~~"
            default:
                return inner
        }
    }

    private static func extractRubyToken(from rubyElement: Element) -> String {
        var pairs: [(base: String, rt: String)] = []
        var currentBase = ""
        var currentRt = ""

        for node in rubyElement.getChildNodes() {
            if let textNode = node as? TextNode {
                let text = textNode.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    if !currentRt.isEmpty {
                        pairs.append((currentBase, currentRt))
                        currentBase = ""
                        currentRt = ""
                    }
                    currentBase += text
                }
            } else if let el = node as? Element {
                let childTag = el.tagName().lowercased()
                switch childTag {
                    case "rp":
                        continue
                    case "rt":
                        let rtText = ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        currentRt += rtText
                    case "rb":
                        if !currentRt.isEmpty {
                            pairs.append((currentBase, currentRt))
                            currentBase = ""
                            currentRt = ""
                        }
                        currentBase += ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    default:
                        currentBase += ((try? el.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if !currentBase.isEmpty || !currentRt.isEmpty {
            pairs.append((currentBase, currentRt))
        }

        return pairs.map { pair in
            if pair.rt.isEmpty {
                return pair.base
            }
            if pair.base.isEmpty {
                return pair.rt
            }
            return "｜\(pair.base)《\(pair.rt)》"
        }.joined()
    }

    private static func extractImageMarkdown(
        from element: Element,
        resolveImageURL: ((String) -> String?)?
    ) -> String? {
        let tag = element.tagName().lowercased()
        var rawSrc: String?
        if tag == "img" {
            rawSrc = (try? element.attr("src")).flatMap { $0.isEmpty ? nil : $0 }
        } else if tag == "image" {
            rawSrc = (try? element.attr("xlink:href")).flatMap { $0.isEmpty ? nil : $0 }
                ?? (try? element.attr("href")).flatMap { $0.isEmpty ? nil : $0 }
        } else if tag == "svg" {
            if let innerImage = try? element.select("image, img").first() {
                return extractImageMarkdown(from: innerImage, resolveImageURL: resolveImageURL)
            }
        }
        guard let src = rawSrc, !src.isEmpty else { return nil }
        let resolved = resolveImageURL?(src) ?? src
        let alt = ((try? element.attr("alt")) ?? "illustration")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "\n", with: " ")
        return "![\(alt)](\(resolved))"
    }

    private static func normalizeInlineWhitespace(_ raw: String) -> String {
        // Collapse raw HTML source newlines/tabs while preserving intentional ideographic spaces (\u{3000})
        var result = ""
        var previousWasAsciiSpace = false
        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == " " {
                if !previousWasAsciiSpace {
                    result.append(" ")
                    previousWasAsciiSpace = true
                }
            } else {
                previousWasAsciiSpace = false
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func stripFallbackTags(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
