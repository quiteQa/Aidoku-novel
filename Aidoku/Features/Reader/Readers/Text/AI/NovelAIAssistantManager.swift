//
//  NovelAIAssistantManager.swift
//  Aidoku
//

import Foundation
import NaturalLanguage

#if canImport(FoundationModels)
import FoundationModels
#endif

struct NovelChapterNLInsights: Sendable {
    let languageName: String
    let characterCount: Int
    let estimatedMinutes: Int
    let detectedNames: [String]
}

@MainActor
final class NovelAIAssistantManager: ObservableObject {
    enum ActionKind {
        case summary
        case characters
        case question(String)
    }

    @Published var isGenerating = false
    @Published var responseText = ""
    @Published var errorMessage: String?

    var isFoundationModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
        }
        #endif
        return false
    }

    /// Always-available Apple NaturalLanguage analysis (works on every iOS device offline).
    nonisolated static func analyzeLocally(text: String) -> NovelChapterNLInsights {
        let clean = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let charCount = clean.count

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(clean.prefix(2000)))
        let langCode = recognizer.dominantLanguage?.rawValue ?? "en"
        let languageName = Locale.current.localizedString(forLanguageCode: langCode) ?? langCode

        let isCJK = langCode.hasPrefix("zh") || langCode.hasPrefix("ja") || langCode.hasPrefix("ko")
        let charsPerMinute = isCJK ? 450 : 1200
        let minutes = max(1, Int(ceil(Double(charCount) / Double(charsPerMinute))))

        // Extract named entities (persons, places, organizations) via Apple NLTagger
        let sample = String(clean.prefix(6000))
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = sample
        var counts: [String: Int] = [:]
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        tagger.enumerateTags(
            in: sample.startIndex..<sample.endIndex,
            unit: .word,
            scheme: .nameType,
            options: options
        ) { tag, tokenRange in
            if let tag, tag == .personalName || tag == .placeName || tag == .organizationName {
                let token = String(sample[tokenRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if token.count >= 2 && token.count <= 20 {
                    counts[token, default: 0] += 1
                }
            }
            return true
        }
        let topNames = counts
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map(\.key)

        return NovelChapterNLInsights(
            languageName: languageName,
            characterCount: charCount,
            estimatedMinutes: minutes,
            detectedNames: topNames
        )
    }

    func run(action: ActionKind, bookTitle: String, chapterTitle: String, chapterText: String) async {
        errorMessage = nil
        responseText = ""

        let excerpt = String(
            chapterText
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .prefix(6000)
        )
        guard !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                errorMessage = NSLocalizedString("AI_UNAVAILABLE_INFO")
                return
            }

            isGenerating = true
            defer { isGenerating = false }

            let localeName = Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? "Chinese"
            let instructions = """
            You are a helpful literary reading assistant inside an ebook reader.
            Answer strictly based on the provided chapter excerpt without inventing plot points.
            Respond concisely in \(localeName).
            """

            let prompt: String
            switch action {
                case .summary:
                    prompt = """
                    Book: \(bookTitle)
                    Chapter: \(chapterTitle)

                    Summarize the key events of this chapter in 3-5 clear bullet points:

                    \(excerpt)
                    """
                case .characters:
                    prompt = """
                    Book: \(bookTitle)
                    Chapter: \(chapterTitle)

                    List the main characters and important terms appearing in this chapter with brief one-line explanations:

                    \(excerpt)
                    """
                case .question(let userQuestion):
                    prompt = """
                    Book: \(bookTitle)
                    Chapter: \(chapterTitle)

                    Excerpt:
                    \(excerpt)

                    Reader's question: \(userQuestion)
                    """
            }

            do {
                let session = LanguageModelSession(instructions: instructions)
                let stream = session.streamResponse(to: prompt)
                for try await partial in stream {
                    responseText = partial.content
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        #endif

        errorMessage = NSLocalizedString("AI_UNAVAILABLE_INFO")
    }
}
