//
//  RubyTextProcessor.swift
//  Aidoku
//

import CoreText
import Foundation
import UIKit

/// Parses Japanese / Chinese Furigana (Ruby) annotations in both Aozora Bunko format
/// (`｜漢字《かんじ》`) and inline HTML `<ruby>漢字<rt>かんじ</rt></ruby>` format, producing
/// clean base text alongside `NSRange`-anchored `CTRubyAnnotation` spans.
enum RubyTextProcessor {
    struct RubySpan: Equatable, Sendable {
        let range: NSRange
        let ruby: String
    }

    struct ExtractionResult: Equatable, Sendable {
        let cleanText: String
        let spans: [RubySpan]
    }

    private static let aozoraPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"[｜|]([^｜|《》\n]{1,30})《([^《》\n]{1,40})》"#
    )

    private static let htmlRubyPattern: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<ruby>\s*([^<]+?)\s*(?:<rp>[^<]*</rp>\s*)?<rt>\s*([^<]+?)\s*</rt>\s*(?:<rp>[^<]*</rp>\s*)?</ruby>"#,
        options: [.caseInsensitive]
    )

    static func stripRubyAnnotations(_ text: String) -> String {
        guard text.contains("《") || text.contains("<ruby") || text.contains("<RUBY") else {
            return text
        }
        return extract(from: text).cleanText
    }

    static func extract(from text: String) -> ExtractionResult {
        var working = text

        // Normalize raw HTML <ruby> tags into ｜Base《Ruby》 first
        if (working.contains("<ruby") || working.contains("<RUBY")), let htmlRegex = htmlRubyPattern {
            working = htmlRegex.stringByReplacingMatches(
                in: working,
                range: NSRange(location: 0, length: (working as NSString).length),
                withTemplate: "｜$1《$2》"
            )
        }

        guard working.contains("《"), let regex = aozoraPattern else {
            return ExtractionResult(cleanText: working, spans: [])
        }

        let nsWorking = working as NSString
        let matches = regex.matches(in: working, range: NSRange(location: 0, length: nsWorking.length))
        guard !matches.isEmpty else {
            return ExtractionResult(cleanText: working, spans: [])
        }

        let cleanBuilder = NSMutableString()
        var spans: [RubySpan] = []
        var cursor = 0

        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                cleanBuilder.append(nsWorking.substring(with: NSRange(location: cursor, length: fullRange.location - cursor)))
            }
            let baseText = nsWorking.substring(with: match.range(at: 1))
            let rubyText = nsWorking.substring(with: match.range(at: 2))
            let baseStart = cleanBuilder.length
            cleanBuilder.append(baseText)
            let baseLen = (baseText as NSString).length
            if baseLen > 0 && !rubyText.isEmpty {
                spans.append(RubySpan(
                    range: NSRange(location: baseStart, length: baseLen),
                    ruby: rubyText
                ))
            }
            cursor = fullRange.location + fullRange.length
        }

        if cursor < nsWorking.length {
            cleanBuilder.append(nsWorking.substring(from: cursor))
        }

        return ExtractionResult(cleanText: cleanBuilder as String, spans: spans)
    }

    /// Apply CoreText `CTRubyAnnotation` attributes onto an `NSMutableAttributedString`
    /// that still contains `｜Base《Ruby》` tokens, replacing the tokens in-place so all
    /// existing bold/italic/header/paragraph attributes are preserved.
    static func applyRubyAnnotations(
        to attributed: NSMutableAttributedString,
        showRuby: Bool,
        textColor: UIColor
    ) {
        let str = attributed.string
        guard str.contains("《"), let regex = aozoraPattern else { return }

        let nsStr = str as NSString
        let matches = regex.matches(in: str, range: NSRange(location: 0, length: nsStr.length))
        guard !matches.isEmpty else { return }

        // Replace from back to front so earlier NSRanges stay valid
        for match in matches.reversed() {
            let fullRange = match.range
            let baseRange = match.range(at: 1)
            let rubyRange = match.range(at: 2)

            let rubyString = nsStr.substring(with: rubyRange)
            let baseAttributed = NSMutableAttributedString(
                attributedString: attributed.attributedSubstring(from: baseRange)
            )

            if showRuby && !rubyString.isEmpty && baseAttributed.length > 0 {
                let effectiveFont = (baseAttributed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
                    ?? UIFont.systemFont(ofSize: 17)
                let annotation = makeCoreTextRuby(
                    rubyText: rubyString,
                    baseFont: effectiveFont,
                    color: textColor
                )
                baseAttributed.addAttribute(
                    NSAttributedString.Key(kCTRubyAnnotationAttributeName as String),
                    value: annotation,
                    range: NSRange(location: 0, length: baseAttributed.length)
                )
            }

            attributed.replaceCharacters(in: fullRange, with: baseAttributed)
        }
    }

    static func makeCoreTextRuby(
        rubyText: String,
        baseFont: UIFont,
        color: UIColor
    ) -> CTRubyAnnotation {
        let rubyFont = UIFont(name: baseFont.fontName, size: max(8, baseFont.pointSize * 0.5))
            ?? UIFont.systemFont(ofSize: max(8, baseFont.pointSize * 0.5))
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: rubyFont,
            kCTForegroundColorAttributeName: color.cgColor
        ]
        return CTRubyAnnotationCreateWithAttributes(
            .auto,
            .auto,
            .before,
            rubyText as CFString,
            attributes as CFDictionary
        )
    }
}
