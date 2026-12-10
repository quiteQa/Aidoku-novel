//
//  TextPaginator.swift
//  Aidoku
//
//  Core pagination engine for breaking markdown text into discrete pages.
//  Supports Chinese & Japanese JIS X 4051 Kinsoku Shori, Ruby Furigana (CTRubyAnnotation),
//  and both Horizontal (横書き) and Vertical (縦書き) CoreText layouts.
//

import CoreText
import UIKit

/// Represents a single page of paginated text
struct TextPage: Identifiable, Equatable {
    let id: Int
    let attributedContent: NSAttributedString
    let markdownContent: String
    let range: NSRange // Range in full attributed string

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
    var letterSpacing: CGFloat = 0
    var horizontalPadding: CGFloat = 24
    var verticalPadding: CGFloat = 32
    var writingMode: TextWritingMode = .horizontal
    var firstLineIndentMode: FirstLineIndentMode = .autoCJK
    var textAlignment: NovelTextAlignment = .natural
    var showRubyFurigana = true
    var tateChuYoko = true

    func resolvedFont(isJapanese: Bool = false, weight: UIFont.Weight = .regular, sizeOverride: CGFloat? = nil) -> UIFont {
        let targetSize = sizeOverride ?? fontSize
        if fontName == "San Francisco" || fontName == "System" {
            // In vertical mode, prefer CJK system fonts with full OpenType vert/vrt2 glyph tables
            if writingMode == .vertical {
                let candidates = isJapanese
                    ? ["Hiragino Mincho ProN", "Hiragino Sans", "PingFang SC"]
                    : ["PingFang SC", "Songti SC", "Hiragino Sans"]
                for candidate in candidates {
                    if let cjkFont = UIFont(name: candidate, size: targetSize) {
                        if weight == .bold, let boldDesc = cjkFont.fontDescriptor.withSymbolicTraits(.traitBold) {
                            return UIFont(descriptor: boldDesc, size: targetSize)
                        }
                        return cjkFont
                    }
                }
            }
            return UIFont.systemFont(ofSize: targetSize, weight: weight)
        }
        var custom = UIFont(name: fontName, size: targetSize) ?? UIFont.systemFont(ofSize: targetSize, weight: weight)
        if weight == .bold, let boldDesc = custom.fontDescriptor.withSymbolicTraits(.traitBold) {
            custom = UIFont(descriptor: boldDesc, size: targetSize)
        }
        return custom
    }

    var font: UIFont {
        resolvedFont()
    }

    func makeParagraphStyle(firstLineIndent: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.firstLineHeadIndent = firstLineIndent
        style.alignment = textAlignment.nsTextAlignment
        style.lineBreakStrategy = [.pushOut]
        return style
    }

    var paragraphStyle: NSParagraphStyle {
        makeParagraphStyle()
    }

    var attributes: [NSAttributedString.Key: Any] {
        baseAttributes(isJapanese: false, firstLineIndent: 0)
    }

    func baseAttributes(isJapanese: Bool, firstLineIndent: CGFloat) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont(isJapanese: isJapanese),
            .paragraphStyle: makeParagraphStyle(firstLineIndent: firstLineIndent),
            .foregroundColor: ReaderTextTheme.getCurrentText()
        ]
        if letterSpacing != 0 {
            attrs[.kern] = letterSpacing
        }
        if writingMode == .vertical {
            attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }
        return attrs
    }
}

/// Main pagination engine
class TextPaginator {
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
    func paginate(markdown: String, pageSize: CGSize) -> [TextPage] {
        self.pageSize = pageSize
        let attributedString = markdownToAttributedString(markdown)
        let contentArea = contentSize(for: pageSize)
        return paginateAttributedString(attributedString, contentSize: contentArea, originalMarkdown: markdown)
    }

    /// Build full attributed text for a markdown chapter (used by both paginator and search/TTS indexing).
    func buildAttributedText(from markdown: String) -> NSAttributedString {
        markdownToAttributedString(markdown)
    }

