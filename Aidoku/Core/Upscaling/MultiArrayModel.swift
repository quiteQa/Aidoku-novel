//
//  MultiArrayModel.swift
//  Aidoku
//
//  Created by Skitty on 6/25/25.
//

// wrapper for coreml multiarray (float buffer) models
// references:
// - https://github.com/nagadomi/nunif/tree/master/waifu2x
// - https://github.com/imxieyi/waifu2x-ios

import Accelerate
import CoreML
import MetalKit

class MultiArrayModel: ImageProcessingModel {
    private let mlmodel: MLModel
    private let inputName: String
    private let outputName: String
    private let shape: [NSNumber]
    private let blockSize: Int
    private let shrinkSize: Int
    private let scale: Int
    private let tileOverlap: Int
    private let preserveGrayscale: Bool

    private var configuredTileOverlap: Int {
        AppSettings.reader.upscaleQuality.get() == .best ? tileOverlap : 0
    }

    required init(model: MLModel, config: [String: Any]) {
        self.mlmodel = model
        self.inputName = (config["inputName"] as? String) ?? "input"
        self.outputName = (config["outputName"] as? String) ?? "output"
        self.blockSize = (config["blockSize"] as? Int) ?? 256
        self.shrinkSize = (config["shrinkSize"] as? Int) ?? 0
        self.scale = (config["scale"] as? Int) ?? 2
        self.preserveGrayscale = (config["preserveGrayscale"] as? Bool) ?? true
        let tileOverlap = (config["tileOverlap"] as? Int) ?? 0
        // prevent more than two tiles from overlapping at once
        self.tileOverlap = min(max(0, tileOverlap), max(0, self.blockSize / 2))
        if let customShape = config["shape"] as? [Int] {
            self.shape = customShape.map { NSNumber(value: $0) }
        } else {
            self.shape = [1, 3, NSNumber(value: blockSize), NSNumber(value: blockSize)]
        }
    }
}

