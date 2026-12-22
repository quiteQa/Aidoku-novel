//
//  CropBordersProcessor.swift
//  Aidoku (iOS)
//
//  Created by Axel Lopez on 20/06/2023.
//

import Foundation
import Nuke
import UIKit

struct CropBordersProcessor: ImageProcessing {

    var identifier: String {
        "com.github.Aidoku/Aidoku/cropBorders"
    }

    private let whiteThreshold: UInt8 = 0xAA
    private let blackThreshold: UInt8 = 0x05
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let downscale: CGFloat = 0.4

    func process(_ image: PlatformImage) -> PlatformImage? {
        guard let cgImage = image.cgImage else { return image }

        return autoreleasepool {
            let newRect = createCropRect(cgImage, scale: downscale)
            guard !newRect.isEmpty else { return image }

            if let croppedImage = cgImage.cropping(to: newRect) {
                return PlatformImage(cgImage: croppedImage, scale: image.scale, orientation: image.imageOrientation)
            } else {
                return image
            }
        }
    }

    func createCropRect(_ cgImage: CGImage, scale: CGFloat = 1) -> CGRect {
        let width = max(1, Int(round(CGFloat(cgImage.width) * scale)))
        let height = max(1, Int(round(CGFloat(cgImage.height) * scale)))

        guard
            let context = createARGBBitmapContext(width: width, height: height),
            let data = context.data?.assumingMemoryBound(to: UInt8.self)
        else {
            return CGRect.zero
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        @inline(__always)
        func isContentPixel(at x: Int, _ y: Int) -> Bool {
            let idx = (y * width + x) * 4 // A, R, G, B
            if data[idx] == 0 { return false }
            let r = data[idx + 1]
            let g = data[idx + 2]
            let b = data[idx + 3]
            if r > whiteThreshold && g > whiteThreshold && b > whiteThreshold { return false }
            if r < blackThreshold && g < blackThreshold && b < blackThreshold { return false }
            return true
        }

        // Scan inward from top edge
        var lowY = height
        topScan: for y in 0..<height {
            for x in 0..<width where isContentPixel(at: x, y) {
                lowY = y
                break topScan
            }
        }
        guard lowY < height else { return .zero }

        // Scan inward from bottom edge
        var highY = lowY
        bottomScan: for y in stride(from: height - 1, through: lowY, by: -1) {
            for x in 0..<width where isContentPixel(at: x, y) {
                highY = y
                break bottomScan
            }
        }

        // Scan inward from left edge within [lowY...highY]
        var lowX = width
        leftScan: for x in 0..<width {
            for y in lowY...highY where isContentPixel(at: x, y) {
                lowX = x
                break leftScan
            }
        }
        guard lowX < width else { return .zero }

        // Scan inward from right edge within [lowY...highY]
        var highX = lowX
        rightScan: for x in stride(from: width - 1, through: lowX, by: -1) {
            for y in lowY...highY where isContentPixel(at: x, y) {
                highX = x
                break rightScan
            }
        }

        let invScaleX = CGFloat(cgImage.width) / CGFloat(width)
        let invScaleY = CGFloat(cgImage.height) / CGFloat(height)
        return CGRect(
            x: CGFloat(lowX) * invScaleX,
            y: CGFloat(lowY) * invScaleY,
            width: CGFloat(highX - lowX) * invScaleX,
            height: CGFloat(highY - lowY) * invScaleY
        )
    }

    func createARGBBitmapContext(width: Int, height: Int) -> CGContext? {
        let bitmapBytesPerRow = width * 4

        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bitmapBytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        )

        return context
    }
}
