//
//  ReaderTextSearchView.swift
//  Aidoku
//

import SwiftUI

struct ReaderTextSearchMatch: Identifiable, Hashable {
    let id: Int
    let offset: Int
    let length: Int
    let prefixSnippet: String
    let matchedText: String
    let suffixSnippet: String
}

struct ReaderTextSearchView: View {
    let chapterTitle: String
    let chapterText: String
    let onSelectMatch: (Int, Int) -> Void

    @State private var query = ""
    @State private var matches: [ReaderTextSearchMatch] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlatformNavigationStack {
            Group {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    UnavailableView(
                        NSLocalizedString("TEXT_SEARCH"),
                        systemImage: "magnifyingglass",
                        description: Text(chapterTitle)
                    )
                } else if matches.isEmpty {
                    UnavailableView(
                        NSLocalizedString("NO_SEARCH_RESULTS"),
                        systemImage: "doc.text.magnifyingglass",
                        description: Text(query)
                    )
                } else {
                    List(matches) { match in
                        Button {
                            dismiss()
                            onSelectMatch(match.offset, match.length)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(highlightedSnippet(for: match))
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(NSLocalizedString("TEXT_SEARCH_PLACEHOLDER"))
            )
            .onChange(of: query) { newValue in
                performSearch(for: newValue)
            }
            .navigationTitle(NSLocalizedString("TEXT_SEARCH"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton {
                        dismiss()
                    }
                }
            }
        }
    }

    private func performSearch(for rawQuery: String) {
        let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, !chapterText.isEmpty else {
            matches = []
            return
        }

        let nsText = chapterText as NSString
        let totalLen = nsText.length
        var results: [ReaderTextSearchMatch] = []
        var searchLocation = 0
        var counter = 0

        while searchLocation < totalLen && results.count < 200 {
            let searchRange = NSRange(location: searchLocation, length: totalLen - searchLocation)
            let found = nsText.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
            guard found.location != NSNotFound else { break }

            let contextRadius = 32
            let prefixStart = max(0, found.location - contextRadius)
            let prefixLen = found.location - prefixStart
            let suffixStart = found.location + found.length
            let suffixLen = min(contextRadius, totalLen - suffixStart)

            let rawPrefix = nsText.substring(with: NSRange(location: prefixStart, length: prefixLen))
                .replacingOccurrences(of: "\n", with: " ")
            let matched = nsText.substring(with: found)
            let rawSuffix = nsText.substring(with: NSRange(location: suffixStart, length: suffixLen))
                .replacingOccurrences(of: "\n", with: " ")

            results.append(ReaderTextSearchMatch(
                id: counter,
                offset: found.location,
                length: found.length,
                prefixSnippet: (prefixStart > 0 ? "…" : "") + rawPrefix,
                matchedText: matched,
                suffixSnippet: rawSuffix + (suffixStart + suffixLen < totalLen ? "…" : "")
            ))
            counter += 1
            searchLocation = found.location + max(1, found.length)
        }

        matches = results
    }

    private func highlightedSnippet(for match: ReaderTextSearchMatch) -> AttributedString {
        var result = AttributedString(match.prefixSnippet)
        var highlight = AttributedString(match.matchedText)
        highlight.foregroundColor = .accentColor
        highlight.font = .subheadline.bold()
        result.append(highlight)
        result.append(AttributedString(match.suffixSnippet))
        return result
    }
}