extension MultiArrayModel {
    func process(_ image: CGImage) async -> CGImage? {
        let overlap = configuredTileOverlap
        if overlap > 0 && shrinkSize == 0 {
            return await processOverlapping(image, overlap: overlap)
        }

        let width = image.width
        let height = image.height
        let channels = 4
        let blockSize = self.blockSize - shrinkSize * 2
        let outScale = scale
        let outWidth = width * outScale
        let outHeight = height * outScale
        let outBlockSize = blockSize * outScale

        // set up pool of buffers
        let poolSize = ProcessInfo.processInfo.activeProcessorCount
        let blockAndShrink = blockSize + 2 * shrinkSize
        let channelStride = blockAndShrink * blockAndShrink
        var bufferPool: [MLMultiArray] = (0..<poolSize).compactMap { _ in
            try? MLMultiArray(shape: shape, dataType: .float32)
        }
        let bufferSemaphore = DispatchSemaphore(value: poolSize)
        let bufferPoolLock = NSLock()

        func getBuffer() -> MLMultiArray {
            bufferSemaphore.wait()
            bufferPoolLock.lock()
            let buffer = bufferPool.removeLast()
            bufferPoolLock.unlock()
            return buffer
        }

        func returnBuffer(_ buffer: MLMultiArray) {
            bufferPoolLock.lock()
            bufferPool.append(buffer)
            bufferPoolLock.unlock()
            bufferSemaphore.signal()
        }

        // expand image by the shrink size
        let expwidth = Int(image.width) + 2 * shrinkSize
        let expheight = Int(image.height) + 2 * shrinkSize
        let expandedImage = image.expand(
            shrinkSize: shrinkSize,
            preserveGrayscale: preserveGrayscale
        )
        let expanded = expandedImage.pixels

        // calculate image block rects
        let rects = calculateRects(width: width, height: height, blockSize: blockSize)

        // feed expanded image data into blocks of MLMultiArrays
        let multiArrayStream = AsyncStream<(Int, MLMultiArray)> { continuation in

            Task.detached {
                for (i, rect) in rects.enumerated() {
                    let x = Int(rect.origin.x)
                    let y = Int(rect.origin.y)
                    let multi = getBuffer()
                    let floatPtr = multi.dataPointer.assumingMemoryBound(to: Float32.self)
                    for yExp in y..<(y + blockAndShrink) {
                        guard yExp >= 0 else { continue }
                        for xExp in x..<(x + blockAndShrink) {
                            guard xExp >= 0 else { continue }
                            let baseIdx = (yExp - y) * blockAndShrink + (xExp - x)
                            // channel 0
                            floatPtr[baseIdx] = Float32(expanded[yExp * expwidth + xExp])
                            // channel 1
                            floatPtr[baseIdx + channelStride] = Float32(
                                expanded[yExp * expwidth + xExp + expwidth * expheight]
                            )
                            // channel 2
                            floatPtr[baseIdx + channelStride * 2] = Float32(
                                expanded[yExp * expwidth + xExp + expwidth * expheight * 2]
                            )
                        }
                    }
                    continuation.yield((i, multi))
                }
                continuation.finish()
            }
        }

        // feed image block arrays into the model
        let predictionStream = AsyncStream<(Int, MLMultiArray)> { [inputName, outputName] continuation in
            Task.detached {
                for await (i, multi) in multiArrayStream {
                    var buffer = multi
                    if let prediction = try? self.mlmodel.prediction(inputName: inputName, outputName: outputName, input: buffer) {
                        buffer = prediction
                    } else {
                        LogManager.logger.error("Failed to get output from multiarray model")
                    }
                    continuation.yield((i, buffer))
                    returnBuffer(multi)
                }
                continuation.finish()
            }
        }

        // helper to send values from [0,1] to [0,255] and clamp using caller-provided scratch buffers
        func normalizeAccelerate(
            _ src: UnsafePointer<Float32>,
            _ dst: UnsafeMutablePointer<UInt8>,
            tempMul: inout [Float32],
            tempClip: inout [Float32],
            count: Int
        ) {
            var scale: Float32 = 255
            var minVal: Float32 = 0
            var maxVal: Float32 = 255
            // multiply by 255
            vDSP_vsmul(src, 1, &scale, &tempMul, 1, vDSP_Length(count))
            // clamp to [0,255]
            vDSP_vclip(&tempMul, 1, &minVal, &maxVal, &tempClip, 1, vDSP_Length(count))
            // convert to u8
            vDSP_vfixu8(&tempClip, 1, dst, 1, vDSP_Length(count))
        }

        // process final output without concurrent writes to shared imgData
        var imgData: [UInt8] = [UInt8](repeating: 0, count: outWidth * outHeight * channels)
        let blockCount = outBlockSize * outBlockSize

        let completed = await withTaskGroup(of: (originX: Int, originY: Int, tileRGB: [UInt8])?.self) { group in
            for await (i, prediction) in predictionStream {
                if Task.isCancelled {
                    group.cancelAll()
                    return false
                }
                let rect = rects[i]
                let originX = Int(rect.origin.x) * outScale
                let originY = Int(rect.origin.y) * outScale
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let dataPointer = prediction.dataPointer.assumingMemoryBound(to: Float32.self)
                    var tempMul = [Float32](repeating: 0, count: blockCount)
                    var tempClip = [Float32](repeating: 0, count: blockCount)
                    var tempBlock = [UInt8](repeating: 0, count: blockCount)
                    var tileRGB = [UInt8](repeating: 0, count: blockCount * 3)
                    for channel in 0..<3 {
                        let channelOffset = blockCount * channel
                        let src = dataPointer.advanced(by: channelOffset)
                        normalizeAccelerate(src, &tempBlock, tempMul: &tempMul, tempClip: &tempClip, count: blockCount)
                        for idx in 0..<blockCount {
                            tileRGB[idx * 3 + channel] = tempBlock[idx]
                        }
                    }
                    return (originX, originY, tileRGB)
                }
            }

            for await result in group {
                guard let (originX, originY, tileRGB) = result else { continue }
                for srcY in 0..<outBlockSize {
                    let destY = originY + srcY
                    guard destY >= 0, destY < outHeight else { continue }
                    for srcX in 0..<outBlockSize {
                        let destX = originX + srcX
                        guard destX >= 0, destX < outWidth else { continue }
                        let srcPixel = (srcY * outBlockSize + srcX) * 3
                        let destIndex = (destY * outWidth + destX) * channels
                        imgData[destIndex] = tileRGB[srcPixel]
                        imgData[destIndex + 1] = tileRGB[srcPixel + 1]
                        imgData[destIndex + 2] = tileRGB[srcPixel + 2]
                    }
                }
            }
            return !Task.isCancelled
        }
        guard completed else { return nil }

