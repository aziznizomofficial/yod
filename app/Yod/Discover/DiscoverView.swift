import SwiftUI
import UniformTypeIdentifiers
import YodCore

/// Decks other people made and share: an open catalogue, AnkiWeb, a link, or a file.
struct DiscoverView: View {
    @Environment(AppModel.self) private var app
    @State private var store = CatalogStore.shared
    @State private var search = ""
    @State private var web: AnkiWebRequest?
    @State private var picksFile = false
    @State private var asksLink = false
    @State private var link = ""

    var body: some View {
        NavigationStack {
            List {
                if words.isEmpty { front } else { results }
            }
            .listSectionSpacing(18)
            .navigationTitle("Discover")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Languages, medicine, coding…")
            .onSubmit(of: .search) { if hits.isEmpty { openAnkiWeb(search) } }
            .navigationDestination(for: Catalog.Entry.self) { DeckPage(entry: $0) }
            .navigationDestination(for: String.self) { name in
                List(store.decks.filter { $0.category == name }) { EntryRow(entry: $0, showsTile: false) }.navigationTitle(name)
            }
            .toolbar {
                Menu("Open", systemImage: "plus") {
                    Button("Open a file", systemImage: "folder") { picksFile = true }
                    Button("Open a link", systemImage: "link") { link = ""; asksLink = true }
                }
            }
        }
        .task { await store.load() }
        .fullScreenCover(item: $web) { AnkiWebView(address: $0.url) }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: Self.fileTypes) { result in
            switch result {
            case .success(let url): app.importing = .init(files: [url])
            case .failure(let error): app.show(error)
            }
        }
        .alert("Open a link", isPresented: $asksLink) {
            TextField("https://…", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Get") {
                guard let url = Downloads.direct(link) else { return app.show(PlainError("That is not a web address.")) }
                app.toast = Toast(text: "Getting the deck…", symbol: "arrow.down.circle.fill")
                Task { await Downloads.shared.get(url, title: nil, into: app) }
            }
        } message: { Text("A link to an .apkg, .colpkg or .csv file. GitHub, Dropbox and Google Drive links work too.") }
    }

    static let fileTypes: [UTType] = ["apkg", "colpkg", "csv", "tsv", "txt"].compactMap { UTType(filenameExtension: $0) }

    private var words: [String] { search.split(separator: " ").map(String.init) }
    private var hits: [Catalog.Entry] {
        let found = store.decks.filter { $0.matches(words) }.map { (deck: $0, distance: $0.distance(to: words)) }
        return (0...3).flatMap { place in found.filter { $0.distance == place }.map(\.deck) }
    }

    private func openAnkiWeb(_ text: String) { web = AnkiWebRequest(search: text) }

    // MARK: Front page

    @ViewBuilder private var front: some View {
        Section {
            Button { openAnkiWeb("") } label: {
                HStack(spacing: 14) {
                    Tile(symbol: "globe", size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AnkiWeb shared decks").font(.headline)
                        Text("Thousands of decks from learners everywhere").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(subjects, id: \.self) { subject in
                        Button(subject) { openAnkiWeb(subject) }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline.weight(.medium)).tint(Palette.accent)
                            .accessibilityHint("Searches AnkiWeb")
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden, edges: .top)
        }
        ForEach(shelves, id: \.name) { shelf in
            Section {
                ForEach(shelf.decks.prefix(3)) { EntryRow(entry: $0, showsTile: false) }
                if shelf.decks.count > 3 { NavigationLink(value: shelf.name) { Text("All \(shelf.decks.count) decks").foregroundStyle(Palette.accent) } }
            } header: {
                HStack(spacing: 10) {
                    Tile(symbol: Tile.symbol(for: shelf.name), size: 30)
                    Text(shelf.name).font(.title3.bold()).foregroundStyle(Color.primary)
                }
                .padding(.bottom, 4)
            }
        }
        if !store.decks.isEmpty {
            Section {} footer: {
                Text("\(store.decks.count) open decks from GitHub and Zenodo, each under the licence its author chose. Checked on \(store.updated.isoDay?.dayText() ?? store.updated).")
            }
        }
    }

    /// Languages that the names of your own decks mention.
    private var known: [String] {
        let mine = app.allDecks.map(\.fullName).joined(separator: " ")
        return Set(store.decks.flatMap(\.languages)).filter { mine.localizedStandardContains($0) }.sorted()
    }

    /// Ideas for AnkiWeb: what you learn already, then what most people look for.
    private var subjects: [String] {
        let popular = ["English", "Spanish", "Arabic", "Quran", "French", "German", "Japanese", "Anatomy", "Medicine", "Geography", "Capitals", "Chemistry", "History"]
        return known + popular.filter { !known.contains($0) }
    }

    /// Subjects you already study come first.
    private var shelves: [(name: String, decks: [Catalog.Entry])] {
        let known = known
        func fits(_ shelf: (name: String, decks: [Catalog.Entry])) -> Bool {
            known.contains { shelf.name.localizedStandardContains($0) }
        }
        let all = store.categories
        return all.filter(fits) + all.filter { !fits($0) }
    }

    // MARK: Search

    @ViewBuilder private var results: some View {
        Section {
            Button { openAnkiWeb(search) } label: { Label("Search AnkiWeb for “\(search)”", systemImage: "globe") }
        }
        let hits = hits
        Section(hits.isEmpty ? "" : hits.count == 1 ? "1 open deck" : "\(hits.count) open decks") { ForEach(hits) { EntryRow(entry: $0) } }
    }
}

struct Tile: View {
    var symbol: String
    var size = 44.0
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27).fill(Palette.accent.opacity(0.13)).frame(width: size, height: size)
            .overlay {
                if symbol.count == 1 { Text(symbol).font(.system(size: size * 0.48, weight: .semibold)) } else { Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)) }
            }
            .foregroundStyle(Palette.accent)
            .accessibilityHidden(true)
    }

    static func symbol(for category: String) -> String {
        switch category {
        case "Arabic & Islam": "ع"
        case "Japanese": "あ"
        case "Chinese": "文"
        case "English": "A"
        case "Languages": "character.bubble.fill"
        case "Medicine": "stethoscope"
        case "Geography": "globe.europe.africa.fill"
        case "Programming": "chevron.left.forwardslash.chevron.right"
        case "Maths & science": "function"
        case "Exams & school": "graduationcap.fill"
        case "History & culture": "building.columns.fill"
        default: "square.stack.fill"
        }
    }
}

