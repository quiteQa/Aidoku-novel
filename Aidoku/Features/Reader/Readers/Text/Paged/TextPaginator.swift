//
//  TextPaginator.swift
//  Aidoku
//
//  Core pagination engine for breaking markdown text into discrete pages.
//  Calculates how much text fits on each page based on available space,
//  font settings, and line spacing.
//

import ImageIO
import UIKit

/// Represents a single page of paginated text
struct TextPage: Identifiable, Equatable {
    let id: Int
    let attributedContent: NSAttributedString
    let markdownContent: String
    let range: NSRange  // Range in original text

    static func == (lhs: TextPage, rhs: TextPage) -> Bool {
        lhs.id == rhs.id
    }
}

/// Configuration for text pagination
struct PaginationConfig {
    var fontSize: CGFloat = 16
    var fontName: String = "System"
    var lineSpacing: CGFloat = 6
    var paragraphSpacing: CGFloat = 12
    var horizontalPadding: CGFloat = 24
    var verticalPadding: CGFloat = 32

    var font: UIFont {
        if fontName == "San Francisco" || fontName == "System" {
            return UIFont.systemFont(ofSize: fontSize)
        }
        return UIFont(name: fontName, size: fontSize) ?? UIFont.systemFont(ofSize: fontSize)
    }

    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        return style
    }

    var attributes: [NSAttributedString.Key: Any] {
        [
            .font: font,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: ReaderTextTheme.getCurrentText()
        ]
    }
}

/// Main pagination engine
class TextPaginator {
    private static let sentenceEnders = CharacterSet(charactersIn: ".!?")

    private struct StyleCache {
        let baseFont: UIFont
        let monoFont: UIFont
        let baseAttributes: [NSAttributedString.Key: Any]
        let newlineString: NSAttributedString
        let listItemParagraphStyle: NSParagraphStyle
        let blockQuoteParagraphStyle: NSParagraphStyle
        let codeBlockParagraphStyle: NSParagraphStyle
        let headerParagraphStyle: NSParagraphStyle
        var headerFonts: [Int: UIFont] = [:]

        init(config: PaginationConfig) {
            let baseFont = config.font
            self.baseFont = baseFont
            self.monoFont = UIFont.monospacedSystemFont(ofSize: config.fontSize * 0.9, weight: .regular)

            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .paragraphStyle: config.paragraphStyle,
                .foregroundColor: ReaderTextTheme.getCurrentText()
            ]
            self.baseAttributes = baseAttrs
            self.newlineString = NSAttributedString(string: "\n", attributes: baseAttrs)

            let listStyle = NSMutableParagraphStyle()
            listStyle.lineSpacing = config.lineSpacing
            listStyle.headIndent = config.fontSize * 1.5
            listStyle.firstLineHeadIndent = 0
            listStyle.paragraphSpacing = config.paragraphSpacing / 3
            listStyle.tabStops = [NSTextTab(textAlignment: .left, location: config.fontSize * 1.5)]
            self.listItemParagraphStyle = listStyle

            let quoteStyle = NSMutableParagraphStyle()
            quoteStyle.lineSpacing = config.lineSpacing
            quoteStyle.headIndent = config.fontSize * 1.5
            quoteStyle.firstLineHeadIndent = config.fontSize * 1.5
            quoteStyle.paragraphSpacing = config.paragraphSpacing
            self.blockQuoteParagraphStyle = quoteStyle

            let codeStyle = NSMutableParagraphStyle()
            codeStyle.lineSpacing = config.lineSpacing * 0.75
            codeStyle.paragraphSpacing = config.paragraphSpacing
            codeStyle.headIndent = config.fontSize * 0.75
            codeStyle.firstLineHeadIndent = config.fontSize * 0.75
            self.codeBlockParagraphStyle = codeStyle

            let headerStyle = NSMutableParagraphStyle()
            headerStyle.lineSpacing = config.lineSpacing
            headerStyle.paragraphSpacingBefore = config.paragraphSpacing
            headerStyle.paragraphSpacing = config.paragraphSpacing / 2
            self.headerParagraphStyle = headerStyle
        }

