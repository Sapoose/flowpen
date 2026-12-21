import SwiftUI
import AVFoundation
import Speech

// MARK: - Text to speech

/// Reads answers aloud in the answer language.
@MainActor
final class AISpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isSpeaking = false
    private let synth = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(markdown: String, language: String) {
        stop()
        let text = Self.plainText(markdown)
        guard !text.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language == "tr" ? "tr-TR" : "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        current = u
        synth.speak(u)
        isSpeaking = true
    }

    func stop() {
        let wasActive = isSpeaking || synth.isSpeaking
        current = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        isSpeaking = false
        if wasActive { deactivateSession() }
    }

    private func finished(_ u: AVSpeechUtterance) {
        // Ignore late callbacks for an utterance we already replaced or stopped.
        guard isSpeaking, u === current else { return }
        current = nil
        isSpeaking = false
        deactivateSession()
    }

    /// Lets other audio (music, podcasts) resume after we're done.
    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }

    /// Strips Markdown, graph blocks and LaTeX markup to something a voice can read.
    static func plainText(_ md: String) -> String {
        var s = md
        let rules: [(String, String)] = [
            ("```graph[\\s\\S]*?```", ""),
            ("```check[\\s\\S]*?```", ""),
            ("```[\\s\\S]*?```", ""),
            ("\\\\frac\\{([^{}]*)\\}\\{([^{}]*)\\}", "$1 / $2"),
            ("\\\\sqrt\\{([^{}]*)\\}", "√ $1"),
            ("\\\\(cdot|times)", " × "),
            ("\\\\(left|right|quad|qquad|,|;|!)", " "),
            ("\\\\text\\{([^{}]*)\\}", "$1"),
            ("\\\\([a-zA-Z]+)", "$1"),
            ("[{}$]", ""),
            ("(?m)^#{1,6}\\s*", ""),
            ("\\*\\*|__|\\*|`", ""),
            ("(?m)^\\s*[-•]\\s+", ""),
            ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1")
        ]
        for (pattern, repl) in rules {
            s = s.replacingOccurrences(of: pattern, with: repl, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Dictation

/// On-device speech-to-text for the "Ask…" and follow-up fields.
@MainActor
final class AIDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var transcript = ""
    /// 0…1 input level for the live waveform.
    @Published private(set) var level: CGFloat = 0
    @Published private(set) var unavailable = false

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var onUpdate: ((String) -> Void)?

    func toggle(onUpdate: @escaping (String) -> Void) {
        if isRecording { stop() } else { start(onUpdate: onUpdate) }
    }

    func start(onUpdate: @escaping (String) -> Void) {
        self.onUpdate = onUpdate
        Self.requestPermissions { [weak self] ok in
            guard let self else { return }
            if ok { self.begin() } else { self.unavailable = true }
        }
    }

    private func begin() {
        let locale = Locale(identifier: AIL.answerLanguage == "tr" ? "tr-TR" : "en-US")
        guard let rec = SFSpeechRecognizer(locale: locale), rec.isAvailable else { unavailable = true; return }
        recognizer = rec
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        if #available(iOS 16.0, *) { req.addsPunctuation = true }
        request = req

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { unavailable = true; return }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format,
                             block: Self.tapBlock(request: req) { [weak self] lvl in self?.level = lvl })
            engine.prepare()
            try engine.start()
        } catch {
            unavailable = true
            cleanup()
            return
        }

        transcript = ""
        isRecording = true
        task = rec.recognitionTask(with: req, resultHandler: Self.resultHandler { [weak self] text, finished in
            guard let self else { return }
            if let text {
                self.transcript = text
                self.onUpdate?(text)
            }
            if finished { self.stop() }
        })
    }

    func stop() {
        guard isRecording || task != nil else { return }
        request?.endAudio()
        task?.finish()
        cleanup()
    }

    private func cleanup() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        task = nil
        request = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // Callbacks below run on arbitrary queues (audio thread, Speech queue), so they are built
    // in nonisolated contexts and hop to the main actor explicitly.

    nonisolated private static func requestPermissions(_ done: @escaping @MainActor (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else { Task { @MainActor in done(false) }; return }
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in done(granted) }
            }
        }
    }

    nonisolated private static func tapBlock(request: SFSpeechAudioBufferRecognitionRequest,
                                             level: @escaping @MainActor (CGFloat) -> Void) -> AVAudioNodeTapBlock {
        var last = Date.distantPast
        return { buffer, _ in
            request.append(buffer)
            let now = Date()
            guard now.timeIntervalSince(last) > 0.06 else { return }
            last = now
            let lvl = rms(buffer)
            Task { @MainActor in level(lvl) }
        }
    }

    nonisolated private static func resultHandler(_ handle: @escaping @MainActor (String?, Bool) -> Void)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        return { result, error in
            let text = result?.bestTranscription.formattedString
            let finished = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in handle(text, finished) }
        }
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(max(1, n / 4)))
        return CGFloat(min(1, rms * 12))
    }
}

/// Mic button with a red pulsing dot + tiny live waveform while recording.
struct AIMicButton: View {
    @ObservedObject var dictation: AIDictation
    var identifier: String = "aiMicButton"
    /// Asks for the AI permission before listening.
    var gate: @MainActor (@escaping @MainActor () -> Void) -> Void = { $0() }
    var onText: (String) -> Void

    var body: some View {
        Button {
            if dictation.isRecording { dictation.stop() } else { gate { dictation.start(onUpdate: onText) } }
        } label: {
            ZStack {
                if dictation.isRecording {
                    HStack(spacing: 2) {
                        Circle().fill(Theme.Colors.danger).frame(width: 6, height: 6)
                            .opacity(0.6 + 0.4 * Double(dictation.level))
                        ForEach(0..<4, id: \.self) { i in
                            Capsule().fill(Theme.Colors.danger)
                                .frame(width: 2, height: 4 + 12 * dictation.level * [0.6, 1, 0.8, 0.5][i])
                        }
                    }
                    .animation(.easeOut(duration: 0.1), value: dictation.level)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dictation.isRecording ? AIL.a("Stop dictation") : AIL.a("Dictate"))
        .accessibilityIdentifier(identifier)
    }
}
