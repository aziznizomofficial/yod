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

    @Test func theStudyScreenFollowsAnkisPreferences() throws {
        let box = try Sandbox()
        try box.add("Basic", ["question", "answer"])
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        #expect(try box.engine.nextStudyItem()?.showsCounts == true)
        var preferences = try box.engine.getPreferences()
        preferences.reviewing.showIntervalsOnButtons = false
        preferences.reviewing.showRemainingDueCounts = false
        try box.engine.setPreferences(preferences)
        let quiet = try #require(try box.engine.nextStudyItem())
        #expect(quiet.intervals.isEmpty && !quiet.showsCounts)
        // A scheduling script changes the answers, not what is shown.
        var reply = Anki_Frontend_SetSchedulingStatesRequest()
        reply.states = quiet.queued.states
        reply.key = "a"
        #expect(try box.engine.item(quiet, customizedBy: reply.serializedData(), key: "a").intervals.isEmpty)
    }

    @Test func aCollectionThatFollowsAnkisFirstSchedulerCanBeUpdated() throws {
        let box = try Sandbox()
        #expect(!box.engine.isOutdated())
        try box.add("Basic", ["new", "answer"])
        let forgotten = try box.engine.searchCards("nid:\(box.add("Basic", ["forgotten", "answer"]))")[0]
        try box.engine.close()
        try box.sql("UPDATE config SET val = X'31' WHERE key = 'schedVer'; DELETE FROM config WHERE key = 'sched2021'")
        // This is how it kept a card that is learned again after it was forgotten.
        try box.sql("UPDATE cards SET type = 2, queue = 1, ivl = 5, factor = 2500, reps = 4, lapses = 1, left = 1001, odue = 5, due = strftime('%s') - 60 WHERE id = \(forgotten)")
        try box.engine.open(box.files)
        #expect(box.engine.isOutdated())
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        #expect(throws: EngineError.self) { try box.engine.nextStudyItem() }

        try box.engine.updateScheduler()
        #expect(!box.engine.isOutdated())
        let item = try #require(try box.engine.nextStudyItem())
        #expect(item.id == forgotten && item.counts == Counts(new: 1, learning: 1))
        try box.engine.answerCard(item.queued.answer(.good, milliseconds: 1500))
        let card = try box.engine.getCard(.init(forgotten))
        #expect(card.ctype == 2 && card.interval == 5 && card.lapses == 1)
    }

    @Test func cardsCanBeGradedWithoutShowingThem() throws {
        let box = try Sandbox()
        try box.add("Basic", ["one", "1"])
        try box.add("Basic", ["two", "2"])
        let cards = try box.engine.searchCards("")
        try box.engine.grade(cards: cards, .easy)
        #expect(try cards.allSatisfy { try box.engine.getCard(.init($0)).ctype == 2 })
        #expect(try box.engine.searchCards("rated:1:4") == cards)
        _ = try box.engine.undo()
        #expect(try box.engine.searchCards("is:new") == cards)
    }

    @Test func findsNotesThatAreThereTwice() throws {
        let box = try Sandbox()
        let sun = try box.add("Basic", [#"<img src="sun.png">"#, "sun"]), book = try box.add("Basic", ["book", "kitob"])
        let sameSun = try box.add("Basic", [#"<div><img src="sun.png"></div>"#, "another sun"])
        let sameBook = try box.add("Basic (and reversed card)", ["<b>book</b> ", "buch"], deck: "German")
        for front in ["books", #"<img src="moon.png">"#, "kitob"] { try box.add("Basic", [front, "book"]) }
        #expect(try box.engine.twins() == [book, sameBook, sun, sameSun])
    }

    @Test func newCardsCanChangeTheirPlaceInTheLine() throws {
        let box = try Sandbox()
        func card(_ word: String) throws -> Int64 { try box.engine.searchCards("front:\(word)")[0] }
        func line() throws -> [String] {
            try box.engine.searchCards("is:new", column: "cardDue").map { try box.engine.getNote(.init(box.engine.getCard(.init($0)).noteID)).fields[0] }
        }
        for word in ["a", "b", "c", "d", "e", "f"] { try box.add("Basic", [word, ""]) }
        try box.engine.setDue(cards: [card("f")], days: "0")
        let last = try box.engine.getCard(.init(card("e"))).due

        #expect(try box.engine.line(up: [card("d"), card("b"), card("f")], first: true).moved == 2) // f is not new
        #expect(try line() == ["d", "b", "a", "c", "e"])
        let moved = try box.engine.getCard(.init(card("e"))).due
        #expect(moved > last)
        // Now there is room, and the others stay where they are.
        #expect(try box.engine.line(up: [card("e")], first: true).moved == 1)
        #expect(try line() == ["e", "d", "b", "a", "c"])
        let resting = try box.engine.getCard(.init(card("c"))).due
        #expect(try box.engine.line(up: [card("a"), card("d")], first: false).moved == 2)
        #expect(try line() == ["e", "b", "c", "a", "d"])
        #expect(try box.engine.getCard(.init(card("c"))).due == resting)
        #expect(try box.engine.line(up: [], first: true).moved == 0)

        // The study screen follows the line.
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        try box.engine.buryOrSuspend(cards: [card("f")], .suspend)
        #expect(try box.engine.nextStudyItem()?.id == card("e"))
    }

    /// A deck may take the newest cards first, or any. What comes first on the study screen is what counts.
    @Test func theLineIsReadTheWayTheDeckDoes() throws {
        let box = try Sandbox()
        for word in ["a", "b", "c", "d"] { try box.add("Basic", [word, ""]) }
        let deck = try box.engine.deck(named: "Test")
        func card(_ word: String) throws -> Int64 { try box.engine.searchCards("front:\(word)")[0] }
        func take(_ order: Anki_DeckConfig_DeckConfig.Config.NewCardGatherPriority) throws {
            let options = try box.engine.getDeckConfigsForUpdate(.init(deck))
            var request = Anki_DeckConfig_UpdateDeckConfigsRequest()
            request.targetDeckID = deck
            request.configs = [options.allConfig[0].config]
            request.configs[0].config.newCardGatherPriority = order
            request.limits = options.currentDeck.limits
            try box.engine.updateDeckConfigs(request)
        }
        func studied() throws -> [String] {
            try box.engine.select(deck: deck)
            return try box.engine.getQueuedCards(.with { $0.fetchLimit = 9 }).cards.map { try box.engine.getNote(.init($0.card.noteID)).fields[0] }
        }
        try take(.highestPosition)
        #expect(try studied() == ["d", "c", "b", "a"])
        #expect(try box.engine.line(up: [card("b"), card("a")], first: true) == .init(moved: 2))
        #expect(try studied() == ["b", "a", "d", "c"])
        #expect(try box.engine.line(up: [card("b"), card("d")], first: false) == .init(moved: 2))
        #expect(try studied() == ["a", "c", "b", "d"])
        try take(.randomCards)
        #expect(try box.engine.line(up: [card("b"), card("d")], first: true) == .init(random: 2))
        try take(.lowestPosition)
        #expect(try box.engine.line(up: [card("d"), card("b")], first: true) == .init(moved: 2))
        #expect(try studied().prefix(2) == ["d", "b"])
    }

    /// The deck that is opened decides for the decks inside it. When they disagree, it has to be named.
    @Test(arguments: [
        ("Languages", [.lowestPosition, .highestPosition], ["Languages"]),
        ("Languages", [.highestPosition, .lowestPosition], ["Languages"]),
        ("Languages::Spanish", [.randomNotes, .lowestPosition], ["Languages::Spanish"]),
        ("Languages::Spanish", [.randomCards, .highestPosition], ["Languages::Spanish"]),
        ("Languages", [.highestPosition, .highestPosition], []),
        ("Languages::Spanish", [.deck, .lowestPosition], []),
    ] as [(String, [Anki_DeckConfig_DeckConfig.Config.NewCardGatherPriority], [String])])
    func theOutermostDeckThatReadsTheLineDecides(opened: String, orders: [Anki_DeckConfig_DeckConfig.Config.NewCardGatherPriority], named: [String]) throws {
        let box = try Sandbox()
        for word in ["a", "b", "c", "d"] { try box.add("Basic", [word, ""], deck: "Languages::Spanish") }
        for (name, order) in zip(["Languages", "Languages::Spanish"], orders) {
            let deck = try box.engine.deck(named: name), options = try box.engine.getDeckConfigsForUpdate(.init(deck))
            var preset = options.allConfig[0].config, request = Anki_DeckConfig_UpdateDeckConfigsRequest()
            preset.id = 0
            preset.name = name
            preset.config.newCardGatherPriority = order
            request.targetDeckID = deck
            request.configs = [preset]
            request.limits = options.currentDeck.limits
            try box.engine.updateDeckConfigs(request)
        }
        func studied() throws -> [String] {
            try box.engine.select(deck: box.engine.deck(named: opened))
            return try box.engine.getQueuedCards(.with { $0.fetchLimit = 9 }).cards.map { try box.engine.getNote(.init($0.card.noteID)).fields[0] }
        }
        let chosen = try box.engine.searchCards("front:c")
        #expect(try box.engine.line(up: chosen, first: true) == .init(moved: 1, decks: named))
        #expect(try studied().first == "c")
        #expect(try box.engine.line(up: chosen, first: false) == .init(moved: 1, decks: named))
        #expect(try studied().last == "c")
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

    @Test func aCardInAFilteredDeckIsListedUnderItsOwn() throws {
        let box = try Sandbox()
        let note = try box.add("Basic", ["a", "b"], deck: "A::B"), card = try #require(box.engine.cardsOfNote(.init(note)).cids.first)
        var deck = try box.engine.getOrCreateFilteredDeck(.init(0))
        deck.config.searchTerms = [.with { $0.search = "deck:A"; $0.limit = 10 }]
        _ = try box.engine.addOrUpdateFilteredDeck(deck)
        try box.engine.prepareBrowser(notes: false)
        let item = try box.engine.browserItem(card, isNote: false)
        #expect(item.deck == "A › B" && item.detail == "In a filtered deck")
        try box.engine.prepareBrowser(notes: true)
        #expect(try box.engine.browserItem(note, isNote: true).deck == "A › B")
    }

    @Test func theLinesOfACardStayApartInTheList() throws {
        let box = try Sandbox()
        let id = try box.add("Basic", ["<img src=\"a house.png\">", "<div class=x>uy</div><p>Lesson 7</p>"])
        try box.engine.prepareBrowser(notes: true)
        let item = try box.engine.browserItem(id, isNote: true)
        #expect(item.question == "a house.png" && item.answer == "uy · Lesson 7" && item.detail == "New" && item.deck == "Test")
        #expect(throws: EngineError.self) { try box.engine.browserItem(1, isNote: true) }
    }

    @Test func theListSaysWhenACardComesBack() throws {
        let box = try Sandbox()
        for front in ["new", "today", "tomorrow", "later", "late", "away", "tonight"] { try box.add("Basic", [front, "x"]) }
        func card(_ front: String) throws -> Int64 { try #require(box.engine.searchCards("front:\(front)").first) }
        for (front, days) in [("today", "0"), ("tomorrow", "1"), ("later", "40"), ("late", "0")] { try box.engine.setDue(cards: [card(front)], days: days) }
        try box.engine.buryOrSuspend(cards: [card("away")], .suspend)
        try box.engine.buryOrSuspend(cards: [card("tonight")], .buryUser)
        try box.engine.close()
        try box.sql("UPDATE cards SET due = due - 3, lapses = 2 WHERE nid = (SELECT id FROM notes WHERE sfld = 'late')")
        try box.engine.open(box.files)
        func detail(_ front: String, _ sort: BrowserSort = .due) throws -> String {
            try box.engine.browserItem(card(front), isNote: false, sort: sort).detail
        }
        try box.engine.prepareBrowser(notes: false)
        let day = try #require(Calendar.current.date(byAdding: .day, value: 40, to: .now)).dayText()
        #expect(try ["new", "today", "tomorrow", "later", "late", "away", "tonight"].map { try detail($0) }
            == ["New", "Due today", "Due tomorrow", "Due \(day)", "Overdue", "Suspended", "Put off"])
        // Sorted by something else, the list shows that instead.
        #expect(try detail("late", .lapses) == "Forgotten 2×" && detail("new", .lapses) == "Never forgotten")
        #expect(try detail("late", .reviews) == "0 reviews" && detail("new", .interval) == "New")
        #expect(try detail("later", .interval).contains("1"), "Anki's own words, such as 1.33 months")
        #expect(try detail("later", .modified) == "Edited \(Date.now.dayText())" && detail("later", .created) == "Due \(day)")
        // In its first steps a card has no interval yet.
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        while let item = try box.engine.nextStudyItem(), item.id != (try card("new")) { try box.engine.buryOrSuspend(cards: [item.id], .suspend) }
        let first = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(first.queued.answer(.again, milliseconds: 900))
        #expect(try [BrowserSort.due, .interval, .ease].map { try detail("new", $0) } == ["Learning", "Learning", "Learning"])
    }

    /// A note stands in the list for all its cards, so what the line says must be true for them together.
    @Test func aNoteSpeaksForAllItsCards() throws {
        let box = try Sandbox()
        func cards(_ id: Int64) throws -> [Int64] { try box.engine.searchCards("nid:\(id)").sorted() }
        func detail(_ id: Int64, _ sort: BrowserSort = .due) throws -> String { try box.engine.browserItem(id, isNote: true, sort: sort).detail }
        let note = try box.add("Basic (and reversed card)", ["a", "b"]), pair = try cards(note)
        let other = try box.add("Basic (and reversed card)", ["c", "d"])
        try box.engine.setDue(cards: pair, days: "1")
        try box.engine.setDue(cards: [pair[0]], days: "0")
        try box.engine.buryOrSuspend(cards: [pair[0]], .suspend)
        try box.engine.close()
        try box.sql("UPDATE cards SET lapses = 6, reps = 1 WHERE id = \(pair[1])")
        try box.engine.open(box.files)
        try box.engine.prepareBrowser(notes: true)
        #expect(try detail(note) == "Due tomorrow", "one is suspended, the other is not")
        #expect(try detail(note, .lapses) == "Forgotten 6×" && detail(note, .reviews) == "1 review")
        #expect(try detail(other) == "New" && detail(other, .interval) == "New" && detail(other, .lapses) == "Never forgotten")
        try box.engine.buryOrSuspend(cards: [pair[1]], .suspend)
        #expect(try detail(note) == "Suspended")
        var move = Anki_Cards_SetDeckRequest()
        move.cardIds = [pair[1]]
        move.deckID = try box.engine.deck(named: "Elsewhere")
        try box.engine.setDeck(move)
        #expect(try box.engine.browserItem(note, isNote: true).deck == "2 decks")
    }

    @Test func daysHaveNames() throws {
        let now = try #require("2026-12-30".isoDay)
        #expect(try #require("(2027-01-02)".isoDay).daysFromToday(now: now) == 3)
        #expect(try #require("2026-12-29".isoDay).daysFromToday(now: now) == -1)
        #expect(try #require("2027-01-02".isoDay).dayText(now: now).contains("2027") == false)
        #expect(try #require("2027-12-02".isoDay).dayText(now: now).contains("2027"))
        #expect(try #require("2025-12-31".isoDay).dayText(now: now).contains("2025"))
        #expect("New #12".isoDay == nil)
    }

    @Test func everyLearnedCardIsAStar() throws {
        let box = try Sandbox()
        for n in 1...4 { try box.add("Basic", ["\(n)", "x"], deck: n == 1 ? "One" : "Test") }
        let ids = try box.engine.searchCards("").sorted()
        #expect(try box.engine.sky() == Sky())
        try box.engine.setDue(cards: [ids[0]], days: "0")
        try box.engine.setDue(cards: [ids[1]], days: "30!")
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        let item = try #require(try box.engine.nextStudyItem())
        try box.engine.answerCard(item.queued.answer(.easy, milliseconds: 900))
        let sky = try box.engine.sky(), stars = Dictionary(uniqueKeysWithValues: sky.stars.map { ($0.id, $0) })
        #expect(stars.count == 3 && sky.new == 1)
        #expect(stars[ids[0]]?.isDim == true && stars[ids[0]]?.isDeep == false)
        #expect(stars[ids[1]]?.isDim == false && stars[ids[1]]?.isDeep == true)
        #expect(stars[item.id]?.isFresh == true && stars[ids[0]]?.isFresh == false)
        #expect(sky.stars.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) && (0...1).contains($0.size) })
        #expect(try box.engine.sky(search: "deck:One").stars.map(\.id) == [ids[0]])
        #expect(try box.engine.sky() == sky, "every star keeps its place")
    }

    @Test func aCardLearnedOverSeveralDaysIsANewStarOnTheLast() throws {
        let box = try Sandbox()
        try box.add("Basic", ["front", "back"])
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        func answer(_ rating: Anki_Scheduler_CardAnswer.Rating) throws {
            let item = try #require(try box.engine.nextStudyItem())
            try box.engine.answerCard(item.queued.answer(rating, milliseconds: 900))
        }
        try answer(.good) // the first step
        try box.engine.close()
        try box.sql("UPDATE revlog SET id = id - 86400000")
        try box.engine.open(box.files)
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        try #require(box.engine.searchCards("introduced:1").isEmpty)
        #expect(try box.engine.sky() == Sky())
        try answer(.easy) // the last one
        let sky = try box.engine.sky()
        #expect(sky.stars.count == 1 && sky.new == 1)
        // Its first review is nothing new.
        try box.engine.setDue(cards: [sky.stars[0].id], days: "0")
        try box.engine.close()
        try box.sql("UPDATE revlog SET id = id - 86400000")
        try box.engine.open(box.files)
        try box.engine.select(deck: box.engine.deck(named: "Test"))
        try answer(.good)
        #expect(try box.engine.sky().stars.map(\.isFresh) == [true] && box.engine.sky().new == 0)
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

    /// Anki makes decks closed, so a deck made or moved inside another would be out of sight.
    /// Someone who studies at one in the morning is still in the day before.
    @Test func aStudyDayMayEndAfterMidnight() throws {
        let box = try Sandbox(), hour = UInt32(Calendar.current.component(.hour, from: .now))
        func today(startingAt start: UInt32) throws -> Date {
            var settings = try box.engine.getPreferences()
            settings.scheduling.rollover = start
            _ = try box.engine.setPreferences(settings)
            return try box.engine.activity().today
        }
        #expect(try Calendar.current.isDateInToday(today(startingAt: 0)))
        if hour < 11 { #expect(try Calendar.current.isDateInYesterday(today(startingAt: hour + 1))) }
    }

    @Test func aNewDeckCanBeSeenAtOnce() throws {
        let box = try Sandbox()
        #expect(try box.engine.asOneStep("Deck created") { try $0.reveal(deck: $0.deck(named: "A::B::C")) })
        try box.add("Basic", ["a", "b"], deck: "D")
        func seen() throws -> [String] { try box.engine.decks().flatMap { $0.visible() }.map(\.deck.fullName) }
        #expect(try seen() == ["A", "A::B", "A::B::C", "D"])
        try box.engine.reveal(deck: box.engine.deck(named: "D")) // nothing around it
        var move = Anki_Decks_RenameDeckRequest()
        move.deckID = try box.engine.deck(named: "D")
        move.newName = "E::D"
        #expect(try box.engine.asOneStep("Deck renamed") { try $0.renameDeck(move); try $0.reveal(deck: move.deckID) })
        #expect(try seen() == ["A", "A::B", "A::B::C", "E", "E::D"])
        #expect(try box.engine.undoChange(named: "Deck renamed") == "Deck renamed")
        #expect(try seen() == ["A", "A::B", "A::B::C", "D"])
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
        var stars = 0
        let sky = try clock.measure { stars = try box.engine.sky().stars.count }
        print("\(stars) stars \(sky)")
        #expect(sky < .milliseconds(400))
        print("home \(home), activity \(activity), first card \(first), answer \(answers.max() ?? .zero) worst, search \(search), 100 rows \(rows)")
        #expect(home < .milliseconds(400) && rows < .milliseconds(400))
        #expect((answers.max() ?? .zero) < .milliseconds(200))
    }
}
