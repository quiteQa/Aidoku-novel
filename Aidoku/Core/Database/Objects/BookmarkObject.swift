//
//  BookmarkObject.swift
//  Aidoku
//

import CoreData
import Foundation

struct BookmarkItem: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let sourceId: String
    let mangaId: String
    let chapterId: String
    var chapterTitle: String?
    var pageIndex: Int
    var characterOffset: Int
    var snippet: String?
    var note: String?
    var dateCreated: Date

    var mangaIdentifier: MangaIdentifier {
        .init(sourceKey: sourceId, mangaKey: mangaId)
    }

    var chapterIdentifier: ChapterIdentifier {
        .init(sourceKey: sourceId, mangaKey: mangaId, chapterKey: chapterId)
    }
}

@objc(BookmarkObject)
public class BookmarkObject: NSManagedObject {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<BookmarkObject> {
        NSFetchRequest<BookmarkObject>(entityName: "Bookmark")
    }

    @NSManaged public var id: String
    @NSManaged public var sourceId: String
    @NSManaged public var mangaId: String
    @NSManaged public var chapterId: String
    @NSManaged public var chapterTitle: String?
    @NSManaged public var pageIndex: Int32
    @NSManaged public var characterOffset: Int32
    @NSManaged public var snippet: String?
    @NSManaged public var note: String?
    @NSManaged public var dateCreated: Date

    func load(from item: BookmarkItem) {
        id = item.id
        sourceId = item.sourceId
        mangaId = item.mangaId
        chapterId = item.chapterId
        chapterTitle = item.chapterTitle
        pageIndex = Int32(item.pageIndex)
        characterOffset = Int32(item.characterOffset)
        snippet = item.snippet
        note = item.note
        dateCreated = item.dateCreated
    }

    func toItem() -> BookmarkItem {
        BookmarkItem(
            id: id,
            sourceId: sourceId,
            mangaId: mangaId,
            chapterId: chapterId,
            chapterTitle: chapterTitle,
            pageIndex: Int(pageIndex),
            characterOffset: Int(characterOffset),
            snippet: snippet,
            note: note,
            dateCreated: dateCreated
        )
    }
}
