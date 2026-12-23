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
    @ObservationIgnored var onFinish: () -> Void = {}

    @ObservationIgnored private let media: URL
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private var queue: [Track] = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let voice = AVSpeechSynthesizer()
    /// What is being spoken. Reports about anything older come too late and are ignored.
    @ObservationIgnored private var spoken: ObjectIdentifier?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    private(set) var isRecording = false
    private(set) var hasRecording = false

    init(media: URL, settings: Settings) {
        self.media = media
        self.settings = settings
        super.init()
        voice.delegate = self
    }

    func play(_ tracks: [Track]) {
        stop()
        guard !tracks.isEmpty else { return onFinish() }
        queue = tracks
        activate()
        next()
    }

    func stop() {
        queue = []
        player?.stop()
        player = nil
        spoken = nil
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
        if isPlaying { onTrack(nil) }
        isPlaying = false
    }

    /// Let music from other apps come back to full volume.
    func end() {
        stop()
        stopRecording()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(settings.playInSilentMode ? .playback : .ambient, mode: .spokenAudio,
                                 options: settings.playInSilentMode ? [.duckOthers] : [])
        try? session.setActive(true)
    }

    private func next() {
        guard !queue.isEmpty else {
            isPlaying = false
            onTrack(nil)
            onFinish()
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
            } else if let player = try? AVAudioPlayer(contentsOf: url) {
                self.player = player
                player.delegate = self
                if !player.play() { next() }
            } else {
                next()
            }
        case .speech(let text, let language, let voices, let speed):
            speak(text, language: language, voices: voices, speed: speed)
        }
    }

    private func showVideo(_ url: URL) {
        let screen = AVPlayerViewController()
        screen.player = AVPlayer(url: url)
        Browser.topController?.present(screen, animated: true) { screen.player?.play() }
        isPlaying = false
        queue = []
    }

    // MARK: Speech

    /// Read text in whatever language it is written in.
    func read(_ text: String) {
        guard !text.isEmpty else { return }
        stop()
        activate()
        isPlaying = true
        speak(text, language: Self.language(of: text), voices: [], speed: 1)
    }

    static func language(of text: String) -> String {
        // Short vocabulary is hard to guess; the script settles it for Arabic.
        if text.unicodeScalars.contains(where: { (0x0620...0x06FF).contains($0.value) }) {
            let persian = text.unicodeScalars.contains { [0x067E, 0x0686, 0x0698, 0x06AF].contains($0.value) }
            return persian ? "fa-IR" : "ar-SA"
        }
        return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? AVSpeechSynthesisVoice.currentLanguageCode()
    }

    static func canRead(_ text: String) -> Bool { !text.isEmpty && bestVoice(language(of: text)) != nil }

    private func speak(_ text: String, language: String, voices: [String], speed: Float) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(language.replacing("_", with: "-"), preferred: voices)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             AVSpeechUtteranceDefaultSpeechRate * Float(settings.speechRate) * (speed > 0 ? speed : 1))
        spoken = ObjectIdentifier(utterance)
        voice.speak(utterance)
    }

    private static func bestVoice(_ language: String, preferred: [String] = []) -> AVSpeechSynthesisVoice? {
        let all = AVSpeechSynthesisVoice.speechVoices()
        for name in preferred {
            let plain = name.replacing("Apple_", with: "").replacing("_", with: " ")
            if let match = all.first(where: { $0.name.localizedCaseInsensitiveContains(plain) }) { return match }
        }
        let code = language.prefix { $0 != "-" }
        return all.filter { $0.language == language || $0.language.hasPrefix("\(code)-") }
            .max { ($0.quality.rawValue, $0.language == language ? 1 : 0) < ($1.quality.rawValue, $1.language == language ? 1 : 0) }
    }

    // MARK: Your own voice

    private var recording: URL { URL.temporaryDirectory.appending(path: "voice.m4a") }

    func startRecording() async {
        guard await AVAudioApplication.requestRecordPermission() else { return }
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try? session.setActive(true)
        recorder = try? AVAudioRecorder(url: recording, settings: Self.recordingFormat)
        isRecording = recorder?.record() ?? false
    }

    func stopRecording() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        isRecording = false
        hasRecording = true
        playRecording()
    }

    func playRecording() {
        stop()
        activate()
        guard let player = try? AVAudioPlayer(contentsOf: recording) else { return }
        self.player = player
        player.delegate = self
        isPlaying = player.play()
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
