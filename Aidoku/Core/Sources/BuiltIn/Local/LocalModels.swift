//
//  LocalModels.swift
//  Aidoku
//
//  Created by Skitty on 6/10/25.
//

import UIKit
import UniformTypeIdentifiers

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

enum LocalFileType: String, CaseIterable, Sendable {
    case cbz, zip, cbr, cb7, cbt, pdf
    case epub, txt, xtx, md, html, fb2, rtf, docx, odt, mobi, azw, azw3, prc

    static func filenameExtension(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        for compoundExtension in ["fb2.zip", "tar.gz"] where name.hasSuffix("." + compoundExtension) {
            return String(url.lastPathComponent.suffix(compoundExtension.count))
        }
        return url.pathExtension
    }

    static func filenameStem(for url: URL) -> String {
        let fileExtension = filenameExtension(for: url)
        return fileExtension.isEmpty ? url.lastPathComponent : String(url.lastPathComponent.dropLast(fileExtension.count + 1))
    }

    static func detect(_ url: URL) -> Self? {
        switch filenameExtension(for: url).lowercased() {
            case "fb2.zip": .fb2
            case "tar.gz": .cbt
            case "htm", "xhtml": .html
            case "markdown": .md
            case "rar": .cbr
            case "7z": .cb7
            case "tar", "tgz": .cbt
            case let fileExtension: Self(rawValue: fileExtension)
        }
    }

    static var documentPickerTypes: [UTType] {
        var types: [UTType] = [.zip, .pdf, .epub, .plainText, .html, .rtf]
        let extensions = allCases.map(\.rawValue) + ["htm", "xhtml", "markdown", "rar", "7z", "tar", "tgz", "gz"]
        types.append(contentsOf: extensions.compactMap { UTType(filenameExtension: $0) })
        return types
    }

    var localizedName: String {
        switch self {
            case .cbz: NSLocalizedString("CBZ_NAME")
            case .zip: NSLocalizedString("ZIP_NAME")
            case .epub: NSLocalizedString("EPUB_NAME")
            case .txt: NSLocalizedString("TXT_NAME")
            case .md: NSLocalizedString("MD_NAME")
            default: rawValue.uppercased()
        }
    }

    var isNovelFormat: Bool {
        switch self {
            case .cbz, .zip, .cbr, .cb7, .cbt, .pdf: false
            default: true
        }
    }

    var requiresArchiveConversion: Bool {
        self == .cbr || self == .cb7 || self == .cbt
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
