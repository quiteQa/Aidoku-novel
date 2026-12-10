//
//  ReaderChapterListView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/20/22.
//

import AidokuRunner
import SwiftUI

struct ReaderChapterListView: View {
    enum Tab: Int, CaseIterable {
        case chapters
        case bookmarks

        var title: String {
            switch self {
                case .chapters: NSLocalizedString("CHAPTER_TOC")
                case .bookmarks: NSLocalizedString("BOOKMARKS")
            }
        }
    }

    var chapterList: [AidokuRunner.Chapter]
    @State var chapter: AidokuRunner.Chapter
    var mangaId: MangaIdentifier?
    var chapterSet: ((AidokuRunner.Chapter) -> Void)?
    var bookmarkSelected: ((BookmarkItem) -> Void)?

    @State private var selectedTab: Tab = .chapters
    @State private var searchQuery = ""
    @State private var reversedOrder = false
    @State private var bookmarks: [BookmarkItem] = []

    @Environment(\.dismiss) private var dismiss

    private var displayedChapters: [AidokuRunner.Chapter] {
        let ordered = reversedOrder ? Array(chapterList.reversed()) : chapterList
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return ordered }
        return ordered.filter { ch in
            displayString(for: ch).lowercased().contains(trimmed)
                || (ch.title?.lowercased().contains(trimmed) ?? false)
        }
    }

    var body: some View {
        PlatformNavigationStack {
            Group {
                if selectedTab == .chapters {
                    chaptersListView
                } else {
                    bookmarksListView
                }
            }
            .navigationTitle(mangaId == nil ? NSLocalizedString("CHAPTERS") : selectedTab.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if mangaId != nil {
                    ToolbarItem(placement: .principal) {
                        Picker("", selection: $selectedTab) {
                            ForEach(Tab.allCases, id: \.self) { tab in
                                Text(tab.title).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 200)
                    }
                }
                if selectedTab == .chapters {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            reversedOrder.toggle()
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .task {
                await reloadBookmarks()
            }
            .onReceive(NotificationCenter.default.publisher(for: .bookmarksChanged)) { _ in
                Task {
                    await reloadBookmarks()
                }
            }
        }
    }

    private var chaptersListView: some View {
        ScrollViewReader { proxy in
            List(displayedChapters) { item in
                Button {
                    self.chapter = item
                    chapterSet?(item)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayString(for: item))
                                .foregroundColor(.primary)
                                .font(.subheadline)
                            if let title = item.title, item.chapterNumber != nil || item.volumeNumber != nil {
                                Text(title)
                                    .foregroundColor(.secondary)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if item == self.chapter {
                            Image(systemName: "checkmark")
                                .foregroundColor(.accentColor)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .id(item.id)
            }
            .searchable(text: $searchQuery)
            .onAppear {
                proxy.scrollTo(chapter.id, anchor: .center)
            }
        }
    }

    @ViewBuilder
    private var bookmarksListView: some View {
        if bookmarks.isEmpty {
            UnavailableView(
                NSLocalizedString("NO_BOOKMARKS"),
                systemImage: "bookmark",
                description: Text(NSLocalizedString("NO_BOOKMARKS_TEXT"))
            )
        } else {
            List {
                ForEach(bookmarks) { bookmark in
                    Button {
                        dismiss()
                        bookmarkSelected?(bookmark)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(bookmark.chapterTitle ?? bookmark.chapterId)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: NSLocalizedString("PAGE_X"), bookmark.pageIndex))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let snippet = bookmark.snippet, !snippet.isEmpty {
                                Text(snippet)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Text(bookmark.dateCreated, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { offsets in
                    let itemsToDelete = offsets.map { bookmarks[$0] }
                    bookmarks.remove(atOffsets: offsets)
                    Task {
                        for item in itemsToDelete {
                            await NovelBookmarkManager.shared.removeBookmark(item)
                        }
                    }
                }
            }
        }
    }

    private func reloadBookmarks() async {
        guard let mangaId else { return }
        bookmarks = await NovelBookmarkManager.shared.getBookmarks(for: mangaId)
    }

    private func displayString(for chapter: AidokuRunner.Chapter) -> String {
        if let chapterNum = chapter.chapterNumber {
            if let volumeNum = chapter.volumeNumber {
                String(
                    format: NSLocalizedString("VOL_X") + " " + NSLocalizedString("CH_X"),
                    volumeNum,
                    chapterNum
                )
            } else {
                String(format: NSLocalizedString("CHAPTER_X"), chapterNum)
            }
        } else if let volumeNum = chapter.volumeNumber {
            String(format: NSLocalizedString("VOLUME_X"), volumeNum)
        } else {
            chapter.title ?? ""
        }
    }
}
