//
//  CJKTextPaginatorTests.swift
//  Aidoku
//

import CoreGraphics
import Foundation
import Testing
@testable import Aidoku

@Suite struct CJKTextPaginatorTests {
    private let pageSize = CGSize(width: 340, height: 520)

    @Test("RubyTextProcessor extracts and strips Aozora and HTML ruby")
    func rubyExtraction() {
        let input = "彼は｜超電磁砲《レールガン》と<ruby>漢字<rt>かんじ</rt></ruby>を読んだ。"
        let result = RubyTextProcessor.extract(from: input)
        #expect(result.cleanText == "彼は超電磁砲と漢字を読んだ。")
        #expect(result.spans.count == 2)
        #expect(result.spans[0].ruby == "レールガン")
        #expect(result.spans[1].ruby == "かんじ")
    }

    @Test("Smart CJK indentation applies 2em for Chinese, 1em for Japanese narrative, and 0em for Japanese dialogue")
    func smartCJKIndentation() {
        let fontSize: CGFloat = 18
        let zhIndent = CJKTypographyRules.firstLineIndent(
            for: "少年推开木门走了进来。",
            mode: .autoCJK,
            fontSize: fontSize,
            isJapaneseDocument: false
        )
        #expect(zhIndent == 36)

        let jaNarrativeIndent = CJKTypographyRules.firstLineIndent(
            for: "少年は静かに扉を開けた。",
            mode: .autoCJK,
            fontSize: fontSize,
            isJapaneseDocument: true
        )
        #expect(jaNarrativeIndent == 18)

        let jaDialogueIndent = CJKTypographyRules.firstLineIndent(
            for: "「おはようございます」",
            mode: .autoCJK,
            fontSize: fontSize,
            isJapaneseDocument: true
        )
        #expect(jaDialogueIndent == 0)
    }

    @Test("Kinsoku Shori prevents Japanese small kana and closing punctuation at page start")
    func japaneseKinsokuBoundary() {
        let text = "これはテストの文章です。やったー！次のページ。" as NSString
        // Suppose proposed cut sits right before "。" (index 11)
        let safeEnd = CJKTypographyRules.enforceKinsokuAtPageBoundary(
            in: text,
            pageStart: 0,
            proposedEnd: 11
        )
        let nextScalar = CJKTypographyRules.scalarAt(text, index: safeEnd)
        #expect(nextScalar != "。")

        // Suppose proposed cut sits right before small tsu "っ" (index 13)
        let safeSmallKanaEnd = CJKTypographyRules.enforceKinsokuAtPageBoundary(
            in: text,
            pageStart: 0,
            proposedEnd: 13
        )
        let nextKana = CJKTypographyRules.scalarAt(text, index: safeSmallKanaEnd)
        #expect(nextKana != "っ")
    }

    @Test("Vertical (Tategaki) pagination produces contiguous pages for Japanese light novel text")
    func verticalJapanesePagination() {
        var config = PaginationConfig()
        config.writingMode = .vertical
        config.fontSize = 18
        config.showRubyFurigana = true
        config.tateChuYoko = true

        let paragraph = "「これが12年ぶりの再会か……」少年は｜超電磁砲《レールガン》の光を思い出しながら、静かな夜の街を見下ろした。\n\n"
        let markdown = String(repeating: paragraph, count: 40)

        let paginator = TextPaginator(config: config)
        let pages = paginator.paginate(markdown: markdown, pageSize: pageSize)

        #expect(pages.count > 1)
        for (index, page) in pages.enumerated() {
            #expect(page.id == index)
            #expect(page.range.length > 0)
            if index > 0 {
                let prev = pages[index - 1]
                #expect(page.range.location == prev.range.location + prev.range.length)
            }
        }
    }

    @Test("Horizontal Chinese pagination produces clean non-empty contiguous pages")
    func horizontalChinesePagination() {
        var config = PaginationConfig()
        config.writingMode = .horizontal
        config.firstLineIndentMode = .autoCJK
        config.textAlignment = .justified

        let paragraph = "　　夜色渐深，山顶的微风拂过松林，远处隐约传来钟声。他收起手中的长剑，缓缓望向天边的明月。\n\n"
        let markdown = String(repeating: paragraph, count: 50)

        let paginator = TextPaginator(config: config)
        let pages = paginator.paginate(markdown: markdown, pageSize: pageSize)

        #expect(pages.count > 1)
        for (index, page) in pages.enumerated() {
            #expect(page.range.length > 0)
            if index > 0 {
                let prev = pages[index - 1]
                #expect(page.range.location == prev.range.location + prev.range.length)
            }
        }
    }
}
