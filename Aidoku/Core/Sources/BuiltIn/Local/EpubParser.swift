//
//  EpubParser.swift
//  Aidoku
//

import Foundation
import SwiftSoup
import UIKit
import ZIPFoundation

enum EpubParser {
    struct ParseResult {
        var book: ParsedNovelBook
        var coverImage: UIImage?
    }

    private struct ManifestItem {
        let id: String
        let href: String
        let resolvedPath: String
        let mediaType: String
        let properties: String
    }

    static func parse(
        url: URL,
        assetsDirectory: URL? = nil,
        metadataOnly: Bool = false
    ) -> ParseResult? {
        guard let archive = try? Archive(url: url, accessMode: .read) else {
            return nil
        }

        // 1. Locate OPF path via META-INF/container.xml
        guard
            let containerXML = extractString(from: archive, path: "META-INF/container.xml"),
            let containerDoc = try? SwiftSoup.parse(containerXML, "", Parser.xmlParser()),
            let opfPathRaw = try? containerDoc.select("rootfile").first()?.attr("full-path"),
            !opfPathRaw.isEmpty
        else {
            return nil
        }

        let opfPath = normalizeArchivePath(opfPathRaw)
        let opfDir = (opfPath as NSString).deletingLastPathComponent
        guard
            let opfXML = extractString(from: archive, path: opfPath),
            let opfDoc = try? SwiftSoup.parse(opfXML, "", Parser.xmlParser())
        else {
            return nil
        }

        // 2. Extract Dublin Core metadata
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let title = firstNonEmptyText(in: opfDoc, selectors: ["dc|title", "title"]) ?? fallbackTitle
        let authors = allNonEmptyTexts(in: opfDoc, selectors: ["dc|creator", "creator"])
        let rawDescription = firstNonEmptyText(in: opfDoc, selectors: ["dc|description", "description"])
        let cleanDescription = rawDescription.map { desc -> String in
            if desc.contains("<"), let parsed = try? SwiftSoup.parse(desc).text() {
                return parsed
            }
            return desc
        }
        let language = firstNonEmptyText(in: opfDoc, selectors: ["dc|language", "language"])
        let tags = allNonEmptyTexts(in: opfDoc, selectors: ["dc|subject", "subject"])

        // Detect RTL / vertical writing progression
        let pageProgression = ((try? opfDoc.select("spine").first()?.attr("page-progression-direction")) ?? "")
            .lowercased()
        let isVerticalPreferred = pageProgression == "rtl"

        // 3. Parse manifest items
        var manifestById: [String: ManifestItem] = [:]
        var manifestByPath: [String: ManifestItem] = [:]
        if let items = try? opfDoc.select("manifest > item, item") {
            for item in items {
                guard
                    let id = try? item.attr("id"), !id.isEmpty,
                    let hrefRaw = try? item.attr("href"), !hrefRaw.isEmpty
                else { continue }
                let decodedHref = hrefRaw.removingPercentEncoding ?? hrefRaw
                let resolved = resolveRelativePath(baseDir: opfDir, relative: decodedHref)
                let mediaType = (try? item.attr("media-type")) ?? ""
                let properties = (try? item.attr("properties")) ?? ""
                let entry = ManifestItem(
                    id: id,
                    href: decodedHref,
                    resolvedPath: resolved,
                    mediaType: mediaType,
                    properties: properties
                )
                manifestById[id] = entry
                manifestByPath[resolved] = entry
            }
        }

        // 4. Extract cover image
        let coverImage = extractCoverImage(
            opfDoc: opfDoc,
            manifestById: manifestById,
            archive: archive
        )

        // 5. Parse spine order
        var spineItems: [ManifestItem] = []
        if let itemrefs = try? opfDoc.select("spine > itemref, itemref") {
            for ref in itemrefs {
                let linear = ((try? ref.attr("linear")) ?? "yes").lowercased()
                guard
                    let idref = try? ref.attr("idref"),
                    let item = manifestById[idref]
                else { continue }
                if linear == "no" && spineItems.count > 1 {
                    continue
                }
                spineItems.append(item)
            }
        }

        if metadataOnly {
            let approxBook = ParsedNovelBook(
                title: title,
                authors: authors,
                description: cleanDescription,
                language: language,
                tags: tags,
                isVerticalPreferred: isVerticalPreferred,
                chapters: []
            )
            return ParseResult(book: approxBook, coverImage: coverImage)
        }

        // 6. Parse TOC map (resolvedPath -> title)
        let tocMap = parseTOC(
            opfDoc: opfDoc,
            manifestById: manifestById,
            archive: archive
        )

        if let assetsDirectory {
            assetsDirectory.createDirectory()
        }

        // 7. Build chapters from spine items, merging untitled continuation fragments
        var chapters: [ParsedNovelChapter] = []
        var pendingTitle: String?
        var pendingMarkdownChunks: [String] = []

        func flushPending() {
            let joined = pendingMarkdownChunks
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            guard !joined.isEmpty else {
                pendingTitle = nil
                pendingMarkdownChunks = []
                return
            }
            let number = Float(chapters.count + 1)
            let resolvedTitle = pendingTitle ?? extractHeadingTitle(from: joined)
                ?? String(format: NSLocalizedString("CHAPTER_X"), number)
            chapters.append(ParsedNovelChapter(
                title: resolvedTitle,
                chapterNumber: number,
                volumeNumber: nil,
                markdown: joined
            ))
            pendingTitle = nil
            pendingMarkdownChunks = []
        }

        var extractedAssetPaths: [String: String] = [:]

        for item in spineItems {
            let isHTML = item.mediaType.contains("html")
                || item.mediaType.contains("xml")
                || item.resolvedPath.hasSuffix(".xhtml")
                || item.resolvedPath.hasSuffix(".html")
                || item.resolvedPath.hasSuffix(".htm")
            guard isHTML, !item.properties.contains("nav") else { continue }
            guard let html = extractString(from: archive, path: item.resolvedPath) else { continue }

            let itemDir = (item.resolvedPath as NSString).deletingLastPathComponent
            let markdown = HTMLToNovelMarkdown.convert(html: html) { rawImgSrc in
                let cleanSrc = (rawImgSrc.components(separatedBy: "#").first ?? rawImgSrc)
                let decodedSrc = cleanSrc.removingPercentEncoding ?? cleanSrc
                let archiveImgPath = resolveRelativePath(baseDir: itemDir, relative: decodedSrc)
                if let cached = extractedAssetPaths[archiveImgPath] {
                    return cached
                }
                guard let assetsDirectory, let entry = findEntry(in: archive, path: archiveImgPath) else {
                    return nil
                }
                let ext = (archiveImgPath as NSString).pathExtension
                let safeName = "img_\(extractedAssetPaths.count + 1).\(ext.isEmpty ? "png" : ext)"
                let destURL = assetsDirectory.appendingPathComponent(safeName)
                do {
                    if destURL.exists {
                        try? FileManager.default.removeItem(at: destURL)
                    }
                    _ = try archive.extract(entry, to: destURL)
                    let urlStr = destURL.absoluteString
                    extractedAssetPaths[archiveImgPath] = urlStr
                    return urlStr
                } catch {
                    return nil
                }
            }

            let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let tocTitle = tocMap[item.resolvedPath] {
                flushPending()
                pendingTitle = tocTitle
                pendingMarkdownChunks = [trimmed]
            } else if pendingMarkdownChunks.isEmpty {
                pendingTitle = extractHeadingTitle(from: trimmed)
                pendingMarkdownChunks = [trimmed]
            } else if spineItems.count <= 40 {
                // Separate spine items as distinct chapters if book has few spine files
                flushPending()
                pendingTitle = extractHeadingTitle(from: trimmed)
                pendingMarkdownChunks = [trimmed]
            } else {
                // Merge split sub-files under the current TOC entry
                pendingMarkdownChunks.append(trimmed)
            }
        }
        flushPending()

        guard !chapters.isEmpty else { return nil }

        let book = ParsedNovelBook(
            title: title,
            authors: authors,
            description: cleanDescription,
            language: language,
            tags: tags,
            isVerticalPreferred: isVerticalPreferred,
            chapters: chapters
        )
        return ParseResult(book: book, coverImage: coverImage)
    }

