//
//  LocalModels.swift
//  Aidoku
//
//  Created by Skitty on 6/10/25.
//

import UIKit

enum LocalFileManagerError: Error {
    case invalidFileType
    case cannotReadArchive
    case noImagesFound
    case emptyTextContent
    case fileCopyFailed
    case cannotSaveImport
}

struct LocalSeriesInfo: Hashable {
    let coverUrl: String
    let name: String
    let chapterCount: Int
}

enum LocalFileType: Hashable, Sendable {
    case cbz
    case zip
    case pdf
    case epub
    case txt
    case xtx
    case md

    var localizedName: String {
        switch self {
            case .cbz: NSLocalizedString("CBZ_NAME")
            case .zip: NSLocalizedString("ZIP_NAME")
            case .pdf: "PDF"
            case .epub: NSLocalizedString("EPUB_NAME")
            case .txt: NSLocalizedString("TXT_NAME")
            case .xtx: "XTX"
            case .md: NSLocalizedString("MD_NAME")
        }
    }

    var isNovelFormat: Bool {
        switch self {
            case .epub, .txt, .xtx, .md: true
            case .cbz, .zip, .pdf: false
        }
    }
}

struct ParsedNovelChapter: Hashable, Sendable {
    let title: String
    let chapterNumber: Float
    let volumeNumber: Float?
    let markdown: String
}

struct ParsedNovelBook: Hashable, Sendable {
    var title: String
    var authors: [String]
    var description: String?
    var language: String?
    var tags: [String]
    var isVerticalPreferred: Bool
    var chapters: [ParsedNovelChapter]
}

struct ImportFileInfo: Hashable {
    let url: URL
    let previewImages: [UIImage]
    let name: String
    let pageCount: Int
    let fileType: LocalFileType
    let comicInfo: ComicInfo?
    var novelBook: ParsedNovelBook?
}
