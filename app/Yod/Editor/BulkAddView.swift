import PhotosUI
import SwiftUI
import VisionKit
import YodCore

/// Many notes at once: paste a list, or photograph a page of a textbook.
struct BulkAddView: View {
    @State var deck: Int64
    @State var type: Int64
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    struct Row: Identifiable, Equatable {
        let id = UUID()
        /// As it was read, before any change by hand.
        var source: [String]
        var fields: [String]
        var isOn = true
        var isDuplicate = false

        /// The same for a line however it is split.
        static func key(_ source: [String]) -> String { source.joined().filter { $0.isLetter || $0.isNumber } }
    }

    @State private var types: [Anki_Notetypes_NotetypeNameId] = []
    @State private var fieldNames: [String] = ["Front", "Back"]
    @State private var text = ""
    @State private var separator = BulkText.Separator.dash
    @State private var isSwapped = false
    @State private var rows: [Row] = []
    @State private var removed: Set<String> = []
    @State private var tags: [String] = []
    @State private var sheet: Sheet?
    @State private var photo: PhotosPickerItem?
    @State private var isReading = false
    @State private var isAdding = false
    @FocusState private var isTyping: Bool

    enum Sheet: Int, Identifiable { case camera, deck, tags; var id: Self { self } }

    init(deck: Int64, type: Int64) {
        _deck = State(initialValue: deck)
        _type = State(initialValue: type)
    }

    private var chosen: [Row] { rows.filter { $0.isOn && !($0.fields.first ?? "").isEmpty } }

