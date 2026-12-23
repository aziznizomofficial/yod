import SwiftUI
import YodCore

struct ImportView: View {
    var request: AppModel.ImportRequest
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ImportModel?
    @State private var confirmsReplace = false

    var body: some View {
        NavigationStack {
            Group {
                if let model { content(model) } else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(model?.title ?? "Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .working = model?.step { Button("Stop") { model?.cancel() } } else { Button("Close", systemImage: "xmark") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(model.map { if case .working = $0.step { true } else { false } } ?? false)
        .task {
            guard model == nil else { return }
            await app.open()
            let model = ImportModel(app: app, request: request)
            self.model = model
            await model.read()
        }
    }

    @ViewBuilder private func content(_ model: ImportModel) -> some View {
        switch model.step {
        case .reading(let text), .working(let text):
            VStack(spacing: 16) { ProgressView().controlSize(.large); Text(text).foregroundStyle(.secondary).monospacedDigit() }
        case .ready:
            switch model.kind {
            case .package: PackageForm(model: model, missing: request.missing)
            case .collection: replace(model)
            case .text: TextForm(model: model)
            }
        case .done(let summary): ImportDone(summary: summary) { dismiss() }
        case .replaced:
            ContentUnavailableView {
                Label("Your collection is here", systemImage: "checkmark.circle")
            } description: {
                Text("\(app.decks.reduce(0) { $0 + $1.cards }.formatted()) cards. The collection you had before is in Settings › Backups."
                     + (app.sync.account == nil ? "" : " The next sync will ask which copy to keep."))
            } actions: { Button("Done") { dismiss() }.prominent() }
        case .failed(let message):
            ContentUnavailableView { Label("This file could not be added", systemImage: "exclamationmark.triangle") } description: { Text(message) }
        }
    }

    private func replace(_ model: ImportModel) -> some View {
        let have = app.decks.reduce(0) { $0 + $1.cards }
        return ScrollView {
            VStack(spacing: 20) {
                if let sample = model.sample { SampleHeader(sample: sample); SampleCards(sample: sample) }
                Label {
                    Text(have == 0 ? "This is a whole collection. It becomes the collection on this phone."
                         : "This is a whole collection. It replaces the \(have.formatted()) cards on this phone. A backup of them is made first.")
                } icon: { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Palette.accent) }
                    .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
        }
        .safeAreaBar(edge: .bottom) {
            BigButton(have == 0 ? "Use this collection" : "Replace my collection") { have == 0 ? start(model) : (confirmsReplace = true) }
        }
        .confirmationDialog("Replace all \(have.formatted()) cards on this phone?", isPresented: $confirmsReplace, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { start(model) }
        }
    }

    private func start(_ model: ImportModel) { Task { await model.run() } }
}

/// The one main action at the bottom of a screen.
struct BigButton: View {
    var title: String
    var symbol: String?
    var action: () -> Void
    init(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack { if let symbol { Image(systemName: symbol) }; Text(title) }.font(.headline).frame(maxWidth: .infinity, minHeight: 32)
        }
        .prominent()
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: 560)
    }
}

private struct SampleHeader: View {
    var sample: DeckSample
    var body: some View {
        FigureRow {
            Figure(value: sample.cards.count.formatted(), label: sample.cards.count == 1 ? "card" : "cards")
            Figure(value: sample.decks.flatMap(\.all).count.formatted(), label: sample.decks.flatMap(\.all).count == 1 ? "deck" : "decks")
            Figure(value: sample.media.formatted(), label: sample.media == 1 ? "media file" : "media files")
        }
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }
}

// MARK: - Decks

private struct PackageForm: View {
    @Bindable var model: ImportModel
    var missing: Int

