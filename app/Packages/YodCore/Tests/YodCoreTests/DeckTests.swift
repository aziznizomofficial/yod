import Foundation
import Testing
@testable import YodCore

@Suite struct DeckTests {
    @Test func undoNeverChangesTheDeckBeingStudied() throws {
        let box = try Sandbox()
        try box.add("Basic", ["a", "1"], deck: "A")
        try box.add("Basic", ["b", "2"], deck: "B")
        let a = try box.engine.deck(named: "A"), b = try box.engine.deck(named: "B")
        try box.engine.select(deck: a)
        #expect(try box.engine.undoLabel() == nil, "a session starts with nothing to undo")
        let item = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(item.queued.answer(.good, milliseconds: 900))
        #expect(try box.engine.undoLabel() != nil)
        try box.engine.undo()
        #expect(try box.engine.undoLabel() == nil && box.engine.getCurrentDeck().id == a)
        #expect(try box.engine.nextStudyItem()?.id == item.id)

        // On the home screen the last real change is found behind any number of chosen decks.
        try box.engine.select(deck: b)
        try box.engine.select(deck: a)
        #expect(try box.engine.undoChange() != nil)
        #expect(try box.engine.searchNotes("").count == 1, "the second note was the last real change")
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

    @Test func plainNotesNeedNoChoice() throws {
        let box = try Sandbox()
        let deck = try box.engine.deck(named: "Inbox")
        let note = try box.engine.addNote(["salom", "hello"], type: box.engine.plainNotetype(), deck: deck, tags: ["shared"])
        #expect(try box.engine.searchNotes("deck:Inbox tag:shared front:salom back:hello") == [note])
    }
}