        applyGrayscaleMask(
            expandedImage.grayscaleMask,
            to: &imgData,
            width: outWidth,
            height: outHeight,
            sourceWidth: width
        )

        // create final cgimage from imgData buffer
        guard
            let cfbuffer = CFDataCreate(nil, &imgData, outWidth * outHeight * channels),
            let dataProvider = CGDataProvider(data: cfbuffer)
        else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue // skip alpha
        return CGImage(
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 8 * channels,
            bytesPerRow: outWidth * channels,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: dataProvider,
            decode: nil,
            shouldInterpolate: true,
            intent: CGColorRenderingIntent.defaultIntent
        )
    }

    // calculate the rects for the image blocks
    private func calculateRects(width: Int, height: Int, blockSize: Int) -> [CGRect] {
        var rects: [CGRect] = []
        let numW = width / blockSize
        let numH = height / blockSize
        let remW = width % blockSize
        let remH = height % blockSize

        // regular tiles
        for i in 0..<numW {
            for j in 0..<numH {
                rects.append(CGRect(x: i * blockSize, y: j * blockSize, width: blockSize, height: blockSize))
            }
        }
        // right edge
        if remW > 0 {
            for j in 0..<numH {
                rects.append(CGRect(x: width - blockSize, y: j * blockSize, width: blockSize, height: blockSize))
            }
        }
        // bottom edge
        if remH > 0 {
            for i in 0..<numW {
                rects.append(CGRect(x: i * blockSize, y: height - blockSize, width: blockSize, height: blockSize))
            }
        }
        // bottom right corner
        if remW > 0 && remH > 0 {
            rects.append(CGRect(x: width - blockSize, y: height - blockSize, width: blockSize, height: blockSize))
        }
        return rects
    }
}