    var body: some View {
        NavigationStack {
            List {
                source
                if !rows.isEmpty {
                    target
                    preview
                }
            }
            .navigationTitle("Add many")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CancelButton(question: "Leave without adding these notes?", discard: "Discard notes") { !text.isEmpty }
                }
                ToolbarItem(placement: .confirmationAction) {
                    AddButton(title: chosen.isEmpty ? "Add" : "Add \(chosen.count.formatted())", isReady: !chosen.isEmpty && !isAdding) { await add() }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { isTyping = false } }
            }
        }
        .interactiveDismissDisabled(!text.isEmpty)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .camera: DocumentCamera { pages in Task { await read(pages) } }.ignoresSafeArea()
            case .deck: DeckPicker(title: "Deck", selected: deck) { deck = $0.id }
            case .tags: TagPicker(title: "Tags", selected: tags) { tags = $0 }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { do { await read([try await item.picture()]) } catch { app.show(error) } }
        }
        .onChange(of: text) {
            separator = BulkText.guess(text)
            split()
        }
        .onChange(of: separator) { split() }
        .onChange(of: isSwapped) { for i in rows.indices where rows[i].fields.count > 1 { rows[i].fields.swapAt(0, 1) } }
        .task(id: type) {
            types = (try? await app.engine.perform { try $0.getNotetypeNames().entries }) ?? []
            let id = type
            fieldNames = (try? await app.engine.perform { try $0.getFieldNames(.init(id)).vals }) ?? fieldNames
            split()
        }
        .task(id: [String(type)] + rows.map { $0.fields.first ?? "" }) { await findDuplicates() }
    }

    // MARK: Parts

    private var source: some View {
        Section {
            TextField("Paste a list, one note per line:\n\nكتاب – kitob\nبيت – uy", text: $text, axis: .vertical)
                .lineLimit(5...12).focused($isTyping)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            (textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) { sources }
                .font(.subheadline)
                .lineLimit(1)
        } footer: { Text("A page from a textbook works too: tables and two-column lists are read as word and meaning.") }
    }

    @ViewBuilder private var sources: some View {
        PasteButton(payloadType: String.self) { strings in Task { @MainActor in text = strings.joined(separator: "\n") } }
            .buttonBorderShape(.capsule).labelStyle(.titleAndIcon)
        if VNDocumentCameraViewController.isSupported {
            Button("Scan", systemImage: "doc.viewfinder") { app.useCamera { sheet = .camera } }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        PhotosPicker(selection: $photo, matching: .images) { Label("Photo", systemImage: "photo") }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        if isReading { ProgressView() }
    }

    private var target: some View {
        Section {
            ChoiceRow("Deck", value: app.deck(deck)?.name ?? "Default") { sheet = .deck }
            Picker("Note type", selection: $type) { ForEach(types, id: \.id) { Text($0.name).tag($0.id) } }
            ChoiceRow("Tags", value: tags.isEmpty ? "None" : tags.joined(separator: ", ")) { sheet = .tags }
            Picker("Between the parts", selection: $separator) { ForEach(BulkText.Separator.allCases) { Text($0.title).tag($0) } }
            Toggle("Swap \(fieldNames.first?.lowercasedFirst ?? "front") and \(fieldNames[safe: 1]?.lowercasedFirst ?? "back")", isOn: $isSwapped)
        }
    }

    private var preview: some View {
        Section {
            ForEach($rows) { $row in
                HStack(spacing: 12) {
                    Button { row.isOn.toggle() } label: {
                        Image(systemName: row.isOn ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(row.isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.tertiary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.isOn ? "Included" : "Left out")
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(row.fields.indices, id: \.self) { i in
                            let rtl = row.fields[i].looksRTL
                            TextField(fieldNames[safe: i] ?? "", text: $row.fields[i], axis: .vertical)
                                .font(i == 0 ? (rtl ? .title3 : .body.weight(.medium)) : .subheadline)
                                .foregroundStyle(i == 0 ? .primary : .secondary)
                                .multilineTextAlignment(rtl ? .trailing : .leading)
                                .focused($isTyping)
                        }
                        if row.isDuplicate { Text("Already in your collection").font(.caption).foregroundStyle(.orange) }
                    }
                }
                .opacity(row.isOn ? 1 : 0.45)
            }
            .onDelete { gone in
                removed.formUnion(gone.map { Row.key(rows[$0].source) })
                rows.remove(atOffsets: gone)
            }
        } header: {
            Text("\(chosen.count) of \(rows.count.named("note"))")
        }
    }

    // MARK: Work

    /// Read the text again. Lines that were there before keep what was done to them by hand.
    private func split() {
        if text.isEmpty { removed = [] }
        var before = Dictionary(grouping: rows) { Row.key($0.source) }
        rows = BulkText.rows(text, separator: separator, columns: max(1, fieldNames.count)).compactMap { source in
            let key = Row.key(source)
            if removed.contains(key) { return nil }
            var fields = source
            if isSwapped, fields.count > 1 { fields.swapAt(0, 1) }
            guard var row = before[key]?.first else { return Row(source: source, fields: fields) }
            before[key]?.removeFirst()
            if row.source != source { (row.source, row.fields) = (source, fields) }
            return row
        }
    }

    private func read(_ pages: [Data]) async {
        isReading = true
        defer { isReading = false }
        do {
            var found: [String] = []
            for page in pages { found.append(try await Scanner.text(in: page)) }
            let new = found.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !new.isEmpty else { return app.toast = Toast(text: "No text found in this picture", symbol: "text.viewfinder", isError: true) }
            text = text.isEmpty ? new : text + "\n" + new
        } catch { app.show(error) }
    }

    private func findDuplicates() async {
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled, !rows.isEmpty else { return }
        let firsts = rows.map { $0.fields.first ?? "" }, type = type
        guard let known = try? await app.engine.perform({ engine in
            try firsts.map { first in
                guard !first.isEmpty else { return false }
                var note = Anki_Notes_Note()
                note.notetypeID = type
                note.fields = [first.htmlEscaped]
                return try engine.noteFieldsCheck(note).state == .duplicate
            }
        }), known.count == rows.count, !Task.isCancelled else { return }
        for (i, isKnown) in known.enumerated() where rows[i].isDuplicate != isKnown {
            rows[i].isDuplicate = isKnown
            if isKnown { rows[i].isOn = false }
        }
    }

    private func add() async {
        isAdding = true
        defer { isAdding = false }
        let notes = chosen.map(\.fields), type = type, deck = deck, tags = tags, count = notes.count
        let done = await app.change("\(count) \(count == 1 ? "note" : "notes") added") { engine in
            var request = Anki_Notes_AddNotesRequest()
            request.requests = try notes.map { fields in
                var one = Anki_Notes_AddNoteRequest()
                one.deckID = deck
                one.note = try engine.newNote(.init(type)) // every note needs the identity Anki gives it here
                one.note.tags = tags
                for (i, text) in fields.enumerated() where i < one.note.fields.count { one.note.fields[i] = text.htmlEscaped }
                return one
            }
            try engine.addNotes(request)
        }
        if done { dismiss() }
    }
}