private struct EntryRow: View {
    var entry: Catalog.Entry
    /// Only where decks about different things stand together.
    var showsTile = true

    var body: some View {
        NavigationLink(value: entry) {
            HStack(spacing: 12) {
                if showsTile { Tile(symbol: Tile.symbol(for: entry.category)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(.body.weight(.medium)).lineLimit(2)
                    if !entry.about.isEmpty { Text(entry.about).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                    Text(size).font(.caption.weight(.medium)).foregroundStyle(Palette.accent).padding(.top, 1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var size: String {
        let cards = entry.cards.map { $0 == 1 ? "1 card" : "\($0.formatted()) cards" }
        let decks = entry.files.count > 1 ? "\(entry.files.count) decks" : nil
        return [decks, cards].compactMap(\.self).joined(separator: ", ").nonEmpty ?? entry.files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file))
    }
}

// MARK: - One deck

private struct DeckPage: View {
    var entry: Catalog.Entry
    @Environment(AppModel.self) private var app
    @State private var showsAll = false

    private var size: Int64 { entry.files.reduce(0) { $0 + $1.size } }
    private static let mostAtOnce: Int64 = 300_000_000

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        Tile(symbol: Tile.symbol(for: entry.category), size: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                            Text("by \(entry.publisher)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if !entry.about.isEmpty { Text(entry.about) }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { facts }
                        VStack(alignment: .leading, spacing: 6) { facts }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
            Section {
                ForEach(showsAll ? entry.files : Array(entry.files.prefix(12))) { file in
                    FileRow(file: file, button: GetButton(id: file.url, title: "Get") { await Downloads.shared.get(file.url, title: file.title, into: app) })
                }
                if entry.files.count > 12, !showsAll { Button("Show all \(entry.files.count)") { withAnimation { showsAll = true } } }
            } header: {
                HStack {
                    Text(entry.files.count == 1 ? "Deck" : "\(entry.files.count) decks").fixedSize()
                    Spacer()
                    if entry.files.count > 1, size < Self.mostAtOnce {
                        Text(size.formatted(.byteCount(style: .file))).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        GetButton(id: entry.source, title: "Get all") { await Downloads.shared.getAll(of: entry, into: app) }
                    }
                }
            }
            if let sample = entry.files.lazy.compactMap(\.sample).first(where: { !$0.isEmpty }) {
                Section("From the deck") {
                    ForEach(sample, id: \.self) { sides in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(sides.first ?? "").font(.body.weight(.medium))
                            if sides.count > 1 { Text(sides[1]).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        .lineLimit(3)
                    }
                }
            }
            Section {
                Link(destination: entry.source) { Label("Source and licence", systemImage: "arrow.up.right.square") }
                ShareLink(item: entry.source) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.openURL, OpenURLAction { Browser.open($0); return .handled })
    }

    @ViewBuilder private var facts: some View {
        if entry.stars > 0 { fact("star", entry.stars.formatted()).accessibilityLabel("\(entry.stars) stars") }
        fact("doc.text", entry.license).accessibilityLabel("Licence \(entry.license)")
        let day = entry.updated.isoDay?.dayText() ?? entry.updated
        fact("clock", day).accessibilityLabel("Updated \(day)")
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 5) { Image(systemName: symbol); Text(text) }.fixedSize().accessibilityElement()
    }
}

private struct FileRow: View {
    var file: Catalog.File
    var button: GetButton

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title)
                Text(details).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            button
        }
    }

    private var details: String {
        var parts = [file.size.formatted(.byteCount(style: .file))]
        if let cards = file.cards { parts.insert("\(cards.formatted()) cards", at: 0) }
        return parts.joined(separator: ", ")
    }
}

/// Turns into a ring while the download runs. A tap on that stops it.
private struct GetButton: View {
    var id: URL
    var title: String
    var get: () async -> Void
    @State private var downloads = Downloads.shared

    var body: some View {
        if let progress = downloads.progress[id] {
            Button { downloads.cancel(id) } label: {
                ZStack {
                    Circle().stroke(.quaternary, lineWidth: 3)
                    Circle().trim(from: 0, to: max(0.03, progress)).stroke(Palette.accent, style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                    RoundedRectangle(cornerRadius: 2).fill(Palette.accent).frame(width: 9, height: 9)
                }
                .frame(width: 30, height: 30)
                .animation(.linear(duration: 0.2), value: progress)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop the download").accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
        } else {
            Button { Task { await get() } } label: { Text(title).fixedSize() }
                .font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule).tint(Palette.accent)
        }
    }
}
