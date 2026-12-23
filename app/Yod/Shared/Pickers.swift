import PhotosUI
import SwiftUI
import YodCore

/// A row that opens something to choose from: its value looks like it can be changed.
struct ChoiceRow: View {
    var title: String
    var value: String
    var action: () -> Void

    init(_ title: String, value: String, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LabeledContent { Text(value).foregroundStyle(Palette.accent) } label: { Text(title).foregroundStyle(Color.primary) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
    }
}

struct DeckPicker: View {
    var title: String
    var selected: Int64?
    var choose: (DeckNode) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    init(title: String, selected: Int64? = nil, choose: @escaping (DeckNode) -> Void) {
        self.title = title
        self.selected = selected
        self.choose = choose
    }

    var body: some View {
        NavigationStack {
            List {
                let decks = app.allDecks.filter { !$0.isFiltered && (search.isEmpty || $0.fullName.localizedStandardContains(search)) }
                ForEach(decks) { deck in
                    Button { choose(deck); dismiss() } label: {
                        HStack {
                            Text(deck.fullName.replacing("::", with: " › ")).foregroundStyle(Color.primary)
                            Spacer()
                            if deck.id == selected { Image(systemName: "checkmark").foregroundStyle(.tint).bold() }
                        }
                    }
                }
                let new = search.trimmingCharacters(in: .whitespaces)
                if !new.isEmpty, !decks.contains(where: { $0.fullName.caseInsensitiveCompare(new) == .orderedSame }) {
                    Button { create(new) } label: { Label("Create “\(new)”", systemImage: "plus") }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find or create a deck")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
        .halfSheet()
    }

    private func create(_ name: String) {
        Task {
            guard await app.change(nil, { try $0.reveal(deck: $0.deck(named: name)) }) else { return }
            if let deck = app.allDecks.first(where: { $0.fullName.caseInsensitiveCompare(name) == .orderedSame }) { choose(deck); dismiss() }
        }
    }
}

struct TagPicker: View {
    var title: String
    @State var selected: [String]
    var save: ([String]) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var all: [String] = []
    @State private var search = ""

    init(title: String, selected: [String], save: @escaping ([String]) -> Void) {
        self.title = title
        _selected = State(initialValue: selected)
        self.save = save
    }

    /// Anki separates tags with spaces, so a space inside a new tag becomes an underscore.
    private var typed: String { search.trimmingCharacters(in: .whitespaces).replacing(" ", with: "_") }

    var body: some View {
        NavigationStack {
            List {
                if !selected.isEmpty {
                    Section("Chosen") {
                        ForEach(selected, id: \.self) { tag in
                            Button { selected.removeAll { $0 == tag } } label: {
                                HStack { Text(tag).foregroundStyle(Color.primary); Spacer(); Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                Section(all.isEmpty ? "" : "Tags") {
                    if !typed.isEmpty, !all.contains(typed), !selected.contains(typed) {
                        Button { add(typed) } label: { Label("Create “\(typed)”", systemImage: "plus") }
                    }
                    ForEach(all.filter { !selected.contains($0) && (search.isEmpty || $0.localizedStandardContains(typed)) }, id: \.self) { tag in
                        Button(tag) { add(tag) }.foregroundStyle(Color.primary)
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find or create a tag")
            .searchPresentationToolbarBehavior(.avoidHidingContent) // "Done" has to stay in sight
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit(of: .search) { if !typed.isEmpty { add(typed) } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { save(selected); dismiss() } }
            }
        }
        .task { all = (try? await app.engine.perform { try $0.allTags().vals }) ?? [] }
    }

    private func add(_ tag: String) {
        if !selected.contains(tag) { selected.append(tag) }
        search = ""
    }
}

extension PhotosPickerItem {
    /// The picture itself. One that is only in iCloud has to come from there first.
    func picture() async throws -> Data {
        if let data = try? await loadTransferable(type: Data.self) { return data }
        throw PlainError("This picture could not be loaded. If it is in iCloud, check your connection.")
    }
}

/// The button that closes a sheet without saving. Where that would throw something away, it asks first.
struct CancelButton: View {
    var title = "Cancel"
    var question = "Leave without saving your changes?"
    var discard = "Discard changes"
    var save: (() -> Void)?
    var isChanged: () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var asks = false

    var body: some View {
        Button(title, systemImage: "xmark") { Task { if await isChanged() { asks = true } else { dismiss() } } }
            .confirmationDialog(question, isPresented: $asks, titleVisibility: .visible) {
                Button(discard, role: .destructive) { dismiss() }
                if let save { Button("Save", action: save) }
            }
    }
}

extension View {
    /// `disabled` for a button in a form. There iOS would write its words in black, like ordinary text.
    func unavailable(_ isUnavailable: Bool) -> some View {
        disabled(isUnavailable)
            .foregroundStyle(isUnavailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            .listItemTint(isUnavailable ? .fixed(.secondary) : nil)
    }

    /// A sheet that opens at half height. Solid, because bright buttons behind it would shine through the glass.
    func halfSheet() -> some View {
        presentationDetents([.medium, .large]).presentationBackground(Color(.systemGroupedBackground))
    }
}
