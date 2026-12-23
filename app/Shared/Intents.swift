import AppIntents
import Foundation

// Compiled into the app and into the widgets. Only the app can open the collection, so whatever touches it is inside
// YOD_APP, and intents that need it say so in a way that makes iOS run them in the app.

nonisolated struct DeckEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Deck"
    static let defaultQuery = DeckQuery()
    var id: Int
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

nonisolated struct DeckQuery: EntityStringQuery {
    private var all: [DeckEntity] { (SharedStore.load()?.decks ?? []).map { DeckEntity(id: Int($0.id), name: $0.name) } }
    func entities(for identifiers: [Int]) async throws -> [DeckEntity] { all.filter { identifiers.contains($0.id) } }
    func entities(matching string: String) async throws -> [DeckEntity] { all.filter { $0.name.localizedStandardContains(string) } }
    func suggestedEntities() async throws -> [DeckEntity] { all }
}

nonisolated enum Grade: String, AppEnum {
    case again, hard, good, easy
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Answer"
    static let caseDisplayRepresentations: [Grade: DisplayRepresentation] = [.again: "Again", .hard: "Hard", .good: "Good", .easy: "Easy"]
    var title: String { rawValue.capitalized }
    var index: Int { self == .again ? 0 : self == .hard ? 1 : self == .good ? 2 : 3 }
}

// MARK: - Opening the app

struct StudyIntent: AppIntent {
    static let title: LocalizedStringResource = "Study"
    static let description = IntentDescription("Opens Yod with the next card.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Deck") var deck: DeckEntity?
    static var parameterSummary: some ParameterSummary { Summary("Study \(\.$deck)") }

    init() {}
    init(deck: DeckEntity?) { self.deck = deck }

    @MainActor func perform() async throws -> some IntentResult {
        #if YOD_APP
        await AppModel.shared.open()
        if let id = deck.map({ Int64($0.id) }) ?? AppModel.shared.suggestedDeck?.id { await AppModel.shared.startStudying(id) }
        #endif
        return .result()
    }
}

struct NewNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Write a note"
    static let description = IntentDescription("Opens Yod with an empty note.")
    static let supportedModes: IntentModes = .foreground

    @MainActor func perform() async throws -> some IntentResult {
        #if YOD_APP
        await AppModel.shared.open()
        AppModel.shared.adding = .init(deck: nil)
        #endif
        return .result()
    }
}

// MARK: - The Study widget

struct StudyWidgetSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Study"
    static let description = IntentDescription("Study a deck on the Home Screen.")
    @Parameter(title: "Deck", description: "Leave empty for the deck you studied last.") var deck: DeckEntity?
}

/// Turn a card over. Needs nothing from the collection, so the widget does it by itself, at once.
struct FlipCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Show the answer"
    static let isDiscoverable = false
    @Parameter(title: "Card") var card: Int

    init() {}
    init(card: Int64) { self.card = Int(card) }

    func perform() async throws -> some IntentResult {
        let id = Int64(card)
        let since = SharedStore.loadFlip().flatMap { $0.card == id ? $0.date : nil } ?? .now
        SharedStore.save(.init(card: id, isOpen: true, date: since))
        return .result()
    }
}

/// Answer the card on the widget. `LiveActivityIntent` is what makes iOS run this in the app, in the background.
struct GradeCardIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer the card"
    static let isDiscoverable = false
    @Parameter(title: "Card") var card: Int
    @Parameter(title: "Deck") var deck: Int
    @Parameter(title: "Answer") var grade: Grade

    init() {}
    init(card: Int64, deck: Int64, grade: Grade) {
        self.card = Int(card)
        self.deck = Int(deck)
        self.grade = grade
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if YOD_APP
        await AppModel.shared.answerOnWidget(card: Int64(card), deck: Int64(deck), grade)
        #endif
        return .result()
    }
}

/// Hear the card on the widget. `AudioPlaybackIntent` also runs in the app.
struct HearCardIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play the card's sound"
    static let isDiscoverable = false
    @Parameter(title: "Card") var card: Int
    @Parameter(title: "Answer side") var isAnswer: Bool

    init() {}
    init(card: Int64, isAnswer: Bool) {
        self.card = Int(card)
        self.isAnswer = isAnswer
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if YOD_APP
        await AppModel.shared.hear(card: Int64(card), isAnswer: isAnswer)
        #endif
        return .result()
    }
}
