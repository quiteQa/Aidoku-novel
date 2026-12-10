//
//  CJKTypographyRules.swift
//  Aidoku
//

import Foundation
import UIKit

enum TextWritingMode: String, CaseIterable, Sendable {
    case horizontal
    case vertical

    var title: String {
        switch self {
            case .horizontal: NSLocalizedString("TEXT_WRITING_HORIZONTAL")
            case .vertical: NSLocalizedString("TEXT_WRITING_VERTICAL")
        }
    }
}

enum FirstLineIndentMode: String, CaseIterable, Sendable {
    case autoCJK = "auto"
    case none
    case oneChar = "1"
    case twoChars = "2"

    var title: String {
        switch self {
            case .autoCJK: NSLocalizedString("INDENT_AUTO_CJK")
            case .none: NSLocalizedString("INDENT_NONE")
            case .oneChar: NSLocalizedString("INDENT_1_CHAR")
            case .twoChars: NSLocalizedString("INDENT_2_CHAR")
        }
    }
}

enum NovelTextAlignment: String, CaseIterable, Sendable {
    case natural
    case justified

    var title: String {
        switch self {
            case .natural: NSLocalizedString("ALIGN_NATURAL")
            case .justified: NSLocalizedString("ALIGN_JUSTIFIED")
        }
    }

    var nsTextAlignment: NSTextAlignment {
        switch self {
            case .natural: .natural
            case .justified: .justified
        }
    }
}

/// Implements Japanese (JIS X 4051) and Chinese (GB/T 15834) typesetting rules:
/// Kinsoku Shori (line/page boundary prohibitions), dialogue-aware indentation,
/// CJK sentence boundary detection, and CJK recommended font ordering.
enum CJKTypographyRules {
    /// Characters prohibited at the start of a line or page (行頭禁則 / 避头点),
    /// including Japanese small kana (拗音・促音), chōonpu (ー), iteration marks, and closing punctuation.
    static let lineStartProhibited: Set<UnicodeScalar> = Set(
        (
            "、。，．・：；？！‼⁇⁈⁉" +
            "）」』】〕〉》〗〙〛｝］’”｠»›" +
            "ヽヾーゝゞ々〻" +
            "ァィゥェォッャュョヮヵヶ" +
            "ぁぃぅぇぉっゃゅょゎゕゖ" +
            "ㇰㇱㇲㇳㇴㇵㇶㇷㇸㇹㇺㇻㇼㇽㇾㇿ" +
            "‐゠–〜～.,:;!?)]}"
        ).unicodeScalars
    )

    /// Characters prohibited at the end of a line or page (行末禁則 / 避尾点).
    static let lineEndProhibited: Set<UnicodeScalar> = Set(
        "（「『【〔〈《〖〘〚｛［‘“｟«‹([{".unicodeScalars
    )

    /// Characters that cannot be split across a page boundary when repeated (分離禁則: ……, ――, ——, ‥).
    static let inseparableRepeatedScalars: Set<UnicodeScalar> = Set(
        "…‥—―ｰ".unicodeScalars
    )

    /// CJK sentence-ending punctuation that does NOT require trailing ASCII whitespace.
    static let cjkSentenceEnders: Set<UnicodeScalar> = Set(
        "。！？；…".unicodeScalars
    )

    /// Closing brackets/quotes that belong attached to a preceding CJK sentence ender.
    static let cjkClosingQuotes: Set<UnicodeScalar> = Set(
        "”’）」』】〕〉》〗〙〛".unicodeScalars
    )

    /// Opening brackets/quotes that start a Japanese dialogue line (JIS X 4051: no 1em indent).
    static let japaneseDialogueOpeners: Set<Character> = Set("「『（【〝“")

    /// Recommended CJK fonts prioritized at the top of the font selector when available on iOS.
    static let recommendedCJKFontFamilies: [String] = [
        "Hiragino Mincho ProN",
        "Hiragino Sans",
        "Hiragino Maru Gothic ProN",
        "PingFang SC",
        "PingFang TC",
        "Songti SC",
        "Songti TC",
        "Kaiti SC",
        "Kaiti TC"
    ]

    static func sortedFontFamilies() -> [String] {
        let systemAvailable = Set(UIFont.familyNames)
        var prioritized: [String] = ["System"]
        for family in recommendedCJKFontFamilies where systemAvailable.contains(family) {
            prioritized.append(family)
        }
        let remaining = systemAvailable
            .subtracting(prioritized)
            .sorted()
        return prioritized + remaining
    }

