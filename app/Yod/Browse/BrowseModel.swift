import SwiftUI
import YodCore

/// The state of the card browser: what is searched, what was found, what is selected.
@Observable
final class BrowseModel {
    struct Filter: Equatable, Identifiable {
        enum Kind: Equatable {
            case deck(String), tag(String), notetype(String), flag(CardFlag), state(State), added(UInt32), edited(UInt32), studied(UInt32), forgotten(UInt32), marked, leech, twins([Int64]), imported([Int64])
        }
        enum State: String, CaseIterable, Identifiable {
            case new, learning, review, due, suspended, buried
            var id: Self { self }
        }
        var kind: Kind
        var id: String {
            switch kind {
            case .twins: "twins"
            case .imported: "imported"
            default: "\(kind)"
            }
        }

        var title: String {
            switch kind {
            case .deck(let name): name.components(separatedBy: "::").last ?? name
            case .tag(let name): "#\(name)"
            case .notetype(let name): name
            case .flag(let flag): flag == .none ? "No flag" : "\(flag.title) flag"
            case .state(let state): state.rawValue.capitalized
            case .added(let days): days == 1 ? "Added today" : "Added in \(days) days"
            case .edited(let days): days == 1 ? "Edited today" : "Edited in \(days) days"
            case .studied(let days): days == 1 ? "Studied today" : "Studied in \(days) days"
            case .forgotten(let days): days == 1 ? "Forgotten today" : "Forgotten in \(days) days"
            case .marked: "Marked"
            case .leech: "Cards I keep forgetting"
            case .twins: "Twice"
            case .imported: "Just imported"
            }
        }

        var symbol: String {
            switch kind {
            case .deck: "rectangle.stack"
            case .tag, .leech: "tag"
            case .notetype: "doc.text"
            case .flag: "flag.fill"
            case .state: "circle.lefthalf.filled"
            case .marked: "star.fill"
            case .added: "plus.circle"
            case .edited: "pencil.circle"
            case .studied, .forgotten: "clock"
            case .twins: "doc.on.doc"
            case .imported: "square.and.arrow.down"
            }
        }

        nonisolated static func fill(_ node: inout Anki_Search_SearchNode, with kind: Kind) {
            switch kind {
            case .deck(let name): node.deck = name
            case .tag(let name): node.tag = name
            case .notetype(let name): node.note = name
            case .flag(let flag): node.flag = flag == .none ? .none : .init(rawValue: Int(flag.rawValue) + 1) ?? .any
            case .state(let state):
                node.cardState = switch state {
                case .new: .new
                case .learning: .learn
                case .review: .review
                case .due: .due
                case .suspended: .suspended
                case .buried: .buried
                }
            case .added(let days): node.addedInDays = days
            case .edited(let days): node.editedInDays = days
            case .studied(let days):
                node.rated.days = days
                node.rated.rating = .any
            case .forgotten(let days):
                node.rated.days = days
                node.rated.rating = .again
            case .marked: node.tag = "marked"
            case .leech: node.tag = "leech"
            case .twins(let notes), .imported(let notes): node.nids.ids = notes
            }
        }
    }

    let app: AppModel
    var text = ""
    var filters: [Filter] = []
    var sort: BrowserSort { didSet { UserDefaults.standard.set(sort.rawValue, forKey: "browseSort") } }
    var reversed: Bool { didSet { UserDefaults.standard.set(reversed, forKey: "browseReversed") } }
    var showsNotes: Bool { didSet { UserDefaults.standard.set(showsNotes, forKey: "browseNotes") } }

    private(set) var ids: [Int64] = []
    /// What the list is the answer to. `query` may be ahead of it for a moment.
    private(set) var shown: Query?
    /// Whether the ids in the list are those of notes.
    var listsNotes: Bool { shown?.notes ?? showsNotes }
    private(set) var error: String?
    private(set) var isLoaded = false
    var selection: Set<Int64> = []
    @ObservationIgnored private var rows: [Int64: BrowserItem] = [:]
    @ObservationIgnored private var generation = 0

    init(app: AppModel) {
        self.app = app
        let store = UserDefaults.standard
        sort = store.string(forKey: "browseSort").flatMap(BrowserSort.init) ?? .created
        reversed = store.object(forKey: "browseReversed") as? Bool ?? true
        showsNotes = store.bool(forKey: "browseNotes")
    }

    struct Query: Equatable {
        var text: String, filters: [Filter], sort: BrowserSort, reversed: Bool, notes: Bool, changes: Int
    }
    var query: Query {
        Query(text: text, filters: filters, sort: showsTwins ? .sortField : sort, reversed: !showsTwins && reversed,
              notes: showsTwins || showsNotes, changes: app.changes)
    }
    var showsTwins: Bool { twins != nil }
    /// The notes that are there twice, when they are what is looked at.
    private var twins: [Int64]? { filters.lazy.compactMap { if case .twins(let notes) = $0.kind { notes } else { nil } }.first }

    func search() async {
        generation += 1
        let mine = generation
        let query = query
        let kinds = filters.map(\.kind), twins = twins
        do {
            let found = try await app.engine.perform { engine in
                var parts = try kinds.map { kind in try engine.searchText { Filter.fill(&$0, with: kind) } }
                let typed = query.text.trimmingCharacters(in: .whitespaces)
                if !typed.isEmpty { parts.append(parts.isEmpty ? typed : "(\(typed))") }
                let search = parts.joined(separator: " ")
                var found = query.notes
                    ? try engine.searchNotes(search, column: query.sort.rawValue, reverse: query.reversed)
                    : try engine.searchCards(search, column: query.sort.rawValue, reverse: query.reversed)
                if let twins { found = twins.filter(Set(found).contains) } // so that those that belong together stay together
                try engine.prepareBrowser(notes: query.notes) // last, because after a search that fails the old list stays
                return found
            }
            guard mine == generation else { return }
            rows = [:]
            ids = found
            shown = query
            error = nil
            selection.formIntersection(found)
        } catch {
            guard mine == generation else { return }
            // Half-typed searches are often invalid. Keep the last results and explain quietly.
            self.error = error.localizedDescription
        }
        isLoaded = true
    }