    var body: some View {
        Form {
            if let sample = model.sample {
                Section {
                    VStack(spacing: 16) { SampleHeader(sample: sample); SampleCards(sample: sample) }
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                } footer: {
                    if missing > 0 { Text(missing == 1 ? "One more file of this series is no longer there." : "\(missing) more files of this series are no longer there.") }
                }
                if sample.studied > 0 {
                    Section {
                        Toggle("Bring learning progress along", isOn: $model.options.withScheduling)
                        if model.options.withScheduling { Toggle("Bring deck options along", isOn: $model.options.withDeckConfigs) }
                    } footer: { Text("\(sample.studied.formatted()) cards in this file were already studied. Keep that if the progress is yours.") }
                }
            }
            Section {
                DisclosureGroup("Notes I already have") {
                    updates("Notes", $model.options.updateNotes)
                    updates("Note types", $model.options.updateNotetypes)
                    Toggle("Merge note types that differ", isOn: $model.options.mergeNotetypes)
                }
            }
        }
        .safeAreaBar(edge: .bottom) { BigButton("Add to my collection", symbol: "plus") { Task { await model.run() } } }
    }

    private func updates(_ title: String, _ value: Binding<Anki_ImportExport_ImportAnkiPackageUpdateCondition>) -> some View {
        Picker(title, selection: value) {
            Text("Update if newer").tag(Anki_ImportExport_ImportAnkiPackageUpdateCondition.ifNewer)
            Text("Always update").tag(Anki_ImportExport_ImportAnkiPackageUpdateCondition.always)
            Text("Keep mine").tag(Anki_ImportExport_ImportAnkiPackageUpdateCondition.never)
        }
    }
}

// MARK: - Text

private struct TextForm: View {
    @Bindable var model: ImportModel
    @Environment(AppModel.self) private var app
    @State private var picksDeck = false
    typealias Delimiter = Anki_ImportExport_CsvMetadata.Delimiter

    private static let delimiters: [(String, Delimiter)] = [("Tab", .tab), ("Comma", .comma), ("Semicolon", .semicolon), ("Colon", .colon), ("Pipe", .pipe), ("Space", .space)]