    // MARK: - Helpers

    private static func parseTOC(
        opfDoc: Document,
        manifestById: [String: ManifestItem],
        archive: Archive
    ) -> [String: String] {
        var map: [String: String] = [:]

        // 1. Try EPUB 3 nav document
        if let navItem = manifestById.values.first(where: {
            $0.properties.split(separator: " ").contains("nav")
        }),
            let navHTML = extractString(from: archive, path: navItem.resolvedPath),
            let navDoc = try? SwiftSoup.parse(navHTML)
        {
            let navDir = (navItem.resolvedPath as NSString).deletingLastPathComponent
            let links = (try? navDoc.select("nav[epub:type=toc] a, nav#toc a, nav a")) ?? Elements()
            for link in links {
                guard
                    let href = try? link.attr("href"), !href.isEmpty,
                    let label = try? link.text().trimmingCharacters(in: .whitespacesAndNewlines),
                    !label.isEmpty
                else { continue }
                let baseHref = (href.components(separatedBy: "#").first ?? href)
                let decoded = baseHref.removingPercentEncoding ?? baseHref
                guard !decoded.isEmpty else { continue }
                let resolved = resolveRelativePath(baseDir: navDir, relative: decoded)
                if map[resolved] == nil {
                    map[resolved] = label
                }
            }
        }

        if !map.isEmpty {
            return map
        }

        // 2. Try EPUB 2 NCX document
        let tocId = try? opfDoc.select("spine").first()?.attr("toc")
        let ncxItem = tocId.flatMap { manifestById[$0] }
            ?? manifestById.values.first(where: {
                $0.mediaType.contains("dtbncx") || $0.resolvedPath.lowercased().hasSuffix(".ncx")
            })

        if let ncxItem,
            let ncxXML = extractString(from: archive, path: ncxItem.resolvedPath),
            let ncxDoc = try? SwiftSoup.parse(ncxXML, "", Parser.xmlParser())
        {
            let ncxDir = (ncxItem.resolvedPath as NSString).deletingLastPathComponent
            if let navPoints = try? ncxDoc.select("navPoint") {
                for point in navPoints {
                    guard
                        let label = try? point.select("> navLabel > text, navLabel text").first()?.text()
                            .trimmingCharacters(in: .whitespacesAndNewlines),
                        !label.isEmpty,
                        let src = try? point.select("> content, content").first()?.attr("src"),
                        !src.isEmpty
                    else { continue }
                    let baseSrc = src.components(separatedBy: "#").first ?? src
                    let decoded = baseSrc.removingPercentEncoding ?? baseSrc
                    let resolved = resolveRelativePath(baseDir: ncxDir, relative: decoded)
                    if map[resolved] == nil {
                        map[resolved] = label
                    }
                }
            }
        }

        return map
    }

