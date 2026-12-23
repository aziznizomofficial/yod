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
    /// change, so `undoLabel` and `undoChange` look past it. Undoing it in the middle of a session would show
    /// cards of another deck.
    public func select(deck: Int64) throws {
        guard try getCurrentDeck().id != deck else { return }
        try setCurrentDeck(.init(deck))
        let label = try getUndoStatus().undo
        selectLabel.withLock { $0 = label }
    }

    /// What Undo would take back, or nil when there is nothing.
    public func undoLabel() throws -> String? {
        let label = try getUndoStatus().undo
        return label.isEmpty || label == selectLabel.withLock({ $0 }) ? nil : label
    }

    /// Undo the last change and say what it was. Nil when there is nothing to undo.
    public func undoChange() throws -> String? {
        while let select = selectLabel.withLock({ $0 }), try getUndoStatus().undo == select { try undo() }
        guard try undoLabel() != nil else { return nil }
        return try undo().operation
    }

    // MARK: Cards outside a study session

    /// The next card of any deck. The deck being studied, the undo history and the queue stay as they are.
    public func nextCard(in deck: Int64) throws -> TextCard? {
        let isElsewhere = try getCurrentDeck().id != deck
        if isElsewhere { try select(deck: deck) }
        defer { if isElsewhere { _ = try? undo() } }
        guard let item = try nextStudyItem() else { return nil }
        let picture = item.card.question.firstMatch(of: #/<img[^>]*?\ssrc=["']?([^"'\s>]+)/#).map { String($0.1) }
        return TextCard(id: item.id, deck: deck, deckName: item.deckName, front: item.card.questionText, back: item.card.answerText,
                        intervals: item.intervals, counts: item.counts, picture: picture?.removingPercentEncoding)
    }

    /// Answer a card from outside a study session. Returns false when it is no longer the next card of its deck, for
    /// example because it was answered in the app a moment ago.
    public func answer(card id: Int64, in deck: Int64, _ rating: Anki_Scheduler_CardAnswer.Rating, milliseconds: UInt32) throws -> Bool {
        let current = try getCurrentDeck().id
        try select(deck: deck)
        defer { try? select(deck: current) }
        var request = Anki_Scheduler_GetQueuedCardsRequest()
        request.fetchLimit = 1
        guard let next = try getQueuedCards(request).cards.first, next.card.id == id else { return false }
        try answerCard(next.answer(rating, milliseconds: milliseconds))
        return true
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
