//
//  ReaderTTSControlSheet.swift
//  Aidoku
//

import AVFoundation
import SwiftUI

struct ReaderTTSControlSheet: View {
    let bookTitle: String
    let chapterTitle: String
    let chapterText: String
    let startOffset: Int
    let preferredLanguage: String?

    @ObservedObject private var speechManager = NovelSpeechManager.shared
    @Environment(\.dismiss) private var dismiss

    private var speedMultiplierText: String {
        let ratio = Double(speechManager.speechRate) / Double(AVSpeechUtteranceDefaultSpeechRate)
        return String(format: "%.2gx", ratio)
    }

    var body: some View {
        PlatformNavigationStack {
            List {
                Section {
                    VStack(spacing: 16) {
                        VStack(spacing: 4) {
                            Text(bookTitle)
                                .font(.headline)
                                .lineLimit(1)
                            Text(chapterTitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if speechManager.totalSentences > 0 {
                            ProgressView(
                                value: Double(speechManager.currentSentenceIndex + 1),
                                total: Double(max(1, speechManager.totalSentences))
                            )
                        }

                        HStack(spacing: 28) {
                            Button {
                                speechManager.previousSentence()
                            } label: {
                                Image(systemName: "backward.end.fill")
                                    .font(.title2)
                            }
                            .disabled(!speechManager.isSpeaking && !speechManager.isPaused)

                            Button {
                                if !speechManager.isSpeaking && !speechManager.isPaused {
                                    speechManager.startSpeaking(
                                        text: chapterText,
                                        startCharacterOffset: startOffset,
                                        bookTitle: bookTitle,
                                        chapterTitle: chapterTitle,
                                        preferredLanguage: preferredLanguage
                                    )
                                } else {
                                    speechManager.togglePlayPause()
                                }
                            } label: {
                                Image(
                                    systemName: (speechManager.isSpeaking && !speechManager.isPaused)
                                        ? "pause.circle.fill"
                                        : "play.circle.fill"
                                )
                                .font(.system(size: 52))
                            }

                            Button {
                                speechManager.nextSentence()
                            } label: {
                                Image(systemName: "forward.end.fill")
                                    .font(.title2)
                            }
                            .disabled(!speechManager.isSpeaking && !speechManager.isPaused)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)

                        if speechManager.isSpeaking || speechManager.isPaused {
                            Button(role: .destructive) {
                                speechManager.stop()
                            } label: {
                                Label(NSLocalizedString("TTS_STOP"), systemImage: "stop.fill")
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(NSLocalizedString("TTS_RATE"))
                            Spacer()
                            Text(speedMultiplierText)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: $speechManager.speechRate,
                            in: (AVSpeechUtteranceMinimumSpeechRate + 0.15)...(AVSpeechUtteranceMaximumSpeechRate - 0.15),
                            step: 0.02
                        )
                    }

                    Picker(NSLocalizedString("TTS_VOICE"), selection: $speechManager.selectedVoiceIdentifier) {
                        Text(NSLocalizedString("TTS_VOICE_AUTO")).tag("")
                        ForEach(speechManager.availableVoicesForCurrentLanguage(), id: \.identifier) { voice in
                            Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                        }
                    }

                    Picker(NSLocalizedString("TTS_SLEEP_TIMER"), selection: $speechManager.sleepTimerOption) {
                        ForEach(TTSSleepTimerOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }

                    Toggle(NSLocalizedString("TTS_AUTO_NEXT_CHAPTER"), isOn: $speechManager.autoNextChapter)
                }
            }
            .navigationTitle(NSLocalizedString("TTS_LISTEN"))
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
}