extension MultiArrayModel {
    // process overlapping tiles one row at a time to bound intermediate memory
    private func processOverlapping(_ image: CGImage, overlap: Int) async -> CGImage? {
        let width = image.width
        let height = image.height
        let channels = 4
        let outWidth = width * scale
        let outHeight = height * scale
        let outTileSize = blockSize * scale
        let outOverlap = overlap * scale
        let xStarts = tileStarts(for: width, overlap: overlap)
        let yStarts = tileStarts(for: height, overlap: overlap)

        let expandedImage = image.expand(
            shrinkSize: 0,
            preserveGrayscale: preserveGrayscale
        )
        let source = expandedImage.pixels
        let sourceChannelStride = width * height
        let inputChannelStride = blockSize * blockSize
        guard let input = try? MLMultiArray(shape: shape, dataType: .float32) else {
            LogManager.logger.error("Failed to allocate input for multiarray model")
            return nil
        }

        let inputPointer = input.dataPointer.assumingMemoryBound(to: Float32.self)
        let ramp = cosineRamp(length: outOverlap)
        var imageData = [UInt8](repeating: 0, count: outWidth * outHeight * channels)
        let predictionChannelStride = outTileSize * outTileSize
        var channelData = [UInt8](repeating: 0, count: predictionChannelStride)
        var multiplied = [Float32](repeating: 0, count: predictionChannelStride)
        var clipped = [Float32](repeating: 0, count: predictionChannelStride)

        for (rowIndex, originY) in yStarts.enumerated() {
            if Task.isCancelled { return nil }

            let inputHeight = min(blockSize, height - originY)
            let outputHeight = inputHeight * scale
            var rowData = [UInt8](repeating: 0, count: outWidth * outputHeight * channels)

            for (columnIndex, originX) in xStarts.enumerated() {
                if Task.isCancelled { return nil }

                for channel in 0..<3 {
                    let sourceOffset = channel * sourceChannelStride
                    let inputOffset = channel * inputChannelStride
                    for inputY in 0..<blockSize {
                        let sourceY = min(originY + inputY, height - 1)
                        for inputX in 0..<blockSize {
                            let sourceX = min(originX + inputX, width - 1)
                            inputPointer[inputOffset + inputY * blockSize + inputX] = Float32(
                                source[sourceOffset + sourceY * width + sourceX]
                            )
                        }
                    }
                }

                let prediction: MLMultiArray
                do {
                    guard let output = try mlmodel.prediction(
                        inputName: inputName,
                        outputName: outputName,
                        input: input
                    ) else {
                        LogManager.logger.error("Multiarray model returned no output")
                        return nil
                    }
                    prediction = output
                } catch {
                    LogManager.logger.error("Failed to get output from multiarray model: \(error)")
                    return nil
                }

                let outputWidth = min(blockSize, width - originX) * scale
                guard prediction.count >= predictionChannelStride * 3 else {
                    LogManager.logger.error("Multiarray model returned an unexpected output shape")
                    return nil
                }
                let predictionPointer = prediction.dataPointer.assumingMemoryBound(to: Float32.self)

                for channel in 0..<3 {
                    normalizeAccelerate(
                        predictionPointer.advanced(by: channel * predictionChannelStride),
                        &channelData,
                        count: predictionChannelStride,
                        multiplied: &multiplied,
                        clipped: &clipped
                    )

                    for outputY in 0..<outputHeight {
                        let sourceRow = outputY * outTileSize
                        let destinationRow = outputY * outWidth
                        for outputX in 0..<outputWidth {
                            let destinationX = originX * scale + outputX
                            let destinationIndex = (destinationRow + destinationX) * channels + channel
                            let value = channelData[sourceRow + outputX]
                            if columnIndex > 0 && outputX < outOverlap {
                                let weight = ramp[outputX]
                                let previous = Float(rowData[destinationIndex])
                                rowData[destinationIndex] = UInt8(
                                    (previous * (1 - weight) + Float(value) * weight).rounded()
                                )
                            } else {
                                rowData[destinationIndex] = value
                            }
                        }
                    }
                }
            }

            let destinationOriginY = originY * scale
            for outputY in 0..<outputHeight {
                let destinationY = destinationOriginY + outputY
                let rowSourceOffset = outputY * outWidth * channels
                let imageDestinationOffset = destinationY * outWidth * channels
                if rowIndex > 0 && outputY < outOverlap {
                    let weight = ramp[outputY]
                    for offset in 0..<(outWidth * channels) where offset % channels != 3 {
                        let destinationIndex = imageDestinationOffset + offset
                        let previous = Float(imageData[destinationIndex])
                        let value = Float(rowData[rowSourceOffset + offset])
                        imageData[destinationIndex] = UInt8(
                            (previous * (1 - weight) + value * weight).rounded()
                        )
                    }
                } else {
                    imageData.replaceSubrange(
                        imageDestinationOffset..<(imageDestinationOffset + outWidth * channels),
                        with: rowData[rowSourceOffset..<(rowSourceOffset + outWidth * channels)]
                    )
                }
            }
        }

        applyGrayscaleMask(
            expandedImage.grayscaleMask,
            to: &imageData,
            width: outWidth,
            height: outHeight,
            sourceWidth: width
        )

        guard
            let buffer = CFDataCreate(nil, &imageData, imageData.count),
            let dataProvider = CGDataProvider(data: buffer)
        else {
            return nil
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        return CGImage(
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 8 * channels,
            bytesPerRow: outWidth * channels,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: dataProvider,
            decode: nil,
            shouldInterpolate: true,
            intent: CGColorRenderingIntent.defaultIntent
        )
    }

    private func normalizeAccelerate(
        _ source: UnsafePointer<Float32>,
        _ destination: UnsafeMutablePointer<UInt8>,
        count: Int,
        multiplied: inout [Float32],
        clipped: inout [Float32]
    ) {
        var scale: Float32 = 255
        var minimum: Float32 = 0
        var maximum: Float32 = 255
        vDSP_vsmul(source, 1, &scale, &multiplied, 1, vDSP_Length(count))
        vDSP_vclip(&multiplied, 1, &minimum, &maximum, &clipped, 1, vDSP_Length(count))
        vDSP_vfixu8(&clipped, 1, destination, 1, vDSP_Length(count))
    }

    private func tileStarts(for length: Int, overlap: Int) -> [Int] {
        let stride = blockSize - overlap
        var result = [0]
        while let last = result.last, last + blockSize < length {
            result.append(last + stride)
        }
        return result
    }

    private func cosineRamp(length: Int) -> [Float] {
        guard length > 0 else { return [] }

        return (0..<length).map { index in
            let position = Double(index * 2 + 1) / Double(length * 2)
            return Float(0.5 - 0.5 * cos(.pi * position))
        }
    }

    private func applyGrayscaleMask(
        _ mask: [UInt8]?,
        to imageData: inout [UInt8],
        width: Int,
        height: Int,
        sourceWidth: Int
    ) {
        guard let mask, scale > 0 else { return }

        let channels = 4
        for y in 0..<height {
            let sourceY = y / scale
            for x in 0..<width {
                let sourceX = x / scale
                guard mask[sourceY * sourceWidth + sourceX] != 0 else { continue }

                let index = (y * width + x) * channels
                let red = Int(imageData[index])
                let green = Int(imageData[index + 1])
                let blue = Int(imageData[index + 2])
                let luminance = UInt8((54 * red + 183 * green + 19 * blue + 128) >> 8)
                imageData[index] = luminance
                imageData[index + 1] = luminance
                imageData[index + 2] = luminance
            }
        }
    }
}

private class MLInput: MLFeatureProvider {
    var input: MLMultiArray
    var featureNames: Set<String>

