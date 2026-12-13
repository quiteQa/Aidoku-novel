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
        let cacheKey = "pdf-content-fit-\(url.absoluteString)-\(modified)-\(attributes?.fileSize ?? 0)"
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
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let rotated = page.rotationAngle % 180 != 0
        let pageSize = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard pageSize.width.isFinite, pageSize.height.isFinite, pageSize.width > 0, pageSize.height > 0,
            maxDimension.isFinite, maxDimension > 0
        else { return nil }

        let fullPage = CGRect(origin: .zero, size: pageSize)
        let region = fittingContent ? fittedRegion(of: page, fullPage: fullPage) ?? fullPage : fullPage
        guard !Task.isCancelled,
            let context = rasterize(page, pageSize: pageSize, region: region, maxDimension: maxDimension),
            let image = context.makeImage()
        else { return nil }
        return UIImage(cgImage: image)
    }

    private static func fittedRegion(of page: CGPDFPage, fullPage: CGRect) -> CGRect? {
        // Locate page content at low resolution, then render that region at reading resolution.
        guard let sample = rasterize(page, pageSize: fullPage.size, region: fullPage, maxDimension: 640, grayscale: true),
            let pixels = sample.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }

        let width = sample.width
        let height = sample.height
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            let row = pixels.advanced(by: y * sample.bytesPerRow)
            for x in 0..<width where row[x] < 249 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        // Preserve blank pages and pages containing only a tiny mark or page number.
        guard maxX - minX + 1 >= max(4, width / 20),
            maxY - minY + 1 >= max(4, height / 20)
        else { return nil }

        let columns = fittedRange(first: minX, last: maxX, length: width)
        let rows = fittedRange(first: minY, last: maxY, length: height)
        guard columns.count < width || rows.count < height else { return nil }

        let pointsPerColumn = fullPage.width / CGFloat(width)
        let pointsPerRow = fullPage.height / CGFloat(height)
        // The first bitmap row is at the top of the page. Quartz draws from the bottom.
        return CGRect(
            x: CGFloat(columns.lowerBound) * pointsPerColumn,
            y: CGFloat(height - rows.upperBound) * pointsPerRow,
            width: CGFloat(columns.count) * pointsPerColumn,
            height: CGFloat(rows.count) * pointsPerRow
        )
    }

    private static func fittedRange(first: Int, last: Int, length: Int) -> Range<Int> {
        // Keep normal margins and add a small inset where a large blank border is removed.
        let minimumMargin = (length + 7) / 8
        let padding = max(3, (last - first + 32) / 32)
        let start = first >= minimumMargin ? max(0, first - padding) : 0
        let end = length - last - 1 >= minimumMargin ? min(length, last + 1 + padding) : length
        return start..<end
    }

    private static func rasterize(
        _ page: CGPDFPage,
        pageSize: CGSize,
        region: CGRect,
        maxDimension: CGFloat,
        grayscale: Bool = false
    ) -> CGContext? {
        let longestSide = max(region.width, region.height)
        let width = max(1, Int((region.width / longestSide * maxDimension).rounded()))
        let height = max(1, Int((region.height / longestSide * maxDimension).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: grayscale ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        let scale = min(bounds.width / region.width, bounds.height / region.height)
        let destination = CGRect(
            x: bounds.midX - region.midX * scale,
            y: bounds.midY - region.midY * scale,
            width: pageSize.width * scale,
            height: pageSize.height * scale
        )
        context.concatenate(page.getDrawingTransform(.cropBox, rect: destination, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context
    }
}
