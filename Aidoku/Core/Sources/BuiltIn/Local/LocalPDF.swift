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
        let cacheKey = "\(url.absoluteString)-\(modified)-\(attributes?.fileSize ?? 0)"
        return ImageRequest(
            id: cacheKey,
            image: {
                try Task.checkCancellation()
                guard let document = document(at: fileURL), pageNumber <= document.numberOfPages,
                    let page = document.page(at: pageNumber),
                    let image = render(page, maxDimension: 2560)
                else { throw CocoaError(.fileReadCorruptFile) }
                try Task.checkCancellation()
                return ImageContainer(image: image)
            },
            processors: processors
        )
    }

    static func render(_ page: CGPDFPage, maxDimension: CGFloat) -> UIImage? {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let rotated = page.rotationAngle % 180 != 0
        let pageWidth = rotated ? box.height : box.width
        let pageHeight = rotated ? box.width : box.height
        guard pageWidth.isFinite, pageHeight.isFinite, pageWidth > 0, pageHeight > 0 else { return nil }

        let longestSide = max(pageWidth, pageHeight)
        let width = max(1, Int((pageWidth / longestSide * maxDimension).rounded()))
        let height = max(1, Int((pageHeight / longestSide * maxDimension).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        return UIImage(cgImage: image)
    }
}