    func row(_ id: Int64) async -> BrowserItem? {
        if let row = rows[id] { return row }
        guard let list = shown, let row = try? await app.engine.perform({ try $0.browserItem(id, isNote: list.notes, sort: list.sort) }) else { return nil }
        guard shown == list else { return nil } // a new list is there, and asks for its rows itself
        rows[id] = row
        return row
    }

    func toggle(_ filter: Filter) {
        if let index = filters.firstIndex(of: filter) { filters.remove(at: index) } else { filters.append(filter) }
    }

    // MARK: Acting on the selection

    private struct Targets: Sendable { var cards: [Int64]; var notes: [Int64] }

    private func act(_ message: @escaping (Int) -> String, _ work: @escaping @Sendable (Engine, [Int64], [Int64]) throws -> Void) async {
        let chosen = Array(selection), notesMode = listsNotes
        let done = await app.change(message(chosen.count)) { engine in
            let cards = notesMode ? try engine.cardIDs(ofNotes: chosen) : chosen
            let notes = notesMode ? chosen : try engine.noteIDs(ofCards: chosen)
            try work(engine, cards, notes)
        }
        if done { selection = [] }
    }

    private var noun: (Int) -> String { listsNotes ? { $0.named("note") } : { $0.named("card") } }

    func move(to deck: Int64, name: String) async {
        await act({ [noun] in "\(noun($0)) moved to \(name)" }) { engine, cards, _ in
            var request = Anki_Cards_SetDeckRequest()
            request.cardIds = cards
            request.deckID = deck
            try engine.setDeck(request)
        }
    }

    func setSuspended(_ on: Bool) async {
        await act({ [noun] in "\(noun($0)) \(on ? "suspended" : "active again")" }) { engine, cards, _ in
            if on { return try engine.buryOrSuspend(cards: cards, .suspend) }
            var request = Anki_Cards_CardIds()
            request.cids = cards
            try engine.restoreBuriedAndSuspendedCards(request)
        }
    }

    func setFlag(_ flag: CardFlag) async {
        await act({ [noun] in flag == .none ? "Flag removed from \(noun($0))" : "\(noun($0)) flagged" }) { engine, cards, _ in
            try engine.setFlag(flag, cards: cards)
        }
    }

    func setTags(_ tags: [String], adding: Bool) async {
        await act({ [noun] in "Tags \(adding ? "added to" : "removed from") \(noun($0))" }) { engine, _, notes in
            var request = Anki_Tags_NoteIdsAndTagsRequest()
            request.noteIds = notes
            request.tags = tags.joined(separator: " ")
            if adding { try engine.addNoteTags(request) } else { try engine.removeNoteTags(request) }
        }
    }

    func grade(_ rating: Rating) async { await act({ [noun] in "\(noun($0)) graded \(rating.title)" }) { try $0.grade(cards: $1, rating); _ = $2 } }
    func forget() async { await act({ [noun] in "\(noun($0)) \($0 == 1 ? "starts" : "start") again as new" }) { try $0.forget(cards: $1); _ = $2 } }
    func setDue(_ days: String) async { await act({ [noun] in "Due date changed for \(noun($0))" }) { try $0.setDue(cards: $1, days: days); _ = $2 } }
    func delete() async { await act({ [noun] in "\(noun($0)) deleted" }) { engine, _, notes in try engine.remove(notes: notes) } }

    /// New cards that should be learned before or after all others, in the order of the list.
    func lineUp(first: Bool) async {
        let chosen = ids.filter(selection.contains), notesMode = listsNotes
        let done = await app.apply { engine in
            let cards = notesMode ? try chosen.flatMap { try engine.cardsOfNote(.init($0)).cids } : chosen
            let step = first ? "Learn first" : "Learn last"
            var line = Engine.LinedUp()
            let canUndo = try engine.asOneStep(step) { line = try $0.line(up: cards, first: first) }
            guard line.moved > 0 else {
                return line.random == 0 ? Toast(text: "Only new cards wait in line", symbol: "info.circle")
                    : Toast(text: "This deck takes new cards at random. Its options can change that.", symbol: "shuffle")
            }
            let decks = line.decks.map { $0.components(separatedBy: "::").last! }.formatted(.list(type: .or).locale(.init(identifier: "en")))
            return Toast(text: "\(line.moved.named("new card")) \(line.moved == 1 ? "comes" : "come") \(first ? "first" : "last")"
                + (decks.isEmpty ? "" : " when you open \(decks)"), undo: canUndo ? step : nil)
        }
        if done { selection = [] }
    }

    func replace(_ find: String, with replacement: String, matchCase: Bool, regex: Bool) async {
        let chosen = Array(selection), notesMode = listsNotes
        await app.apply { engine in
            var count = 0
            let canUndo = try engine.asOneStep("Find and replace") { engine in
                var request = Anki_Search_FindAndReplaceRequest()
                request.nids = notesMode ? chosen : try engine.noteIDs(ofCards: chosen)
                request.search = find
                request.replacement = replacement
                request.matchCase = matchCase
                request.regex = regex
                count = Int(try engine.findAndReplace(request).count)
            }
            return Toast(text: "\(count.named("note")) changed", undo: canUndo ? "Find and replace" : nil)
        }
    }
}
