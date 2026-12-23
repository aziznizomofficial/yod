import SwiftUI
import YodCore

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

    /// Whether the app is dark, whatever a single screen on top of it looks like.
    var isNight = false

    // Where the person is
    var tab = Tab.study
    var study: StudyRequest?
    var adding: AddRequest?
    var importing: ImportRequest?

    var browseRequest: BrowseModel.Filter.Kind?

    struct StudyRequest: Identifiable, Equatable { var id = UUID(); var deck: Int64 }
    struct AddRequest: Identifiable, Equatable { var id = UUID(); var deck: Int64?; var like: Anki_Notes_Note? }
    /// Several files are the parts of one series.
    struct ImportRequest: Identifiable, Equatable {
        var id = UUID()
        var files: [URL]
        var title: String?
        /// How many files of a series are no longer there.
        var missing = 0
    }

    private var openTask: Task<Void, Never>?

    private init() {
        do {
            engine = try Engine()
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
        sync = SyncModel(engine: engine, files: files, backups: backups)
        sync.onChange = { [weak self] in await self?.refresh() }
        sync.isStudying = { [weak self] in self?.study != nil }
        sync.onQuestion = { [weak self] in self?.ask($0) }
    }

    private func ask(_ question: SyncModel.Question) {
        let actions = question.answers(cards: cards).map { [sync] answer in
            (title: answer.title, action: { () -> Void in Task { await sync.answer(upload: answer.upload) } })
        }
        UIAlertController(question.title, question.message, cancel: "Decide later", actions: actions).showWhenPossible()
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
                try await engine.perform { try $0.open(files) }
                try await load() // throws when the file is damaged, which must not look like an empty collection
                if await adoptTransfer() { try await load() }
                #if DEBUG
                if Demo.isOn {
                    try await engine.perform { [transfer] in try Demo.fill($0); try Demo.deliver(to: transfer.folder) }
                    try await load()
                }
                #endif
                phase = .ready
                #if DEBUG
                if Demo.isOn, CommandLine.arguments.contains("-import") { importing = ImportRequest(files: [Demo.package]) }
                if Demo.isOn, CommandLine.arguments.contains("-table") { importing = ImportRequest(files: [Demo.table]) }
                if let place = Demo.place { handle(place) }
                Demo.turn()
                Demo.copy()
                #endif
                await collectSharedNotes()
            } catch {
                await fail(error)
            }
        }
        openTask = task
        await task.value
    }

    /// Files > On My iPhone > Yod > Transfer.
    private let transfer = Transfer(folder: URL.documentsDirectory.appending(path: "Transfer", directoryHint: .isDirectory))

    /// Use a collection that was copied onto this phone, as long as there is none yet. True when there was one.
    private func adoptTransfer() async -> Bool {
        do { return try await engine.perform { [transfer, files] in try transfer.adoptIfEmpty($0, files) } } catch {
            show(error)
            return false
        }
    }

    /// The collection cannot be used. It is closed, so that nothing writes to it any more.
    private func fail(_ error: any Error) async {
        phase = .failed(error.localizedDescription)
        (study, adding, importing) = (nil, nil, nil)
        try? await engine.perform { try $0.close() }
    }

    /// Go on with a backup, or with nothing, when the collection does not open. The damaged file is kept next to the backups.
    /// To sync then brings the copy on AnkiWeb, now or as soon as there is a connection.
    func recover(from package: URL?, thenSync: Bool = false) async {
        phase = .opening
        do {
            let files = files, folder = Backups.folder
            try await engine.perform { engine in
                try? engine.close()
                try engine.recover(files, from: package, keeping: folder)
            }
            try await load()
            phase = .ready
        } catch {
            let isBackupsFault = package != nil && (error as? EngineError).map { !$0.isDiskFull } == true
            return await fail(isBackupsFault ? PlainError("This backup does not open either. Please choose another one.") : error)
        }
        if thenSync { return await sync.sync(media: settings.syncMedia) }
        toast = Toast(text: package == nil ? "This is a new, empty collection" : "Backup restored")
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
        do { try await load() } catch { show(error) }
    }

    private func load() async throws {
        (decks, isOutdated) = try await engine.perform { (try $0.decks(), $0.isOutdated()) }
        changes += 1
        guard !isOutdated else { return } // the engine counts nothing before the update
        do { activity = try await engine.perform { try $0.activity() } } catch let error as EngineError where !error.isDamage {
            show(error) // one card that makes no sense must not lock out all others
        }
        publishSoon()
    }

    var allDecks: [DeckNode] { decks.flatMap(\.all) }
    var cards: Int { decks.reduce(0) { $0 + $1.cards } }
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

    /// Run a change off the main thread, then refresh. Shows the error, or `message` with an Undo button if there is
    /// something to take back.
    @discardableResult
    func change(_ message: String? = nil, symbol: String = "checkmark.circle.fill", _ work: @escaping @Sendable (Engine) throws -> Void) async -> Bool {
        await apply { engine in
            guard let message else { try work(engine); return nil }
            return Toast(text: message, symbol: symbol, undo: try engine.asOneStep(message, work) ? message : nil)
        }
    }

    /// The same for changes whose message depends on what came out.
    @discardableResult func apply(_ work: @escaping @Sendable (Engine) throws -> Toast?) async -> Bool {
        do {
            let message = try await engine.perform(work)
            await refresh()
            if let message { toast = message }
        } catch {
            show(error)
            return false
        }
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

    /// Show these cards in Browse.
    func browse(_ what: BrowseModel.Filter.Kind) {
        browseRequest = what
        tab = .browse
    }

    /// Take back the last change, or the one called `step` as long as nothing else was changed after it.
    func undo(_ step: String? = nil) async {
        do {
            let undone = try await engine.perform { try $0.undoChange(named: step) }
            await refresh()
            await session?.reload(keepSide: true)
            toast = undone.map { Toast(text: "Undone: \($0.midSentence)", symbol: "arrow.uturn.backward.circle.fill") }
                ?? Toast(text: step == nil ? "There is nothing to undo" : "Too late to undo this alone", symbol: "arrow.uturn.backward.circle")
        } catch {
            show(error)
        }
    }

    func show(_ error: Error) {
        if (error as? EngineError)?.isInterrupted == true || error is CancellationError { return }
        if (error as? EngineError)?.kind == .schedulerUpgradeRequired { return offerUpdate() }
        if case .failed = phase { return } // it says what is wrong already
        if (error as? EngineError)?.isCollectionClosed == true { return phase = .failed("It was closed for a moment and did not open again.") }
        if (error as? EngineError)?.isDamage == true {
            Task { await fail(error) }
            return
        }
        let advice = (error as? EngineError)?.isUnreadable == true ? " “Check the database” in Settings repairs that." : ""
        toast = Toast(text: error.localizedDescription + advice, symbol: "exclamationmark.triangle.fill", isError: true)
    }

    /// True when a change to note types would turn the next ordinary sync into one that replaces a whole side.
    func schemaChangeForcesFullSync() async -> Bool {
        guard sync.account != nil else { return false }
        return (try? await engine.perform { try !$0.getDeckConfigsForUpdate(.init(1)).schemaModified }) ?? true
    }

    // MARK: Collections of an old Anki

    /// Nothing can be studied before the collection is updated. It says so once by itself, and again when someone tries.
    private var isOutdated = false { didSet { if isOutdated, !oldValue { offerUpdate() } } }

    private func offerUpdate() {
        let next = sync.account == nil ? "" : " Yod then asks which copy to keep: choose the one on this phone."
        UIAlertController("Update your collection?", """
            It comes from an old version of Anki and follows a scheduler that is no longer in use. \
            Your cards keep their progress, and a backup is made first.\(next)
            """, cancel: "Not now", actions: [("Update", { [weak self] in Task { await self?.update() } })]).showWhenPossible()
    }

    private func update() async {
        do { try await backups.create(force: true) } catch { return show(error) }
        let done = await apply { engine in
            try engine.updateScheduler()
            return Toast(text: "Your collection is up to date")
        }
        if done, sync.account != nil { await sync.sync(media: settings.syncMedia) }
    }

    // MARK: Studying

    func startStudying(_ deck: Int64) async {
        guard !isOutdated else { return offerUpdate() }
        await sync.yieldToStudy()
        guard self.deck(deck) != nil else { return toast = Toast(text: "This deck is no longer here", symbol: "questionmark.folder", isError: true) }
        UserDefaults.standard.set(deck, forKey: "lastDeck")
        study = StudyRequest(deck: deck)
    }

    func finishedStudying() async {
        await refresh()
        if settings.autoSync { await sync.sync(quiet: true, media: settings.syncMedia) }
        _ = try? await backups.create(force: false)
    }

    // MARK: Leaving and returning

    @ObservationIgnored private var isInFront = false

    func becameActive() async {
        isInFront = true
        await open()
        guard phase == .ready, study == nil else { return }
        if transfer.isReady, await adoptTransfer() { settings.welcomed = false } // shows what arrived
        await refresh()
        await collectSharedNotes()
        if settings.autoSync { await sync.sync(quiet: true, media: settings.syncMedia) }
    }

    func enteredBackground() async {
        isInFront = false
        guard phase == .ready else { return }
        await publish()
        await Reminders.schedule(from: snapshot, settings: settings)
        Refresher.schedule()
        guard settings.autoSync else { return }
        // Someone who only reads a message in the middle of a session comes back at once, and wants to keep Undo.
        if study != nil { try? await Task.sleep(for: .seconds(10)) }
        if !isInFront { await sync.sync(quiet: true, media: false, duringSession: true) }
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
            importing = ImportRequest(files: [url])
        } else if url.scheme == "yod" {
            switch url.host() {
            case "study":
                let id = Int64(url.lastPathComponent)
                Task {
                    await open()
                    if let deck = id.flatMap(deck)?.id ?? suggestedDeck?.id { await startStudying(deck) }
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
    /// Anki writes "Answer Card", which looks odd in the middle of a sentence. Names inside other texts stay as they are.
    var midSentence: String { split(separator: " ").allSatisfy { $0.first?.isUppercase == true } ? lowercased() : lowercasedFirst }
}
