import AVFoundation
import SwiftUI
import YodCore

/// Meanings, recordings and example sentences for a word, each one tap away from the note.
struct LookupView: View {
    enum Insertion { case text(String), audio(MediaMaker.File) }

    @State private var query: String
    private let insert: (Insertion) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var meanings: [Lookup.Meaning] = []
    @State private var recordings: [Lookup.Recording] = []
    @State private var sentences: [Lookup.Sentence] = []
    @State private var phase = Phase.waiting
    @State private var player: AVAudioPlayer?
    @State private var loading: URL?
    @State private var showsSystemDictionary = false
    private let lookup = Lookup()

    enum Phase: Equatable { case waiting, searching, done, failed(String) }

    init(query: String, insert: @escaping (Insertion) -> Void) {
        _query = State(initialValue: Lookup.headword(query))
        self.insert = insert
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(languages, id: \.self) { language in
                    Section(language) {
                        ForEach(meanings.filter { $0.language == language }) { meaning in
                            ForEach(meaning.texts, id: \.self) { text in
                                row(text, caption: meaning.partOfSpeech.lowercased()) { insert(.text(text)) }
                            }
                        }
                    }
                }
                if !recordings.isEmpty { Section("Recordings by native speakers") { ForEach(recordings, content: recordingRow) } }
                if !sentences.isEmpty {
                    Section("In a sentence") {
                        ForEach(sentences) { sentence in
                            row(sentence.text, caption: sentence.translation, rtl: sentence.text.looksRTL) {
                                insert(.text("\(sentence.text)\n\(sentence.translation)"))
                            }
                        }
                    }
                }
                if phase == .done || !meanings.isEmpty {
                    Section {
                        if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: word) {
                            Button("Open the iPhone dictionary", systemImage: "character.book.closed") { showsSystemDictionary = true }
                        }
                    } footer: {
                        Text("From Wiktionary, Wikimedia Commons and Tatoeba, under Creative Commons licences.")
                    }
                }
            }
            .overlay { status }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Word")
            .onSubmit(of: .search) { Task { await search() } }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Look up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task { if !query.isEmpty { await search() } }
        .sheet(isPresented: $showsSystemDictionary) { SystemDictionary(term: word).ignoresSafeArea() }
    }

    /// The language of the word first, then the rest.
    private var languages: [String] {
        let all = Set(meanings.map(\.language)).sorted()
        let own = Locale(identifier: "en").localizedString(forLanguageCode: AudioPlayer.language(of: word)) ?? ""
        return all.filter { $0 == own } + all.filter { $0 != own }
    }

    @ViewBuilder private var status: some View {
        switch phase {
        case .waiting: ContentUnavailableView("Look up a word", systemImage: "character.book.closed", description: Text("Meanings, pronunciation and example sentences."))
        case .searching where meanings.isEmpty: ProgressView()
        case .failed(let text): ContentUnavailableView("No connection", systemImage: "wifi.slash", description: Text(text))
        case .done where meanings.isEmpty && recordings.isEmpty && sentences.isEmpty: ContentUnavailableView.search(text: word)
        default: EmptyView()
        }
    }

    private func row(_ text: String, caption: String, rtl: Bool = false, add: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: rtl ? .trailing : .leading, spacing: 2) {
                Text(text).font(rtl ? .title3 : .body)
                Text(caption).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: rtl ? .trailing : .leading)
            Button("Insert", systemImage: "plus.circle.fill") {
                add()
                dismiss()
            }
            .labelStyle(.iconOnly).font(.title3).buttonStyle(.plain).foregroundStyle(Palette.accent)
        }
        .textSelection(.enabled)
    }

    private func recordingRow(_ recording: Lookup.Recording) -> some View {
        HStack {
            Button { Task { await play(recording) } } label: {
                Label { Text(recording.title).lineLimit(2).foregroundStyle(.primary) } icon: {
                    if loading == recording.url { ProgressView() } else { Image(systemName: "play.circle.fill").font(.title3) }
                }
            }
            Spacer()
            Button("Insert", systemImage: "plus.circle.fill") { Task { await add(recording) } }
                .labelStyle(.iconOnly).font(.title3).buttonStyle(.plain).foregroundStyle(Palette.accent)
        }
    }

    private func search() async {
        word = Lookup.headword(query)
        guard !word.isEmpty else { return }
        phase = .searching
        meanings = []; recordings = []; sentences = []
        let word = word
        let code = Locale.Language(identifier: AudioPlayer.language(of: word)).languageCode?.identifier(.alpha3) ?? "eng"
        async let recordings = try? lookup.recordings(word)
        async let sentences = try? lookup.sentences(word, in: code, to: code == "eng" ? "uzb" : "eng")
        do {
            meanings = try await lookup.meanings(word)
            self.recordings = await recordings ?? []
            self.sentences = await sentences ?? []
            if word == self.word { phase = .done }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func fetch(_ recording: Lookup.Recording) async -> Data? {
        loading = recording.url
        defer { loading = nil }
        do { return try await lookup.download(recording) } catch { app.show(error); return nil }
    }

    private func play(_ recording: Lookup.Recording) async {
        guard let data = await fetch(recording) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        player = try? AVAudioPlayer(data: data)
        player?.play()
    }

    private func add(_ recording: Lookup.Recording) async {
        guard let data = await fetch(recording) else { return }
        let ext = recording.url.pathExtension.isEmpty ? "mp3" : recording.url.pathExtension
        insert(.audio(.init(name: "\(word).\(ext)", data: data, isImage: false)))
        dismiss()
    }
}

private struct SystemDictionary: UIViewControllerRepresentable {
    var term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { .init(term: term) }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
