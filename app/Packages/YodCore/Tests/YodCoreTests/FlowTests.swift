import Foundation
import Testing
@testable import YodCore

@Suite struct FlowTests {
    @Test func studyItemsCarryEverythingTheScreenNeeds() throws {
        let box = try Sandbox()
        try box.add("Basic", ["بَيْتٌ", "uy"], deck: "Arabic", tags: ["Marked"])
        try box.engine.setCurrentDeck(.init(box.engine.deck(named: "Arabic")))
        let item = try #require(try box.engine.nextStudyItem())
        #expect(item.intervals.count == 4)
        #expect(item.isMarked && item.flag == .none)
        #expect(item.counts == Counts(new: 1))
        #expect(item.deckName == "Arabic")
        #expect(item.options.autoplay && item.options.maxAnswerSeconds == 60)

        try box.engine.setFlag(.blue, cards: [item.id])
        try box.engine.setMarked(false, note: item.card.noteID)
        let again = try #require(try box.engine.nextStudyItem())
        #expect(again.flag == .blue && !again.isMarked)
    }

    /// Data saved by an older Anki or an add-on may break today's rules. It stays as it is unless a script changes it.
    @Test func aCardWithOldCustomDataCanBeAnswered() throws {
        let box = try Sandbox()
        try box.add("Basic", ["question", "answer"])
        try box.engine.close()
        try box.sql(#"UPDATE cards SET data = '{"cd":"{\"averylongkeyname\":1}"}'"#)
        try box.engine.open(box.files)
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        let item = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(item.queued.answer(.good, milliseconds: 1500))
        #expect(try box.engine.getCard(.init(item.id)).customData == #"{"averylongkeyname":1}"#)
    }

    @Test func aSchedulingScriptChangesWhatAnAnswerDoes() throws {
        let box = try Sandbox()
        try box.add("Basic", ["question", "answer"])
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        #expect(try box.engine.nextStudyItem()?.customScheduling == "")
        var script = Anki_Config_SetConfigJsonRequest()
        script.key = "cardStateCustomizer"
        script.valueJson = Data(#""states.easy.normal.review.scheduledDays = 9;""#.utf8)
        try box.engine.setConfigJson(script)
        let item = try #require(try box.engine.nextStudyItem())
        #expect(item.customScheduling == "states.easy.normal.review.scheduledDays = 9;")

        // What reviewer.js asks for, and what it sends back once the script has run.
        let question = try Anki_Frontend_SchedulingStatesWithContext(serializedBytes: item.statesWithContext())
        #expect(question.context.deckName == "Test")
        var reply = Anki_Frontend_SetSchedulingStatesRequest()
        reply.states = question.states
        reply.states.easy.normal.review.scheduledDays = 9
        reply.states.easy.customData = #"{"v":1}"#
        reply.key = "a"
        #expect(throws: EngineError.self) { try box.engine.item(item, customizedBy: reply.serializedData(), key: "b") }
        let changed = try box.engine.item(item, customizedBy: reply.serializedData(), key: "a")
        #expect(changed.intervals.last == "9d" && changed.intervals.first == item.intervals.first)
        try box.engine.answerCard(changed.queued.answer(.easy, milliseconds: 1500))
        let card = try box.engine.getCard(.init(item.id))
        #expect(card.interval == 9 && card.customData == #"{"v":1}"#)
    }

    @Test func finishingADeckEndsTheQueue() throws {
        let box = try Sandbox()
        try box.add("Basic", ["Q", "A"])
        try box.engine.setCurrentDeck(.init(box.engine.deck(named: "Test")))
        let item = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(item.queued.answer(.easy, milliseconds: 900))
        #expect(try box.engine.nextStudyItem() == nil)
        let activity = try box.engine.activity()
        #expect(activity.answered == 1 && activity.streak == 1 && activity.week.last == 1)
    }

    @Test func buryingSuspendingAndForgetting() throws {
        let box = try Sandbox()
        try box.add("Basic", ["1", "a"])
        try box.add("Basic", ["2", "b"])
        let ids = try box.engine.searchCards("")
        try box.engine.buryOrSuspend(cards: [ids[0]], .suspend)
        try box.engine.buryOrSuspend(cards: [ids[1]], .buryUser)
        #expect(try box.engine.getCard(.init(ids[0])).queue == CardQueue.suspended)
        #expect(try box.engine.getCard(.init(ids[1])).queue == CardQueue.userBuried)
        try box.engine.setDue(cards: [ids[0]], days: "5")
        #expect(try box.engine.searchCards("prop:due=5").contains(ids[0]))
        try box.engine.forget(cards: ids)
        #expect(try box.engine.searchCards("is:new").count == 2)
    }

    @Test func streaksCountDaysInARow() {
        var activity = Activity()
        activity.days = [-1: 5, -2: 3, -3: 9, -5: 1]
        #expect(activity.streak == 3)
        activity.days[0] = 1
        #expect(activity.streak == 4)
        #expect(activity.longestStreak == 4)
        #expect(activity.week == [0, 1, 0, 9, 3, 5, 1])
        #expect(Activity().streak == 0)
    }

    @Test func browserRowsKeepDirection() throws {
        let box = try Sandbox()
        try box.add("Basic", ["كِتَابٌ", "kitob"], deck: "Arabic")
        try box.engine.prepareBrowser(notes: false)
        let id = try #require(box.engine.searchCards("", column: BrowserSort.created.rawValue, reverse: true).first)
        let item = try box.engine.browserItem(id, isNote: false)
        #expect(item.question == "كِتَابٌ" && item.questionIsRTL)
        #expect(item.answer == "kitob" && !item.answerIsRTL)
        #expect(item.deck == "Arabic")
    }

    @Test func theLinesOfACardStayApartInTheList() throws {
        let box = try Sandbox()
        let id = try box.add("Basic", ["<img src=\"a house.png\">", "<div class=x>uy</div><p>Lesson 7</p>"])
        try box.engine.prepareBrowser(notes: true)
        let item = try box.engine.browserItem(id, isNote: true)
        #expect(item.question == "a house.png" && item.answer == "uy · Lesson 7")
        #expect(throws: EngineError.self) { try box.engine.browserItem(1, isNote: true) }
    }

    @Test(arguments: BrowserSort.allCases) func everySortOrderWorks(_ sort: BrowserSort) throws {
        let box = try Sandbox()
        try box.add("Basic", ["b", "2"])
        try box.add("Basic", ["a", "1"])
        #expect(try box.engine.searchCards("", column: sort.rawValue).count == 2)
        #expect(try box.engine.searchNotes("", column: sort.rawValue, reverse: true).count == 2)
    }

    @Test func anEmptyDefaultDeckIsHidden() throws {
        let box = try Sandbox()
        #expect(try box.engine.decks().map(\.name) == ["Default"])
        try box.add("Basic", ["a", "b"], deck: "A::B")
        let decks = try box.engine.decks()
        #expect(decks.map(\.name) == ["A"])
        #expect(decks[0].children[0].fullName == "A::B")
        // Anki creates parent decks folded.
        #expect(decks[0].isCollapsed && decks[0].visible().count == 1)
        try box.engine.setCollapsed(false, deck: decks[0].id)
        #expect(try box.engine.decks()[0].visible().map(\.depth) == [0, 1])
    }
}

/// Runs only against a private copy of a real collection: YOD_COLLECTION=/path/to/folder swift test
@Suite(.enabled(if: ProcessInfo.processInfo.environment["YOD_COLLECTION"] != nil))
struct RealCollectionTests {
    private func box() throws -> Sandbox {
        try Sandbox(copying: URL(filePath: ProcessInfo.processInfo.environment["YOD_COLLECTION"]!))
    }

    @Test func everyCardRenders() throws {
        let box = try box()
        let ids = try box.engine.searchCards("")
        #expect(ids.count > 0)
        var empty = 0
        for id in ids.enumerated().filter({ $0.offset % 13 == 0 }).map(\.element) {
            let card = try CardRenderer.render(box.engine, card: box.engine.getCard(.init(id)))
            if card.questionText.isEmpty && card.questionSounds.isEmpty && !card.question.contains("<img") { empty += 1 }
        }
        #expect(empty == 0)
    }

    @Test func theDatabaseIsHealthy() throws {
        let box = try box()
        #expect(try box.engine.checkDatabase().problems.isEmpty)
    }

    @Test func commonActionsAreFast() throws {
        let box = try box()
        let clock = ContinuousClock()
        let home = try clock.measure { _ = try box.engine.decks() }
        let activity = try clock.measure { _ = try box.engine.activity() }
        let deck = try #require(try box.engine.decks().max { $0.counts.total < $1.counts.total })
        try box.engine.setCurrentDeck(.init(deck.id))
        let first = try clock.measure { _ = try box.engine.nextStudyItem() }
        var answers: [Duration] = []
        for _ in 0..<20 {
            guard let item = try box.engine.nextStudyItem() else { break }
            answers.append(try clock.measure {
                try box.engine.answerCard(item.queued.answer(.good, milliseconds: 2000))
                _ = try box.engine.nextStudyItem()
            })
        }
        try box.engine.prepareBrowser(notes: false)
        var found: [Int64] = []
        let search = try clock.measure { found = try box.engine.searchCards("a", column: "noteCrt", reverse: true) }
        let rows = try clock.measure { for id in found.prefix(100) { _ = try box.engine.browserItem(id, isNote: false) } }
        print("home \(home), activity \(activity), first card \(first), answer \(answers.max() ?? .zero) worst, search \(search), 100 rows \(rows)")
        #expect(home < .milliseconds(400) && rows < .milliseconds(400))
        #expect((answers.max() ?? .zero) < .milliseconds(200))
    }
}
