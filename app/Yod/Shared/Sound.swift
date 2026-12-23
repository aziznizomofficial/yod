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

    /// A player that starts without delay, or nil when the phone can't play the file.
    static func player(for url: URL) async -> AVAudioPlayer? {
        await withCheckedContinuation { done in
            queue.async {
                nonisolated(unsafe) let player = try? AVAudioPlayer(contentsOf: url)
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
    private(set) var all: [AVSpeechSynthesisVoice] = []
    @ObservationIgnored private var loading: Task<Void, Never>?

    private init() {
        Task {
            // Voices come and go in the Settings app.
            for await _ in NotificationCenter.default.notifications(named: AVSpeechSynthesizer.availableVoicesDidChangeNotification).map({ _ in }) {
                all = await Self.installed()
            }
        }
    }

    /// Comes back when the list is complete.
    func load() async {
        if loading == nil { loading = Task { all = await Self.installed() } }
        await loading?.value
    }

    @concurrent nonisolated private static func installed() async -> [AVSpeechSynthesisVoice] { AVSpeechSynthesisVoice.speechVoices() }

    func speaking(_ language: String) -> [AVSpeechSynthesisVoice] {
        let code = language.prefix { $0 != "-" }
        return all.filter { $0.language == language || $0.language.hasPrefix("\(code)-") }
    }

    func best(for language: String, preferred: [String] = []) -> AVSpeechSynthesisVoice? {
        for name in preferred {
            let plain = name.replacing("Apple_", with: "").replacing("_", with: " ")
            if let match = all.first(where: { $0.name.localizedCaseInsensitiveContains(plain) }) { return match }
        }
        return speaking(language).max { ($0.quality.rawValue, $0.language == language ? 1 : 0) < ($1.quality.rawValue, $1.language == language ? 1 : 0) }
    }
}
