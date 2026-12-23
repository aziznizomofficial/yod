import SwiftUI
import YodCore

struct Toast: Identifiable, Equatable {
    var id = UUID()
    var text: String
    var symbol = "checkmark.circle.fill"
    var canUndo = false
    var isError = false
}

/// The one open collection and everything the screens share about it.
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Phase: Equatable { case opening, ready, failed(String) }
    enum Tab: Hashable { case study, browse, discover, stats }

    let engine: Engine
    let files: CollectionFiles
    let backups: Backups
    let sync: SyncModel
    let settings: Settings

    private(set) var phase = Phase.opening
    private(set) var decks: [DeckNode] = []
    private(set) var activity = Activity()
    /// Goes up after every change to the collection. Screens reload when it moves.
    private(set) var changes = 0
    var toast: Toast?

    // Where the person is
    var tab = Tab.study
    var study: StudyRequest?
    var adding: AddRequest?
    var importing: ImportRequest?

    var browseRequest: BrowseRequest?

    enum BrowseRequest: Equatable { case deck(String), search(String) }
    struct StudyRequest: Identifiable, Equatable { var id = UUID(); var deck: Int64 }
    struct AddRequest: Identifiable, Equatable { var id = UUID(); var deck: Int64?; var fields: [String] = [] }
    struct ImportRequest: Identifiable, Equatable { var id = UUID(); var url: URL; var title: String? }

    private var openTask: Task<Void, Never>?

    private init() {
        do {
            engine = try Engine(languages: Locale.preferredLanguages)
        } catch {
            fatalError("Anki engine: \(error.localizedDescription)")
        }
        #if DEBUG
        if Demo.isOn { Demo.clear() }
        settings = Demo.isOn ? Settings(store: Demo.defaults) : Settings()
        files = Demo.isOn ? Demo.files : Self.realFiles
        #else
        settings = Settings()
        files = Self.realFiles
        #endif
        backups = Backups(engine: engine)
        sync = SyncModel(engine: engine, backups: backups)
        sync.onChange = { [weak self] in await self?.refresh() }
    }

    private static var realFiles: CollectionFiles {
        CollectionFiles(folder: URL.applicationSupportDirectory.appending(path: "Collection", directoryHint: .isDirectory))
    }

    // MARK: Opening

    /// Open the collection once, no matter how many scenes, intents or background tasks ask.
    func open() async {
        if let openTask { return await openTask.value }
        DeckSample.removeLeftovers()
        let task = Task {
            do {
                let files = files
                try await engine.perform { engine in
                    try engine.open(files)
                    _ = try Transfer.adoptIfEmpty(engine, files)
                }
                #if DEBUG
                if Demo.isOn { try await engine.perform { try Demo.fill($0) } }
                #endif
                await refresh()
                phase = .ready
                #if DEBUG
                if Demo.isOn, CommandLine.arguments.contains("-import") { importing = ImportRequest(url: Demo.package) }
                #endif
                await collectSharedNotes()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
        openTask = task
        await task.value
    }

    func retryOpen() async {
        openTask = nil
        phase = .opening
        await open()
    }

    /// Put another whole collection in place of this one. A backup is made first, and a file that turns out to be
    /// broken leaves everything as it was.
    func replaceCollection(with package: URL) async throws {
        await sync.cancel()
        if !allDecks.allSatisfy({ $0.cards == 0 }) { try await backups.create(force: true) }
        let files = files
        try await engine.perform { engine in
            try engine.close()
            let result = Result { try engine.replaceCollection(files, with: package) }
            try engine.open(files)
            try result.get()
        }
        await refresh()
    }

    // MARK: Reading

    func refresh() async {
        do {
            decks = try await engine.perform { try $0.decks() }
            changes += 1
            activity = try await engine.perform { try $0.activity() }
            publishSoon()
        } catch {
            show(error)
        }
    }

    var allDecks: [DeckNode] { decks.flatMap(\.all) }
    var due: Counts {
        decks.reduce(into: Counts()) {
            $0.new += $1.counts.new
            $0.learning += $1.counts.learning
            $0.review += $1.counts.review
        }
    }
    func deck(_ id: Int64) -> DeckNode? { allDecks.first { $0.id == id } }

    /// The deck to offer next: the one studied last if anything is left in it, otherwise the fullest one.
    var suggestedDeck: DeckNode? {
        let last = UserDefaults.standard.object(forKey: "lastDeck") as? Int64
        if let deck = last.flatMap(deck), deck.counts.total > 0 { return deck }
        return decks.filter { $0.counts.total > 0 }.max { $0.counts.total < $1.counts.total }
    }

    // MARK: Changing

    /// Run a change off the main thread, then refresh. Shows the error, or `message` with an Undo button.
    @discardableResult
    func change(_ message: String? = nil, symbol: String = "checkmark.circle.fill", undo: Bool = true,
                _ work: @escaping @Sendable (Engine) throws -> Void) async -> Bool {
        do {
            try await engine.perform(work)
        } catch {
            show(error)
            return false
        }
        await refresh()
        if let message { toast = Toast(text: message, symbol: symbol, canUndo: undo) }
        if settings.autoSync, study == nil { sync.syncSoon(media: settings.syncMedia) }
        return true
    }

    func toggleCollapsed(_ deck: DeckNode) async {
        let id = deck.id, collapsed = !deck.isCollapsed
        do {
            let decks = try await engine.perform { engine in
                try engine.setCollapsed(collapsed, deck: id)
                return try engine.decks()
            }
            withAnimation(.snappy) { self.decks = decks }
        } catch { show(error) }
    }

    func undo() async {
        do {
            let undone = try await engine.perform { try $0.undoChange() }
            await refresh()
            toast = undone.map { Toast(text: "Undid \($0.lowercasedFirst)", symbol: "arrow.uturn.backward.circle.fill") }
                ?? Toast(text: "There is nothing to undo", symbol: "arrow.uturn.backward.circle")
        } catch {
            show(error)
        }
    }

    func show(_ error: Error) {
        if (error as? EngineError)?.isInterrupted == true || error is CancellationError { return }
        toast = Toast(text: error.localizedDescription, symbol: "exclamationmark.triangle.fill", isError: true)
    }

    /// True when a change to note types would turn the next ordinary sync into one that replaces a whole side.
    func schemaChangeForcesFullSync() async -> Bool {
        guard sync.account != nil else { return false }
        return (try? await engine.perform { try !$0.getDeckConfigsForUpdate(.init(1)).schemaModified }) ?? true
    }

    // MARK: Studying

    func startStudying(_ deck: Int64) async {
        await sync.yieldToStudy()
        UserDefaults.standard.set(deck, forKey: "lastDeck")
        study = StudyRequest(deck: deck)
    }

    func finishedStudying() async {
        await refresh()
        if settings.autoSync { await sync.sync(quiet: true, media: settings.syncMedia) }
        _ = try? await backups.create(force: false)
    }

    // MARK: Leaving and returning

    func becameActive() async {
        await open()
        guard phase == .ready, study == nil else { return }
        do {
            let files = files
            if Transfer.isReady, try await engine.perform({ try Transfer.adoptIfEmpty($0, files) }) { settings.welcomed = false } // shows what arrived
        } catch { show(error) }
        await refresh()
        await collectSharedNotes()
        if settings.autoSync { await sync.sync(quiet: true, media: settings.syncMedia) }
    }

    func enteredBackground() async {
        guard phase == .ready else { return }
        await publish()
        await Reminders.schedule(from: snapshot, settings: settings)
        if settings.autoSync { await sync.sync(quiet: true, media: false) }
        Refresher.schedule()
    }

    /// Widgets, badge and reminders hear about changes a moment later and only once, so they never hold up a screen.
    private func publishSoon() {
        isStale = true
        guard publishing == nil else { return }
        publishing = Task {
            while isStale {
                try? await Task.sleep(for: .milliseconds(500))
                isStale = false
                await publish()
            }
            publishing = nil
        }
    }
    @ObservationIgnored private var publishing: Task<Void, Never>?
    @ObservationIgnored private var isStale = false

    var snapshot = Snapshot()
    /// The session on screen, if there is one.
    @ObservationIgnored weak var session: StudyModel?
    @ObservationIgnored var widgetPlayer: AudioPlayer?

    // MARK: Opening files and links

    func handle(_ url: URL) {
        if url.isFileURL {
            importing = ImportRequest(url: url)
        } else if url.scheme == "yod" {
            switch url.host() {
            case "study":
                let id = Int64(url.lastPathComponent)
                Task {
                    await open()
                    if let deck = id ?? suggestedDeck?.id { await startStudying(deck) }
                }
            case "add": adding = AddRequest()
            case "browse": tab = .browse
            default: tab = .study
            }
        }
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
