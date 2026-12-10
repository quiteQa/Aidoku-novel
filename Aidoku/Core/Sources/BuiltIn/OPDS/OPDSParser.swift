//
//  OPDSParser.swift
//  Aidoku
//

import Foundation
import SwiftSoup

struct OPDSFeed: Sendable {
    struct AcquisitionLink: Hashable, Sendable {
        let url: URL
        let mediaType: String
    }

    struct NavigationItem: Hashable, Sendable {
        let id: String
        let title: String
        let url: URL
    }

    struct Entry: Hashable, Sendable {
        let id: String
        let title: String
        let authors: [String]
        let summary: String?
        let tags: [String]
        let coverURL: URL?
        let updated: Date?
        let subsectionURL: URL?
        let acquisitions: [AcquisitionLink]
    }

    var title: String?
    var nextURL: URL?
    var searchTemplateOrDescriptionURL: URL?
    var isSearchTemplateDirect = false
    var navigationItems: [NavigationItem] = []
    var entries: [Entry] = []
}

enum OPDSParser {
    private static let isoFormatter = ISO8601DateFormatter()

    static func parseFeed(data: Data, baseURL: URL) -> OPDSFeed? {
        // Check if JSON (OPDS 2.0)
        if let firstNonSpace = data.first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }),
            firstNonSpace == UInt8(ascii: "{")
        {
            return parseOPDS2JSON(data: data, baseURL: baseURL)
        }
        guard let xml = String(data: data, encoding: .utf8) ?? TxtBookParser.decodeText(from: data) else {
            return nil
        }
        return parseAtomXML(xml: xml, baseURL: baseURL)
    }

    static func parseOpenSearchTemplate(data: Data, baseURL: URL) -> String? {
        guard
            let xml = String(data: data, encoding: .utf8),
            let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()),
            let urls = try? doc.select("Url, url")
        else {
            return nil
        }
        for el in urls {
            let type = ((try? el.attr("type")) ?? "").lowercased()
            let template = (try? el.attr("template")) ?? ""
            guard template.contains("{searchTerms}") else { continue }
            if type.contains("atom+xml") || type.contains("opds") || type.isEmpty {
                if template.hasPrefix("http://") || template.hasPrefix("https://") {
                    return template
                }
                if let resolved = URL(string: template, relativeTo: baseURL)?.absoluteString {
                    return resolved
                }
            }
        }
        return nil
    }

    // MARK: - OPDS 1.x Atom XML

    // swiftlint:disable:next cyclomatic_complexity
    static func parseAtomXML(xml: String, baseURL: URL) -> OPDSFeed? {
        guard let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()) else {
            return nil
        }
        guard let feedEl = try? doc.select("feed").first() else {
            return nil
        }

        var feed = OPDSFeed()
        feed.title = try? feedEl.select("> title").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines)

        // Top-level feed links
        if let feedLinks = try? feedEl.select("> link") {
            for link in feedLinks {
                let rel = ((try? link.attr("rel")) ?? "").lowercased()
                let type = ((try? link.attr("type")) ?? "").lowercased()
                let href = (try? link.attr("href")) ?? ""
                guard !href.isEmpty else { continue }

                if rel == "next", let next = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                    feed.nextURL = next
                } else if rel == "search" {
                    if href.contains("{searchTerms}") {
                        feed.searchTemplateOrDescriptionURL = URL(string: href.replacingOccurrences(of: "{searchTerms}", with: "__QUERY__"), relativeTo: baseURL)?.absoluteURL
                        feed.isSearchTemplateDirect = true
                    } else if let searchURL = URL(string: href, relativeTo: baseURL)?.absoluteURL {
                        feed.searchTemplateOrDescriptionURL = searchURL
                        feed.isSearchTemplateDirect = false
                    }
                } else if rel == "subsection" || type.contains("profile=opds-catalog") {
                    let linkTitle = (try? link.attr("title"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !linkTitle.isEmpty, rel != "self" && rel != "start" && rel != "up",
                        let url = URL(string: href, relativeTo: baseURL)?.absoluteURL
                    {
                        feed.navigationItems.append(.init(id: url.absoluteString, title: linkTitle, url: url))
                    }
                }
            }
        }

        // Feed entries (may be navigation subsections OR book/series items)
        if let entryElements = try? feedEl.select("> entry") {
            for entryEl in entryElements {
                let id = ((try? entryEl.select("> id").first()?.text()) ?? UUID().uuidString)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = ((try? entryEl.select("> title").first()?.text()) ?? NSLocalizedString("UNTITLED"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let authors = ((try? entryEl.select("> author > name")) ?? Elements()).compactMap {
                    (try? $0.text().trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                }
                let rawSummary = (try? entryEl.select("> summary").first()?.text())
                    ?? (try? entryEl.select("> content").first()?.text())
                let summary = rawSummary.map { text -> String in
                    if text.contains("<"), let stripped = try? SwiftSoup.parse(text).text() {
                        return stripped
                    }
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let tags = ((try? entryEl.select("> category")) ?? Elements()).compactMap { cat -> String? in
                    let label = (try? cat.attr("label")) ?? ""
                    if !label.isEmpty { return label }
                    let term = (try? cat.attr("term")) ?? ""
                    return term.isEmpty ? nil : term
                }
                let updatedStr = (try? entryEl.select("> updated").first()?.text()) ?? ""
                let updated = isoFormatter.date(from: updatedStr)

                var coverURL: URL?
                var thumbnailURL: URL?
                var subsectionURL: URL?
                var acquisitions: [OPDSFeed.AcquisitionLink] = []

                if let links = try? entryEl.select("> link") {
                    for link in links {
                        let rel = ((try? link.attr("rel")) ?? "").lowercased()
                        let type = ((try? link.attr("type")) ?? "").lowercased()
                        let href = (try? link.attr("href")) ?? ""
                        guard !href.isEmpty, let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL else {
                            continue
                        }

                        if rel.contains("image/thumbnail") || rel == "thumbnail" {
                            thumbnailURL = resolved
                        } else if rel.contains("opds-spec.org/image") || rel == "cover" || (type.hasPrefix("image/") && coverURL == nil) {
                            coverURL = resolved
                        } else if rel.contains("acquisition") || isSupportedBookMimeType(type) {
                            acquisitions.append(.init(url: resolved, mediaType: type))
                        } else if rel == "subsection" || type.contains("atom+xml") {
                            subsectionURL = resolved
                        }
                    }
                }

                // Pure navigation entry (no cover & no acquisition, only subsection feed link)
                if acquisitions.isEmpty && coverURL == nil && thumbnailURL == nil, let subURL = subsectionURL {
                    feed.navigationItems.append(.init(id: subURL.absoluteString, title: title, url: subURL))
                } else {
                    feed.entries.append(.init(
                        id: id,
                        title: title,
                        authors: authors,
                        summary: summary,
                        tags: tags,
                        coverURL: coverURL ?? thumbnailURL,
                        updated: updated,
                        subsectionURL: subsectionURL,
                        acquisitions: acquisitions
                    ))
                }
            }
        }

        return feed
    }

    // MARK: - OPDS 2.0 JSON

    private static func parseOPDS2JSON(data: Data, baseURL: URL) -> OPDSFeed? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        var feed = OPDSFeed()
        if let metadata = root["metadata"] as? [String: Any] {
            feed.title = metadata["title"] as? String
        }
        if let links = root["links"] as? [[String: Any]] {
            for link in links {
                guard let href = link["href"] as? String else { continue }
                let rel = (link["rel"] as? String)?.lowercased() ?? ""
                if rel == "next" {
                    feed.nextURL = URL(string: href, relativeTo: baseURL)?.absoluteURL
                } else if rel == "search" {
                    let cleaned = href.replacingOccurrences(of: "{?query}", with: "?query=__QUERY__")
                        .replacingOccurrences(of: "{query}", with: "__QUERY__")
                    feed.searchTemplateOrDescriptionURL = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL
                    feed.isSearchTemplateDirect = true
                }
            }
        }
        if let navList = root["navigation"] as? [[String: Any]] {
            for nav in navList {
                guard
                    let href = nav["href"] as? String,
                    let title = nav["title"] as? String,
                    let url = URL(string: href, relativeTo: baseURL)?.absoluteURL
                else { continue }
                feed.navigationItems.append(.init(id: url.absoluteString, title: title, url: url))
            }
        }
        if let pubs = root["publications"] as? [[String: Any]] {
            for pub in pubs {
                let meta = pub["metadata"] as? [String: Any] ?? [:]
                let title = (meta["title"] as? String) ?? NSLocalizedString("UNTITLED")
                let id = (meta["identifier"] as? String) ?? title
                let desc = meta["description"] as? String
                var authors: [String] = []
                if let authorStr = meta["author"] as? String {
                    authors = [authorStr]
                } else if let authorList = meta["author"] as? [[String: Any]] {
                    authors = authorList.compactMap { $0["name"] as? String }
                }
                var coverURL: URL?
                if let images = pub["images"] as? [[String: Any]],
                    let firstHref = images.first?["href"] as? String
                {
                    coverURL = URL(string: firstHref, relativeTo: baseURL)?.absoluteURL
                }
                var acquisitions: [OPDSFeed.AcquisitionLink] = []
                if let links = pub["links"] as? [[String: Any]] {
                    for link in links {
                        guard
                            let href = link["href"] as? String,
                            let url = URL(string: href, relativeTo: baseURL)?.absoluteURL
                        else { continue }
                        let type = (link["type"] as? String)?.lowercased() ?? ""
                        if isSupportedBookMimeType(type) || ((link["rel"] as? String)?.contains("acquisition") == true) {
                            acquisitions.append(.init(url: url, mediaType: type))
                        }
                    }
                }
                feed.entries.append(.init(
                    id: id,
                    title: title,
                    authors: authors,
                    summary: desc,
                    tags: [],
                    coverURL: coverURL,
                    updated: nil,
                    subsectionURL: nil,
                    acquisitions: acquisitions
                ))
            }
        }
        return feed
    }

    static func isSupportedBookMimeType(_ mime: String) -> Bool {
        mime.contains("epub")
            || mime.contains("comicbook")
            || mime.contains("cbz")
            || mime == "application/zip"
            || mime.hasPrefix("text/plain")
            || mime.hasPrefix("text/markdown")
    }
}
