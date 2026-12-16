//
//  LocalPDFRasterizer.swift
//  Aidoku
//

import CoreGraphics

enum LocalPDFRasterizer {
    static func render(_ page: CGPDFPage, maxDimension: CGFloat, fittingContent: Bool = false) -> CGImage? {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let rotated = page.rotationAngle % 180 != 0
        let pageSize = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard pageSize.width.isFinite, pageSize.height.isFinite, pageSize.width > 0, pageSize.height > 0,
            maxDimension.isFinite, maxDimension > 0
        else { return nil }

        let fullPage = CGRect(origin: .zero, size: pageSize)
        let region = fittingContent ? fittedRegion(of: page, fullPage: fullPage) ?? fullPage : fullPage
        guard !Task.isCancelled,
            let context = rasterize(page, pageSize: pageSize, region: region, maxDimension: maxDimension)
        else { return nil }
        return context.makeImage()
    }

    private static func fittedRegion(of page: CGPDFPage, fullPage: CGRect) -> CGRect? {
        // Analyze a small RGB render before drawing the fitted region at reading resolution.
        guard let sample = rasterize(page, pageSize: fullPage.size, region: fullPage, maxDimension: 640),
            let pixels = sample.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }

        let width = sample.width
        let height = sample.height
        var columnCounts = [Int](repeating: 0, count: width)
        var rowCounts = [Int](repeating: 0, count: height)
        var inkPixels = 0

        for y in 0..<height {
            let row = pixels.advanced(by: y * sample.bytesPerRow)
            var rowInk = 0
            for x in 0..<width {
                let pixel = x * 4
                // Slightly off-white paper and faint scan edges are still part of the margin.
                if min(row[pixel], row[pixel + 1], row[pixel + 2]) < 240 {
                    columnCounts[x] += 1
                    rowInk += 1
                }
            }
            rowCounts[y] = rowInk
            inkPixels += rowInk
        }

        // A few isolated marks at the edges should not keep the entire canvas in view.
        let ignoredPixels = min(24, max(8, inkPixels / 2_000))
        let contentColumns = contentRange(in: columnCounts, ignoring: ignoredPixels)
        let contentRows = contentRange(in: rowCounts, ignoring: ignoredPixels)
        guard contentColumns.count >= max(4, width / 20),
            contentRows.count >= max(4, height / 20)
        else { return nil }

        let columns = fittedRange(contentColumns, length: width)
        let rows = fittedRange(contentRows, length: height)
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

    private static func contentRange(in counts: [Int], ignoring pixels: Int) -> Range<Int> {
        var start = 0
        var end = counts.count
        var remaining = pixels
        while start < end, counts[start] <= remaining {
            remaining -= counts[start]
            start += 1
        }
        remaining = pixels
        while end > start, counts[end - 1] <= remaining {
            remaining -= counts[end - 1]
            end -= 1
        }
        return start..<end
    }

    private static func fittedRange(_ content: Range<Int>, length: Int) -> Range<Int> {
        // Keep normal margins and leave a small inset wherever a large blank border is removed.
        let minimumMargin = (length + 7) / 8
        let padding = max(4, (content.count + 31) / 32)
        let start = content.lowerBound >= minimumMargin ? max(0, content.lowerBound - padding) : 0
        let end = length - content.upperBound >= minimumMargin ? min(length, content.upperBound + padding) : length
        return start..<end
    }

    private static func rasterize(
        _ page: CGPDFPage,
        pageSize: CGSize,
        region: CGRect,
        maxDimension: CGFloat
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
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        let scale = min(bounds.width / region.width, bounds.height / region.height)
        // Apply the viewport zoom directly. The PDF transform positions and rotates the page in its own bounds.
        context.translateBy(x: bounds.midX - region.midX * scale, y: bounds.midY - region.midY * scale)
        context.scaleBy(x: scale, y: scale)
        let pageBounds = CGRect(origin: .zero, size: pageSize)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: pageBounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context
    }
}
