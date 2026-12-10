//
//  NovelParserTests.swift
//  Aidoku
//

import CoreFoundation
import Foundation
import Testing
@testable import Aidoku

@Suite struct NovelParserTests {
    @Test("TXT parser splits Chinese chapters and extracts metadata")
    func txtChineseChapterSplit() {
        let sample = """
        作者：测试作者
        简介：
        这是一个用于测试中文自动分章的故事简介。

        第一章 初入江湖
        那一天，风雪交加，少年踏上了旅途。

        第二章 剑气纵横
        山谷之间传来清脆的剑鸣声。
        """

        let book = TxtBookParser.parse(text: sample, fallbackTitle: "江湖行")
        #expect(book != nil)
        #expect(book?.authors == ["测试作者"])
        #expect(book?.chapters.count == 2)
        #expect(book?.chapters[0].title.contains("第一章") == true)
        #expect(book?.chapters[1].title.contains("第二章") == true)
    }

    @Test("TXT parser splits Japanese light novel chapters and normalizes Aozora ruby")
    func txtJapaneseAozoraSplit() {
        let sample = """
        プロローグ
        彼は｜超電磁砲《レールガン》を放った。漢字《かんじ》のテスト。

        第1話 学園都市の朝
        「おはようございます」と彼女は言った。
        """

        let book = TxtBookParser.parse(text: sample, fallbackTitle: "テスト小説")
        #expect(book != nil)
        #expect(book?.chapters.count == 2)
        #expect(book?.chapters[0].title == "プロローグ")
        #expect(book?.chapters[0].markdown.contains("｜超電磁砲《レールガン》") == true)
        #expect(book?.chapters[0].markdown.contains("｜漢字《かんじ》") == true)
    }

    @Test("TXT decoder detects GB18030 Chinese encoding")
    func txtGB18030Decoding() {
        let original = "第一章 测试中文编码\n\n这是一段使用 GB18030 编码保存的小说正文。"
        let cfEnc = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let data = original.data(using: String.Encoding(rawValue: cfEnc))!
        let decoded = TxtBookParser.decodeText(from: data)
        #expect(decoded == original)
    }

    @Test("HTMLToNovelMarkdown preserves Japanese ruby and images")
    func htmlToNovelMarkdownConversion() {
        let html = """
        <html><body>
            <h1>第一章</h1>
            <p>彼女は<ruby>超電磁砲<rp>(</rp><rt>レールガン</rt><rp>)</rp></ruby>を使った。</p>
            <img src="images/illust01.jpg" alt="scene"/>
        </body></html>
        """
        let md = HTMLToNovelMarkdown.convert(html: html) { src in
            "file:///tmp/\(src)"
        }
        #expect(md.contains("# 第一章"))
        #expect(md.contains("｜超電磁砲《レールガン》"))
        #expect(md.contains("![scene](file:///tmp/images/illust01.jpg)"))
    }

    @Test("OPDS 1.x Atom XML feed parses entries, covers, and acquisitions")
    func opdsAtomFeedParsing() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
            <title>My Calibre Library</title>
            <link rel="search" type="application/opensearchdescription+xml" href="/opds/search.xml"/>
            <link rel="next" href="/opds/new?page=2"/>
            <entry>
                <id>urn:uuid:book-1</id>
                <title>Test Light Novel</title>
                <author><name>Jane Doe</name></author>
                <summary>A wonderful story.</summary>
                <link rel="http://opds-spec.org/image" type="image/jpeg" href="/covers/1.jpg"/>
                <link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="/download/1.epub"/>
            </entry>
        </feed>
        """
        let baseURL = URL(string: "https://books.example.com/opds/")!
        let feed = OPDSParser.parseFeed(data: Data(xml.utf8), baseURL: baseURL)
        #expect(feed != nil)
        #expect(feed?.title == "My Calibre Library")
        #expect(feed?.nextURL?.absoluteString == "https://books.example.com/opds/new?page=2")
        #expect(feed?.entries.count == 1)
        #expect(feed?.entries.first?.title == "Test Light Novel")
        #expect(feed?.entries.first?.authors == ["Jane Doe"])
        #expect(feed?.entries.first?.acquisitions.first?.mediaType == "application/epub+zip")
    }

    @Test("MediaContentType infers novels from tags and extensions")
    func mediaContentTypeInference() {
        #expect(MediaContentType.infer(sourceKey: "local", mangaKey: "book.epub") == .novel)
        #expect(MediaContentType.infer(sourceKey: "ext.demo", tags: ["Fantasy", "Light Novel"]) == .novel)
        #expect(MediaContentType.infer(sourceKey: "ext.demo", tags: ["Action", "Shonen"]) == .manga)
        #expect(MediaContentType.inferSourceType(sourceId: "opds.calibre", name: "Calibre") == .mixed)
    }
}
