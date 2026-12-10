//
//  CoreDataManager+Bookmark.swift
//  Aidoku
//

import CoreData
import Foundation

extension CoreDataManager {
    func clearBookmarks(context: NSManagedObjectContext) {
        clear(request: BookmarkObject.fetchRequest(), context: context)
    }

    func getBookmarks(context: NSManagedObjectContext) -> [BookmarkObject] {
        let request = BookmarkObject.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "dateCreated", ascending: false)]
        return (try? context.fetch(request)) ?? []
    }

    func getBookmarks(
        mangaId: MangaIdentifier,
        chapterId: String? = nil,
        context: NSManagedObjectContext
    ) -> [BookmarkItem] {
        let request = BookmarkObject.fetchRequest()
        if let chapterId {
            request.predicate = NSPredicate(
                format: "sourceId == %@ AND mangaId == %@ AND chapterId == %@",
                mangaId.sourceKey,
                mangaId.mangaKey,
                chapterId
            )
        } else {
            request.predicate = NSPredicate(
                format: "sourceId == %@ AND mangaId == %@",
                mangaId.sourceKey,
                mangaId.mangaKey
            )
        }
        request.sortDescriptors = [NSSortDescriptor(key: "dateCreated", ascending: false)]
        return ((try? context.fetch(request)) ?? []).map { $0.toItem() }
    }

    func addBookmark(_ item: BookmarkItem) async {
        await container.performBackgroundTask { context in
            let request = BookmarkObject.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", item.id)
            request.fetchLimit = 1
            let object = (try? context.fetch(request))?.first ?? BookmarkObject(context: context)
            object.load(from: item)
            do {
                try context.save()
            } catch {
                LogManager.logger.error("CoreDataManager.addBookmark: \(error.localizedDescription)")
            }
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .bookmarksChanged, object: item.mangaIdentifier)
        }
    }

    func removeBookmark(id: String, mangaId: MangaIdentifier? = nil) async {
        await container.performBackgroundTask { context in
            let request = BookmarkObject.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@", id)
            if let objects = try? context.fetch(request) {
                for obj in objects {
                    context.delete(obj)
                }
                try? context.save()
            }
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .bookmarksChanged, object: mangaId)
        }
    }
}
