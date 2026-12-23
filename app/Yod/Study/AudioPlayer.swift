import AVFoundation
import AVKit
import NaturalLanguage
import YodCore

/// Plays what a card asks for, one item after another: recorded files, or the phone's own voice.
@Observable
final class AudioPlayer: NSObject {
    /// A sound and the play button it belongs to.
    struct Track: Equatable {
        var sound: CardSound
        var side: CardPage.Side
        var index: Int
    }

    private(set) var isPlaying = false
    @ObservationIgnored var onTrack: (Track?) -> Void = { _ in }

    @ObservationIgnored private let media: URL
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private var queue: [Track] = []
    /// Whatever has to be ready before the next sound can start.
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private lazy var voice: AVSpeechSynthesizer = {
        let voice = AVSpeechSynthesizer()
        voice.delegate = self
        return voice
    }()
    /// What is being spoken. Reports about anything older come too late and are ignored.
    @ObservationIgnored private var spoken: ObjectIdentifier?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    private(set) var isRecording = false
    private(set) var hasRecording = false

    init(media: URL, settings: Settings) {
        self.media = media
        self.settings = settings
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(soundWasTaken), name: AVAudioSession.interruptionNotification, object: nil)
    }

    /// A call or an alarm ends a sound without a word, and a card may be waiting for its end.
    @objc nonisolated private func soundWasTaken(_ note: Notification) {
        guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor in self.stop() }
    }

    func play(_ tracks: [Track]) {
        stop()
        guard !tracks.isEmpty else { return }
        queue = tracks
        begin { $0.next() }
    }

    /// Get the phone ready, then go on, unless something else was asked for in the meantime.
    private func begin(_ start: @escaping (AudioPlayer) -> Void) {
        isPlaying = true
        starting = Task {
            await Sound.prepare(for: .study(inSilentMode: settings.playInSilentMode))
            if !Task.isCancelled { start(self) }
        }
    }

    func stop() {
        starting?.cancel()
        queue = []
        player?.stop()
        player = nil
        if spoken != nil { voice.stopSpeaking(at: .immediate) }
        spoken = nil
        if isPlaying { onTrack(nil) }
        isPlaying = false
    }

    func end() {
        stop()
        endRecording()
        Sound.finish()
    }

    private func next() {
        guard !queue.isEmpty else {
            isPlaying = false
            onTrack(nil)
            return
        }
        let track = queue.removeFirst()
        isPlaying = true
        onTrack(track)
        switch track.sound {
        case .file(let name):
            let url = media.appending(path: name)
            if ["mp4", "mov", "m4v", "mpg", "mpeg", "webm", "avi", "mkv"].contains(url.pathExtension.lowercased()) {
                showVideo(url)
            } else {
                starting = Task {
                    if await !playFile(url), !Task.isCancelled { next() }
                }
            }
        case .speech(let text, let language, let voices, let speed):
            speak(text, language: language, voices: voices, speed: speed)
        }
    }

    private func playFile(_ url: URL) async -> Bool {
        let new = await Sound.player(for: url)
        guard !Task.isCancelled else { return false }
        player = new
        new?.delegate = self
        guard new?.play() == true else { return false }
        #if DEBUG
        Demo.heard()
        #endif
        return true
    }

    private func showVideo(_ url: URL) {
        let screen = AVPlayerViewController()
        screen.player = AVPlayer(url: url)
        Browser.topController?.present(screen, animated: true) { screen.player?.play() }
        isPlaying = false
        queue = []
    }

    // MARK: Speech

    /// Read text aloud. A card often mixes languages, so every line gets a voice of its own.
    func read(_ text: String) {
        guard !text.isEmpty else { return stop() }
        play(text.split(separator: "\n").map(String.init).map { line in
            Track(sound: .speech(text: line, language: Self.language(of: line), voices: [], speed: 1), side: .question, index: -1)
        })
    }

    static func language(of text: String) -> String {
        // Short vocabulary is hard to guess; the script settles it for Arabic.
        if text.unicodeScalars.contains(where: { (0x0620...0x06FF).contains($0.value) }) {
            let persian = text.unicodeScalars.contains { [0x067E, 0x0686, 0x0698, 0x06AF].contains($0.value) }
            return persian ? "fa-IR" : "ar-SA"
        }
        // A single word fits many languages. Those this phone is used in are the likeliest.
        let recognizer = NLLanguageRecognizer()
        let own = Locale.preferredLanguages.map { NLLanguage(String($0.prefix { $0 != "-" })) }
        recognizer.languageHints = Dictionary(own.map { ($0, 0.5) }) { first, _ in first }
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue ?? AVSpeechSynthesisVoice.currentLanguageCode()
    }

    /// English names of the languages this word may be from, likeliest first.
    static func likelyLanguages(of word: String) -> [String] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(word)
        let codes = [language(of: word)] + recognizer.languageHypotheses(withMaximum: 4).sorted { $0.value > $1.value }.map(\.key.rawValue)
        return codes.compactMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) }
    }

    static func canRead(_ text: String) -> Bool {
        text.split(separator: "\n").contains { Voices.shared.best(for: language(of: String($0))) != nil }
    }

    private func speak(_ text: String, language: String, voices: [String], speed: Float) {
        starting = Task {
            await Voices.shared.load()
            guard !Task.isCancelled else { return }
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = Voices.shared.best(for: language.replacing("_", with: "-"), preferred: voices)
            utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                                 AVSpeechUtteranceDefaultSpeechRate * Float(settings.speechRate) * (speed > 0 ? speed : 1))
            spoken = ObjectIdentifier(utterance)
            voice.speak(utterance)
        }
    }

    // MARK: Your own voice

    private var recording: URL { URL.temporaryDirectory.appending(path: "voice.m4a") }

    func startRecording() async {
        guard await AVAudioApplication.requestRecordPermission() else { return }
        stop()
        await Sound.prepare(for: .recording)
        recorder = try? AVAudioRecorder(url: recording, settings: Self.recordingFormat)
        isRecording = recorder?.record() ?? false
    }

    func stopRecording() {
        guard isRecording else { return }
        endRecording()
        playRecording()
    }

    private func endRecording() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        isRecording = false
        hasRecording = true
    }

    func playRecording() {
        stop()
        begin { player in
            player.starting = Task { player.isPlaying = await player.playFile(player.recording) }
        }
    }

    func forgetRecording() { hasRecording = false }

    static let recordingFormat: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]
}

extension AudioPlayer: AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in if self.player.map(ObjectIdentifier.init) == id { self.next() } }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in if self.spoken == id { self.next() } }
    }
}