    // MARK: - Markdown + Ruby + CJK Styling

    private func markdownToAttributedString(_ markdown: String) -> NSAttributedString {
        // Normalize raw HTML <ruby> tags into ｜Base《Ruby》 before CommonMark parsing
        let normalizedMarkdown: String
        if markdown.contains("<ruby") || markdown.contains("<RUBY") {
            let htmlRubyRegex = try? NSRegularExpression(
                pattern: #"<ruby>\s*([^<]+?)\s*(?:<rp>[^<]*</rp>\s*)?<rt>\s*([^<]+?)\s*</rt>\s*(?:<rp>[^<]*</rp>\s*)?</ruby>"#,
                options: [.caseInsensitive]
            )
            normalizedMarkdown = htmlRubyRegex?.stringByReplacingMatches(
                in: markdown,
                range: NSRange(location: 0, length: (markdown as NSString).length),
                withTemplate: "｜$1《$2》"
            ) ?? markdown
        } else {
            normalizedMarkdown = markdown
        }

        let isJapaneseDoc = CJKTypographyRules.containsJapaneseKana(in: normalizedMarkdown)
        let isCJKDoc = isJapaneseDoc || CJKTypographyRules.containsCJK(in: normalizedMarkdown)
        let textColor = ReaderTextTheme.getCurrentText()

        guard let parsed = try? AttributedString(
            markdown: normalizedMarkdown,
            options: .init(interpretedSyntax: .full)
        ) else {
            let fallback = NSMutableAttributedString(
                string: normalizedMarkdown,
                attributes: config.baseAttributes(isJapanese: isJapaneseDoc, firstLineIndent: 0)
            )
            RubyTextProcessor.applyRubyAnnotations(
                to: fallback,
                showRuby: config.showRubyFurigana,
                textColor: textColor
            )
            if config.writingMode == .vertical && config.tateChuYoko {
                applyTateChuYoko(to: fallback)
            }
            return fallback
        }

        let result = NSMutableAttributedString()
        var lastBlockIdentity: Int?

        for run in parsed.runs {
            var text = String(parsed[run.range].characters)
            let blockIntent = run.presentationIntent
            let inlineIntent = run.inlinePresentationIntent
            let currentIdentity = blockIntent?.components.first?.identity
            let isNewBlock = currentIdentity != lastBlockIdentity

            if let current = currentIdentity, current != lastBlockIdentity, result.length > 0 {
                result.append(NSAttributedString(
                    string: "\n",
                    attributes: config.baseAttributes(isJapanese: isJapaneseDoc, firstLineIndent: 0)
                ))
            }

            // Render inline images (e.g. EPUB illustrations)
            if let imageURL = run.imageURL {
                if let attachmentString = imageAttachmentString(for: imageURL) {
                    result.append(attachmentString)
                }
                lastBlockIdentity = currentIdentity
                continue
            }

            let isPlainParagraph = isPlainBodyParagraph(intent: blockIntent)

            // When starting a new CJK body paragraph with automatic indent enabled,
            // strip redundant leading full-width spaces (\u{3000}) to avoid 4em double indent
            if isNewBlock && isPlainParagraph && isCJKDoc && config.firstLineIndentMode != .none {
                var stripped = text
                while stripped.first == "\u{3000}" {
                    stripped.removeFirst()
                }
                text = stripped
            }

            let cleanSampleForIndent = RubyTextProcessor.stripRubyAnnotations(text)
            let indentPoints: CGFloat = if isPlainParagraph {
                CJKTypographyRules.firstLineIndent(
                    for: cleanSampleForIndent,
                    mode: config.firstLineIndentMode,
                    fontSize: config.fontSize,
                    isJapaneseDocument: isJapaneseDoc
                )
            } else {
                0
            }

            var runAttrs = config.baseAttributes(isJapanese: isJapaneseDoc, firstLineIndent: indentPoints)
            if let intent = blockIntent {
                mergeBlockAttributes(into: &runAttrs, intent: intent, isJapanese: isJapaneseDoc)

                if isNewBlock, let bulletStr = listBulletString(for: intent) {
                    result.append(NSAttributedString(string: bulletStr, attributes: runAttrs))
                }
            }

            if let inline = inlineIntent {
                mergeInlineAttributes(into: &runAttrs, intent: inline)
            }

            if let link = run.link {
                runAttrs[.link] = link
            }

            result.append(NSAttributedString(string: text, attributes: runAttrs))
            lastBlockIdentity = currentIdentity
        }

        // Convert ｜Base《Ruby》 tokens into CoreText CTRubyAnnotation attributes
        RubyTextProcessor.applyRubyAnnotations(
            to: result,
            showRuby: config.showRubyFurigana,
            textColor: textColor
        )

        // Apply Tate-chu-yoko (縦中横) for 2-character half-width numbers / !? in vertical mode
        if config.writingMode == .vertical && config.tateChuYoko {
            applyTateChuYoko(to: result)
        }

        return result
    }

