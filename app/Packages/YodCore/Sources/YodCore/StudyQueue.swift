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
        let home = card.originalDeckID != 0 ? card.originalDeckID : card.deckID
        guard case .normal(let normal) = try getDeck(.init(home)).kind else { return StudyOptions() }
        var id = Anki_DeckConfig_DeckConfigId()
        id.dcid = normal.configID
        return StudyOptions(try getDeckConfig(id).config)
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

    public func remove(notes: [Int64]) throws {
        var request = Anki_Notes_RemoveNotesRequest()
        request.noteIds = notes
        try removeNotes(request)
    }
}
