//
//  LocalPDFTests.swift
//  AidokuTests
//

@testable import Aidoku
import Testing
import UIKit

@MainActor
struct LocalPDFTests {
    private let pageBounds = CGRect(x: 0, y: 0, width: 600, height: 800)

    @Test("A small off-center drawing fills the available width without stretching")
    func fitsTheDrawnContent() throws {
        let artwork = CGRect(x: 130, y: 115, width: 240, height: 120)
        let document = try makeDocument(artwork: artwork)
        let page = try #require(document.page(at: 1))
        let original = try #require(LocalPDF.render(page, maxDimension: 640))
        let fitted = try #require(LocalPDF.render(page, maxDimension: 640, fittingContent: true))

        #expect(original.size == CGSize(width: 480, height: 640))
        #expect(fitted.size.width == 640)
        #expect((308...332).contains(Int(fitted.size.height)))
        let center = try #require(centerGray(of: fitted))
        #expect(center < 32)
    }

    @Test("Blank pages and edge-to-edge artwork keep their page dimensions", arguments: [false, true])
    func keepsPageDimensions(filled: Bool) throws {
        let document = try makeDocument(artwork: filled ? pageBounds : nil)
        let page = try #require(document.page(at: 1))
        let fitted = try #require(LocalPDF.render(page, maxDimension: 640, fittingContent: true))

        #expect(fitted.size == CGSize(width: 480, height: 640))
    }

    private func makeDocument(artwork: CGRect?) throws -> CGPDFDocument {
        let data = UIGraphicsPDFRenderer(bounds: pageBounds).pdfData { renderer in
            renderer.beginPage()
            if let artwork {
                renderer.cgContext.setFillColor(gray: 0, alpha: 1)
                renderer.cgContext.fill(artwork)
            }
        }
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGPDFDocument(provider))
    }

    private func centerGray(of image: UIImage) -> UInt8? {
        guard let image = image.cgImage,
            let center = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)),
            let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.data?.load(as: UInt8.self)
    }
}
