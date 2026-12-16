//
//  LocalPDF.swift
//  Aidoku
//

import AidokuRunner
import CoreGraphics
import Nuke
import UIKit

enum LocalPDF {
    private static let pageFragment = "aidoku-pdf-page-"

    static func document(at url: URL) -> CGPDFDocument? {
        guard url.isFileURL, let document = CGPDFDocument(url as CFURL) else { return nil }
        let isReadable = document.isUnlocked || "".withCString { document.unlockWithPassword($0) }
        return isReadable && document.numberOfPages > 0 ? document : nil
    }

    static func pages(at url: URL) -> [AidokuRunner.Page] {
        guard let document = document(at: url),
            let fileURL = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return [] }

        return (1...document.numberOfPages).compactMap { pageNumber in
            var components = fileURL
            components.fragment = "\(pageFragment)\(pageNumber)"
            guard let pageURL = components.url else { return nil }
            return .init(content: .url(url: pageURL))
        }
    }

    static func imageRequest(for url: URL, processors: [any ImageProcessing]) -> ImageRequest? {
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf",
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let fragment = components.fragment, fragment.hasPrefix(pageFragment),
            let pageNumber = Int(fragment.dropFirst(pageFragment.count)), pageNumber > 0
        else { return nil }

        components.fragment = nil
        guard let fileURL = components.url?.resolvingSymlinksInPath() else { return nil }
        let library = FileManager.default.documentDirectory
            .appendingPathComponent("Local", isDirectory: true)
            .resolvingSymlinksInPath()
        guard fileURL.pathComponents.starts(with: library.pathComponents) else { return nil }

        let attributes = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = attributes?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        let cacheKey = "pdf-content-fit-v2-\(url.absoluteString)-\(modified)-\(attributes?.fileSize ?? 0)"
        return ImageRequest(
            id: cacheKey,
            image: {
                try Task.checkCancellation()
                guard let document = document(at: fileURL), pageNumber <= document.numberOfPages,
                    let page = document.page(at: pageNumber),
                    let image = render(page, maxDimension: 2560, fittingContent: true)
                else { throw CocoaError(.fileReadCorruptFile) }
                try Task.checkCancellation()
                return ImageContainer(image: image)
            },
            processors: processors
        )
    }

    static func render(_ page: CGPDFPage, maxDimension: CGFloat, fittingContent: Bool = false) -> UIImage? {
        guard let image = LocalPDFRasterizer.render(page, maxDimension: maxDimension, fittingContent: fittingContent) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}
