//
//  ReaderAIAssistantView.swift
//  Aidoku
//

import SwiftUI

#if canImport(Translation)
import Translation
#endif

struct ReaderAIAssistantView: View {
    let bookTitle: String
    let chapterTitle: String
    let chapterText: String
    let currentPageSnippet: String

    @StateObject private var manager = NovelAIAssistantManager()
    @State private var insights: NovelChapterNLInsights?
    @State private var questionInput = ""
    @State private var showSystemTranslation = false
    @Environment(\.dismiss) private var dismiss

    private var translationText: String {
        let candidate = currentPageSnippet.isEmpty ? String(chapterText.prefix(1200)) : currentPageSnippet
        return candidate.replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    var body: some View {
        PlatformNavigationStack {
            List {
                // Quick Actions (Apple Intelligence + Apple System Translation)
                Section {
                    HStack(spacing: 10) {
                        Button {
                            Task {
                                await manager.run(
                                    action: .summary,
                                    bookTitle: bookTitle,
                                    chapterTitle: chapterTitle,
                                    chapterText: chapterText
                                )
                            }
                        } label: {
                            Label(NSLocalizedString("AI_SUMMARY"), systemImage: "text.alignleft")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manager.isGenerating || !manager.isFoundationModelAvailable)

                        Button {
                            Task {
                                await manager.run(
                                    action: .characters,
                                    bookTitle: bookTitle,
                                    chapterTitle: chapterTitle,
                                    chapterText: chapterText
                                )
                            }
                        } label: {
                            Label(NSLocalizedString("AI_CHARACTERS"), systemImage: "person.2")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.isGenerating || !manager.isFoundationModelAvailable)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

                    #if canImport(Translation)
                    if #available(iOS 17.4, *) {
                        Button {
                            showSystemTranslation = true
                        } label: {
                            Label(NSLocalizedString("AI_TRANSLATE_CHAPTER"), systemImage: "translate")
                        }
                        .translationPresentation(isPresented: $showSystemTranslation, text: translationText)
                    }
                    #endif
                }

                // On-device Q&A input (iOS 26+ Apple Foundation Models)
                if manager.isFoundationModelAvailable {
                    Section {
                        HStack {
                            TextField(NSLocalizedString("AI_ASK_PLACEHOLDER"), text: $questionInput)
                                .submitLabel(.send)
                                .onSubmit {
                                    submitQuestion()
                                }
                            Button(NSLocalizedString("AI_SEND")) {
                                submitQuestion()
                            }
                            .disabled(manager.isGenerating || questionInput.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(NSLocalizedString("AI_UNAVAILABLE_TITLE"), systemImage: "apple.intelligence")
                                .font(.subheadline.weight(.semibold))
                            Text(NSLocalizedString("AI_UNAVAILABLE_INFO"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                // Live streaming output
                if manager.isGenerating || !manager.responseText.isEmpty || manager.errorMessage != nil {
                    Section(NSLocalizedString("AI_ASSISTANT")) {
                        if manager.isGenerating && manager.responseText.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(NSLocalizedString("AI_GENERATING"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !manager.responseText.isEmpty {
                            Text(manager.responseText)
                                .font(.body)
                                .textSelection(.enabled)
                                .padding(.vertical, 4)
                        }
                        if let errorMessage = manager.errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                // Always-available Apple NaturalLanguage chapter statistics & named entities
                if let insights {
                    Section(NSLocalizedString("AI_KEY_TERMS")) {
                        HStack {
                            Label(insights.languageName, systemImage: "globe")
                            Spacer()
                            Text("\(insights.characterCount) chars • ~\(insights.estimatedMinutes) min")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !insights.detectedNames.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(insights.detectedNames, id: \.self) { name in
                                        Text(name)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
            }
            .navigationTitle(NSLocalizedString("AI_ASSISTANT"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
            .task {
                if insights == nil {
                    let text = chapterText
                    insights = await Task.detached(priority: .userInitiated) {
                        NovelAIAssistantManager.analyzeLocally(text: text)
                    }.value
                }
            }
        }
    }

    private func submitQuestion() {
        let trimmed = questionInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        questionInput = ""
        Task {
            await manager.run(
                action: .question(trimmed),
                bookTitle: bookTitle,
                chapterTitle: chapterTitle,
                chapterText: chapterText
            )
        }
    }
}
