//
//  LocalNovelParser.swift
//  Aidoku
//

import CoreFoundation
import Foundation
import SwiftSoup
import UIKit
import ZIPFoundation

enum LocalNovelParser {
    private static let encodingDeclaration = try? NSRegularExpression(
        pattern: #"(?:<\?xml\s[^>]*\bencoding|<meta\s[^>]*\bcharset)\s*=\s*['"]?\s*([A-Za-z0-9._-]+)"#,
        options: .caseInsensitive
    )

    static func parse(
        url: URL,
        type: LocalFileType,
        assetsDirectory: URL? = nil
    ) -> EpubParser.ParseResult? {
        let title = url.deletingPathExtension().lastPathComponent
        switch type {
            case .epub:
                return EpubParser.parse(url: url, assetsDirectory: assetsDirectory)
            case .txt, .xtx, .md:
                return TxtBookParser.parse(url: url).map { .init(book: $0) }
            case .html:
                return parseHTML(url: url, fallbackTitle: title)
            case .fb2:
                return parseFB2(url: url, fallbackTitle: title)
            case .rtf:
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                    let attributedText = try? NSAttributedString(
                        data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil
                    )
                else { return nil }
                return TxtBookParser.parse(text: attributedText.string, fallbackTitle: title).map { .init(book: $0) }
            case .docx, .odt:
                return parseOfficeDocument(url: url, type: type, fallbackTitle: title)
            case .mobi, .azw, .azw3, .prc:
                return LocalKindleParser.parse(url: url, fallbackTitle: title, assetsDirectory: assetsDirectory)
            case .cbz, .zip, .cbr, .cb7, .cbt, .pdf:
                return nil
        }
    }

    private static func parseHTML(url: URL, fallbackTitle: String) -> EpubParser.ParseResult? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            let html = decodeMarkup(data),
            let document = try? SwiftSoup.parse(html)
        else { return nil }
        let title = (try? document.title()).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        // The selected HTML file may refer to assets outside the import or on the network.
        _ = try? document.select("img, image, svg").remove()
        guard let html = try? document.outerHtml() else { return nil }
        let markdown = HTMLToNovelMarkdown.convert(html: html)
        return TxtBookParser.parse(text: markdown, fallbackTitle: title, isMarkdown: true).map { .init(book: $0) }
    }

    private static func parseFB2(url: URL, fallbackTitle: String) -> EpubParser.ParseResult? {
        let data: Data?
        if url.pathExtension.lowercased() == "zip" {
            guard let archive = try? Archive(url: url, accessMode: .read),
                let entry = archive.first(where: { $0.type == .file && $0.path.lowercased().hasSuffix(".fb2") })
            else { return nil }
            data = extract(entry, from: archive)
        } else {
            data = try? Data(contentsOf: url, options: .mappedIfSafe)
        }
        guard let data, let xml = decodeMarkup(data),
            let document = try? SwiftSoup.parse(xml, "", Parser.xmlParser()),
            let root = try? document.select("FictionBook").first(),
            let bodies = try? root.select("body")
        else { return nil }

        let embeddedTitle = try? root.select("title-info > book-title").first()?.text()
        let filename = fallbackTitle.lowercased().hasSuffix(".fb2") ? String(fallbackTitle.dropLast(4)) : fallbackTitle
        let title = embeddedTitle.flatMap { $0.isEmpty ? nil : $0 } ?? filename
        let authors = (try? root.select("title-info > author"))?.compactMap { element -> String? in
            guard let nameParts = try? element.select("first-name, middle-name, last-name, nickname") else { return nil }
            let name = nameParts.compactMap { try? $0.text() }.joined(separator: " ")
            return name.isEmpty ? nil : name
        } ?? []
        let description = try? root.select("title-info > annotation").first()?.text()

        var sections: [String] = []
        for body in bodies {
            if let headings = try? body.select("title, subtitle") {
                for heading in headings {
                    guard let text = try? heading.text() else { continue }
                    _ = try? heading.tagName("h2").text(text)
                }
            }
            _ = try? body.select("image").remove()
            if let html = try? body.html() {
                sections.append(HTMLToNovelMarkdown.convert(html: html))
            }
        }
        guard var book = TxtBookParser.parse(text: sections.joined(separator: "\n\n"), fallbackTitle: title, isMarkdown: true)
        else { return nil }
        if !authors.isEmpty {
            book.authors = authors
        }
        book.description = description ?? book.description
        return .init(book: book)
    }

    private static func parseOfficeDocument(url: URL, type: LocalFileType, fallbackTitle: String) -> EpubParser.ParseResult? {
        let isWordDocument = type == .docx
        let contentPath = isWordDocument ? "word/document.xml" : "content.xml"
        guard let archive = try? Archive(url: url, accessMode: .read),
            let entry = archive[contentPath], let data = extract(entry, from: archive),
            let xml = decodeMarkup(data),
            let document = try? SwiftSoup.parse(xml, "", Parser.xmlParser()),
            let elements = try? document.select(isWordDocument ? "w|body w|p" : "office|text text|p, office|text text|h")
        else { return nil }

        let paragraphs = elements.compactMap { element -> String? in
            if !isWordDocument {
                guard let text = try? element.text(), !text.isEmpty else { return nil }
                return element.tagName().hasSuffix(":h") ? "## \(text)" : text
            }
            guard let runs = try? element.select("w|t, w|tab, w|br, w|cr") else { return nil }
            let text = runs.map { run -> String in
                switch run.tagName() {
                    case "w:tab": "\t"
                    case "w:br", "w:cr": "\n"
                    default: run.getChildNodes().compactMap { ($0 as? TextNode)?.getWholeText() }.joined()
                }
            }.joined()
            guard !text.isEmpty else { return nil }
            let style = (try? element.select("w|pStyle").first()?.attr("w:val")) ?? ""
            return style.hasPrefix("Heading") ? "## \(text)" : text
        }
        return TxtBookParser.parse(
            text: paragraphs.joined(separator: "\n\n"),
            fallbackTitle: fallbackTitle,
            isMarkdown: true
        ).map { .init(book: $0) }
    }

    private static func decodeMarkup(_ data: Data) -> String? {
        let sample = String(decoding: data.prefix(4096), as: UTF8.self)
        if let declaration = encodingDeclaration?.firstMatch(
            in: sample, range: NSRange(sample.startIndex..., in: sample)
        ), let range = Range(declaration.range(at: 1), in: sample) {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(String(sample[range]) as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
                if let decoded = String(data: data, encoding: encoding) {
                    return decoded
                }
            }
        }
        return TxtBookParser.decodeText(from: data)
    }

    private static func extract(_ entry: Entry, from archive: Archive) -> Data? {
        guard entry.type == .file, entry.uncompressedSize <= 64 * 1024 * 1024 else { return nil }
        var data = Data()
        guard (try? archive.extract(entry, consumer: { data.append($0) })) != nil else { return nil }
        return data
    }
}
