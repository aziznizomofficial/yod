import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Turns photos, recordings and speech into files that every Anki app can show or play.
nonisolated enum MediaMaker {
    struct File: Sendable {
        var name: String
        var data: Data
        var isImage: Bool
    }

    static let unreadable = PlainError("This picture could not be read.")

    static func stamp(_ prefix: String, _ ext: String) -> String {
        "\(prefix)-\(Int(Date.now.timeIntervalSince1970 * 1000)).\(ext)"
    }

    /// Photos shrink to a sensible size and become JPEG, because HEIC does not open everywhere.
    /// Drawings, GIFs and small web pictures stay exactly as they are.
    static func image(_ data: Data, type: UTType? = nil, longestSide: CGFloat = 1600) -> File? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let kind = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else {
            // The system does not read SVG, but a card shows it.
            return type == .svg ? File(name: stamp("picture", "svg"), data: data, isImage: true) : nil
        }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let side = max(info?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0, info?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0)
        let isPortable = [.jpeg, .png, .gif, .webP].contains(kind)
        if isPortable, kind == .gif || (side <= longestSide && data.count < 1_500_000), let ext = kind.preferredFilenameExtension {
            return File(name: stamp("picture", ext == "jpeg" ? "jpg" : ext), data: data, isImage: true)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let keepsAlpha = kind == .png && ![.none, .noneSkipLast, .noneSkipFirst].contains(small.alphaInfo)
        let image = UIImage(cgImage: small)
        guard let out = keepsAlpha ? image.pngData() : image.jpegData(compressionQuality: 0.82) else { return nil }
        return File(name: stamp("picture", keepsAlpha ? "png" : "jpg"), data: out, isImage: true)
    }

    /// Speak text into a file with the best voice on this phone, so the card talks on every device.
    static func speech(_ text: String, voice: AVSpeechSynthesisVoice, rate: Float) async throws -> File {
        let url = URL.temporaryDirectory.appending(path: stamp("speech", "m4a"))
        defer { try? FileManager.default.removeItem(at: url) }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * rate
        let writer = SpeechWriter(url: url)
        try await writer.write(utterance)
        return File(name: stamp("speech", "m4a"), data: try Data(contentsOf: url), isImage: false)
    }
}

/// Collects the synthesiser's buffers into an AAC file.
nonisolated private final class SpeechWriter: @unchecked Sendable {
    private let voice = AVSpeechSynthesizer()
    private let url: URL
    private var file: AVAudioFile?
    private var isDone = false

    init(url: URL) { self.url = url }

    func write(_ utterance: AVSpeechUtterance) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            voice.write(utterance) { [self] buffer in
                guard !isDone, let pcm = buffer as? AVAudioPCMBuffer else { return }
                do {
                    if pcm.frameLength == 0 { // the synthesiser ends with an empty buffer
                        isDone = true
                        file = nil // closes the file
                        return done.resume()
                    }
                    if file == nil {
                        let settings: [String: Any] = [
                            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: pcm.format.sampleRate,
                            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000,
                        ]
                        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: pcm.format.commonFormat,
                                               interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                } catch {
                    isDone = true
                    done.resume(throwing: error)
                }
            }
        }
    }
}
