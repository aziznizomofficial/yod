import AVFoundation

/// The phone's sound settings. Changing them can take a moment, so that happens in order on a queue of its own and
/// never holds up the screen.
nonisolated enum Sound {
    enum Use { case study(inSilentMode: Bool), listening, recording }

    private static let queue = DispatchQueue(label: "sound", qos: .userInitiated)

    static func prepare(for use: Use) async {
        await withCheckedContinuation { done in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                switch use {
                case .study(true): try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                case .study(false): try? session.setCategory(.ambient, mode: .spokenAudio)
                case .listening: try? session.setCategory(.playback)
                case .recording: try? session.setCategory(.playAndRecord, options: [.defaultToSpeaker, .allowBluetoothHFP])
                }
                try? session.setActive(true)
                done.resume()
            }
        }
    }

    /// Let music from other apps come back to full volume.
    static func finish() {
        queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Starts to record into a file, or says why that is not possible.
    @MainActor static func record(to url: URL) async throws -> AVAudioRecorder {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw PlainError("Allow the microphone in Settings › Apps › Yod.")
        }
        await prepare(for: .recording)
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw PlainError("The microphone is busy. Is a call going on?") }
        return recorder
    }

    /// A player that starts without delay, or nil when the phone can't play the file.
    static func player(for url: URL) async -> AVAudioPlayer? {
        await withCheckedContinuation { done in
            queue.async {
                nonisolated(unsafe) let player = try? AVAudioPlayer(contentsOf: url)
                #if DEBUG
                if Demo.isOn { player?.volume = 0 } // the Mac that runs the walks may stand in a bedroom
                #endif
                player?.prepareToPlay()
                done.resume(returning: player)
            }
        }
    }
}

/// The voices installed on this phone. The first look takes a while, so it happens in the background.
@Observable
final class Voices {
    static let shared = Voices()
    private var all: [AVSpeechSynthesisVoice] = []
    /// The ones that the system itself picks for each language.
    private var usual: Set<String> = []
    @ObservationIgnored private var loading: Task<Void, Never>?

    private init() {
        Task {
            // Voices come and go in the Settings app.
            for await _ in NotificationCenter.default.notifications(named: AVSpeechSynthesizer.availableVoicesDidChangeNotification).map({ _ in }) {
                (all, usual) = await Self.installed()
            }
        }
    }

    /// Comes back when the list is complete.
    func load() async {
        if loading == nil { loading = Task { (all, usual) = await Self.installed() } }
        await loading?.value
    }

    @concurrent nonisolated private static func installed() async -> ([AVSpeechSynthesisVoice], Set<String>) {
        let all = AVSpeechSynthesisVoice.speechVoices()
        return (all, Set(Set(all.map(\.language)).compactMap { AVSpeechSynthesisVoice(language: $0)?.identifier }))
    }

    private static func speaks(_ voice: AVSpeechSynthesisVoice, _ language: String) -> Bool {
        voice.language == language || voice.language.hasPrefix("\(language.prefix { $0 != "-" })-")
    }

    /// The best one comes first. Bells, bubbles and the other joke voices are left out.
    func speaking(_ language: String) -> [AVSpeechSynthesisVoice] {
        let main = Locale.Language(identifier: language).maximalIdentifier, own = Locale.preferredLanguages
        func rank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int, Int, Int) {
            let region = own.contains(voice.language) ? 2 : Locale.Language(identifier: voice.language).maximalIdentifier == main ? 1 : 0
            return (voice.language == language ? 1 : 0, voice.quality.rawValue, usual.contains(voice.identifier) ? 1 : 0, region)
        }
        return all.filter { Self.speaks($0, language) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { rank($0) == rank($1) ? $0.name < $1.name : rank($0) > rank($1) }
    }

    func best(for language: String, preferred: [String] = []) -> AVSpeechSynthesisVoice? {
        for name in preferred {
            let plain = name.replacing("Apple_", with: "").replacing("_", with: " ")
            if let match = all.first(where: { Self.speaks($0, language) && $0.name.localizedCaseInsensitiveContains(plain) }) { return match }
        }
        return speaking(language).first
    }
}
