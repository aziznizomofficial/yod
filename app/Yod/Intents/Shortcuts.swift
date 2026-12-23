import AppIntents
import YodCore

struct CardsDueIntent: AppIntent {
    static let title: LocalizedStringResource = "Cards due"
    static let description = IntentDescription("Tells how many cards are waiting today.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        await AppModel.shared.open()
        await AppModel.shared.refresh()
        let due = AppModel.shared.due.total
        return .result(value: due, dialog: due == 0 ? "You are done for today." : due == 1 ? "One card is waiting." : "\(due) cards are waiting.")
    }
}

struct AddCardIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a card"
    static let description = IntentDescription("Adds a note with a front and a back without opening Yod.")

    @Parameter(title: "Front", requestValueDialog: "What goes on the front?") var front: String
    @Parameter(title: "Back", requestValueDialog: "What goes on the back?") var back: String
    @Parameter(title: "Deck") var deck: DeckEntity?
    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$front) with \(\.$back) to \(\.$deck)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppModel.shared.open()
        let fields = [front.htmlEscaped, back.htmlEscaped], deck = deck.map { Int64($0.id) }
        try await AppModel.shared.engine.perform { engine in
            let home = try deck ?? engine.getCurrentDeck().id
            try engine.addNote(fields, type: engine.plainNotetype(), deck: home)
        }
        await AppModel.shared.refresh()
        await AppModel.shared.publish() // before iOS puts the app back to sleep
        if AppModel.shared.settings.autoSync { AppModel.shared.sync.syncSoon(after: .seconds(3)) }
        return .result(dialog: "Added \(front).")
    }
}

struct SyncIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync"
    static let description = IntentDescription("Syncs with AnkiWeb.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        await app.open()
        guard app.sync.account != nil else { return .result(dialog: "Sign in to AnkiWeb in Yod first.") }
        await app.sync.sync(media: app.settings.syncMedia)
        switch app.sync.state {
        case .failed(let problem): return .result(dialog: "\(problem)")
        case .question: return .result(dialog: "Yod has a question about this sync. Open it to answer.")
        default: return .result(dialog: "Everything is in step.")
        }
    }
}

struct YodShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StudyIntent(), phrases: ["Study with \(.applicationName)", "Start \(.applicationName)", "Study \(\.$deck) with \(.applicationName)"],
                    shortTitle: "Study", systemImageName: "play.fill")
        AppShortcut(intent: AddCardIntent(), phrases: ["Add a card to \(.applicationName)", "New card in \(.applicationName)"],
                    shortTitle: "Add a card", systemImageName: "plus")
        AppShortcut(intent: CardsDueIntent(), phrases: ["How many cards are due in \(.applicationName)", "What is due in \(.applicationName)"],
                    shortTitle: "Cards due", systemImageName: "rectangle.on.rectangle.angled")
        AppShortcut(intent: SyncIntent(), phrases: ["Sync \(.applicationName)"], shortTitle: "Sync", systemImageName: "arrow.triangle.2.circlepath")
    }
}
