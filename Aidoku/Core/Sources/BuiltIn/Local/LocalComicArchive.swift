//
//  LocalComicArchive.swift
//  Aidoku
//

import CBookArchive
import CryptoKit
import Foundation
import SevenZip
import ZIPFoundation

/// Reads non-ZIP comic archives through the same page and metadata path as CBZ files.
enum LocalComicArchive {
    private static let cacheDirectory = FileManager.default.cachesDirectory
        .appendingPathComponent("LocalComicArchives", isDirectory: true)

    private static let maximumPageBytes: Int64 = 250 * 1024 * 1024
    private static let maximumComicBytes: Int64 = 2 * 1024 * 1024 * 1024
    // The 7-Zip SDK decompresses an entire solid block before returning the requested image.
    private static let maximumSevenZipBytes: UInt64 = 256 * 1024 * 1024

    static func clearCache() {
        cacheDirectory.removeItem()
    }

    static func zipURL(for sourceURL: URL, type: LocalFileType) throws -> URL {
        let values = try sourceURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        let cacheKey = "\(sourceURL.standardizedFileURL.path)|\(modified)|\(values.fileSize ?? 0)"
        let digest = SHA256.hash(data: Data(cacheKey.utf8)).map { String(format: "%02x", $0) }.joined()

        cacheDirectory.createDirectory()
        let destination = cacheDirectory.appendingPathComponent(digest + ".cbz")
        if destination.exists {
            return destination
        }

        let stagingURL = cacheDirectory.appendingPathComponent(UUID().uuidString + ".cbz")
        defer { stagingURL.removeItem() }
        let output = try ZIPFoundation.Archive(url: stagingURL, accessMode: .create)
        if type == .cb7 {
            try copySevenZipPages(from: sourceURL, to: output)
        } else {
            try copyArchivePages(from: sourceURL, type: type, to: output)
        }

        guard output.contains(where: { LocalFileManager.allowedImageExtensions.contains($0.path.pathExtension().lowercased()) })
        else { throw LocalFileManagerError.noImagesFound }

        do {
            try FileManager.default.moveItem(at: stagingURL, to: destination)
        } catch {
            // Another reader may have finished converting the same file first.
            guard destination.exists else { throw error }
        }
        return destination
    }

    private static func copyArchivePages(
        from url: URL,
        type: LocalFileType,
        to output: ZIPFoundation.Archive
    ) throws {
        guard let reader = archive_read_new() else { throw LocalFileManagerError.cannotReadArchive }
        defer { archive_read_free(reader) }

        if type == .cbr {
            archive_read_support_format_rar(reader)
            archive_read_support_format_rar5(reader)
        } else {
            archive_read_support_filter_gzip(reader)
            archive_read_support_format_tar(reader)
        }
        guard archive_read_open_filename(reader, url.path, 64 * 1024) == ARCHIVE_OK else {
            throw LocalFileManagerError.cannotReadArchive
        }

        var paths: Set<String> = []
        var totalSize: Int64 = 0
        var header: OpaquePointer?
        while true {
            try Task.checkCancellation()
            let result = archive_read_next_header(reader, &header)
            if result == ARCHIVE_EOF { break }
            guard result == ARCHIVE_OK || result == ARCHIVE_WARN, let header else {
                throw LocalFileManagerError.cannotReadArchive
            }
            guard Int(archive_entry_filetype(header)) == Int(AE_IFREG),
                archive_entry_hardlink(header) == nil,
                let pathname = archive_entry_pathname_utf8(header) ?? archive_entry_pathname(header),
                let path = pagePath(String(cString: pathname)), paths.insert(path).inserted
            else { continue }

            let size = archive_entry_size(header)
            guard size > 0, size <= maximumPageBytes, size <= maximumComicBytes - totalSize,
                archive_entry_is_encrypted(header) == 0
            else { throw LocalFileManagerError.cannotReadArchive }

            try output.addEntry(with: path, type: .file, uncompressedSize: size) { _, bytes in
                try Task.checkCancellation()
                var data = Data(count: bytes)
                let count = data.withUnsafeMutableBytes { buffer in
                    archive_read_data(reader, buffer.baseAddress, buffer.count)
                }
                guard count == bytes else { throw LocalFileManagerError.cannotReadArchive }
                return data
            }
            totalSize += size
        }
    }

    private static func copySevenZipPages(from url: URL, to output: ZIPFoundation.Archive) throws {
        let archive = try SevenZip.Archive(fileURL: url)
        var totalSize: UInt64 = 0
        for entry in archive.entries where !entry.directory {
            guard entry.uncompressedSize <= maximumSevenZipBytes - totalSize else {
                throw LocalFileManagerError.cannotReadArchive
            }
            totalSize += entry.uncompressedSize
        }

        var paths: Set<String> = []
        for entry in archive.entries where !entry.directory {
            try Task.checkCancellation()
            guard let path = pagePath(entry.path), paths.insert(path).inserted, entry.uncompressedSize > 0 else {
                continue
            }
            let data = try archive.extract(entry: entry)
            try output.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { offset, count in
                let start = Int(offset)
                return data.subdata(in: start..<(start + count))
            }
        }
    }

    private static func pagePath(_ path: String) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/").filter { $0 != "." }
        guard !normalized.hasPrefix("/"), !normalized.contains(":"),
            !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }),
            let filename = parts.last
        else { return nil }

        let name = String(filename)
        if name.caseInsensitiveCompare("ComicInfo.xml") == .orderedSame {
            return "ComicInfo.xml"
        }
        guard LocalFileManager.allowedImageExtensions.contains(name.pathExtension().lowercased()) else { return nil }
        return parts.joined(separator: "/")
    }
}
