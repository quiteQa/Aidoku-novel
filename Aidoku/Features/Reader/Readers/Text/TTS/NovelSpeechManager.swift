//
//  NovelSpeechManager.swift
//  Aidoku
//

import AVFoundation
import Combine
import MediaPlayer
import NaturalLanguage
import UIKit

enum TTSSleepTimerOption: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case minutes15 = 15
    case minutes30 = 30
    case minutes60 = 60
    case endOfChapter = -1

    var id: Int { rawValue }

    var title: String {
        switch self {
            case .off: NSLocalizedString("TTS_TIMER_OFF")
            case .minutes15: NSLocalizedString("TTS_TIMER_15M")
            case .minutes30: NSLocalizedString("TTS_TIMER_30M")
            case .minutes60: NSLocalizedString("TTS_TIMER_60M")
            case .endOfChapter: NSLocalizedString("TTS_TIMER_END_OF_CHAPTER")
        }
    }
}

struct TTSSentenceSegment: Sendable {
    let text: String
    let range: NSRange
}

@MainActor
final class NovelSpeechManager: NSObject, ObservableObject {
    static let shared = NovelSpeechManager()

    @Published private(set) var isSpeaking = false
    @Published private(set) var isPaused = false
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var totalSentences = 0
    @Published var speechRate: Float {
        didSet {
            UserDefaults.standard.set(speechRate, forKey: "Reader.ttsRate")
        }
    }
    @Published var selectedVoiceIdentifier: String {
        didSet {
            UserDefaults.standard.set(selectedVoiceIdentifier, forKey: "Reader.ttsVoiceId")
        }
    }
    @Published var autoNextChapter: Bool {
        didSet {
            UserDefaults.standard.set(autoNextChapter, forKey: "Reader.ttsAutoNextChapter")
        }
    }
    @Published var sleepTimerOption: TTSSleepTimerOption = .off {
        didSet {
            scheduleSleepTimer()
        }
    }

