//
//  NovelCoreTextView.swift
//  Aidoku
//

import CoreText
import UIKit

/// Custom CoreText attribute keys for inline illustrations and Tate-chu-yoko (縦中横) runs.
enum NovelCoreTextAttribute {
    static let inlineImage = NSAttributedString.Key("AidokuNovelInlineImage")
    static let inlineImageSize = NSAttributedString.Key("AidokuNovelInlineImageSize")
    static let tateChuYoko = NSAttributedString.Key("AidokuNovelTateChuYoko")
}

/// High-precision CoreText page renderer supporting:
/// - Horizontal (`横書き`) and Vertical (`縦書き`, `CTFrameProgression.rightToLeft` + vertical glyph forms)
/// - Native `CTRubyAnnotation` Furigana & Bouten rendering
/// - Tate-chu-yoko (`縦中横`) horizontal 2-character runs inside vertical columns
/// - Inline image attachments
/// - Real-time TTS active-sentence & in-text search highlight overlays
/// - Zero-OCR character-level hit-testing (`characterLookup(at:)`) for `ReaderDictionaryReader`
final class NovelCoreTextView: UIView {
    var attributedText: NSAttributedString = .init() {
        didSet {
            rebuildFrame()
            setNeedsDisplay()
        }
    }

    var textInsets: UIEdgeInsets = .zero {
        didSet {
            guard textInsets != oldValue else { return }
            rebuildFrame()
            setNeedsDisplay()
        }
    }

    var writingMode: TextWritingMode = .horizontal {
        didSet {
            guard writingMode != oldValue else { return }
            rebuildFrame()
            setNeedsDisplay()
        }
    }

    /// Character range relative to `attributedText` highlighted by TTS or in-chapter search.
    var highlightedRange: NSRange? {
        didSet {
            guard highlightedRange != oldValue else { return }
            setNeedsDisplay()
        }
    }

