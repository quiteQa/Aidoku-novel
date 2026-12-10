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
        "小説",
        "ライトノベル",
        "ラノベ",
        "文芸"
    ]

    private static let novelFileExtensions: Set<String> = [
        "epub",
        "txt",
        "md",
        "markdown"
    ]

    static func infer(
        sourceKey: String,
        mangaKey: String? = nil,
        tags: [String]? = nil,
        url: URL? = nil
    ) -> MediaContentType {
        if let urlExt = url?.pathExtension.lowercased(), novelFileExtensions.contains(urlExt) {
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
        let lowerSource = sourceKey.lowercased()
        if lowerSource.contains(".novel") || lowerSource.hasSuffix("-novel") || lowerSource.hasPrefix("novel.") {
            return .novel
        }
        return .manga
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
