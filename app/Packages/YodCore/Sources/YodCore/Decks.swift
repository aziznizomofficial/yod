import Foundation

/// A card as plain text, for places that cannot show a web page: widgets, Siri and Shortcuts.
public struct TextCard: Sendable, Equatable {
    public var id: Int64
    public var deck: Int64
    public var deckName: String
    public var front: String
    public var back: String
    public var intervals: [String]
    public var counts: Counts
    /// The first picture on the front, by its name in the media folder.
    public var picture: String?
}

extension Engine {
    // MARK: Choosing a deck

    /// Make `deck` the one being studied. Anki records this as a step to undo, but people do not think of it as a
    /// change, and undoing it in the middle of a session would show cards of another deck. So the step is taken back
    /// at once, after which the engine builds its queue anew, and the choice is stored without one.
    public func select(deck: Int64) throws {
        guard try getCurrentDeck().id != deck else { return }
        try getDeck(.init(deck)) // throws when the deck is gone
        // The engine adds no step when the same deck was already stored.
        guard try setCurrentDeck(.init(deck)).config else { return }
        try undo()
        var choice = Anki_Config_SetConfigJsonRequest()
        choice.key = "curDeck"
        choice.valueJson = Data("\(deck)".utf8)
        try setConfigJson(choice)
    }

    /// Do something in another deck, then go back to the one being studied.
    private func visit<T>(_ deck: Int64, _ work: () throws -> T) throws -> T {
        let current = try getCurrentDeck().id
        try select(deck: deck)
        defer { try? select(deck: current) }
        return try work()
    }

    /// The name of an empty step that marks where a study session began.
    private static let sessionStart = "Yod session"

    /// Study `deck`. Undo in the session reaches back to this point, not to what was done before it.
    public func beginSession(in deck: Int64) throws {
        try select(deck: deck)
        if try getUndoStatus().undo != Self.sessionStart { try addCustomUndoEntry(.init(Self.sessionStart)) }
    }

    /// What Undo would take back, or nil when there is nothing, or nothing in this session.
    public func undoLabel() throws -> String? {
        let label = try getUndoStatus().undo
        return label.isEmpty || label == Self.sessionStart ? nil : label
    }

    /// Undo the last change, whenever it was, and say what it was. With a `name`, only if that change is still the last
    /// one. Nil when nothing was undone.
    public func undoChange(named name: String? = nil) throws -> String? {
        while try getUndoStatus().undo == Self.sessionStart { try undo() }
        guard let label = try undoLabel(), name == nil || label == name else { return nil }
        return try undo().operation
    }

    /// Run a change so that Undo takes all of it back at once, under this name. False when there is nothing to take back,
    /// because nothing changed or Anki cannot undo it. A change that fails half-way is taken back right here.
    public func asOneStep(_ name: String, _ work: (Engine) throws -> Void) throws -> Bool {
        try asOneStep(name) { engine, _ in try work(engine) }
    }

    /// The same for long work, which has to call `join` now and then: Anki remembers only the last thirty steps.
    public func asOneStep(_ name: String, _ work: (Engine, _ join: () throws -> Void) throws -> Void) throws -> Bool {
        let mark = try addCustomUndoEntry(.init(name))
        var hasChanges = false, isWhole = true
        func join() throws {
            guard try getUndoStatus().undo != name else { return } // nothing but the mark itself
            hasChanges = true
            if (try? mergeUndoEntries(mark)) == nil { isWhole = false }
        }
        do {
            try work(self, join)
            try join()
        } catch {
            while let top = try? getUndoStatus().undo, !top.isEmpty, (try? undo()) != nil, top != name {}
            throw error
        }
        if !hasChanges { try undo() }
        return hasChanges && isWhole
    }

    // MARK: Cards outside a study session

    /// The next card of any deck. The deck being studied and the undo history stay as they are. One that only works in the
    /// app has neither text nor picture.
    public func nextCard(in deck: Int64) throws -> TextCard? {
        guard let item = try visit(deck, nextStudyItem) else { return nil }
        var card = TextCard(id: item.id, deck: deck, deckName: item.deckName, front: item.card.questionText, back: item.card.answerText,
                            intervals: item.intervals, counts: item.counts)
        if item.card.hidesParts { (card.front, card.back) = ("", "") } else {
            let picture = item.card.question.firstMatch(of: #/<img[^>]*?\ssrc=["']?([^"'\s>]+)/#).map { String($0.1) }
            card.picture = picture?.removingPercentEncoding
        }
        return card
    }

    /// Answer a card from outside a study session. Returns false when it is no longer the next card of its deck, for
    /// example because it was answered in the app a moment ago.
    public func answer(card id: Int64, in deck: Int64, _ rating: Anki_Scheduler_CardAnswer.Rating, milliseconds: UInt32) throws -> Bool {
        try visit(deck) {
            var request = Anki_Scheduler_GetQueuedCardsRequest()
            request.fetchLimit = 1
            guard let next = try getQueuedCards(request).cards.first, next.card.id == id else { return false }
            try answerCard(next.answer(rating, milliseconds: milliseconds))
            return true
        }
    }

    /// Add a note with these fields. Extra fields stay empty.
    @discardableResult
    public func addNote(_ fields: [String], type: Int64, deck: Int64, tags: [String] = []) throws -> Int64 {
        var note = try newNote(.init(type))
        for (i, text) in fields.enumerated() where i < note.fields.count { note.fields[i] = text }
        note.tags = tags
        var request = Anki_Notes_AddNoteRequest()
        request.note = note
        request.deckID = deck
        return try addNote(request).noteID
    }

    /// The note type to use for a plain front and back: the one used last if it has two fields or more, else any "Basic".
    public func plainNotetype() throws -> Int64 {
        let current = try? defaultsForAdding(.init()).notetypeID
        if let current, let type = try? getNotetype(.init(current)), type.config.kind != .cloze, type.fields.count >= 2 { return current }
        for entry in try getNotetypeNames().entries {
            let type = try getNotetype(.init(entry.id))
            if type.config.kind != .cloze, type.fields.count >= 2 { return entry.id }
        }
        throw EngineError(kind: .notFoundError, message: "There is no note type with a front and a back.")
    }
}

extension Anki_Cards_Card {
    /// The deck a card belongs to, also while it sits in a filtered one.
    public var homeDeck: Int64 { originalDeckID != 0 ? originalDeckID : deckID }
}
