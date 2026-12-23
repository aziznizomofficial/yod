import SwiftUI
import YodCore

/// A temporary deck filled by a search. Pass 0 to make a new one.
struct FilteredDeckView: View {
    var deck: Int64
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Anki_Decks_FilteredDeckForUpdate?
    @State private var original: Anki_Decks_FilteredDeckForUpdate?
    @State private var orders: [String] = []
    @State private var matches: [Int] = [0, 0]

    var body: some View {
        NavigationStack {
            Form {
                if let draft {
                    Section("Name") { TextField("Name", text: bound(\.name)) }
                    ForEach(draft.config.searchTerms.indices, id: \.self, content: term)
                    if draft.config.searchTerms.count < 2 {
                        Button("Add a second filter", systemImage: "plus") { addTerm() }
                    }
                    Section {
                        Toggle("Answers change when cards are due", isOn: bound(\.config.reschedule))
                        if !draft.config.reschedule {
                            NumberRow("Again shows it after", value: bound(\.config.previewAgainSecs), unit: "seconds")
                            NumberRow("Hard shows it after", value: bound(\.config.previewHardSecs), unit: "seconds")
                            NumberRow("Good shows it after", value: bound(\.config.previewGoodSecs), unit: "seconds")
                        }
                        Toggle("Create it even when nothing matches", isOn: bound(\.allowEmpty))
                    } footer: {
                        Text(draft.config.reschedule ? "The cards return to their own decks once they are answered." : "Good for cramming: your schedule stays as it is. 0 seconds sends the card home.")
                    }
                }
            }
            .navigationTitle(deck == 0 ? "New filtered deck" : "Edit filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CancelButton { draft != original } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(deck == 0 ? "Create" : "Rebuild", systemImage: "checkmark") { save() }.disabled(draft == nil)
                }
            }
        }
        .interactiveDismissDisabled(draft != original)
        .task {
            let deck = deck
            do { (draft, orders) = try await app.engine.perform { (try $0.getOrCreateFilteredDeck(.init(deck)), try $0.filteredDeckOrderLabels().vals.map(\.strippingIsolates)) } }
            catch { app.show(error); dismiss() }
            original = draft
        }
        .task(id: draft?.config.searchTerms.map(\.search)) { await count() }
    }

    private func bound<T>(_ path: WritableKeyPath<Anki_Decks_FilteredDeckForUpdate, T>) -> Binding<T> {
        Binding(get: { draft![keyPath: path] }, set: { draft?[keyPath: path] = $0 })
    }

    @ViewBuilder private func term(_ i: Int) -> some View {
        Section {
            TextField("Search", text: bound(\.config.searchTerms[i].search), axis: .vertical)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(Self.examples, id: \.0) { title, search in
                        Button(title) { add(search, to: i) }.buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline)
                    }
                    Menu("Deck") {
                        ForEach(app.allDecks.filter { !$0.isFiltered }) { node in
                            Button(node.fullName.replacing("::", with: " › ")) {
                                Task { if let text = try? await app.engine.perform({ try $0.searchText { $0.deck = node.fullName } }) { add(text, to: i) } }
                            }
                        }
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).font(.subheadline)
                }
            }
            .scrollIndicators(.hidden)
            NumberRow("Cards at most", value: bound(\.config.searchTerms[i].limit), in: 1...9999)
            Picker("Order", selection: bound(\.config.searchTerms[i].order)) {
                ForEach(Array(orders.enumerated()), id: \.offset) { index, label in
                    if let order = Anki_Decks_Deck.Filtered.SearchTerm.Order(rawValue: index) { Text(label == "Order due" ? "In due order" : label).tag(order) }
                }
            }
            if i > 0 { Button("Remove this filter", role: .destructive) { draft?.config.searchTerms.remove(at: i) } }
        } header: { Text(i == 0 ? "Cards" : "And also") } footer: { Text("Matching: \((matches[safe: i] ?? 0).named("card")).") }
    }

    private static let examples = [("Due", "is:due"), ("New", "is:new"), ("Forgotten this week", "rated:7:1"), ("Marked", "tag:marked"), ("Hard ones", "prop:lapses>3"), ("Added this week", "added:7")]

    private func add(_ text: String, to i: Int) {
        guard var search = draft?.config.searchTerms[safe: i]?.search else { return }
        search += search.isEmpty || search.hasSuffix(" ") ? text : " " + text
        draft?.config.searchTerms[i].search = search
    }

    private func addTerm() {
        var term = Anki_Decks_Deck.Filtered.SearchTerm()
        term.limit = 100
        term.order = .due
        draft?.config.searchTerms.append(term)
    }

    private func count() async {
        guard let terms = draft?.config.searchTerms.map(\.search) else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        var counts: [Int] = []
        for term in terms {
            // The same cards Anki leaves out when it builds the deck.
            counts.append((try? await app.engine.perform { try $0.searchCards("(\(term.isEmpty ? "deck:*" : term)) -is:suspended -is:buried -deck:filtered").count }) ?? 0)
        }
        if !Task.isCancelled { matches = counts }
    }

    private func save() {
        guard let draft else { return }
        Task {
            if await app.change(deck == 0 ? "Deck created" : "Deck rebuilt", { _ = try $0.addOrUpdateFilteredDeck(draft) }) { dismiss() }
        }
    }
}
