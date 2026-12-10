//
//  OPDSSource.swift
//  Aidoku
//

import AidokuRunner
import CryptoKit
import Foundation

extension AidokuRunner.Source {
    static func opds(
        key: String = "opds",
        name: String,
        server: String
    ) -> AidokuRunner.Source {
        .init(
            url: nil,
            key: key,
            name: name,
            version: 1,
            languages: ["multi"],
            urls: UserDefaults.standard.string(forKey: "\(key).server")
                .flatMap { URL(string: $0) }
                .flatMap { [$0] } ?? [],
            contentRating: .safe,
            config: .init(
                languageSelectType: .single
            ),
            staticListings: [],
            staticFilters: [],
            staticSettings: [],
            runner: OPDSSourceRunner(sourceKey: key, name: name, server: server)
        )
    }
}

actor OPDSSourceRunner: Runner {
    static let sourceKeyPrefix = "opds"

    let sourceKey: String
    private var name: String
    private var defaultServer: String

    // Cache pagination next-page URLs per feed identifier
    private var nextURLByPage: [String: URL] = [:]
    private var cachedEntryByKey: [String: OPDSFeed.Entry] = [:]
    private var cachedSearchTemplate: String?

    let features: SourceFeatures = .init(
        providesListings: true,
        providesHome: false,
        dynamicFilters: false,
        dynamicSettings: true,
        dynamicListings: true,
        providesImageRequests: true,
        providesBaseUrl: true,
        handlesBasicLogin: true
    )

    init(sourceKey: String, name: String, server: String) {
        self.sourceKey = sourceKey
        self.name = name
        self.defaultServer = server
    }

    private func getConfiguredServer() throws(SourceError) -> URL {
        let raw = UserDefaults.standard.string(forKey: "\(sourceKey).server") ?? defaultServer
        guard let url = URL(string: raw) else {
            throw SourceError.message("NO_SERVER_CONFIGURED")
        }
        return url
    }

    private func getAuthorizationHeader() -> String? {
        let username = UserDefaults.standard.string(forKey: "\(sourceKey).login.username")
        let password = UserDefaults.standard.string(forKey: "\(sourceKey).login.password")
        guard let username, !username.isEmpty, let password else { return nil }
        let encoded = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    private func fetchData(from url: URL) async throws(SourceError) -> Data {
        var request = URLRequest(url: url)
        if let auth = getAuthorizationHeader() {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        request.setValue(
            "application/atom+xml, application/opds+json, application/xml, text/xml, */*",
            forHTTPHeaderField: "Accept"
        )
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode)
        else {
            throw SourceError.networkError
        }
        return data
    }

    // MARK: - Runner Conformance

    func getBaseUrl() async throws -> URL? {
        try? getConfiguredServer()
    }

    func getImageRequest(url: String, context: PageContext?) async throws -> URLRequest {
        guard let targetURL = URL(string: url) else {
            throw SourceError.message("INVALID_URL")
        }
        var request = URLRequest(url: targetURL)
        if let auth = getAuthorizationHeader() {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func getListings() async throws -> [AidokuRunner.Listing] {
        let rootURL = try getConfiguredServer()
        let data = try await fetchData(from: rootURL)
        guard let feed = OPDSParser.parseFeed(data: data, baseURL: rootURL) else {
            return []
        }
        await cacheSearchTemplateIfNeeded(from: feed, baseURL: rootURL)

        var listings: [AidokuRunner.Listing] = []
        if !feed.entries.isEmpty {
            listings.append(.init(id: rootURL.absoluteString, name: feed.title ?? name, kind: .default))
        }
        for nav in feed.navigationItems {
            listings.append(.init(id: nav.url.absoluteString, name: nav.title, kind: .default))
        }
        return listings
    }

    func getMangaList(listing: AidokuRunner.Listing, page: Int) async throws -> AidokuRunner.MangaPageResult {
        let feedURL: URL
        if page == 1 {
            guard let url = URL(string: listing.id) else {
                throw SourceError.message("INVALID_URL")
            }
            feedURL = url
        } else {
            guard let next = nextURLByPage["\(listing.id)#\(page)"] else {
                return .init(entries: [], hasNextPage: false)
            }
            feedURL = next
        }
        return try await loadEntriesPage(from: feedURL, scopeId: listing.id, page: page)
    }

    func getSearchMangaList(
        query: String?,
        page: Int,
        filters: [AidokuRunner.FilterValue]
    ) async throws -> AidokuRunner.MangaPageResult {
        let rootURL = try getConfiguredServer()
        guard let query, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            return try await loadEntriesPage(from: rootURL, scopeId: "root", page: page)
        }

        if page > 1 {
            guard let next = nextURLByPage["search:\(query)#\(page)"] else {
                return .init(entries: [], hasNextPage: false)
            }
            return try await loadEntriesPage(from: next, scopeId: "search:\(query)", page: page)
        }

        if cachedSearchTemplate == nil {
            if let data = try? await fetchData(from: rootURL),
                let rootFeed = OPDSParser.parseFeed(data: data, baseURL: rootURL)
            {
                await cacheSearchTemplateIfNeeded(from: rootFeed, baseURL: rootURL)
            }
        }

        if let template = cachedSearchTemplate {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            let urlString = template.replacingOccurrences(of: "__QUERY__", with: encoded)
                .replacingOccurrences(of: "{searchTerms}", with: encoded)
            if let searchURL = URL(string: urlString) {
                return try await loadEntriesPage(from: searchURL, scopeId: "search:\(query)", page: 1)
            }
        }

        // Fallback: client-side filter over root / first catalog feed
        let initial = try await loadEntriesPage(from: rootURL, scopeId: "root", page: 1)
        let lower = query.lowercased()
        let filtered = initial.entries.filter {
            $0.title.lowercased().contains(lower)
                || ($0.authors?.contains(where: { $0.lowercased().contains(lower) }) ?? false)
        }
        return .init(entries: filtered, hasNextPage: false)
    }

    func getMangaUpdate(
        manga: AidokuRunner.Manga,
        needsDetails: Bool,
        needsChapters: Bool
    ) async throws -> AidokuRunner.Manga {
        var updated = manga
        let entry = cachedEntryByKey[manga.key]

        if needsDetails, let entry {
            updated.title = entry.title
            updated.authors = entry.authors.isEmpty ? updated.authors : entry.authors
            updated.description = entry.summary ?? updated.description
            updated.cover = entry.coverURL?.absoluteString ?? updated.cover
            updated.tags = entry.tags.isEmpty ? updated.tags : entry.tags
        }

        guard needsChapters else {
            return updated
        }

        // Case 1: Entry has a direct book acquisition link (EPUB / TXT / CBZ)
        if let acquisition = preferredAcquisition(from: entry, fallbackKey: manga.key) {
            updated.chapters = try await buildChaptersFromAcquisition(
                acquisition: acquisition,
                bookTitle: updated.title,
                uploadedDate: entry?.updated
            )
            return updated
        }

        // Case 2: Entry is a series/folder pointing to a subsection OPDS feed
        let subURL = entry?.subsectionURL ?? URL(string: manga.key)
        if let subURL {
            let data = try await fetchData(from: subURL)
            if let subFeed = OPDSParser.parseFeed(data: data, baseURL: subURL) {
                var chapters: [AidokuRunner.Chapter] = []
                for (index, subEntry) in subFeed.entries.enumerated() {
                    cachedEntryByKey[subEntry.id] = subEntry
                    guard let acq = preferredAcquisition(from: subEntry, fallbackKey: nil) else { continue }
                    let key = encodeChapterKey(url: acq.url, mime: acq.mediaType, subIndex: nil)
                    chapters.append(.init(
                        key: key,
                        title: subEntry.title,
                        chapterNumber: Float(index + 1),
                        dateUploaded: subEntry.updated,
                        url: acq.url,
                        thumbnail: subEntry.coverURL?.absoluteString
                    ))
                }
                // Aidoku lists chapters newest-first
                updated.chapters = chapters.reversed()
            }
        }

        return updated
    }

    func getPageList(
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter
    ) async throws -> [AidokuRunner.Page] {
        guard let decoded = decodeChapterKey(chapter.key) else {
            return []
        }

        let cacheFolder = try await ensureDownloadedBook(url: decoded.url, mime: decoded.mime)
        let bookFile = cacheFolder.appendingPathComponent("book.bin")

        if decoded.mime.contains("epub") || decoded.url.pathExtension.lowercased() == "epub" {
            let assetsDir = cacheFolder.appendingPathComponent("assets", isDirectory: true)
            guard let parsed = EpubParser.parse(url: bookFile, assetsDirectory: assetsDir) else {
                return []
            }
            if let idx = decoded.subIndex, idx >= 0 && idx < parsed.book.chapters.count {
                return [.init(content: .text(parsed.book.chapters[idx].markdown))]
            }
            let allMarkdown = parsed.book.chapters.map(\.markdown).joined(separator: "\n\n---\n\n")
            return allMarkdown.isEmpty ? [] : [.init(content: .text(allMarkdown))]
        }

        if decoded.mime.hasPrefix("text/") || ["txt", "md"].contains(decoded.url.pathExtension.lowercased()) {
            guard let parsed = TxtBookParser.parse(url: bookFile) else { return [] }
            if let idx = decoded.subIndex, idx >= 0 && idx < parsed.chapters.count {
                return [.init(content: .text(parsed.chapters[idx].markdown))]
            }
            let allMarkdown = parsed.chapters.map(\.markdown).joined(separator: "\n\n")
            return allMarkdown.isEmpty ? [] : [.init(content: .text(allMarkdown))]
        }

        // CBZ / ZIP comic archive
        return LocalFileManager.shared.readPages(from: bookFile)
    }

    func getSettings() async throws -> [Setting] {
        let server = UserDefaults.standard.string(forKey: "\(sourceKey).server") ?? defaultServer
        return [
            .init(
                title: NSLocalizedString("SERVER_URL"),
                value: .group(.init(items: [
                    .init(
                        key: "server",
                        title: NSLocalizedString("OPDS_SERVER_URL"),
                        value: .text(.init(placeholder: server, defaultValue: server))
                    )
                ]))
            )
        ]
    }

    func handleBasicLogin(key: String, username: String, password: String) async throws -> Bool {
        UserDefaults.standard.setValue(username, forKey: "\(sourceKey).login.username")
        UserDefaults.standard.setValue(password, forKey: "\(sourceKey).login.password")
        return true
    }

    // MARK: - Internal Helpers

    private func loadEntriesPage(
        from feedURL: URL,
        scopeId: String,
        page: Int
    ) async throws -> AidokuRunner.MangaPageResult {
        let data = try await fetchData(from: feedURL)
        guard let feed = OPDSParser.parseFeed(data: data, baseURL: feedURL) else {
            return .init(entries: [], hasNextPage: false)
        }
        await cacheSearchTemplateIfNeeded(from: feed, baseURL: feedURL)

        var currentFeed = feed
        // If user opened a pure navigation feed that itself contains sub-navigation links and 0 books,
        // automatically follow the first subsection so listings are never blank
        if currentFeed.entries.isEmpty, let firstSub = currentFeed.navigationItems.first, page == 1 {
            if let subData = try? await fetchData(from: firstSub.url),
                let subFeed = OPDSParser.parseFeed(data: subData, baseURL: firstSub.url)
            {
                currentFeed = subFeed
            }
        }

        if let next = currentFeed.nextURL {
            nextURLByPage["\(scopeId)#\(page + 1)"] = next
        }

        let mangaEntries: [AidokuRunner.Manga] = currentFeed.entries.map { entry in
            let key = preferredAcquisition(from: entry, fallbackKey: nil)
                .map { encodeMangaAcquisitionKey(entryId: entry.id, link: $0) }
                ?? entry.subsectionURL?.absoluteString
                ?? entry.id
            cachedEntryByKey[key] = entry

            var tags = entry.tags
            let isNovel = entry.acquisitions.contains {
                $0.mediaType.contains("epub") || $0.mediaType.hasPrefix("text/")
                    || ["epub", "txt", "md"].contains($0.url.pathExtension.lowercased())
            }
            if isNovel && !tags.contains(where: { $0.lowercased().contains("novel") }) {
                tags.insert(NSLocalizedString("NOVEL"), at: 0)
            }

            return AidokuRunner.Manga(
                sourceKey: sourceKey,
                key: key,
                title: entry.title,
                cover: entry.coverURL?.absoluteString,
                authors: entry.authors.isEmpty ? nil : entry.authors,
                description: entry.summary,
                url: entry.acquisitions.first?.url ?? entry.subsectionURL,
                tags: tags.isEmpty ? nil : tags
            )
        }

        return .init(entries: mangaEntries, hasNextPage: currentFeed.nextURL != nil)
    }

    private func cacheSearchTemplateIfNeeded(from feed: OPDSFeed, baseURL: URL) async {
        guard cachedSearchTemplate == nil, let searchURL = feed.searchTemplateOrDescriptionURL else {
            return
        }
        if feed.isSearchTemplateDirect {
            cachedSearchTemplate = searchURL.absoluteString
        } else if let data = try? await fetchData(from: searchURL),
            let template = OPDSParser.parseOpenSearchTemplate(data: data, baseURL: searchURL)
        {
            cachedSearchTemplate = template
        }
    }

    private func preferredAcquisition(
        from entry: OPDSFeed.Entry?,
        fallbackKey: String?
    ) -> OPDSFeed.AcquisitionLink? {
        if let entry, !entry.acquisitions.isEmpty {
            // Prefer EPUB > CBZ/ZIP > Plain Text
            if let epub = entry.acquisitions.first(where: { $0.mediaType.contains("epub") }) {
                return epub
            }
            if let cbz = entry.acquisitions.first(where: { $0.mediaType.contains("comicbook") || $0.mediaType.contains("cbz") }) {
                return cbz
            }
            return entry.acquisitions.first
        }
        if let fallbackKey, let decoded = decodeMangaAcquisitionKey(fallbackKey) {
            return decoded
        }
        return nil
    }

    private func buildChaptersFromAcquisition(
        acquisition: OPDSFeed.AcquisitionLink,
        bookTitle: String,
        uploadedDate: Date?
    ) async throws -> [AidokuRunner.Chapter] {
        let isEpub = acquisition.mediaType.contains("epub")
            || acquisition.url.pathExtension.lowercased() == "epub"
        let isText = acquisition.mediaType.hasPrefix("text/")
            || ["txt", "md"].contains(acquisition.url.pathExtension.lowercased())

        if isEpub || isText {
            if let cacheFolder = try? await ensureDownloadedBook(url: acquisition.url, mime: acquisition.mediaType) {
                let bookFile = cacheFolder.appendingPathComponent("book.bin")
                let assetsDir = cacheFolder.appendingPathComponent("assets", isDirectory: true)
                let parsedChapters: [ParsedNovelChapter]? = if isEpub {
                    EpubParser.parse(url: bookFile, assetsDirectory: assetsDir)?.book.chapters
                } else {
                    TxtBookParser.parse(url: bookFile)?.chapters
                }
                if let parsedChapters, !parsedChapters.isEmpty {
                    // Aidoku expects descending chapter order (latest first)
                    return parsedChapters.enumerated().reversed().map { idx, ch in
                        .init(
                            key: encodeChapterKey(url: acquisition.url, mime: acquisition.mediaType, subIndex: idx),
                            title: ch.title,
                            chapterNumber: ch.chapterNumber,
                            volumeNumber: ch.volumeNumber,
                            dateUploaded: uploadedDate,
                            url: acquisition.url
                        )
                    }
                }
            }
        }

        // Single archive/book fallback
        return [
            .init(
                key: encodeChapterKey(url: acquisition.url, mime: acquisition.mediaType, subIndex: nil),
                title: bookTitle,
                chapterNumber: 1,
                dateUploaded: uploadedDate,
                url: acquisition.url
            )
        ]
    }

    private func ensureDownloadedBook(url: URL, mime: String) async throws(SourceError) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            .compactMap { String(format: "%02x", $0) }
            .joined()
            .prefix(24)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("opds_cache_\(digest)", isDirectory: true)
        let bookFile = folder.appendingPathComponent("book.bin")
        if !bookFile.exists {
            folder.createDirectory()
            let data = try await fetchData(from: url)
            do {
                try data.write(to: bookFile, options: .atomic)
            } catch {
                throw SourceError.message("FILE_WRITE_FAILED")
            }
        }
        return folder
    }

    private func encodeMangaAcquisitionKey(entryId: String, link: OPDSFeed.AcquisitionLink) -> String {
        "opds_acq|\(link.mediaType)|\(link.url.absoluteString)"
    }

    private func decodeMangaAcquisitionKey(_ key: String) -> OPDSFeed.AcquisitionLink? {
        guard key.hasPrefix("opds_acq|") else { return nil }
        let parts = key.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, let url = URL(string: parts[2]) else { return nil }
        return .init(url: url, mediaType: parts[1])
    }

    private func encodeChapterKey(url: URL, mime: String, subIndex: Int?) -> String {
        let idxPart = subIndex.map(String.init) ?? "all"
        return "\(mime)|\(idxPart)|\(url.absoluteString)"
    }

    private func decodeChapterKey(_ key: String) -> (mime: String, subIndex: Int?, url: URL)? {
        let parts = key.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, let url = URL(string: parts[2]) else { return nil }
        let idx = parts[1] == "all" ? nil : Int(parts[1])
        return (parts[0], idx, url)
    }
}
