import Foundation
import Testing
@testable import YodCore

@Suite struct DeckTests {
    @Test func undoInASessionStopsWhereTheSessionBegan() throws {
        let box = try Sandbox()
        try box.add("Basic", ["a", "1"], deck: "A")
        try box.add("Basic", ["b", "2"], deck: "B")
        let a = try box.engine.deck(named: "A"), b = try box.engine.deck(named: "B")
        try box.engine.beginSession(in: a)
        #expect(try box.engine.undoLabel() == nil, "a session starts with nothing to undo")
        let item = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(item.queued.answer(.good, milliseconds: 900))
        #expect(try box.engine.undoLabel() != nil)
        try box.engine.undo()
        #expect(try box.engine.undoLabel() == nil && box.engine.getCurrentDeck().id == a)
        #expect(try box.engine.nextStudyItem()?.id == item.id)

        // A note added in between, then the same deck once more.
        try box.add("Basic", ["c", "3"], deck: "B")
        try box.engine.beginSession(in: a)
        #expect(try box.engine.undoLabel() == nil, "the new note is not this session's business")

        // On the home screen the last real change is found behind any number of sessions.
        try box.engine.beginSession(in: b)
        try box.engine.beginSession(in: a)
        #expect(try box.engine.undoChange() != nil)
        #expect(try box.engine.searchNotes("").count == 2 && box.engine.searchNotes("front:c").isEmpty)
    }

    /// A widget or a link from before may still ask for a deck that is gone.
    @Test func aDeckThatIsGoneIsRefusedAndUndoStaysExact() throws {
        let box = try Sandbox()
        try box.add("Basic", ["old", "1"], deck: "Old")
        let old = try box.engine.deck(named: "Old")
        try box.engine.select(deck: old)
        var gone = Anki_Decks_DeckIds()
        gone.dids = [old]
        try box.engine.removeDecks(gone)
        for word in ["one", "two", "three"] { try box.add("Basic", [word, "x"], deck: "Words") }

        #expect(throws: EngineError.self) { try box.engine.select(deck: old) }
        #expect(throws: EngineError.self) { try box.engine.nextCard(in: old) }
        #expect(try box.engine.undoChange() != nil)
        #expect(try box.engine.searchNotes("").count == 2, "one Undo takes back one note")
    }

    @Test func movingCardsAndChoosingDecksAreToldApart() throws {
        let box = try Sandbox()
        try box.add("Basic", ["a", "1"], deck: "A")
        let b = try box.engine.deck(named: "B")
        try box.engine.select(deck: b)
        var move = Anki_Cards_SetDeckRequest()
        move.cardIds = try box.engine.searchCards("deck:A")
        move.deckID = b
        try box.engine.setDeck(move)
        try box.engine.select(deck: box.engine.deck(named: "A"))
        #expect(try box.engine.undoChange() != nil)
        #expect(try box.engine.searchCards("deck:A").count == 1 && box.engine.searchNotes("").count == 1)
    }

    // MARK: One step for Undo

    @Test func aChangeOfSeveralPartsIsOneStep() throws {
        let box = try Sandbox()
        try box.add("Basic", ["old", "1"])
        let done = try box.engine.asOneStep("Two notes added") { engine in
            for word in ["a", "b"] { try engine.addNote([word, ""], type: engine.plainNotetype(), deck: 1) }
        }
        #expect(try done && box.engine.searchNotes("").count == 3 && box.engine.undoLabel() == "Two notes added")
        #expect(try box.engine.undoChange(named: "Two notes added") == "Two notes added")
        #expect(try box.engine.searchNotes("").count == 1)
    }

    @Test func aChangeThatChangesNothingIsNoStep() throws {
        let box = try Sandbox()
        try box.add("Basic", ["old", "1"])
        let before = try box.engine.undoLabel()
        #expect(try !box.engine.asOneStep("Deck created") { _ = try $0.deck(named: "Default") })
        #expect(try box.engine.undoLabel() == before && box.engine.undoChange(named: "Deck created") == nil)
        #expect(try box.engine.searchNotes("").count == 1, "the note from before is not touched")
    }

