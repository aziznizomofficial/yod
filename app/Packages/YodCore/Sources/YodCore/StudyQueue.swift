import Foundation

/// One card on its way through the study screen, with everything the screen needs already worked out.
public struct StudyItem: Sendable, Identifiable {
    public var queued: Anki_Scheduler_QueuedCards.QueuedCard
    public var card: RenderedCard
    /// Next intervals for Again, Hard, Good, Easy. Empty when Anki's preferences say not to show them.
    public var intervals: [String]
    public var counts: Counts
    /// Whether Anki's preferences say to show how many cards are left.
    public var showsCounts: Bool
    public var isMarked: Bool
    public var options: StudyOptions
    /// JavaScript from "Custom scheduling" in Anki's deck options, which adjusts what each answer does. Mostly empty.
    public var customScheduling: String

    public var id: Int64 { queued.card.id }
    public var flag: CardFlag { CardFlag(rawValue: queued.card.flags & 0b111) ?? .none }
    public var deckName: String { queued.context.deckName }
}

/// The parts of a deck's options that change how the study screen behaves.
public struct StudyOptions: Sendable, Equatable {
    public var autoplay = true
    public var showTimer = false
    public var stopTimerOnAnswer = false
    public var maxAnswerSeconds = 60
    public var replayQuestionWithAnswer = true
    public var secondsToShowQuestion: Double = 0
    public var secondsToShowAnswer: Double = 0
    public var answerAction = Anki_DeckConfig_DeckConfig.Config.AnswerAction.buryCard
    public var questionAction = Anki_DeckConfig_DeckConfig.Config.QuestionAction.showAnswer
    public var waitForAudio = true

    public init() {}

    init(_ config: Anki_DeckConfig_DeckConfig.Config) {
        autoplay = !config.disableAutoplay
        showTimer = config.showTimer
        stopTimerOnAnswer = config.stopTimerOnAnswer
        maxAnswerSeconds = Int(config.capAnswerTimeToSecs)
        replayQuestionWithAnswer = !config.skipQuestionWhenReplayingAnswer
        secondsToShowQuestion = Double(config.secondsToShowQuestion)
        secondsToShowAnswer = Double(config.secondsToShowAnswer)
        answerAction = config.answerAction
        questionAction = config.questionAction
        waitForAudio = config.waitForAudio
    }

    public var canAutoAdvance: Bool { secondsToShowQuestion > 0 || secondsToShowAnswer > 0 }
}

extension Engine {
    /// The next card of the current deck, or nil when it is finished for now.
    public func nextStudyItem() throws -> StudyItem? {
        var request = Anki_Scheduler_GetQueuedCardsRequest()
        request.fetchLimit = 1
        let queue = try getQueuedCards(request)
        guard let queued = queue.cards.first else { return nil }
        let shown = try getPreferences().reviewing
        return StudyItem(
            queued: queued,
            card: try CardRenderer.render(self, card: queued.card),
            intervals: shown.showIntervalsOnButtons ? try describeNextStates(queued.states).vals.map(\.strippingIsolates) : [],
            counts: Counts(new: Int(queue.newCount), learning: Int(queue.learningCount), review: Int(queue.reviewCount)),
            showsCounts: shown.showRemainingDueCounts,
            isMarked: try getNote(.init(queued.card.noteID)).tags.contains { $0.lowercased() == "marked" },
            options: try studyOptions(for: queued.card),
            customScheduling: customScheduling())
    }

    public func studyOptions(for card: Anki_Cards_Card) throws -> StudyOptions {
        // A card borrowed by a filtered deck still follows the options of its home deck.
        try preset(ofDeck: card.homeDeck).map { StudyOptions($0) } ?? StudyOptions()
    }

    /// Nil for a filtered deck, which has none.
    private func preset(ofDeck deck: Int64) throws -> Anki_DeckConfig_DeckConfig.Config? {
        guard case .normal(let normal) = try getDeck(.init(deck)).kind else { return nil }
        return try getDeckConfig(.with { $0.dcid = normal.configID }).config
    }

    public func setMarked(_ marked: Bool, note: Int64) throws {
        var request = Anki_Tags_NoteIdsAndTagsRequest()
        request.noteIds = [note]
        request.tags = "marked"
        if marked { try addNoteTags(request) } else { try removeNoteTags(request) }
    }

    public func setFlag(_ flag: CardFlag, cards: [Int64]) throws {
        var request = Anki_Cards_SetFlagRequest()
        request.cardIds = cards
        request.flag = flag.rawValue
        try setFlag(request)
    }

    public func buryOrSuspend(cards: [Int64] = [], notes: [Int64] = [],
                              _ mode: Anki_Scheduler_BuryOrSuspendCardsRequest.Mode) throws {
        var request = Anki_Scheduler_BuryOrSuspendCardsRequest()
        request.cardIds = cards
        request.noteIds = notes
        request.mode = mode
        try buryOrSuspendCards(request)
    }