    var body: some View {
        Form {
            Section("The first rows") { preview }
            Section {
                Picker("Columns are separated by", selection: Binding(get: { model.table.delimiter }, set: { new in model.change { try await model.readTable(delimiter: new) } })) {
                    ForEach(Self.delimiters, id: \.0) { Text($0).tag($1) }
                }
                .disabled(model.table.forceDelimiter)
                Toggle("Contains HTML", isOn: Binding(get: { model.table.isHtml }, set: { new in model.change { try await model.readTable(isHTML: new) } }))
                    .disabled(model.table.forceIsHtml)
            }
            Section("Goes into") {
                if case .notetypeColumn(let column) = model.table.notetype {
                    LabeledContent("Note type", value: "From column \(column)")
                } else {
                    Picker("Note type", selection: Binding(get: { model.table.globalNotetype.id }, set: { new in model.change { try await model.readTable(notetype: new) } })) {
                        ForEach(model.notetypes, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
                ChoiceRow("Deck", value: deckName) { picksDeck = true }
                    .disabled({ if case .deckColumn = model.table.deck { true } else { false } }())
            }
            if !model.fields.isEmpty {
                Section("Fields") {
                    ForEach(model.fields.indices, id: \.self) { i in
                        column(model.fields[i], canBeEmpty: i > 0, value: Binding(
                            get: { model.table.globalNotetype.fieldColumns[safe: i] ?? 0 },
                            set: { if model.table.globalNotetype.fieldColumns.indices.contains(i) { model.table.globalNotetype.fieldColumns[i] = $0 } }))
                    }
                }
            }
            Section("Tags") {
                column("From a column", canBeEmpty: true, value: $model.table.tagsColumn)
                TextField("Tags for every note", text: $model.tags).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Section {
                Picker("If the note exists", selection: $model.table.dupeResolution) {
                    Text("Update it").tag(Anki_ImportExport_CsvMetadata.DupeResolution.update)
                    Text("Keep mine").tag(Anki_ImportExport_CsvMetadata.DupeResolution.preserve)
                    Text("Add it again").tag(Anki_ImportExport_CsvMetadata.DupeResolution.duplicate)
                }
                Picker("Look for it in", selection: $model.table.matchScope) {
                    Text("All notes of this type").tag(Anki_ImportExport_CsvMetadata.MatchScope.notetype)
                    Text("The same deck").tag(Anki_ImportExport_CsvMetadata.MatchScope.notetypeAndDeck)
                }
            } footer: { Text("Notes are compared by their first field.") }
        }
        .safeAreaBar(edge: .bottom) { BigButton("Add notes", symbol: "plus") { Task { await model.run() } } }
        .sheet(isPresented: $picksDeck) {
            DeckPicker(title: "Deck", selected: model.table.deckID) { model.table.deckID = $0.id }
        }
    }

    private var deckName: String {
        switch model.table.deck {
        case .deckID(let id)?: app.deck(id)?.fullName.replacing("::", with: " › ") ?? "Default"
        case .deckName(let name)?: "New: \(name)"
        case .deckColumn(let column)?: "From column \(column)"
        case nil: "Choose"
        }
    }

    private var preview: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                if model.table.columnLabels.contains(where: { !$0.isEmpty }) {
                    GridRow { ForEach(model.table.columnLabels.indices, id: \.self) { Text(model.table.columnLabels[$0]).bold() } }
                }
                ForEach(model.table.preview.prefix(4).indices, id: \.self) { row in
                    GridRow { ForEach(model.table.preview[row].vals.indices, id: \.self) { Text(model.table.preview[row].vals[$0].prefix(60)) } }
                }
            }
            .font(.subheadline)
        }
        .scrollIndicators(.hidden)
    }

    private func column(_ title: String, canBeEmpty: Bool, value: Binding<UInt32>) -> some View {
        Picker(title, selection: value) {
            if canBeEmpty || value.wrappedValue == 0 { Text("Nothing").tag(UInt32(0)) }
            ForEach(model.table.columnLabels.indices, id: \.self) { Text(model.columnName($0)).tag(UInt32($0 + 1)) }
        }
    }
}

// MARK: - Done

private struct ImportDone: View {
    var summary: ImportSummary
    var close: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: summary.touched.isEmpty ? "equal.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 64)).foregroundStyle(Palette.accent).symbolEffect(.bounce, value: summary).padding(.top, 48)
                Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 10) {
                    if !summary.added.isEmpty, !summary.updated.isEmpty { line("arrow.clockwise", "\(summary.updated.count.formatted()) notes updated") }
                    if summary.same > 0 { line("equal", "\(summary.same.formatted()) you already had") }
                    ForEach(summary.skipped.sorted { $0.key < $1.key }, id: \.key) { reason, count in line("minus.circle", "\(count.formatted()) left out: \(reason)") }
                }
                .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 0) {
                if let deck = summary.deck, let node = app.deck(deck), node.counts.total > 0 {
                    BigButton("Study \(node.name)", symbol: "play.fill") { close(); Task { try? await Task.sleep(for: .milliseconds(450)); await app.startStudying(deck) } }
                }
                HStack {
                    if !summary.touched.isEmpty { Button("Show the notes") { show() } }
                    Button("Done", action: close)
                }
                .buttonStyle(.glass).controlSize(.large).padding(.bottom, 10)
            }
        }
        .sensoryFeedback(.success, trigger: summary, condition: { _, _ in app.settings.haptics })
    }

    private var title: String {
        // Cards, because that is what the preview counted. An update may also bring some.
        if !summary.added.isEmpty { return summary.cards == 1 ? "1 card added" : "\(summary.cards.formatted()) cards added" }
        if !summary.updated.isEmpty { return summary.updated.count == 1 ? "1 note updated" : "\(summary.updated.count.formatted()) notes updated" }
        return "Nothing new in this file"
    }
    private func line(_ symbol: String, _ text: String) -> some View { Label(text, systemImage: symbol).font(.subheadline) }

    private func show() {
        close()
        let notes = summary.touched
        // A search with thousands of ids is slow, and "added today" finds the same notes after a big import.
        app.browseRequest = .search(notes.count <= 300 ? "nid:" + notes.map(String.init).joined(separator: ",") : summary.added.isEmpty ? "edited:1" : "added:1")
        app.tab = .browse
    }
}
