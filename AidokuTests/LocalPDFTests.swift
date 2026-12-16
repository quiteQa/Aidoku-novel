//
//  LocalPDFTests.swift
//  AidokuTests
//

@testable import Aidoku
import CoreGraphics
import Foundation
import Testing

struct LocalPDFTests {
    private let pageBounds = CGRect(x: 0, y: 0, width: 600, height: 800)

    @Test("A small off-center drawing fills the available width without stretching")
    func fitsTheDrawnContent() throws {
        let artwork = CGRect(x: 130, y: 565, width: 240, height: 120)
        let document = try makeDocument { context in
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(artwork)
        }
        let page = try #require(document.page(at: 1))
        let original = try #require(LocalPDFRasterizer.render(page, maxDimension: 640))
        let fitted = try #require(LocalPDFRasterizer.render(page, maxDimension: 640, fittingContent: true))

        #expect(original.width == 480)
        #expect(original.height == 640)
        #expect(fitted.width == 640)
        #expect((308...332).contains(fitted.height))
        let center = try #require(redComponent(of: fitted, x: 0.5, y: 0.5))
        #expect(center < 32)
    }

    @Test("A cover occupying one third of the page width expands despite faint edges and scan specks")
    func fitsContentWithNoisyMargins() throws {
        let document = try makeDocument { context in
            context.setStrokeColor(gray: 0.97, alpha: 1)
            context.setLineWidth(1)
            context.stroke(pageBounds.insetBy(dx: 1, dy: 1))
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 8, y: 10, width: 1.5, height: 1.5))
            context.fill(CGRect(x: 588, y: 789, width: 1.5, height: 1.5))
            context.fill(CGRect(x: 204, y: 269, width: 192, height: 262))
        }
        let page = try #require(document.page(at: 1))
        let original = try #require(LocalPDFRasterizer.render(page, maxDimension: 640))
        let fitted = try #require(LocalPDFRasterizer.render(page, maxDimension: 640, fittingContent: true))

        let originalMargin = try #require(redComponent(of: original, x: 0.1, y: 0.5))
        let fittedLeft = try #require(redComponent(of: fitted, x: 0.1, y: 0.5))
        let fittedRight = try #require(redComponent(of: fitted, x: 0.9, y: 0.5))
        #expect(originalMargin > 240)
        #expect(fittedLeft < 32)
        #expect(fittedRight < 32)
        #expect(abs(Double(fitted.width) / Double(fitted.height) - 192.0 / 262.0) < 0.05)
    }

    @Test("Blank pages and edge-to-edge artwork keep their page dimensions", arguments: [false, true])
    func keepsPageDimensions(filled: Bool) throws {
        let document = try makeDocument { context in
            if filled {
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(pageBounds)
            }
        }
        let page = try #require(document.page(at: 1))
        let fitted = try #require(LocalPDFRasterizer.render(page, maxDimension: 640, fittingContent: true))

        #expect(fitted.width == 480)
        #expect(fitted.height == 640)
    }

    private func makeDocument(draw: (CGContext) -> Void) throws -> CGPDFDocument {
        let data = NSMutableData()
        var mediaBox = pageBounds
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        let context = try #require(pdfContext)
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGPDFDocument(provider))
    }

    private func redComponent(of image: CGImage, x: CGFloat, y: CGFloat) -> UInt8? {
        let pixel = CGRect(x: Int(x * CGFloat(image.width)), y: Int(y * CGFloat(image.height)), width: 1, height: 1)
        guard let sample = image.cropping(to: pixel),
            let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else { return nil }
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.data?.load(as: UInt8.self)
    }
}