    private func isPlainBodyParagraph(intent: PresentationIntent?) -> Bool {
        guard let intent else { return true }
        for component in intent.components {
            switch component.kind {
                case .header, .listItem, .blockQuote, .codeBlock, .unorderedList, .orderedList:
                    return false
                default:
                    continue
            }
        }
        return true
    }

    // MARK: - CoreText Run Delegates (Inline Images & Tate-chu-yoko)

    private final class RunMetricsBox {
        let ascent: CGFloat
        let descent: CGFloat
        let width: CGFloat

        init(ascent: CGFloat, descent: CGFloat, width: CGFloat) {
            self.ascent = ascent
            self.descent = descent
            self.width = width
        }
    }

    private static func makeRunDelegate(ascent: CGFloat, descent: CGFloat, width: CGFloat) -> CTRunDelegate? {
        let box = RunMetricsBox(ascent: ascent, descent: descent, width: width)
        let retained = Unmanaged.passRetained(box).toOpaque()
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateCurrentVersion,
            dealloc: { refCon in
                Unmanaged<RunMetricsBox>.fromOpaque(refCon).release()
            },
            getAscent: { refCon in
                Unmanaged<RunMetricsBox>.fromOpaque(refCon).takeUnretainedValue().ascent
            },
            getDescent: { refCon in
                Unmanaged<RunMetricsBox>.fromOpaque(refCon).takeUnretainedValue().descent
            },
            getWidth: { refCon in
                Unmanaged<RunMetricsBox>.fromOpaque(refCon).takeUnretainedValue().width
            }
        )
        return CTRunDelegateCreate(&callbacks, retained)
    }

    private func imageAttachmentString(for url: URL) -> NSAttributedString? {
        let image: UIImage?
        if url.isFileURL {
            image = UIImage(contentsOfFile: url.path)
        } else if let data = try? Data(contentsOf: url) {
            image = UIImage(data: data)
        } else {
            image = nil
        }
        guard let image else { return nil }

        let content = contentSize(for: pageSize)
        let maxWidth = content.width > 50 ? content.width * 0.96 : 280
        let maxHeight = content.height > 50 ? content.height * 0.88 : 380
        let scale = min(1, maxWidth / max(1, image.size.width), maxHeight / max(1, image.size.height))
        let displaySize = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = config.paragraphSpacing

        var attrs: [NSAttributedString.Key: Any] = [
            .font: config.font,
            .paragraphStyle: style,
            NovelCoreTextAttribute.inlineImage: image,
            NovelCoreTextAttribute.inlineImageSize: NSValue(cgSize: displaySize)
        ]

        let ascent = config.writingMode == .vertical ? displaySize.width / 2 : displaySize.height
        let descent = config.writingMode == .vertical ? displaySize.width / 2 : 0
        let advance = config.writingMode == .vertical ? displaySize.height : displaySize.width
        if let delegate = Self.makeRunDelegate(ascent: ascent, descent: descent, width: advance) {
            attrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = delegate
        }
        if config.writingMode == .vertical {
            attrs[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }

        return NSAttributedString(string: "\u{FFFC}", attributes: attrs)
    }

    private static let tateChuYokoRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z])([0-9]{2}|!\?|!!|\?!)(?![0-9A-Za-z])"#
    )

    private func applyTateChuYoko(to attributed: NSMutableAttributedString) {
        guard let regex = Self.tateChuYokoRegex else { return }
        let nsStr = attributed.string as NSString
        let matches = regex.matches(in: attributed.string, range: NSRange(location: 0, length: nsStr.length))
        guard !matches.isEmpty else { return }

        for match in matches.reversed() {
            let range = match.range
            let token = nsStr.substring(with: range)
            var existingAttrs = attributed.attributes(at: range.location, effectiveRange: nil)
            let font = (existingAttrs[.font] as? UIFont) ?? config.font
            let em = font.pointSize
            if let delegate = Self.makeRunDelegate(ascent: em * 0.5, descent: em * 0.5, width: em) {
                existingAttrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = delegate
                existingAttrs[NovelCoreTextAttribute.tateChuYoko] = token
                let replacement = NSAttributedString(string: "\u{FFFC}", attributes: existingAttrs)
                attributed.replaceCharacters(in: range, with: replacement)
            }
        }
    }

    // MARK: - Block & Inline Styling

    private func mergeBlockAttributes(
        into attrs: inout [NSAttributedString.Key: Any],
        intent: PresentationIntent,
        isJapanese: Bool
    ) {
        for component in intent.components {
            switch component.kind {
                case .header(level: let level):
                    mergeHeaderAttributes(into: &attrs, level: level, isJapanese: isJapanese)
                case .listItem:
                    mergeListItemAttributes(into: &attrs)
                case .blockQuote:
                    mergeBlockQuoteAttributes(into: &attrs)
                case .codeBlock:
                    mergeCodeBlockAttributes(into: &attrs)
                default:
                    break
            }
        }
    }

    private func mergeHeaderAttributes(
        into attrs: inout [NSAttributedString.Key: Any],
        level: Int,
        isJapanese: Bool
    ) {
        let sizeMultiplier: CGFloat = switch level {
            case 1: 1.65
            case 2: 1.4
            case 3: 1.22
            case 4: 1.12
            default: 1.05
        }

        let headerFontSize = config.fontSize * sizeMultiplier
        let headerFont = config.resolvedFont(isJapanese: isJapanese, weight: .bold, sizeOverride: headerFontSize)

        let style = NSMutableParagraphStyle()
        style.lineSpacing = config.lineSpacing
        style.paragraphSpacingBefore = config.paragraphSpacing
        style.paragraphSpacing = max(6, config.paragraphSpacing * 0.75)

        attrs[.font] = headerFont
        attrs[.paragraphStyle] = style
    }

    private func mergeListItemAttributes(into attrs: inout [NSAttributedString.Key: Any]) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = config.lineSpacing
        style.headIndent = config.fontSize * 1.5
        style.firstLineHeadIndent = 0
        style.paragraphSpacing = config.paragraphSpacing / 3
        style.tabStops = [NSTextTab(textAlignment: .left, location: config.fontSize * 1.5)]

        attrs[.paragraphStyle] = style
    }

    private func listBulletString(for intent: PresentationIntent) -> String? {
        for component in intent.components {
            if case .listItem(ordinal: let ordinal) = component.kind {
                let isOrdered = intent.components.contains { $0.kind == .orderedList }
                return isOrdered ? "\(ordinal).\t" : "\u{2022}\t"
            }
        }
        return nil
    }

    private func mergeBlockQuoteAttributes(into attrs: inout [NSAttributedString.Key: Any]) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = config.lineSpacing
        style.headIndent = config.fontSize * 1.5
        style.firstLineHeadIndent = config.fontSize * 1.5
        style.paragraphSpacing = config.paragraphSpacing

        attrs[.paragraphStyle] = style
        attrs[.foregroundColor] = ReaderTextTheme.getCurrentText().withAlphaComponent(0.75)
    }

    private func mergeCodeBlockAttributes(into attrs: inout [NSAttributedString.Key: Any]) {
        let monoFont = UIFont.monospacedSystemFont(ofSize: config.fontSize * 0.9, weight: .regular)

        let style = NSMutableParagraphStyle()
        style.lineSpacing = config.lineSpacing * 0.75
        style.paragraphSpacing = config.paragraphSpacing
        style.headIndent = config.fontSize * 0.75
        style.firstLineHeadIndent = config.fontSize * 0.75

        attrs[.font] = monoFont
        attrs[.paragraphStyle] = style
        attrs[.foregroundColor] = ReaderTextTheme.getCurrentText().withAlphaComponent(0.8)
    }

    private func mergeInlineAttributes(
        into attrs: inout [NSAttributedString.Key: Any],
        intent: InlinePresentationIntent
    ) {
        var font = (attrs[.font] as? UIFont) ?? config.font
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
            font = UIFont.monospacedSystemFont(ofSize: config.fontSize * 0.9, weight: .regular)
        }

        attrs[.font] = font

        if intent.contains(.strikethrough) {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
    }

    // MARK: - CoreText Frame Pagination + CJK Kinsoku Shori

    private func paginateAttributedString(
        _ attributedString: NSAttributedString,
        contentSize: CGSize,
        originalMarkdown: String
    ) -> [TextPage] {
        var pages: [TextPage] = []
        let fullLength = attributedString.length

        guard fullLength > 0 else {
            return []
        }

        guard contentSize.width > 50 && contentSize.height > 50 else {
            return [
                TextPage(
                    id: 0,
                    attributedContent: attributedString,
                    markdownContent: originalMarkdown,
                    range: NSRange(location: 0, length: fullLength)
                )
            ]
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attributedString as CFAttributedString)
        let framePath = CGPath(rect: CGRect(origin: .zero, size: contentSize), transform: nil)
        let frameAttrs: [CFString: Any] = if config.writingMode == .vertical {
            [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue]
        } else {
            [:]
        }

        var currentLocation = 0
        var pageIndex = 0

        while currentLocation < fullLength {
            let ctFrame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: currentLocation, length: 0),
                framePath,
                frameAttrs as CFDictionary
            )
            let visibleCFRange = CTFrameGetVisibleStringRange(ctFrame)

            // If an oversized single attachment/line didn't fit at all, advance by at least 1 full scalar
            let fittedLength: Int
            if visibleCFRange.length <= 0 {
                let nsText = attributedString.string as NSString
                let step = (UTF16.isLeadSurrogate(nsText.character(at: currentLocation)) && currentLocation + 1 < fullLength) ? 2 : 1
                fittedLength = min(step, fullLength - currentLocation)
            } else {
                fittedLength = visibleCFRange.length
            }

            let proposedRange = NSRange(location: currentLocation, length: fittedLength)
            let adjustedRange = adjustRangeToBreakPoint(
                attributedString: attributedString,
                proposedRange: proposedRange
            )

            let pageContent = attributedString.attributedSubstring(from: adjustedRange)
            let markdownSlice = pageContent.string

            pages.append(TextPage(
                id: pageIndex,
                attributedContent: pageContent,
                markdownContent: markdownSlice,
                range: adjustedRange
            ))

            currentLocation = adjustedRange.location + adjustedRange.length
            pageIndex += 1

            if pageIndex > 15_000 {
                break
            }
        }

        return pages
    }

    /// Cleanly break at paragraph, CJK sentence, Western sentence, or word boundary,
    /// and enforce JIS X 4051 / GB/T 15834 Kinsoku Shori across page breaks.
    private func adjustRangeToBreakPoint(
        attributedString: NSAttributedString,
        proposedRange: NSRange
    ) -> NSRange {
        let text = attributedString.string as NSString
        let start = proposedRange.location
        let endLocation = start + proposedRange.length

        if endLocation >= text.length {
            return proposedRange
        }

        // First enforce Kinsoku Shori right at the exact CoreText frame cutoff
        let kinsokuSafeEnd = CJKTypographyRules.enforceKinsokuAtPageBoundary(
            in: text,
            pageStart: start,
            proposedEnd: endLocation
        )

        // Search the tail 15% of the page for clean paragraph / sentence / word breaks
        let minBreakLocation = start + (proposedRange.length * 85) / 100
        guard kinsokuSafeEnd > minBreakLocation else {
            return NSRange(location: start, length: max(1, kinsokuSafeEnd - start))
        }
        let searchRange = NSRange(location: minBreakLocation, length: kinsokuSafeEnd - minBreakLocation)

        // 1. Paragraph break (newline)
        let paragraphBreak = text.rangeOfCharacter(from: .newlines, options: .backwards, range: searchRange)
        if paragraphBreak.location != NSNotFound {
            return NSRange(location: start, length: paragraphBreak.location - start + 1)
        }

        // 2. CJK sentence break (。！？；… plus any immediately following closing quotes 」』”）)
        var cursor = kinsokuSafeEnd - 1
        while cursor >= minBreakLocation {
            if let scalar = CJKTypographyRules.scalarAt(text, index: cursor),
                CJKTypographyRules.cjkSentenceEnders.contains(scalar)
            {
                var breakEnd = cursor + (scalar.value > 0xFFFF ? 2 : 1)
                // Consume trailing closing quotes/brackets or paired ellipsis
                while breakEnd < kinsokuSafeEnd,
                    let nextScalar = CJKTypographyRules.scalarAt(text, index: breakEnd),
                    CJKTypographyRules.cjkClosingQuotes.contains(nextScalar)
                        || CJKTypographyRules.cjkSentenceEnders.contains(nextScalar)
                {
                    breakEnd += (nextScalar.value > 0xFFFF ? 2 : 1)
                }
                let finalEnd = CJKTypographyRules.enforceKinsokuAtPageBoundary(
                    in: text,
                    pageStart: start,
                    proposedEnd: breakEnd
                )
                if finalEnd > minBreakLocation {
                    return NSRange(location: start, length: finalEnd - start)
                }
            }
            cursor -= 1
        }

        // 3. Western sentence break (. ! ?) followed by whitespace (never splits "3.5" or "example.com")
        let westernEnders = CharacterSet(charactersIn: ".!?")
        var sentenceSearch = searchRange
        while sentenceSearch.length > 0 {
            let sentenceBreak = text.rangeOfCharacter(from: westernEnders, options: .backwards, range: sentenceSearch)
            guard sentenceBreak.location != NSNotFound else { break }

            let breakEnd = sentenceBreak.location + 1
            if breakEnd < text.length,
                let scalar = UnicodeScalar(text.character(at: breakEnd)),
                CharacterSet.whitespacesAndNewlines.contains(scalar)
            {
                return NSRange(location: start, length: breakEnd + 1 - start)
            }
            sentenceSearch.length = sentenceBreak.location - sentenceSearch.location
        }

        // 4. ASCII / Unicode whitespace word break (essential for Latin words)
        let wordBreak = text.rangeOfCharacter(from: .whitespaces, options: .backwards, range: searchRange)
        if wordBreak.location != NSNotFound {
            return NSRange(location: start, length: wordBreak.location - start + 1)
        }

        // 5. CJK character boundary with Kinsoku enforcement
        return NSRange(location: start, length: max(1, kinsokuSafeEnd - start))
    }
}

// MARK: - Pagination Result
extension TextPaginator {
    struct PaginationResult {
        let pages: [TextPage]
        let totalCharacters: Int
        let config: PaginationConfig
        let pageSize: CGSize

        var pageCount: Int { pages.count }
        var isEmpty: Bool { pages.isEmpty }
    }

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