    @Test func aChangeThatFailsHalfWayLeavesNothingBehind() throws {
        let box = try Sandbox()
        try box.add("Basic", ["old", "1"])
        let before = try box.engine.undoLabel()
        #expect(throws: EngineError.self) {
            try box.engine.asOneStep("Moved") { engine in
                try engine.addNote(["new", ""], type: engine.plainNotetype(), deck: 1)
                try engine.getNote(.init(1))
            }
        }
        #expect(try box.engine.searchNotes("").count == 1 && box.engine.undoLabel() == before)
    }

    @Test func aMessageOnlyTakesBackItsOwnChange() throws {
        let box = try Sandbox()
        #expect(try box.engine.asOneStep("Note added") { try $0.addNote(["a", ""], type: $0.plainNotetype(), deck: 1) })
        try box.add("Basic", ["later", "1"])
        #expect(try box.engine.undoChange(named: "Note added") == nil && box.engine.searchNotes("").count == 2)
    }

    @Test func undoWithNothingToUndo() throws {
        let box = try Sandbox()
        #expect(try box.engine.undoLabel() == nil && box.engine.undoChange() == nil)
    }

    @Test func aWidgetReadsAndAnswersWithoutDisturbingTheSession() throws {
        let box = try Sandbox()
        for i in 0..<3 { try box.add("Basic", ["a\(i)", "<b>\(i)</b>"], deck: "A") }
        try box.add("Basic", ["<img src=\"dot%20one.png\">كتاب", "kitob"], deck: "B")
        let a = try box.engine.deck(named: "A"), b = try box.engine.deck(named: "B")
        try box.engine.select(deck: a)
        let session = try #require(try box.engine.nextStudyItem())
        let before = try box.engine.getUndoStatus().undo

        let card = try #require(try box.engine.nextCard(in: b))
        #expect(card.front == "كتاب" && card.back == "kitob" && card.picture == "dot one.png")
        #expect(card.intervals.count == 4 && card.counts.new == 1)
        #expect(try box.engine.getCurrentDeck().id == a && box.engine.getUndoStatus().undo == before)
        #expect(try box.engine.nextStudyItem()?.id == session.id)

        #expect(try box.engine.answer(card: card.id, in: b, .easy, milliseconds: 1200))
        #expect(try !box.engine.answer(card: card.id, in: b, .easy, milliseconds: 1200), "a second tap does nothing")
        #expect(try box.engine.nextCard(in: b) == nil)
        #expect(try box.engine.getCurrentDeck().id == a && box.engine.nextStudyItem()?.id == session.id)
        #expect(try box.engine.undoChange() != nil)
        #expect(try box.engine.nextCard(in: b)?.id == card.id, "undo brings the widget's answer back")
    }

    @Test func aNewCollectionIsUntouchedUntilSomethingIsMade() throws {
        let new = try Sandbox()
        #expect(try new.engine.isUntouched())
        let deck = try Sandbox()
        _ = try deck.engine.deck(named: "Mine")
        #expect(try !deck.engine.isUntouched())
        let type = try Sandbox()
        var copy = try type.notetype("Basic")
        copy.id = 0
        copy.name = "Mine"
        try type.engine.addNotetype(copy)
        #expect(try !type.engine.isUntouched())
    }

    @Test func plainNotesNeedNoChoice() throws {
        let box = try Sandbox()
        let deck = try box.engine.deck(named: "Inbox")
        let note = try box.engine.addNote(["salom", "hello"], type: box.engine.plainNotetype(), deck: deck, tags: ["shared"])
        #expect(try box.engine.searchNotes("deck:Inbox tag:shared front:salom back:hello") == [note])
    }
}