    func featureValue(for featureName: String) -> MLFeatureValue? {
        MLFeatureValue(multiArray: input)
    }

    init(name: String, input: MLMultiArray) {
        self.input = input
        self.featureNames = [name]
    }
}

private extension MLModel {
    func prediction(inputName: String, outputName: String, input: MLMultiArray) throws -> MLMultiArray? {
        let inputProvider = MLInput(name: inputName, input: input)
        let outFeatures = try self.prediction(from: inputProvider)
        return outFeatures.featureValue(for: outputName)?.multiArrayValue
    }
}

private extension CGImage {
    // expands image by shrinkSize and optionally returns a grayscale mask
    func expand(shrinkSize: Int, preserveGrayscale: Bool) -> (pixels: [Float], grayscaleMask: [UInt8]?) {
        let clipEta8: Float = 0.00196078411

        let exwidth = width + 2 * shrinkSize
        let exheight = height + 2 * shrinkSize

        // extract rgba pixel data
        var u8Array = [UInt8](repeating: 0, count: width * height * 4)
        u8Array.withUnsafeMutableBytes { u8Pointer in
            let context = CGContext(
                data: u8Pointer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 4 * width,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(
                self,
                in: CGRect(
                    x: 0,
                    y: 0,
                    width: width,
                    height: height
                )
            )
        }

        // process main image area
        let mainW = width
        let mainH = height
        let mainOffsetX = shrinkSize
        let mainOffsetY = shrinkSize

        var arr = [Float](repeating: 0, count: 3 * exwidth * exheight)
        let grayscaleMask: [UInt8]? = if preserveGrayscale {
            createGrayscaleMask(pixelData: u8Array)
        } else {
            nil
        }

        let pixelCount = mainW * mainH
        var tempFloat = [Float](repeating: 0, count: pixelCount)
        var tempScaled = [Float](repeating: 0, count: pixelCount)

        u8Array.withUnsafeBufferPointer { buf in
            guard let src = buf.baseAddress else { return }
            var scale: Float = 1 / 255
            var eta = clipEta8
            for channel in 0..<3 {
                vDSP_vfltu8(src.advanced(by: channel), 4, &tempFloat, 1, vDSP_Length(pixelCount))
                vDSP_vsmsa(&tempFloat, 1, &scale, &eta, &tempScaled, 1, vDSP_Length(pixelCount))

                let channelBase = channel * exwidth * exheight
                tempScaled.withUnsafeBufferPointer { srcBuf in
                    guard let srcAddr = srcBuf.baseAddress else { return }
                    arr.withUnsafeMutableBufferPointer { dstBuf in
                        guard let dstAddr = dstBuf.baseAddress else { return }
                        for y in 0..<mainH {
                            let dstStart = channelBase + (mainOffsetY + y) * exwidth + mainOffsetX
                            dstAddr.advanced(by: dstStart).update(from: srcAddr.advanced(by: y * mainW), count: mainW)
                        }
                    }
                }
            }
        }

        guard shrinkSize > 0 else {
            return (pixels: arr, grayscaleMask: grayscaleMask)
        }

        @inline(__always)
        func mainPixel(channel: Int, x: Int, y: Int) -> Float {
            arr[channel * exwidth * exheight + (mainOffsetY + y) * exwidth + (mainOffsetX + x)] - clipEta8
        }

        // helper to fill a region with a color
        func fillRegion(channel: Int, xRange: Range<Int>, yRange: Range<Int>, value: Float) {
            let base = channel * exwidth * exheight
            for y in yRange {
                let rowStart = base + y * exwidth
                arr.replaceSubrange(
                    rowStart + xRange.lowerBound..<rowStart + xRange.upperBound,
                    with: repeatElement(value, count: xRange.count)
                )
            }
        }

        // process sides and corners
        for channel in 0..<3 {
            // top left
            fillRegion(
                channel: channel,
                xRange: 0..<shrinkSize,
                yRange: 0..<shrinkSize,
                value: mainPixel(channel: channel, x: 0, y: 0)
            )
            // top right
            fillRegion(
                channel: channel,
                xRange: width + shrinkSize..<width + 2 * shrinkSize,
                yRange: 0..<shrinkSize,
                value: mainPixel(channel: channel, x: mainW - 1, y: 0)
            )
            // bottom left
            fillRegion(
                channel: channel,
                xRange: 0..<shrinkSize,
                yRange: height + shrinkSize..<height + 2 * shrinkSize,
                value: mainPixel(channel: channel, x: 0, y: mainH - 1)
            )
            // bottom right
            fillRegion(
                channel: channel,
                xRange: width + shrinkSize..<width + 2 * shrinkSize,
                yRange: height + shrinkSize..<height + 2 * shrinkSize,
                value: mainPixel(channel: channel, x: mainW - 1, y: mainH - 1)
            )
        }

        // top and bottom sides
        for x in 0..<width {
            let xx = x + shrinkSize
            for channel in 0..<3 {
                fillRegion(
                    channel: channel,
                    xRange: xx..<xx + 1,
                    yRange: 0..<shrinkSize,
                    value: mainPixel(channel: channel, x: x, y: 0)
                )
                fillRegion(
                    channel: channel,
                    xRange: xx..<xx + 1,
                    yRange: height + shrinkSize..<height + 2 * shrinkSize,
                    value: mainPixel(channel: channel, x: x, y: mainH - 1)
                )
            }
        }

        // left and right sides
        for y in 0..<height {
            let yy = y + shrinkSize
            for channel in 0..<3 {
                fillRegion(
                    channel: channel,
                    xRange: 0..<shrinkSize,
                    yRange: yy..<yy + 1,
                    value: mainPixel(channel: channel, x: 0, y: y)
                )
                fillRegion(
                    channel: channel,
                    xRange: width + shrinkSize..<width + 2 * shrinkSize,
                    yRange: yy..<yy + 1,
                    value: mainPixel(channel: channel, x: mainW - 1, y: y)
                )
            }
        }

        return (pixels: arr, grayscaleMask: grayscaleMask)
    }

    private func createGrayscaleMask(pixelData: [UInt8]) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: width * height)
        for index in mask.indices {
            let offset = index * 4
            let red = Int(pixelData[offset])
            let green = Int(pixelData[offset + 1])
            let blue = Int(pixelData[offset + 2])
            let maximum = max(red, max(green, blue))
            let minimum = min(red, min(green, blue))
            mask[index] = maximum - minimum <= 2 ? 1 : 0
        }
        return mask
    }
}
