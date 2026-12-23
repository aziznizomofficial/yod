import AVFoundation
import PencilKit
import SwiftUI
import YodCore

/// Takes one photo with the camera.
struct CameraPicker: UIViewControllerRepresentable {
    var use: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) { parent.use(data) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

struct RecorderView: View {
    var use: (MediaMaker.File) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recorder: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var hasTake = false
    @State private var isRecording = false
    @State private var levels: [Float] = []
    @State private var isDenied = false
    private let url = URL.temporaryDirectory.appending(path: "take.m4a")

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                HStack(alignment: .center, spacing: 3) {
                    ForEach(Array(levels.suffix(48).enumerated()), id: \.offset) { _, level in
                        Capsule().fill(isRecording ? Color.red : Palette.accent).frame(width: 4, height: max(4, CGFloat(level) * 72))
                    }
                }
                .frame(height: 80)
                .animation(.linear(duration: 0.06), value: levels.count)
                HStack(spacing: 36) {
                    Button("Listen", systemImage: "play.fill") { play() }.disabled(!hasTake || isRecording)
                    Button { if isRecording { stop() } else { Task { await start() } } } label: {
                        Image(systemName: isRecording ? "stop.fill" : "mic.fill").font(.title)
                            .frame(width: 72, height: 72).foregroundStyle(.white)
                            .background(Color.red, in: .circle)
                    }
                    .accessibilityLabel(isRecording ? "Stop" : "Record")
                    Button("Use it", systemImage: "checkmark") { finish() }.disabled(!hasTake || isRecording)
                }
                .labelStyle(.iconOnly)
                .font(.title2)
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
                if isDenied { Text("Allow the microphone in Settings › Apps › Yod.").font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.height(300)])
        .task(id: isRecording) {
            while isRecording, !Task.isCancelled {
                recorder?.updateMeters()
                levels.append(pow(10, (recorder?.averagePower(forChannel: 0) ?? -60) / 30))
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        .onDisappear {
            recorder?.stop()
            player?.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func start() async {
        guard await AVAudioApplication.requestRecordPermission() else { return isDenied = true }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try? session.setActive(true)
        levels = []
        recorder = try? AVAudioRecorder(url: url, settings: AudioPlayer.recordingFormat)
        recorder?.isMeteringEnabled = true
        isRecording = recorder?.record() ?? false
    }

    private func stop() {
        recorder?.stop()
        isRecording = false
        hasTake = true
    }

    private func play() {
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }

    private func finish() {
        if let data = try? Data(contentsOf: url) { use(.init(name: MediaMaker.stamp("recording", "m4a"), data: data, isImage: false)) }
        dismiss()
    }
}

/// Handwriting or a sketch, saved as a picture.
struct DrawingView: View {
    var use: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var canvas = PKCanvasView()
    @State private var tools = PKToolPicker()

    var body: some View {
        NavigationStack {
            DrawingCanvas(view: canvas, tools: tools)
                .background(.white)
                .navigationTitle("Draw")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Use it", systemImage: "checkmark") { finish() } }
                }
        }
        .environment(\.colorScheme, .light) // cards may be light or dark, so the ink is drawn on white paper
        .interactiveDismissDisabled()
    }

    private func finish() {
        let bounds = canvas.drawing.bounds.insetBy(dx: -16, dy: -16)
        guard !canvas.drawing.bounds.isEmpty else { return dismiss() }
        let ink = canvas.drawing.image(from: bounds, scale: 2)
        let paper = UIGraphicsImageRenderer(size: ink.size, format: { $0.scale = 2; return $0 }(UIGraphicsImageRendererFormat())).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: ink.size))
            ink.draw(at: .zero)
        }
        use(paper)
        dismiss()
    }

    private struct DrawingCanvas: UIViewRepresentable {
        let view: PKCanvasView
        let tools: PKToolPicker
        func makeUIView(context: Context) -> PKCanvasView {
            view.drawingPolicy = .anyInput
            view.overrideUserInterfaceStyle = .light
            tools.colorUserInterfaceStyle = .light
            tools.addObserver(view)
            tools.setVisible(true, forFirstResponder: view)
            Task { view.becomeFirstResponder() }
            return view
        }
        func updateUIView(_ view: PKCanvasView, context: Context) {}
    }
}

/// Makes a pronunciation file out of text with a voice on this phone.
struct SpeechView: View {
    @State var text: String
    var use: (MediaMaker.File) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var voice: AVSpeechSynthesisVoice?
    @State private var rate = 0.8
    @State private var isWorking = false
    @State private var problem: String?
    @State private var player: AVAudioPlayer?

    init(text: String, use: @escaping (MediaMaker.File) -> Void) {
        _text = State(initialValue: text)
        self.use = use
    }

    private var voices: [AVSpeechSynthesisVoice] {
        let code = AudioPlayer.language(of: text).prefix(2)
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Text to speak", text: $text, axis: .vertical).font(text.looksRTL ? .title2 : .body)
                    .multilineTextAlignment(text.looksRTL ? .trailing : .leading)
                Section {
                    if voices.isEmpty {
                        Text("This phone has no voice for this language.").foregroundStyle(.secondary)
                    } else {
                        Picker("Voice", selection: $voice) {
                            ForEach(voices, id: \.identifier) { Text($0.name + Self.quality($0)).tag(Optional($0)) }
                        }
                        LabeledContent("Speed") { Slider(value: $rate, in: 0.5...1.1) }
                    }
                } footer: { Text(problem ?? "Better voices are free to download in Settings › Accessibility › Read & Speak › Voices.") }
                Button("Listen", systemImage: "play.fill") { Task { await make(thenUse: false) } }.disabled(voice == nil || isWorking)
            }
            .navigationTitle("Speak the text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert", systemImage: "checkmark") { Task { await make(thenUse: true) } }.disabled(voice == nil || isWorking || text.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { voice = voices.first }
        .onChange(of: text) { if voice.map({ !voices.contains($0) }) ?? true { voice = voices.first } }
    }

    private static func quality(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: " (premium)"
        case .enhanced: " (enhanced)"
        default: ""
        }
    }

    private func make(thenUse: Bool) async {
        guard let voice else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let file = try await MediaMaker.speech(text, voice: voice, rate: Float(rate))
            if thenUse {
                use(file)
                dismiss()
            } else {
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                player = try AVAudioPlayer(data: file.data)
                player?.play()
            }
        } catch { problem = error.localizedDescription }
    }
}