    public func forget(cards: [Int64], restorePosition: Bool = true, resetCounts: Bool = false) throws {
        var request = Anki_Scheduler_ScheduleCardsAsNewRequest()
        request.cardIds = cards
        request.log = true
        request.restorePosition = restorePosition
        request.resetCounts = resetCounts
        try scheduleCardsAsNew(request)
    }

    /// `days` uses Anki's syntax: "3", "1-7" for a random day, "3!" to change the interval too.
    public func setDue(cards: [Int64], days: String) throws {
        var request = Anki_Scheduler_SetDueDateRequest()
        request.cardIds = cards
        request.days = days
        try setDueDate(request)
    }

    /// Count an answer without showing the cards, for someone who met them somewhere else.
    public func grade(cards: [Int64], _ rating: Anki_Scheduler_CardAnswer.Rating) throws {
        var request = Anki_Scheduler_GradeNowRequest()
        request.cardIds = cards
        request.rating = rating
        try gradeNow(request)
    }

    public struct LinedUp: Equatable, Sendable {
        /// How many cards are new and have another place now.
        public var moved = 0
        /// How many are new too, but in decks that take new cards at random.
        public var random = 0
        /// The decks to open for this order, where decks that lie inside one another disagree.
        public var decks: [String] = []

        public init(moved: Int = 0, random: Int = 0, decks: [String] = []) {
            (self.moved, self.random, self.decks) = (moved, random, decks)
        }
    }

    /// New cards wait in a line. Put these at its front or at its end, in the order given.
    ///
    /// Decks read the line from either end, or at random, and the deck that is opened decides for all that lie inside it.
    /// Where they disagree, the outermost one counts, as long as it is not one that takes cards at random.
    public func line(up cards: [Int64], first: Bool) throws -> LinedUp {
        enum Reading { case oldestFirst, newestFirst, random }
        let names = Dictionary(uniqueKeysWithValues: try deckNames().map { ($0.id, $0.name) })
        let decks = Dictionary(names.map { ($0.value, $0.key) }) { found, _ in found }
        func reading(of deck: Int64) throws -> Reading {
            switch try preset(ofDeck: deck)?.newCardGatherPriority {
            case .highestPosition: .newestFirst
            case .deckThenRandomNotes, .randomNotes, .randomCards: .random
            default: .oldestFirst
            }
        }
        func rule(for home: Int64) throws -> (reading: Reading, deck: String?) {
            let parts = names[home, default: ""].components(separatedBy: "::")
            let path = parts.indices.map { parts[...$0].joined(separator: "::") }
            let readings = try path.map { try reading(of: decks[$0] ?? home) }
            guard let outermost = readings.firstIndex(where: { $0 != .random }) else { return (.random, nil) }
            return (readings[outermost], Set(readings).count > 1 ? path[outermost] : nil)
        }

        var rules: [Int64: (reading: Reading, deck: String?)] = [:]
        var rising: [Int64] = [], falling: [Int64] = [], result = LinedUp()
        for id in cards {
            let card = try getCard(.init(id)), home = card.homeDeck
            guard card.ctype == 0 else { continue }
            let rule = try rules[home] ?? rule(for: home)
            rules[home] = rule
            switch rule.reading {
            case .oldestFirst: rising.append(id)
            case .newestFirst: falling.append(id)
            case .random: result.random += 1
            }
            if let deck = rule.deck, !result.decks.contains(deck) { result.decks.append(deck) }
        }
        // Decks that begin with the newest cards read the line from its other end.
        result.moved = try place(rising, inFront: first) + place(falling.reversed(), inFront: !first)
        return result
    }

    private func place(_ cards: [Int64], inFront first: Bool) throws -> Int {
        guard !cards.isEmpty else { return 0 }
        let count = UInt32(cards.count), end = try searchCards("is:new -deck:filtered", column: "cardDue", reverse: !first).first
        let position = try end.map { try UInt32(max(0, getCard(.init($0)).due)) } ?? 0
        func sort(from start: UInt32, step: UInt32 = 1, shift: Bool = false) throws -> Int {
            var request = Anki_Scheduler_SortCardsRequest()
            request.cardIds = cards
            request.startingFrom = start
            request.stepSize = step
            request.shiftExisting = shift
            return Int(try sortCards(request).count)
        }
        if !first { return try sort(from: position + 1) }
        if position >= count { return try sort(from: position - count) }
        // There is no room in front, so all others move back, and far enough for the next times too.
        let step = max(1, 1000 / count)
        _ = try sort(from: 0, step: step, shift: true)
        return try sort(from: (step - 1) * count)
    }

    public func remove(notes: [Int64]) throws {
        var request = Anki_Notes_RemoveNotesRequest()
        request.noteIds = notes
        try removeNotes(request)
    }
}
