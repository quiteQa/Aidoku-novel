//
//  BackupBookmark.swift
//  Aidoku
//

import CoreData
import Foundation

struct BackupBookmark: Codable, Hashable, Sendable {
    var id: String
    var sourceId: String
    var mangaId: String
    var chapterId: String
    var chapterTitle: String?
    var pageIndex: Int
    var characterOffset: Int
    var snippet: String?
    var note: String?
    var dateCreated: Date

    init(bookmarkObject: BookmarkObject) {
        id = bookmarkObject.id
        sourceId = bookmarkObject.sourceId
        mangaId = bookmarkObject.mangaId
        chapterId = bookmarkObject.chapterId
        chapterTitle = bookmarkObject.chapterTitle
        pageIndex = Int(bookmarkObject.pageIndex)
        characterOffset = Int(bookmarkObject.characterOffset)
        snippet = bookmarkObject.snippet
        note = bookmarkObject.note
        dateCreated = bookmarkObject.dateCreated
    }

    func toObject(context: NSManagedObjectContext) -> BookmarkObject {
        let obj = BookmarkObject(context: context)
        obj.id = id
        obj.sourceId = sourceId
        obj.mangaId = mangaId
        obj.chapterId = chapterId
        obj.chapterTitle = chapterTitle
        obj.pageIndex = Int32(pageIndex)
        obj.characterOffset = Int32(characterOffset)
        obj.snippet = snippet
        obj.note = note
        obj.dateCreated = dateCreated
        return obj
    }
}
