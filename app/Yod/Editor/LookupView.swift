import AVFoundation
import SwiftUI
import YodCore

/// Meanings, recordings and example sentences for a word, each one tap away from the note.
struct LookupView: View {
    enum Insertion { case meaning(String), sentence(String), audio(MediaMaker.File) }

    @State private var query: String
    private let insert: (Insertion) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var meanings: [Lookup.Meaning] = []
    @State private var languages: [String] = []
    @State private var showsAllLanguages = false
    @State private var recordings: [Lookup.Recording] = []
    @State private var sentences: [Lookup.Sentence] = []
    @State private var phase = Phase.waiting
    @State private var player: AVAudioPlayer?
    @State private var loading: URL?
    @State private var showsSystemDictionary = false
    /// What is in the note already, by its text or address.
    @State private var added: Set<String> = []
    @AppStorage("lookupLanguage") private var lastLanguage = ""
    private let lookup = Lookup()

    enum Phase: Equatable { case waiting, searching, done, failed(String) }

    init(query: String, insert: @escaping (Insertion) -> Void) {
        _query = State(initialValue: Lookup.headword(query))
        self.insert = insert
    }

    var body: some View {
        NavigationStack {
            List {
                let shown = showsAllLanguages ? languages : Array(languages.prefix(2))
                ForEach(shown, id: \.self) { language in
                    Section(language) {
                        ForEach(meanings.filter { $0.language == language }) { meaning in
                            ForEach(meaning.texts, id: \.self) { text in
                                row(text, caption: meaning.partOfSpeech.lowercased()) {
                                    insert(.meaning(text))
                                    lastLanguage = language
                                }
                            }
                        }
                    }
                }
                if shown.count < languages.count {
                    Button((languages.count - shown.count).named("more language")) { withAnimation { showsAllLanguages = true } }
                }
                if !recordings.isEmpty { Section("Recordings by native speakers") { ForEach(recordings, content: recordingRow) } }
                if !sentences.isEmpty {
                    Section("In a sentence") {
                        ForEach(sentences) { sentence in
                            row(sentence.text, caption: sentence.translation, rtl: sentence.text.looksRTL) {
                                insert(.sentence("\(sentence.text)\n\(sentence.translation)"))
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
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .onSubmit(of: .search) { Task { await search() } }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Look up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .halfSheet()
        .sensoryFeedback(trigger: added.count) { old, new in app.settings.haptics && new > old ? .success : nil }
        .task { if !query.isEmpty { await search() } }
        .sheet(isPresented: $showsSystemDictionary) { SystemDictionary(term: word).ignoresSafeArea() }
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
            addButton(text) { add() }
        }
        .textSelection(.enabled)
    }

    /// Turns into a tick. The sheet stays open, because a note often takes a meaning, a recording and a sentence.
    private func addButton(_ key: String, _ add: @escaping () -> Void) -> some View {
        let isAdded = added.contains(key)
        return Button(isAdded ? "Added" : "Add", systemImage: isAdded ? "checkmark.circle.fill" : "plus.circle") {
            added.insert(key)
            add()
        }
        .labelStyle(.iconOnly).font(.title3).buttonStyle(.plain).foregroundStyle(Palette.accent)
        .contentTransition(.symbolEffect(.replace))
        .disabled(isAdded)
    }

    private func recordingRow(_ recording: Lookup.Recording) -> some View {
        HStack {
            Button { Task { await play(recording) } } label: {
                Label { Text(recording.title).lineLimit(2).foregroundStyle(Color.primary) } icon: {
                    if loading == recording.url { ProgressView() } else { Image(systemName: "play.circle.fill").font(.title3) }
                }
            }
            Spacer()
            addButton(recording.url.absoluteString) { Task { await add(recording) } }
        }
    }

    private func search() async {
        word = Lookup.headword(query)
        guard !word.isEmpty else { return }
        phase = .searching
        meanings = []; recordings = []; sentences = []; added = []; showsAllLanguages = false
        let word = word, likely = [lastLanguage] + AudioPlayer.likelyLanguages(of: word)
        async let recordings = try? lookup.recordings(word)
        do {
            let meanings = try await lookup.meanings(word), languages = Lookup.order(meanings.map(\.language), likely: likely)
            guard word == self.word else { return } // another word was searched in the meantime
            (self.meanings, self.languages) = (meanings, languages)
            let code = (languages.first ?? likely.dropFirst().first).flatMap(Lookup.code) ?? "eng"
            async let sentences = try? lookup.sentences(word, in: code, to: Lookup.targets(from: code))
            let extras = (await recordings ?? [], await sentences ?? [])
            guard word == self.word else { return }
            (self.recordings, self.sentences) = extras
            phase = .done
        } catch {
            if word == self.word { phase = .failed(error.localizedDescription) }
        }
    }

    private func fetch(_ recording: Lookup.Recording) async -> Data? {
        loading = recording.url
        defer { loading = nil }
        do { return try await lookup.download(recording) } catch { app.show(error); return nil }
    }

    private func play(_ recording: Lookup.Recording) async {
        guard let data = await fetch(recording) else { return }
        await Sound.prepare(for: .listening)
        player = try? AVAudioPlayer(data: data)
        #if DEBUG
        if Demo.isOn { player?.volume = 0 }
        #endif
        player?.play()
    }

    private func add(_ recording: Lookup.Recording) async {
        guard let data = await fetch(recording) else {
            added.remove(recording.url.absoluteString)
            return
        }
        let ext = recording.url.pathExtension.isEmpty ? "mp3" : recording.url.pathExtension
        insert(.audio(.init(name: "\(word).\(ext)", data: data, isImage: false)))
    }
}

private struct SystemDictionary: UIViewControllerRepresentable {
    var term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController { .init(term: term) }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