    private var ctFrame: CTFrame?
    private var frameRect: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildFrame()
        setNeedsDisplay()
    }

    private func rebuildFrame() {
        guard attributedText.length > 0, bounds.width > 10, bounds.height > 10 else {
            ctFrame = nil
            return
        }

        let contentRect = bounds.inset(by: textInsets)
        guard contentRect.width > 10 && contentRect.height > 10 else {
            ctFrame = nil
            return
        }

        // CoreText uses bottom-left origin coordinates
        let cgRect = CGRect(
            x: contentRect.minX,
            y: bounds.height - contentRect.maxY,
            width: contentRect.width,
            height: contentRect.height
        )
        self.frameRect = cgRect

        let framesetter = CTFramesetterCreateWithAttributedString(attributedText as CFAttributedString)
        let path = CGPath(rect: cgRect, transform: nil)
        let frameAttrs: [CFString: Any] = if writingMode == .vertical {
            [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue]
        } else {
            [:]
        }
        ctFrame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: 0),
            path,
            frameAttrs as CFDictionary
        )
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let bgColor = backgroundColor ?? ReaderTextTheme.getCurrentBackground()
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(bounds)

        guard let ctFrame else { return }

        ctx.saveGState()
        // Flip to CoreText bottom-left coordinate system
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)

        // 1. Draw highlight rectangles (TTS sentence or search match) behind glyphs
        if let highlightedRange, highlightedRange.length > 0 {
            let rectsInCT = characterBoundingRectsInCoreTextCoords(for: highlightedRange, frame: ctFrame)
            let accent = tintColor.withAlphaComponent(0.24)
            ctx.setFillColor(accent.cgColor)
            for r in rectsInCT {
                let padded = r.insetBy(dx: -2, dy: -2)
                let path = UIBezierPath(roundedRect: padded, cornerRadius: 4)
                ctx.addPath(path.cgPath)
                ctx.fillPath()
            }
        }

        // 2. Draw CoreText frame (includes vertical glyphs and CTRubyAnnotation furigana!)
        CTFrameDraw(ctFrame, ctx)

        // 3. Draw custom CTRun attachments (inline illustrations & Tate-chu-yoko horizontal runs)
        drawCustomRuns(in: ctFrame, context: ctx)

        ctx.restoreGState()
    }

    private func drawCustomRuns(in frame: CTFrame, context ctx: CGContext) {
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        guard !lines.isEmpty else { return }

        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)

        for (lineIdx, line) in lines.enumerated() {
            let lineOrigin = Point(
                x: frameRect.origin.x + origins[lineIdx].x,
                y: frameRect.origin.y + origins[lineIdx].y
            )
            let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
            for run in runs {
                let attrs = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]

                // Inline image attachment
                if let image = attrs[NovelCoreTextAttribute.inlineImage] as? UIImage {
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    let typographicWidth = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
                    let runOffset = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)

                    let imgSize = (attrs[NovelCoreTextAttribute.inlineImageSize] as? NSValue)?.cgSizeValue ?? image.size
                    let drawRect: CGRect
                    if writingMode == .vertical {
                        drawRect = CGRect(
                            x: lineOrigin.x - ascent,
                            y: lineOrigin.y - runOffset - imgSize.height,
                            width: imgSize.width,
                            height: imgSize.height
                        )
                    } else {
                        drawRect = CGRect(
                            x: lineOrigin.x + runOffset,
                            y: lineOrigin.y - descent,
                            width: max(typographicWidth, imgSize.width),
                            height: imgSize.height
                        )
                    }
                    if let cgImage = image.cgImage {
                        ctx.draw(cgImage, in: drawRect)
                    }
                }

                // Tate-chu-yoko (縦中横): 2-character horizontal run centered inside a vertical column cell
                if writingMode == .vertical, let tcyString = attrs[NovelCoreTextAttribute.tateChuYoko] as? String {
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    _ = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                    let runOffset = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                    let font = (attrs[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 16)
                    let color = (attrs[.foregroundColor] as? UIColor) ?? ReaderTextTheme.getCurrentText()
                    let cellExtent = ascent + descent

                    let tcyFont = UIFont(name: font.fontName, size: font.pointSize * 0.85)
                        ?? UIFont.systemFont(ofSize: font.pointSize * 0.85)
                    let tcyAttr = NSAttributedString(
                        string: tcyString,
                        attributes: [
                            .font: tcyFont,
                            .foregroundColor: color
                        ]
                    )
                    let tcyLine = CTLineCreateWithAttributedString(tcyAttr)
                    var tcyAsc: CGFloat = 0
                    var tcyDesc: CGFloat = 0
                    let tcyWidth = CGFloat(CTLineGetTypographicBounds(tcyLine, &tcyAsc, &tcyDesc, nil))

                    ctx.saveGState()
                    let drawX = lineOrigin.x - tcyWidth / 2
                    let drawY = lineOrigin.y - runOffset - cellExtent + tcyDesc
                    ctx.textPosition = CGPoint(x: drawX, y: drawY)
                    CTLineDraw(tcyLine, ctx)
                    ctx.restoreGState()
                }
            }
        }
    }

    private struct Point {
        let x: CGFloat
        let y: CGFloat
    }

    // MARK: - Character Hit-Testing for Native Dictionary Lookup

    struct HitTestLookupResult {
        let substringFromTap: String
        let fullPageText: String
        let primaryCharRect: CGRect
        let followingCharRects: [CGRect]
    }

    /// Locate the character tapped/long-pressed in `self` coordinates (UIKit top-left origin)
    /// and return up to `maxLookupLength` subsequent characters along with their exact UIKit bounding rects.
    func characterLookup(at pointInView: CGPoint, maxLookupLength: Int = 24) -> HitTestLookupResult? {
        guard let ctFrame, attributedText.length > 0 else { return nil }
        let lines = CTFrameGetLines(ctFrame) as? [CTLine] ?? []
        guard !lines.isEmpty else { return nil }

        // Convert UIKit point (top-left origin) to CoreText coordinates (bottom-left origin)
        let ctPoint = CGPoint(x: pointInView.x, y: bounds.height - pointInView.y)

        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(ctFrame, CFRange(location: 0, length: 0), &origins)

        let nsString = attributedText.string as NSString
        var hitCharIndex: Int?

        for (i, line) in lines.enumerated() {
            let origin = CGPoint(x: frameRect.origin.x + origins[i].x, y: frameRect.origin.y + origins[i].y)
            let lineRectCT = lineBoundsInCoreText(line: line, origin: origin)
            let hitToleranceRect = lineRectCT.insetBy(dx: -6, dy: -6)
            guard hitToleranceRect.contains(ctPoint) else { continue }

            let relativePoint = if writingMode == .vertical {
                // In CoreText vertical frames, line advances downwards from origin.y
                CGPoint(x: origin.y - ctPoint.y, y: ctPoint.x - origin.x)
            } else {
                CGPoint(x: ctPoint.x - origin.x, y: ctPoint.y - origin.y)
            }

            var idx = CTLineGetStringIndexForPosition(line, relativePoint)
            let lineRange = CTLineGetStringRange(line)
            let lineEnd = lineRange.location + lineRange.length
            if idx == kCFNotFound {
                continue
            }
            if idx >= lineEnd && lineEnd > lineRange.location {
                idx = lineEnd - 1
            }
            if idx >= 0 && idx < nsString.length {
                // Snap back to lead surrogate if needed
                if UTF16.isTrailSurrogate(nsString.character(at: idx)) && idx > 0 {
                    idx -= 1
                }
                hitCharIndex = idx
                break
            }
        }

        guard let startIdx = hitCharIndex, startIdx < nsString.length else {
            return nil
        }

        // Skip whitespace hits
        if let scalar = CJKTypographyRules.scalarAt(nsString, index: startIdx),
            CharacterSet.whitespacesAndNewlines.contains(scalar)
        {
            return nil
        }

        // Collect up to `maxLookupLength` character rects starting at `startIdx`
        var charRectsUIKit: [CGRect] = []
        var cursor = startIdx
        var collectedChars = 0

        while cursor < nsString.length && collectedChars < maxLookupLength {
            let u1 = nsString.character(at: cursor)
            if u1 == 0x0A || u1 == 0x0D || u1 == 0xFFFC {
                break
            }
            let charLen = (UTF16.isLeadSurrogate(u1) && cursor + 1 < nsString.length) ? 2 : 1
            let charRange = NSRange(location: cursor, length: charLen)
            let rectsCT = characterBoundingRectsInCoreTextCoords(for: charRange, frame: ctFrame)
            let rectUIKit = rectsCT.first.map(convertCoreTextRectToUIKit) ?? .zero
            charRectsUIKit.append(rectUIKit)
            cursor += charLen
            collectedChars += 1
        }

        guard let firstRect = charRectsUIKit.first, cursor > startIdx else {
            return nil
        }

        let slice = nsString.substring(with: NSRange(location: startIdx, length: cursor - startIdx))
        return HitTestLookupResult(
            substringFromTap: slice,
            fullPageText: attributedText.string,
            primaryCharRect: firstRect,
            followingCharRects: charRectsUIKit
        )
    }

    private func lineBoundsInCoreText(line: CTLine, origin: CGPoint) -> CGRect {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let length = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        if writingMode == .vertical {
            return CGRect(
                x: origin.x - descent,
                y: origin.y - length,
                width: ascent + descent,
                height: length
            )
        } else {
            return CGRect(
                x: origin.x,
                y: origin.y - descent,
                width: length,
                height: ascent + descent
            )
        }
    }

    private func characterBoundingRectsInCoreTextCoords(for targetRange: NSRange, frame: CTFrame) -> [CGRect] {
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        guard !lines.isEmpty else { return [] }

        var origins = Array(repeating: CGPoint.zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)

        var rects: [CGRect] = []
        let targetEnd = targetRange.location + targetRange.length

        for (i, line) in lines.enumerated() {
            let cfRange = CTLineGetStringRange(line)
            let lineStart = cfRange.location
            let lineEnd = cfRange.location + cfRange.length

            let overlapStart = max(targetRange.location, lineStart)
            let overlapEnd = min(targetEnd, lineEnd)
            guard overlapEnd > overlapStart else { continue }

            let origin = CGPoint(x: frameRect.origin.x + origins[i].x, y: frameRect.origin.y + origins[i].y)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)

            let startOffset = CTLineGetOffsetForStringIndex(line, overlapStart, nil)
            let endOffset = CTLineGetOffsetForStringIndex(line, overlapEnd, nil)
            let minOff = min(startOffset, endOffset)
            let maxOff = max(startOffset, endOffset)
            guard maxOff > minOff else { continue }

            if writingMode == .vertical {
                rects.append(CGRect(
                    x: origin.x - descent,
                    y: origin.y - maxOff,
                    width: ascent + descent,
                    height: maxOff - minOff
                ))
            } else {
                rects.append(CGRect(
                    x: origin.x + minOff,
                    y: origin.y - descent,
                    width: maxOff - minOff,
                    height: ascent + descent
                ))
            }
        }
        return rects
    }

    private func convertCoreTextRectToUIKit(_ ctRect: CGRect) -> CGRect {
        CGRect(
            x: ctRect.origin.x,
            y: bounds.height - ctRect.maxY,
            width: ctRect.width,
            height: ctRect.height
        )
    }
}