    static func containsJapaneseKana(in text: String) -> Bool {
        for scalar in text.unicodeScalars.prefix(2000) {
            let v = scalar.value
            if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                return true
            }
        }
        return false
    }

    static func containsCJK(in text: String) -> Bool {
        for scalar in text.unicodeScalars.prefix(2000) {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
            {
                return true
            }
        }
        return false
    }

    /// Strip leading full-width ideographic spaces (`\u{3000}`) or leading ASCII spaces
    /// when automatic paragraph first-line indentation is active, preventing double indentation.
    static func stripLeadingIndentSpaces(_ paragraph: String) -> String {
        var idx = paragraph.startIndex
        while idx < paragraph.endIndex {
            let ch = paragraph[idx]
            if ch == "\u{3000}" || ch == " " || ch == "\t" {
                idx = paragraph.index(after: idx)
            } else {
                break
            }
        }
        return idx == paragraph.startIndex ? paragraph : String(paragraph[idx...])
    }

    /// Compute first-line indent in points for a paragraph based on `FirstLineIndentMode` and script.
    static func firstLineIndent(
        for paragraph: String,
        mode: FirstLineIndentMode,
        fontSize: CGFloat,
        isJapaneseDocument: Bool
    ) -> CGFloat {
        switch mode {
            case .none:
                return 0
            case .oneChar:
                return fontSize
            case .twoChars:
                return fontSize * 2
            case .autoCJK:
                guard let firstChar = paragraph.first else { return 0 }
                if isJapaneseDocument {
                    // JIS X 4051: narrative lines indent 1em; dialogue lines starting with 「『（ start flush
                    if japaneseDialogueOpeners.contains(firstChar) {
                        return 0
                    }
                    return fontSize
                }
                if containsCJK(in: paragraph) {
                    return fontSize * 2
                }
                return 0
        }
    }

    /// Adjust a proposed page-end index (UTF-16 offset in `nsText`) so it never violates
    /// line-start / line-end / inseparable Kinsoku Shori across the page break.
    static func enforceKinsokuAtPageBoundary(
        in nsText: NSString,
        pageStart: Int,
        proposedEnd: Int
    ) -> Int {
        guard proposedEnd > pageStart && proposedEnd < nsText.length else {
            return proposedEnd
        }

        var end = proposedEnd
        let minAllowedEnd = pageStart + max(1, (proposedEnd - pageStart) * 70 / 100)

        // Backtrack while:
        // 1. Next page would start with a line-start-prohibited character (e.g. 。、」っー), OR
        // 2. Current page would end with a line-end-prohibited character (e.g. 「『（), OR
        // 3. We are splitting a pair of inseparable characters (…… or ―― or ——)
        var iterations = 0
        while end > minAllowedEnd && end < nsText.length && iterations < 16 {
            let nextScalar = scalarAt(nsText, index: end)
            let prevScalar = scalarBefore(nsText, index: end)

            let violatesNextStart = nextScalar.map { lineStartProhibited.contains($0) } ?? false
            let violatesPrevEnd = prevScalar.map { lineEndProhibited.contains($0) } ?? false
            let violatesInseparable = if let prev = prevScalar, let next = nextScalar {
                prev == next && inseparableRepeatedScalars.contains(prev)
            } else {
                false
            }

            if violatesNextStart || violatesPrevEnd || violatesInseparable {
                // Step back one full Unicode scalar (1 or 2 UTF-16 code units)
                end -= utf16LengthBefore(nsText, index: end)
                iterations += 1
            } else {
                break
            }
        }

        return max(pageStart + 1, end)
    }

    static func scalarAt(_ nsText: NSString, index: Int) -> UnicodeScalar? {
        guard index >= 0 && index < nsText.length else { return nil }
        let u1 = nsText.character(at: index)
        if UTF16.isLeadSurrogate(u1), index + 1 < nsText.length {
            let u2 = nsText.character(at: index + 1)
            if UTF16.isTrailSurrogate(u2) {
                let codePoint = ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00)) + 0x10000
                return UnicodeScalar(codePoint)
            }
        }
        return UnicodeScalar(u1)
    }

    static func scalarBefore(_ nsText: NSString, index: Int) -> UnicodeScalar? {
        guard index > 0 && index <= nsText.length else { return nil }
        let u2 = nsText.character(at: index - 1)
        if UTF16.isTrailSurrogate(u2), index - 2 >= 0 {
            let u1 = nsText.character(at: index - 2)
            if UTF16.isLeadSurrogate(u1) {
                let codePoint = ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00)) + 0x10000
                return UnicodeScalar(codePoint)
            }
        }
        return UnicodeScalar(u2)
    }

    private static func utf16LengthBefore(_ nsText: NSString, index: Int) -> Int {
        guard index >= 2 else { return 1 }
        let u2 = nsText.character(at: index - 1)
        let u1 = nsText.character(at: index - 2)
        return (UTF16.isLeadSurrogate(u1) && UTF16.isTrailSurrogate(u2)) ? 2 : 1
    }
}
