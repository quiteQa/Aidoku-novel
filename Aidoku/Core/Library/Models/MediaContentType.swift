//
//  MediaContentType.swift
//  Aidoku
//

import AidokuRunner
import Foundation

enum MediaContentType: Int16, Codable, CaseIterable, Hashable, Sendable {
    case manga = 0
    case novel = 1
    case mixed = 2

    var stringValue: String {
        switch self {
            case .manga: "manga"
            case .novel: "novel"
            case .mixed: "mixed"
        }
    }

    init?(stringValue: String) {
        switch stringValue {
            case "manga": self = .manga
            case "novel": self = .novel
            case "mixed": self = .mixed
            default: return nil
        }
    }

    var title: String {
        switch self {
            case .manga: NSLocalizedString("MANGA")
            case .novel: NSLocalizedString("NOVEL")
            case .mixed: NSLocalizedString("MEDIA_MIXED")
        }
    }

    var systemImageName: String {
        switch self {
            case .manga: "photo.on.rectangle.angled"
            case .novel: "book.pages"
            case .mixed: "text.book.closed"
        }
    }

    var isNovelLike: Bool {
        self == .novel || self == .mixed
    }

    private static let novelTagKeywords: Set<String> = [
        "novel",
        "light novel",
        "lightnovel",
        "web novel",
        "webnovel",
        "fiction",
        "epub",
        "txt",
        "小说",
        "轻小说",
        "网文",
        "网络小说",
        "小說",
        "輕小說",
        "小説",
        "ライトノベル",
        "ラノベ",
        "文芸",
        NSLocalizedString("NOVEL").lowercased()
    ]

    private static let novelFileExtensions: Set<String> = [
        "epub",
        "txt",
        "xtx",
        "md",
        "markdown",
        "html",
        "htm",
        "xhtml",
        "fb2",
        "fb2.zip",
        "rtf",
        "docx",
        "odt",
        "mobi",
        "azw",
        "azw3",
        "prc"
    ]

    static func isNovelFile(_ url: URL?) -> Bool {
        guard let url else { return false }
        return novelFileExtensions.contains(url.pathExtension.lowercased())
            || url.lastPathComponent.lowercased().hasSuffix(".fb2.zip")
    }

    private static func isNovelMediaType(_ value: Substring) -> Bool {
        let mediaType = value.lowercased()
        return mediaType.contains("epub") || mediaType.hasPrefix("text/")
    }

    static func isNovelChapter(sourceKey: String, chapterKey: String, url: URL?) -> Bool {
        if isNovelFile(url) {
            return true
        }
        guard sourceKey.lowercased().hasPrefix("opds") else { return false }
        return isNovelMediaType(chapterKey.prefix(while: { $0 != "|" }))
    }

    static func infer(
        sourceKey: String,
        mangaKey: String? = nil,
        tags: [String]? = nil,
        url: URL? = nil,
        sourceType: MediaContentType? = nil
    ) -> MediaContentType {
        if isNovelFile(url) {
            return .novel
        }
        if let mangaKey, mangaKey.hasPrefix("opds_acq|"),
            let mediaType = mangaKey.split(separator: "|", maxSplits: 2).dropFirst().first,
            isNovelMediaType(mediaType)
        {
            return .novel
        }
        if let key = mangaKey?.lowercased() {
            for ext in novelFileExtensions where key.hasSuffix(".\(ext)") {
                return .novel
            }
            if key.hasPrefix("novel:") || key.hasPrefix("epub:") || key.hasPrefix("txt:") {
                return .novel
            }
        }
        if let tags {
            for tag in tags {
                let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if novelTagKeywords.contains(normalized) {
                    return .novel
                }
            }
        }
        let sourceType = sourceType ?? inferSourceType(sourceId: sourceKey, name: "")
        return sourceType == .novel ? .novel : .manga
    }

    static func inferSourceType(
        sourceId: String,
        name: String,
        altNames: [String] = []
    ) -> MediaContentType {
        let lowerId = sourceId.lowercased()
        if lowerId == "local"
            || lowerId.hasPrefix("kavita")
            || lowerId.hasPrefix("komga")
            || lowerId.hasPrefix("opds")
        {
            return .mixed
        }
        let allNames = ([name] + altNames).map { $0.lowercased() }
        let novelHints = ["novel", "syosetu", "kakuyomu", "aozora", "ln", "小说", "轻小说", "小説", "文庫", "阅读"]
        let mangaHints = ["manga", "comic", "toon", "漫画", "マンガ", "コミック"]

        let matchesNovel = lowerId.contains("novel")
            || allNames.contains(where: { candidate in novelHints.contains(where: { candidate.contains($0) }) })
        let matchesManga = lowerId.contains("manga")
            || allNames.contains(where: { candidate in mangaHints.contains(where: { candidate.contains($0) }) })

        if matchesNovel && matchesManga {
            return .mixed
        }
        if matchesNovel {
            return .novel
        }
        return .manga
    }
}

enum MediaFilterScope: Int, CaseIterable, Codable, Sendable {
    case all = 0
    case manga = 1
    case novel = 2

    var title: String {
        switch self {
            case .all: NSLocalizedString("ALL")
            case .manga: NSLocalizedString("MANGA")
            case .novel: NSLocalizedString("NOVEL")
        }
    }

    func matches(_ contentType: MediaContentType) -> Bool {
        switch self {
            case .all: true
            case .manga: contentType == .manga || contentType == .mixed
            case .novel: contentType == .novel || contentType == .mixed
        }
    }
}
