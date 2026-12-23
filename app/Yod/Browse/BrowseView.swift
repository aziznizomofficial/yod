import SwiftUI
import YodCore

struct BrowseView: View {
    @Environment(AppModel.self) private var app
    @State private var model: BrowseModel?

    var body: some View {
        NavigationStack {
            Group {
                if let model { BrowseList(model: model) } else { Color.clear }
            }
            .navigationTitle("Browse")
        }
        .onAppear { if model == nil { model = BrowseModel(app: app) } }
    }
}

private struct BrowseList: View {
    @Bindable var model: BrowseModel
    @Environment(AppModel.self) private var app
    @State private var editMode = EditMode.inactive
    @State private var sheet: Sheet?
    @State private var confirmsDelete = false

    enum Sheet: Identifiable {
        case filters, edit(Int64), info(Int64), deck, tags(adding: Bool), due, replace, changeType(notes: [Int64], from: Int64), export(notes: [Int64])
        var id: String {
            switch self {
            case .changeType: "changeType"
            case .export: "export"
            default: "\(self)"
            }
        }
    }

    var body: some View {
        List(selection: $model.selection) {
            if !model.filters.isEmpty || model.error != nil { header }
            ForEach(model.ids, id: \.self) { id in
                BrowseRow(model: model, id: id)
                    .contentShape(.rect)
                    .onTapGesture { if editMode == .inactive { open(id) } else { toggle(id) } }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { model.selection = [id]; confirmsDelete = true }.tint(.red)
                        Button("Info", systemImage: "info.circle") { info(id) }.tint(.gray)
                    }
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, $editMode)
        .overlay { empty }
        .searchable(text: $model.text, prompt: "Search cards")
        .searchSuggestions { suggestions }
        .searchPresentationToolbarBehavior(.avoidHidingContent) // what was found can be selected and sorted too
        .navigationSubtitle(status)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .toolbar { toolbar }
        .task(id: model.query) {
            // Wait for a pause in typing, but answer everything else at once.
            if model.isLoaded { try? await Task.sleep(for: .milliseconds(120)) }
            if !Task.isCancelled { await model.search() }
        }
        .task(id: app.browseRequest) { follow() }
        .sheet(item: $sheet, content: sheetView)
        .confirmationDialog(deletion, isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.delete(); editMode = .inactive } }
        }
        .onChange(of: editMode) { if editMode == .inactive { model.selection = [] } }
    }

    private var status: String {
        if editMode == .active { return "\(model.selection.count.formatted()) selected" }
        return model.isLoaded ? model.ids.count.named(model.listsNotes ? "note" : "card") : " "
    }

    private var deletion: String {
        let count = model.selection.count
        return count == 1 ? "Delete this note and all its cards?" : "Delete \(model.listsNotes ? "" : "the notes of ")\(count.named(model.listsNotes ? "note" : "card")) and all their cards?"
    }

    private func follow() {
        guard let request = app.browseRequest else { return }
        app.browseRequest = nil
        switch request {
        case .deck(let name):
            model.text = ""
            model.filters = [.init(kind: .deck(name))]
        case .search(let text):
            model.filters = []
            model.text = text
        case .twins(let notes):
            model.text = ""
            model.filters = [.init(kind: .twins(notes))]
        }
    }

    // MARK: Parts

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.filters.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(model.filters) { filter in
                            Button { model.toggle(filter) } label: {
                                Label(filter.title, systemImage: "xmark").font(.subheadline.weight(.medium)).lineLimit(1)
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(Palette.accent)
                            .accessibilityLabel("Remove filter \(filter.title)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let error = model.error { Text(error).font(.footnote).foregroundStyle(.orange) }
        }
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var empty: some View {
        if model.isLoaded, model.ids.isEmpty {
            if model.text.isEmpty, model.filters.isEmpty {
                ContentUnavailableView("No cards yet", systemImage: "rectangle.stack", description: Text("Cards you add or import show up here."))
            } else {
                ContentUnavailableView.search(text: model.text)
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        if model.text.isEmpty, model.filters.isEmpty {
            ForEach([BrowseModel.Filter(kind: .state(.due)), .init(kind: .state(.new)), .init(kind: .added(7)), .init(kind: .forgotten(7)), .init(kind: .marked), .init(kind: .leech)]) { filter in
                Button { model.filters = [filter] } label: { Label(filter.title, systemImage: filter.symbol) }
            }
            Button { sheet = .filters } label: { Label("Decks, tags and more", systemImage: "line.3.horizontal.decrease") }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(editMode == .active ? "Done" : "Select") {
                withAnimation { editMode = editMode == .active ? .inactive : .active }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if editMode == .active {
                Button(model.selection.count == model.ids.count ? "Select none" : "Select all") {
                    model.selection = model.selection.count == model.ids.count ? [] : Set(model.ids)
                }
                actions
            } else {
                Button("Filter", systemImage: model.filters.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") { sheet = .filters }
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    Picker("Sort by", selection: Binding(get: { model.sort }, set: { model.sort = $0; model.reversed = $0.startsReversed })) {
                        ForEach(BrowserSort.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Reverse order", isOn: $model.reversed)
                    Divider()
                    Toggle("One row per note", isOn: $model.showsNotes)
                }
                .disabled(model.showsTwins)
            }
        }
    }

    private var actions: some View {
        Menu("Actions", systemImage: "ellipsis") {
            Button("Move to deck…", systemImage: "folder") { sheet = .deck }
            Menu("Flag", systemImage: "flag") {
                ForEach(CardFlag.allCases) { flag in Button(flag.title) { finish { await model.setFlag(flag) } } }
            }
            Button("Add tags…", systemImage: "tag") { sheet = .tags(adding: true) }
            Button("Remove tags…", systemImage: "tag.slash") { sheet = .tags(adding: false) }
            Divider()
            Button("Suspend", systemImage: "pause.circle") { finish { await model.setSuspended(true) } }
            Button("Unsuspend", systemImage: "play.circle") { finish { await model.setSuspended(false) } }
            Menu("Grade now", systemImage: "checkmark.circle") {
                ForEach(Rating.buttons, id: \.self) { rating in Button(rating.title) { finish { await model.grade(rating) } } }
            }
            Menu("Order of new cards", systemImage: "arrow.up.arrow.down") {
                Button("Learn these first") { finish { await model.lineUp(first: true) } }
                Button("Learn these last") { finish { await model.lineUp(first: false) } }
            }
            Button("Change due date…", systemImage: "calendar") { sheet = .due }
            Button("Start again as new", systemImage: "arrow.counterclockwise") { finish { await model.forget() } }
            Divider()
            Button("Find and replace…", systemImage: "text.magnifyingglass") { sheet = .replace }
            Button("Change note type…", systemImage: "arrow.triangle.swap") { Task { await changeType() } }
            Button("Export…", systemImage: "square.and.arrow.up") { Task { await export() } }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
        }
        .disabled(model.selection.isEmpty)
    }

    private func changeType() async {
        let chosen = Array(model.selection), notesMode = model.listsNotes
        do {
            let (notes, type) = try await app.engine.perform { engine in
                let notes = notesMode ? chosen : try engine.noteIDs(ofCards: chosen)
                var ids = Anki_Notes_NoteIds()
                ids.noteIds = notes
                return (notes, try engine.getSingleNotetypeOfNotes(ids).ntid)
            }
            sheet = .changeType(notes: notes, from: type)
        } catch { app.show(error) }
    }

    private func export() async {
        let chosen = Array(model.selection), notesMode = model.listsNotes
        do {
            sheet = .export(notes: notesMode ? chosen : try await app.engine.perform { try $0.noteIDs(ofCards: chosen) })
        } catch { app.show(error) }
    }

    private func finish(_ work: @escaping () async -> Void) {
        Task {
            await work()
            withAnimation { editMode = .inactive }
        }
    }

    // MARK: Rows

    private func toggle(_ id: Int64) { if model.selection.remove(id) == nil { model.selection.insert(id) } }

    private func open(_ id: Int64) {
        guard !model.listsNotes else { return sheet = .edit(id) }
        Task {
            do { sheet = .edit(try await app.engine.perform { try $0.getCard(.init(id)).noteID }) } catch { app.show(error) }
        }
    }

    private func info(_ id: Int64) {
        guard model.listsNotes else { return sheet = .info(id) }
        Task {
            if let card = try? await app.engine.perform({ try $0.cardIDs(ofNotes: [id]).first }) { sheet = .info(card) }
        }
    }

    @ViewBuilder private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .filters: FilterView(model: model)
        case .edit(let id): NoteEditorView(mode: .edit(note: id))
        case .info(let id): CardInfoView(card: id)
        case .deck: DeckPicker(title: "Move to deck") { deck in finish { await model.move(to: deck.id, name: deck.name) } }
        case .tags(let adding):
            TagPicker(title: adding ? "Add tags" : "Remove tags", selected: []) { tags in finish { await model.setTags(tags, adding: adding) } }
        case .due: DueDateView(count: model.selection.count) { days in finish { await model.setDue(days) } }
        case .export(let notes): ExportView(deck: nil, notes: notes)
        case .changeType(let notes, let type): ChangeNotetypeView(notes: notes, from: type) { withAnimation { editMode = .inactive } }
        case .replace: ReplaceView(count: model.selection.count) { find, new, matchCase, regex in
            finish { await model.replace(find, with: new, matchCase: matchCase, regex: regex) }
        }
        }
    }
}

private struct BrowseRow: View {
    var model: BrowseModel
    var id: Int64
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var row: BrowserItem?

    var body: some View {
        let deck = row?.deck.components(separatedBy: " › ").last
        VStack(alignment: .leading, spacing: 3) {
            if textSize.isAccessibilitySize { // no room for two things side by side
                Text(row?.question.nonEmpty ?? " ").font(.body.weight(.medium)).lineLimit(2)
                Text(row?.answer.nonEmpty ?? " ").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                Text([row?.detail, deck].compactMap(\.self).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            } else {
                line(row?.question, .body.weight(.medium), .primary, row?.detail)
                line(row?.answer, .subheadline, .secondary, deck)
            }
        }
        .padding(.vertical, 2)
        // Flags and marks sit in the margin, so the words line up with the title.
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4).padding(.vertical, 3).offset(x: -11) }
        .opacity(row?.color == .suspended ? 0.5 : 1)
        .task(id: Key(id: id, list: model.shown)) { if let new = await model.row(id) { row = new } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// The words, and at the end of the line something smaller about the card.
    private func line(_ text: String?, _ font: Font, _ color: HierarchicalShapeStyle, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(text?.nonEmpty ?? " ").font(font).foregroundStyle(color).lineLimit(1)
            Spacer(minLength: 0)
            Text(detail ?? "").font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .frame(maxWidth: 150, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        }
    }

    private struct Key: Equatable { var id: Int64; var list: BrowseModel.Query? }

    private var color: Color {
        switch row?.color {
        case .marked: .yellow
        case .suspended: .gray
        case .buried: .brown
        case .flagRed: .red
        case .flagOrange: .orange
        case .flagGreen: .green
        case .flagBlue: .blue
        case .flagPink: .pink
        case .flagTurquoise: .teal
        case .flagPurple: .purple
        default: .clear
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Sheets

private struct FilterView: View {
    @Bindable var model: BrowseModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var tags: [String] = []
    @State private var notetypes: [String] = []
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    Section("Cards") {
                        ForEach(BrowseModel.Filter.State.allCases) { row(.state($0)) }
                    }
                    Section("Lately") {
                        row(.added(1)); row(.added(7)); row(.edited(7)); row(.studied(1)); row(.forgotten(1)); row(.forgotten(7))
                    }
                    Section("Flags and marks") {
                        row(.marked); row(.leech)
                        ForEach(CardFlag.allCases.dropFirst()) { row(.flag($0), color: $0.color) }
                    }
                }
                section("Decks", app.allDecks.map { ($0.fullName.replacing("::", with: " › "), .deck($0.fullName)) })
                section("Tags", tags.map { ($0, .tag($0)) })
                section("Note types", notetypes.map { ($0, .notetype($0)) })
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Decks, tags, note types")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Clear") { model.filters = [] }.disabled(model.filters.isEmpty) }
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
        }
        .task {
            tags = (try? await app.engine.perform { try $0.allTags().vals }) ?? []
            notetypes = (try? await app.engine.perform { try $0.getNotetypeNames().entries.map(\.name) }) ?? []
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [(String, BrowseModel.Filter.Kind)]) -> some View {
        let shown = search.isEmpty ? items : items.filter { $0.0.localizedStandardContains(search) }
        if !shown.isEmpty { Section(title) { ForEach(shown, id: \.0) { row($0.1, title: $0.0) } } }
    }

    private func row(_ kind: BrowseModel.Filter.Kind, title: String? = nil, color: Color = Palette.accent) -> some View {
        let filter = BrowseModel.Filter(kind: kind)
        return Button { model.toggle(filter) } label: {
            HStack {
                Label { Text(title ?? filter.title).foregroundStyle(Color.primary) } icon: { Image(systemName: filter.symbol).foregroundStyle(color) }
                Spacer()
                if model.filters.contains(filter) { Image(systemName: "checkmark").foregroundStyle(.tint).bold() }
            }
        }
        .accessibilityAddTraits(model.filters.contains(filter) ? .isSelected : [])
    }
}

private struct ReplaceView: View {
    var count: Int
    var apply: (String, String, Bool, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""
    @State private var replacement = ""
    @State private var matchCase = false
    @State private var regex = false

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Find", text: $find); TextField("Replace with", text: $replacement) }
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Section { Toggle("Match capital letters", isOn: $matchCase); Toggle("Regular expression", isOn: $regex) }
            }
            .navigationTitle("Find and replace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Replace", systemImage: "checkmark") { apply(find, replacement, matchCase, regex); dismiss() }.disabled(find.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
