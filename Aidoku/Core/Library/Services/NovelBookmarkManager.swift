//
//  NovelBookmarkManager.swift
//  Aidoku
//

import AidokuRunner
import Foundation

final class NovelBookmarkManager: Sendable {
    static let shared = NovelBookmarkManager()

    private init() {}

    func getBookmarks(for mangaId: MangaIdentifier, chapterId: String? = nil) async -> [BookmarkItem] {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getBookmarks(
                mangaId: mangaId,
                chapterId: chapterId,
                context: context
            )
        }
    }

    func existingBookmark(
        mangaId: MangaIdentifier,
        chapterId: String,
        pageIndex: Int,
        characterOffset: Int
    ) async -> BookmarkItem? {
        let items = await getBookmarks(for: mangaId, chapterId: chapterId)
        return items.first { item in
            if characterOffset > 0 && item.characterOffset > 0 {
                return abs(item.characterOffset - characterOffset) < 120
            }
            return item.pageIndex == pageIndex
        }
    }

    @discardableResult
    func toggleBookmark(
        mangaId: MangaIdentifier,
        chapter: AidokuRunner.Chapter,
        pageIndex: Int,
        characterOffset: Int,
        snippet: String?
    ) async -> Bool {
        if let existing = await existingBookmark(
            mangaId: mangaId,
            chapterId: chapter.key,
            pageIndex: pageIndex,
            characterOffset: characterOffset
        ) {
            await CoreDataManager.shared.removeBookmark(id: existing.id, mangaId: mangaId)
            return false
        }

        let item = BookmarkItem(
            id: UUID().uuidString,
            sourceId: mangaId.sourceKey,
            mangaId: mangaId.mangaKey,
            chapterId: chapter.key,
            chapterTitle: chapter.formattedTitle(),
            pageIndex: max(1, pageIndex),
            characterOffset: max(0, characterOffset),
            snippet: snippet?.isEmpty == false ? snippet : nil,
            note: nil,
            dateCreated: .now
        )
        await CoreDataManager.shared.addBookmark(item)
        return true
    }

    func removeBookmark(_ item: BookmarkItem) async {
        await CoreDataManager.shared.removeBookmark(id: item.id, mangaId: item.mangaIdentifier)
    }
}