    private static func extractCoverImage(
        opfDoc: Document,
        manifestById: [String: ManifestItem],
        archive: Archive
    ) -> UIImage? {
        // Check EPUB 3 cover-image property
        var candidate = manifestById.values.first {
            $0.properties.split(separator: " ").contains("cover-image")
        }

        // Check EPUB 2 <meta name="cover" content="cover-id"/>
        if candidate == nil, let metas = try? opfDoc.select("meta") {
            for meta in metas {
                let name = ((try? meta.attr("name")) ?? "").lowercased()
                if name == "cover", let contentId = try? meta.attr("content"), !contentId.isEmpty {
                    if let item = manifestById[contentId], item.mediaType.hasPrefix("image/") {
                        candidate = item
                        break
                    }
                }
            }
        }

        // Heuristic fallback
        if candidate == nil {
            candidate = manifestById.values.first {
                $0.mediaType.hasPrefix("image/")
                    && ($0.id.lowercased().contains("cover") || $0.href.lowercased().contains("cover"))
            }
        }

        guard
            let coverItem = candidate,
            let data = extractData(from: archive, path: coverItem.resolvedPath)
        else {
            return nil
        }
        return UIImage(data: data)
    }

    private static func extractHeadingTitle(from markdown: String) -> String? {
        for line in markdown.components(separatedBy: .newlines).prefix(6) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" || $0 == " " })
                let clean = RubyTextProcessor.stripRubyAnnotations(String(title))
                if !clean.isEmpty && clean.count <= 80 {
                    return clean
                }
            }
        }
        return nil
    }

    private static func firstNonEmptyText(in doc: Document, selectors: [String]) -> String? {
        for selector in selectors {
            if let elements = try? doc.select(selector) {
                for el in elements {
                    if let text = try? el.text().trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        return text
                    }
                }
            }
        }
        return nil
    }

    private static func allNonEmptyTexts(in doc: Document, selectors: [String]) -> [String] {
        for selector in selectors {
            if let elements = try? doc.select(selector) {
                let values = elements.compactMap {
                    (try? $0.text().trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                }
                if !values.isEmpty {
                    return values
                }
            }
        }
        return []
    }

    private static func findEntry(in archive: Archive, path: String) -> Entry? {
        let normalized = normalizeArchivePath(path)
        if let exact = archive[normalized] {
            return exact
        }
        let lower = normalized.lowercased()
        return archive.first { normalizeArchivePath($0.path).lowercased() == lower }
    }

    private static func extractData(from archive: Archive, path: String) -> Data? {
        guard let entry = findEntry(in: archive, path: path) else { return nil }
        var data = Data()
        do {
            _ = try archive.extract(entry) { chunk in
                data.append(chunk)
            }
            return data
        } catch {
            return nil
        }
    }

    private static func extractString(from archive: Archive, path: String) -> String? {
        guard let data = extractData(from: archive, path: path) else { return nil }
        return TxtBookParser.decodeText(from: data)
    }

    private static func normalizeArchivePath(_ path: String) -> String {
        var components: [String] = []
        for part in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/") {
            if part == "." || part.isEmpty {
                continue
            } else if part == ".." {
                if !components.isEmpty {
                    components.removeLast()
                }
            } else {
                components.append(String(part))
            }
        }
        return components.joined(separator: "/")
    }

    private static func resolveRelativePath(baseDir: String, relative: String) -> String {
        if relative.hasPrefix("/") {
            return normalizeArchivePath(String(relative.dropFirst()))
        }
        if baseDir.isEmpty || baseDir == "." {
            return normalizeArchivePath(relative)
        }
        return normalizeArchivePath("\(baseDir)/\(relative)")
    }
}
