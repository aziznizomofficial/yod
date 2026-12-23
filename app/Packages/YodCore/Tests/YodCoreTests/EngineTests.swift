import Foundation
import SQLite3
import Testing
@testable import YodCore

/// A throwaway collection on disk, closed and deleted at the end of the test.
final class Sandbox {
    let engine: Engine
    let files: CollectionFiles
    let home: URL

    init(copying source: URL? = nil) throws {
        home = FileManager.default.temporaryDirectory.appending(path: "yod-\(UUID().uuidString)", directoryHint: .isDirectory)
        files = CollectionFiles(folder: home.appending(path: "Collection", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if let source { try FileManager.default.copyItem(at: source, to: files.folder) }
        engine = try Engine()
        try engine.open(files)
    }

    deinit {
        try? engine.close()
        try? FileManager.default.removeItem(at: home)
    }

    func notetype(_ name: String) throws -> Anki_Notetypes_Notetype {
        try engine.getNotetype(engine.getNotetypeIdByName(.init(name)))
    }

    @discardableResult
    func add(_ type: String, _ fields: [String], deck: String = "Test", tags: [String] = []) throws -> Int64 {
        var note = try engine.newNote(engine.getNotetypeIdByName(.init(type)))
        for (i, text) in fields.enumerated() { note.fields[i] = text }
        note.tags = tags
        var request = Anki_Notes_AddNoteRequest()
        request.note = note
        request.deckID = try engine.deck(named: deck)
        return try engine.addNote(request).noteID
    }

    func queue(limit: UInt32 = 5) throws -> Anki_Scheduler_QueuedCards {
        var request = Anki_Scheduler_GetQueuedCardsRequest()
        request.fetchLimit = limit
        return try engine.getQueuedCards(request)
    }

    func answer(_ item: Anki_Scheduler_QueuedCards.QueuedCard, _ rating: Anki_Scheduler_CardAnswer.Rating) throws {
        try engine.answerCard(item.answer(rating, milliseconds: 1500))
    }

    /// Change the closed collection behind the engine's back, the way other programs may have left it.
    func sql(_ statement: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(files.collection.path(percentEncoded: false), &database) == SQLITE_OK)
        try #require(sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK)
    }
}

@Suite struct EngineTests {
    @Test func opensAnEmptyCollection() throws {
        let box = try Sandbox()
        #expect(try box.engine.deckNames().map(\.name) == ["Default"])
        #expect(try box.engine.searchCards("").isEmpty)
    }

    @Test func reportsReadableErrors() throws {
        let box = try Sandbox()
        #expect(throws: EngineError.self) { try box.engine.searchCards("(unclosed") }
        do {
            _ = try box.engine.searchCards("(unclosed")
        } catch let error as EngineError {
            #expect(error.kind == .searchError)
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test func studiesUndoesAndCounts() throws {
        let box = try Sandbox()
        for i in 1...3 { try box.add("Basic", ["Q\(i)", "A\(i)"]) }
        try box.engine.setCurrentDeck(.init(box.engine.deck(named: "Test")))

        let first = try box.queue()
        #expect(first.newCount == 3)
        try box.answer(first.cards[0], .good)
        let second = try box.queue()
        #expect(second.newCount == 2 && second.learningCount == 1)
        #expect(second.cards[0].card.id != first.cards[0].card.id)

        try box.engine.undo()
        let undone = try box.queue()
        #expect(undone.newCount == 3)
        #expect(undone.cards[0].card.id == first.cards[0].card.id)
    }

    @Test func nextIntervalsAreDescribed() throws {
        let box = try Sandbox()
        try box.add("Basic", ["Q", "A"])
        try box.engine.setCurrentDeck(.init(box.engine.deck(named: "Test")))
        let labels = try box.engine.describeNextStates(box.queue().cards[0].states).vals
        #expect(labels.count == 4 && labels.allSatisfy { !$0.isEmpty })
    }

    @Test func countsByDeckIncludeChildren() throws {
        let box = try Sandbox()
        try box.add("Basic", ["a", "b"], deck: "Arabic::Book 1")
        try box.add("Basic", ["c", "d"], deck: "Arabic::Book 2")
        let arabic = try #require(box.engine.deckTree().children.first { $0.name == "Arabic" })
        #expect(arabic.newCount == 2)
        #expect(arabic.children.map(\.name) == ["Book 1", "Book 2"])
    }

    @Test func filterTextIsEscapedByTheEngine() throws {
        let box = try Sandbox()
        try box.add("Basic", ["x", "y"], deck: "It's \"quoted\" (odd)")
        let text = try box.engine.searchText { $0.deck = "It's \"quoted\" (odd)" }
        #expect(try box.engine.searchCards(text).count == 1)
    }

    @Test func backsUpAndExports() throws {
        let box = try Sandbox()
        try box.add("Basic", ["Q", "A"])
        let folder = box.files.folder.appending(path: "backups")
        #expect(try box.engine.backup(to: folder, force: true))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).count == 1)

        let package = box.files.folder.appending(path: "out.apkg")
        var export = Anki_ImportExport_ExportAnkiPackageRequest()
        export.outPath = package.path()
        export.options.withMedia = true
        export.limit.wholeCollection = Anki_Generic_Empty()
        #expect(try box.engine.exportAnkiPackage(export).val == 1)

        let other = try Sandbox()
        var request = Anki_ImportExport_ImportAnkiPackageRequest()
        request.packagePath = package.path()
        request.options = try other.engine.getImportAnkiPackagePresets()
        let log = try other.engine.importAnkiPackage(request).log
        #expect(log.new.count == 1)
        #expect(try other.engine.searchNotes("").count == 1)
    }

    @Test func configRoundTrips() throws {
        let box = try Sandbox()
        try box.engine.setConfig("yodTest", to: ["a": 1])
        #expect(box.engine.config("yodTest") == ["a": 1])
        #expect(box.engine.config("missing", as: Int.self) == nil)
    }
}
