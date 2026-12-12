//
//  LocalKindleParser.swift
//  Aidoku
//

import CLibmobi
import Foundation
import SwiftSoup
import UIKit

enum LocalKindleParser {
    static func parse(url: URL, fallbackTitle: String, assetsDirectory: URL?) -> EpubParser.ParseResult? {
        guard let bookData = mobi_init() else { return nil }
        defer { mobi_free(bookData) }
        guard mobi_load_filename(bookData, url.path) == MOBI_SUCCESS,
            !mobi_is_encrypted(bookData),
            let raw = mobi_init_rawml(bookData)
        else { return nil }
        defer { mobi_free_rawml(raw) }
        guard mobi_parse_rawml_opt(raw, bookData, false, false, true) == MOBI_SUCCESS else { return nil }

        let title = takeMetadata(mobi_meta_get_title(bookData)) ?? fallbackTitle
        let images = exportImages(from: raw.pointee.resources, assetsDirectory: assetsDirectory)
        var sections: [String] = []
        var current = raw.pointee.markup
        while let part = current {
            defer { current = part.pointee.next }
            guard let bytes = part.pointee.data, part.pointee.size > 0 else { continue }
            let html = String(decoding: UnsafeBufferPointer(start: bytes, count: part.pointee.size), as: UTF8.self)
            guard let document = try? SwiftSoup.parse(html) else { continue }
            if let elements = try? document.select("img, image") {
                for element in elements {
                    let source = (try? element.attr("src")) ?? ""
                    let href = (try? element.attr("xlink:href")) ?? ""
                    let name = (source.isEmpty ? href : source).lastPathComponent()
                    if images[name] == nil {
                        try? element.remove()
                    }
                }
            }
            guard let cleaned = try? document.outerHtml() else { continue }
            sections.append(HTMLToNovelMarkdown.convert(html: cleaned) { source in
                images[source.lastPathComponent()]
            })
        }

        guard var book = TxtBookParser.parse(
            text: sections.joined(separator: "\n\n"),
            fallbackTitle: title,
            isMarkdown: true
        ) else { return nil }
        if let author = takeMetadata(mobi_meta_get_author(bookData)) {
            book.authors = [author]
        }
        book.description = takeMetadata(mobi_meta_get_description(bookData)) ?? book.description
        book.language = takeMetadata(mobi_meta_get_language(bookData)) ?? book.language
        return .init(book: book)
    }

    private static func takeMetadata(_ value: UnsafeMutablePointer<CChar>?) -> String? {
        guard let value else { return nil }
        defer { free(value) }
        let result = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func exportImages(
        from resources: UnsafeMutablePointer<MOBIPart>?,
        assetsDirectory: URL?
    ) -> [String: String] {
        guard let assetsDirectory else { return [:] }
        assetsDirectory.createDirectory()
        var images: [String: String] = [:]
        var current = resources
        let prefix = UUID().uuidString
        while let resource = current {
            let part = resource.pointee
            current = part.next
            guard let bytes = part.data, part.size > 0, part.size <= 25 * 1024 * 1024 else { continue }

            let meta = mobi_get_filemeta_by_type(part.type)
            let fileExtension = withUnsafeBytes(of: meta.`extension`) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard LocalFileManager.allowedImageExtensions.contains(fileExtension) else { continue }

            let name = String(format: "resource%05d.%@", Int32(clamping: part.uid), fileExtension)
            let destination = assetsDirectory.appendingPathComponent("\(prefix)-\(name)")
            let data = Data(bytes: bytes, count: part.size)
            if (try? data.write(to: destination, options: .atomic)) != nil {
                images[name] = destination.absoluteString
            }
        }
        return images
    }
}