        mutating func headerFont(for level: Int, config: PaginationConfig) -> UIFont {
            if let cached = headerFonts[level] {
                return cached
            }
            let sizeMultiplier: CGFloat = switch level {
            case 1: 1.75
            case 2: 1.5
            case 3: 1.25
            case 4: 1.15
            case 5: 1.1
            default: 1.05
            }
            let headerFontSize = config.fontSize * sizeMultiplier
            var font: UIFont
            if config.fontName == "San Francisco" || config.fontName == "System" {
                font = UIFont.systemFont(ofSize: headerFontSize, weight: .bold)
            } else {
                font = UIFont(name: config.fontName, size: headerFontSize)
                    ?? UIFont.systemFont(ofSize: headerFontSize)
                if let boldDescriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) {
                    font = UIFont(descriptor: boldDescriptor, size: headerFontSize)
                }
            }
            headerFonts[level] = font
            return font
        }
    }

    private var config: PaginationConfig
    private var pageSize: CGSize = .zero

    /// Read-only access to the current pagination configuration.
    var currentConfig: PaginationConfig { config }

    init(config: PaginationConfig = PaginationConfig()) {
        self.config = config
    }

    /// Update pagination configuration
    func updateConfig(_ config: PaginationConfig) {
        self.config = config
    }

    /// Calculate the usable content area for a page
    func contentSize(for pageSize: CGSize) -> CGSize {
        CGSize(
            width: pageSize.width - (config.horizontalPadding * 2),
            height: pageSize.height - (config.verticalPadding * 2)
        )
    }

    /// Paginate markdown text into discrete pages
    /// - Parameters:
    ///   - markdown: The source markdown text
    ///   - pageSize: The available page size (full screen)
    /// - Returns: Array of TextPage objects
    func paginate(markdown: String, pageSize: CGSize) -> [TextPage] {
        self.pageSize = pageSize

        // Convert markdown to attributed string
        let attributedString = markdownToAttributedString(markdown)

        // Calculate content area
        let contentArea = contentSize(for: pageSize)

        // Paginate the attributed string
        return paginateAttributedString(attributedString, contentSize: contentArea, originalMarkdown: markdown)
    }

    /// Convert markdown to NSAttributedString using Apple's built-in CommonMark parser,
    /// then apply custom styling (fonts, paragraph styles, list formatting) from `config`.
    private func markdownToAttributedString(_ markdown: String) -> NSAttributedString {
        var styleCache = StyleCache(config: config)

        // Parse the full CommonMark document via Apple's AttributedString API
        guard let parsed = try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .full)
        ) else {
            // Fallback: plain text with base styling
            return NSAttributedString(string: markdown, attributes: styleCache.baseAttributes)
        }

        let result = NSMutableAttributedString()
        var lastBlockIdentity: Int?

        result.beginEditing()
        defer { result.endEditing() }

        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let blockIntent = run.presentationIntent
            let inlineIntent = run.inlinePresentationIntent
            let currentIdentity = blockIntent?.components.first?.identity

            // Insert paragraph separator when the block changes
            if let current = currentIdentity, current != lastBlockIdentity, result.length > 0 {
                result.append(styleCache.newlineString)
            }

            // Render inline images (e.g. epub illustrations) as text attachments
            if let imageURL = run.imageURL {
                if let attachmentString = imageAttachmentString(for: imageURL) {
                    result.append(attachmentString)
                }
                lastBlockIdentity = currentIdentity
                continue
            }

            // Determine block-level attributes
            var runAttrs = styleCache.baseAttributes
            if let intent = blockIntent {
                mergeBlockAttributes(into: &runAttrs, intent: intent, cache: &styleCache)

                // Insert list bullet/number at the start of a new list item block
                if let current = currentIdentity, current != lastBlockIdentity {
                    if let bulletStr = listBulletString(for: intent) {
                        result.append(NSAttributedString(string: bulletStr, attributes: runAttrs))
                    }
                }
            }

            // Apply inline styling on top of block attributes
            if let inline = inlineIntent {
                mergeInlineAttributes(into: &runAttrs, intent: inline, cache: styleCache)
            }

            // Preserve hyperlinks
            if let link = run.link {
                runAttrs[.link] = link
            }

            result.append(NSAttributedString(string: text, attributes: runAttrs))
            lastBlockIdentity = currentIdentity
        }

        return result
    }

    /// Build a centered text attachment for an image, downsampled and scaled to fit
    /// the page content area so pagination never produces an unfillable page.
    private func imageAttachmentString(for url: URL) -> NSAttributedString? {
        guard url.isFileURL else { return nil }

        let content = contentSize(for: pageSize)
        let maxWidth = content.width > 50 ? content.width : 300
        let maxHeight = content.height > 50 ? content.height * 0.95 : 400
        let maxPixelDimension = max(maxWidth, maxHeight) * 3

        let image: UIImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                image = UIImage(cgImage: cgImage)
            } else {
                image = UIImage(contentsOfFile: url.path)
            }
        } else {
            image = UIImage(contentsOfFile: url.path)
        }

        guard let image else { return nil }

        let scale = min(1, maxWidth / max(1, image.size.width), maxHeight / max(1, image.size.height))

        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(
            x: 0,
            y: 0,
            width: image.size.width * scale,
            height: image.size.height * scale
        )

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = config.paragraphSpacing

        let result = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }

    // MARK: - Block Styling

    /// Merge block-level attributes (header, list, quote, code) into the given dictionary.
    private func mergeBlockAttributes(
        into attrs: inout [NSAttributedString.Key: Any],
        intent: PresentationIntent,
        cache: inout StyleCache
    ) {
        for component in intent.components {
            switch component.kind {
            case .header(level: let level):
                attrs[.font] = cache.headerFont(for: level, config: config)
                attrs[.paragraphStyle] = cache.headerParagraphStyle
            case .listItem:
                attrs[.paragraphStyle] = cache.listItemParagraphStyle
            case .blockQuote:
                attrs[.paragraphStyle] = cache.blockQuoteParagraphStyle
                attrs[.foregroundColor] = UIColor.secondaryLabel
            case .codeBlock:
                attrs[.font] = cache.monoFont
                attrs[.paragraphStyle] = cache.codeBlockParagraphStyle
                attrs[.foregroundColor] = UIColor.secondaryLabel
            default:
                break
            }
        }
    }

    /// Return the bullet/number prefix for a list item, or nil if the intent is not a list item.
    private func listBulletString(for intent: PresentationIntent) -> String? {
        for component in intent.components {
            if case .listItem(ordinal: let ordinal) = component.kind {
                let isOrdered = intent.components.contains { $0.kind == .orderedList }
                return isOrdered ? "\(ordinal).\t" : "\u{2022}\t"
            }
        }
        return nil
    }

    // MARK: - Inline Styling

    /// Merge inline attributes (bold, italic, code, strikethrough) into the given dictionary.
    private func mergeInlineAttributes(
        into attrs: inout [NSAttributedString.Key: Any],
        intent: InlinePresentationIntent,
        cache: StyleCache
    ) {
        var font = (attrs[.font] as? UIFont) ?? cache.baseFont
        var traits: UIFontDescriptor.SymbolicTraits = []

        if intent.contains(.stronglyEmphasized) {
            traits.insert(.traitBold)
        }
        if intent.contains(.emphasized) {
            traits.insert(.traitItalic)
        }

        if !traits.isEmpty, let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            font = UIFont(descriptor: descriptor, size: font.pointSize)
        }

        if intent.contains(.code) {
            font = cache.monoFont
        }

        attrs[.font] = font

        if intent.contains(.strikethrough) {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
    }

    /// Split attributed string into pages based on available height.
    /// Reuses a single TextKit stack over a bounded adaptive lookahead window so
    /// pagination scales linearly O(N) with chapter length instead of O(N^2).
    private func paginateAttributedString(
        _ attributedString: NSAttributedString,
        contentSize: CGSize,
        originalMarkdown: String
    ) -> [TextPage] {
        var pages: [TextPage] = []
        let fullLength = attributedString.length
        var currentLocation = 0
        var pageIndex = 0

        // Ensure we have valid content size
        guard contentSize.width > 50 && contentSize.height > 50 else {
            // Return entire text as single page if size is invalid
            let page = TextPage(
                id: 0,
                attributedContent: attributedString,
                markdownContent: originalMarkdown,
                range: NSRange(location: 0, length: fullLength)
            )
            return [page]
        }

        let nsText = attributedString.string as NSString

        // Reuse a single TextKit pipeline across all pages
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: contentSize)
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        // Generous upper bound on characters that can fit on one page; grows if needed
        let estimatedPageChars = Int((contentSize.width * contentSize.height) / max(1, config.fontSize * config.fontSize * 0.25))
        let baseWindowSize = max(4096, estimatedPageChars + 2048)

        while currentLocation < fullLength {
            let remainingLength = fullLength - currentLocation
            var windowLength = min(remainingLength, baseWindowSize)
            var characterRange = NSRange(location: 0, length: 0)

            while true {
                let windowRange = NSRange(location: currentLocation, length: windowLength)
                textStorage.setAttributedString(attributedString.attributedSubstring(from: windowRange))

                layoutManager.ensureLayout(for: textContainer)
                let glyphRange = layoutManager.glyphRange(for: textContainer)
                if glyphRange.length == 0 {
                    characterRange = NSRange(location: 0, length: 0)
                    break
                }

                var actualGlyphRange = NSRange()
                characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: &actualGlyphRange)

                // If the entire lookahead window fit inside the container and more text remains,
                // double the window so we measure the true page boundary.
                if characterRange.length >= windowLength && windowLength < remainingLength {
                    windowLength = min(remainingLength, windowLength * 2)
                    continue
                }
                break
            }

            if characterRange.length == 0 {
                break
            }

            // Adjust for the offset we're at
            let absoluteRange = NSRange(location: currentLocation + characterRange.location, length: characterRange.length)

            // Try to break at a paragraph or sentence boundary
            let adjustedRange = adjustRangeToBreakPoint(
                text: nsText,
                proposedRange: absoluteRange
            )

            // Extract the page content
            let pageContent = attributedString.attributedSubstring(from: adjustedRange)

            let page = TextPage(
                id: pageIndex,
                attributedContent: pageContent,
                markdownContent: "",
                range: adjustedRange
            )
            pages.append(page)

            // Move to next page
            currentLocation = adjustedRange.location + adjustedRange.length
            pageIndex += 1

            // Safety check to prevent infinite loops
            if pageIndex > 10000 {
                break
            }
        }

        // Ensure we have at least one page
        if pages.isEmpty && fullLength > 0 {
            let page = TextPage(
                id: 0,
                attributedContent: attributedString,
                markdownContent: originalMarkdown,
                range: NSRange(location: 0, length: fullLength)
            )
            pages.append(page)
        }

        return pages
    }

    /// Adjust range to break at a clean boundary without wasting too much space.
    /// Only searches the last portion of the page to keep pages consistently full.
    private func adjustRangeToBreakPoint(
        text: NSString,
        proposedRange: NSRange
    ) -> NSRange {
        let endLocation = proposedRange.location + proposedRange.length

        // If we're at the end of the text, use the proposed range
        if endLocation >= text.length {
            return proposedRange
        }

        // Only search the last 15% of the page for clean break points.
        // This keeps pages consistently full while still avoiding mid-word breaks.
        let minBreakLocation = proposedRange.location + (proposedRange.length * 85) / 100
        let searchRange = NSRange(
            location: minBreakLocation,
            length: endLocation - minBreakLocation
        )

        guard searchRange.length > 0 else { return proposedRange }

        // Try to find paragraph break (newline) in the tail
        let paragraphBreak = text.rangeOfCharacter(
            from: CharacterSet.newlines,
            options: .backwards,
            range: searchRange
        )

        if paragraphBreak.location != NSNotFound {
            return NSRange(location: proposedRange.location, length: paragraphBreak.location - proposedRange.location + 1)
        }

        // Try to find sentence break (. ! ?) in the tail. Only accept an ender that
        // is followed by whitespace; otherwise tokens like "3.5", "example.com" or
        // a closing quote after the period would be split across pages.
        var sentenceSearch = searchRange
        while sentenceSearch.length > 0 {
            let sentenceBreak = text.rangeOfCharacter(
                from: Self.sentenceEnders,
                options: .backwards,
                range: sentenceSearch
            )
            guard sentenceBreak.location != NSNotFound else { break }

            // UnicodeScalar(_: UInt16) is nil for surrogate halves (e.g. emoji);
            // those are never whitespace, so they don't count as a break either
            let breakEnd = sentenceBreak.location + 1
            if
                breakEnd < text.length,
                let scalar = UnicodeScalar(text.character(at: breakEnd)),
                CharacterSet.whitespacesAndNewlines.contains(scalar)
            {
                // Include the sentence ender and the whitespace after it
                return NSRange(location: proposedRange.location, length: breakEnd + 1 - proposedRange.location)
            }

            // Keep looking for an earlier sentence ender
            sentenceSearch.length = sentenceBreak.location - sentenceSearch.location
        }

        // Try to find word break (space) in the tail
        let wordBreak = text.rangeOfCharacter(
            from: CharacterSet.whitespaces,
            options: .backwards,
            range: searchRange
        )

        if wordBreak.location != NSNotFound {
            return NSRange(location: proposedRange.location, length: wordBreak.location - proposedRange.location + 1)
        }

        // No good break point found, use proposed range
        return proposedRange
    }
}

// MARK: - Pagination Result
extension TextPaginator {
    /// Result of pagination with metadata
    struct PaginationResult {
        let pages: [TextPage]
        let totalCharacters: Int
        let config: PaginationConfig
        let pageSize: CGSize

        var pageCount: Int { pages.count }
        var isEmpty: Bool { pages.isEmpty }
    }

    /// Paginate with full result metadata
    func paginateWithMetadata(markdown: String, pageSize: CGSize) -> PaginationResult {
        let pages = paginate(markdown: markdown, pageSize: pageSize)
        return PaginationResult(
            pages: pages,
            totalCharacters: markdown.count,
            config: config,
            pageSize: pageSize
        )
    }
}