    var onHighlightRange: ((NSRange?) -> Void)?
    var onChapterFinished: (() -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var segments: [TTSSentenceSegment] = []
    private var detectedLanguageCode: String = "zh-CN"
    private var currentBookTitle: String = ""
    private var currentChapterTitle: String = ""
    private var sleepTimer: Timer?
    private var ignoreNextFinishCallback = false

    private override init() {
        let savedRate = UserDefaults.standard.object(forKey: "Reader.ttsRate") as? Float
        self.speechRate = savedRate ?? AVSpeechUtteranceDefaultSpeechRate
        self.selectedVoiceIdentifier = UserDefaults.standard.string(forKey: "Reader.ttsVoiceId") ?? ""
        if UserDefaults.standard.object(forKey: "Reader.ttsAutoNextChapter") != nil {
            self.autoNextChapter = UserDefaults.standard.bool(forKey: "Reader.ttsAutoNextChapter")
        } else {
            self.autoNextChapter = true
        }
        super.init()
        synthesizer.delegate = self
        configureRemoteCommands()
    }

    func startSpeaking(
        text: String,
        startCharacterOffset: Int = 0,
        bookTitle: String,
        chapterTitle: String,
        preferredLanguage: String? = nil
    ) {
        let cleanText = text.replacingOccurrences(of: "\u{FFFC}", with: " ")
        let parsedSegments = Self.tokenizeSentences(in: cleanText)
        guard !parsedSegments.isEmpty else { return }

        stopInternal(clearCallbacks: false)

        self.currentBookTitle = bookTitle
        self.currentChapterTitle = chapterTitle
        self.segments = parsedSegments
        self.totalSentences = parsedSegments.count
        self.detectedLanguageCode = Self.resolveBCP47Language(
            sample: String(cleanText.prefix(1500)),
            hint: preferredLanguage
        )

        let startIdx = parsedSegments.firstIndex(where: {
            $0.range.location + $0.range.length > startCharacterOffset
        }) ?? 0

        activateAudioSession()
        speakSentence(at: startIdx)
    }

    func togglePlayPause() {
        if isSpeaking && !isPaused {
            synthesizer.pauseSpeaking(at: .immediate)
            isPaused = true
            updateNowPlayingInfo()
        } else if isPaused {
            synthesizer.continueSpeaking()
            isPaused = false
            updateNowPlayingInfo()
        } else if !segments.isEmpty {
            activateAudioSession()
            speakSentence(at: min(currentSentenceIndex, segments.count - 1))
        }
    }

    func nextSentence() {
        guard !segments.isEmpty else { return }
        let next = min(segments.count - 1, currentSentenceIndex + 1)
        jumpToSentence(at: next)
    }

    func previousSentence() {
        guard !segments.isEmpty else { return }
        let prev = max(0, currentSentenceIndex - 1)
        jumpToSentence(at: prev)
    }

    func stop() {
        stopInternal(clearCallbacks: false)
    }

    func stopAndDetach() {
        stopInternal(clearCallbacks: true)
    }

    func availableVoicesForCurrentLanguage() -> [AVSpeechSynthesisVoice] {
        let prefix = String(detectedLanguageCode.prefix(2)).lowercased()
        let matching = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(prefix)
        }
        let pool = matching.isEmpty ? AVSpeechSynthesisVoice.speechVoices() : matching
        return pool.sorted { lhs, rhs in
            if lhs.quality != rhs.quality {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            return lhs.name < rhs.name
        }
    }

    // MARK: - Internal Playback

    private func jumpToSentence(at index: Int) {
        guard index >= 0 && index < segments.count else { return }
        ignoreNextFinishCallback = true
        synthesizer.stopSpeaking(at: .immediate)
        speakSentence(at: index)
    }

    private func speakSentence(at index: Int) {
        guard index >= 0 && index < segments.count else { return }
        currentSentenceIndex = index
        let segment = segments[index]

        let utterance = AVSpeechUtterance(string: segment.text)
        utterance.rate = min(max(speechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.voice = resolveVoice()
        utterance.postUtteranceDelay = 0.08

        isSpeaking = true
        isPaused = false
        onHighlightRange?(segment.range)
        updateNowPlayingInfo()

        synthesizer.speak(utterance)
    }

    private func resolveVoice() -> AVSpeechSynthesisVoice? {
        if !selectedVoiceIdentifier.isEmpty,
            let custom = AVSpeechSynthesisVoice(identifier: selectedVoiceIdentifier)
        {
            return custom
        }
        let matching = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(String(detectedLanguageCode.prefix(2)).lowercased()) }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
        return matching.first ?? AVSpeechSynthesisVoice(language: detectedLanguageCode)
    }

    private func stopInternal(clearCallbacks: Bool) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            ignoreNextFinishCallback = true
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        isPaused = false
        onHighlightRange?(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if clearCallbacks {
            onHighlightRange = nil
            onChapterFinished = nil
            segments = []
            totalSentences = 0
        }
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .allowAirPlay])
            try session.setActive(true)
        } catch {
            LogManager.logger.error("Failed to configure TTS AVAudioSession: \(error)")
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPaused == true || self?.isSpeaking == false {
                    self?.togglePlayPause()
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isSpeaking == true && self?.isPaused == false {
                    self?.togglePlayPause()
                }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePlayPause()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.nextSentence()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.previousSentence()
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentBookTitle,
            MPMediaItemPropertyArtist: currentChapterTitle,
            MPNowPlayingInfoPropertyPlaybackRate: (isSpeaking && !isPaused) ? 1 : 0
        ]
        if totalSentences > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(totalSentences)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentSentenceIndex)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func scheduleSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard sleepTimerOption.rawValue > 0 else { return }
        let seconds = TimeInterval(sleepTimerOption.rawValue * 60)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.stop()
                self?.sleepTimerOption = .off
            }
        }
    }

    // MARK: - Sentence Tokenization & Language Detection

    static func tokenizeSentences(in text: String) -> [TTSSentenceSegment] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text

        var result: [TTSSentenceSegment] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let slice = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                let nsRange = NSRange(range, in: text)
                result.append(TTSSentenceSegment(text: slice, range: nsRange))
            }
            return true
        }
        return result
    }

    static func resolveBCP47Language(sample: String, hint: String?) -> String {
        if let hint, !hint.isEmpty, hint != "multi" {
            let lower = hint.lowercased()
            if lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower == "zh-hant" {
                return "zh-TW"
            }
            if lower.hasPrefix("zh") {
                return "zh-CN"
            }
            if lower.hasPrefix("ja") {
                return "ja-JP"
            }
            if lower.hasPrefix("en") {
                return "en-US"
            }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        switch recognizer.dominantLanguage {
            case .japanese: return "ja-JP"
            case .traditionalChinese: return "zh-TW"
            case .simplifiedChinese: return "zh-CN"
            case .korean: return "ko-KR"
            case .english: return "en-US"
            default:
                if CJKTypographyRules.containsJapaneseKana(in: sample) {
                    return "ja-JP"
                }
                if CJKTypographyRules.containsCJK(in: sample) {
                    return "zh-CN"
                }
                return Locale.current.identifier
        }
    }
}

// MARK: - AVSpeechSynthesizerDelegate
extension NovelSpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.ignoreNextFinishCallback {
                self.ignoreNextFinishCallback = false
                return
            }
            let nextIndex = self.currentSentenceIndex + 1
            if nextIndex < self.segments.count {
                self.speakSentence(at: nextIndex)
            } else {
                self.isSpeaking = false
                self.isPaused = false
                self.onHighlightRange?(nil)
                if self.sleepTimerOption == .endOfChapter {
                    self.sleepTimerOption = .off
                    self.stop()
                } else if self.autoNextChapter {
                    self.onChapterFinished?()
                }
            }
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.ignoreNextFinishCallback {
                self.ignoreNextFinishCallback = false
            }
        }
    }
}
