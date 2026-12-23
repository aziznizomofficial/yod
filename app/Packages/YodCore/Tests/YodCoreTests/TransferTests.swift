import Foundation
import Testing
@testable import YodCore

@Suite struct TransferTests {
    private func file(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yod-out-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    @Test func aDeckTravelsWithMediaAndCanBeLookedAtFirst() throws {
        let from = try Sandbox()
        let picture = try from.engine.addMedia(Data([1, 2, 3]), name: "dot.png")
        try from.add("Basic", ["one", "<img src=\"\(picture)\">"], deck: "Trip::A")
        try from.add("Basic", ["two", "2"], deck: "Trip::B")
        var options = ExportOptions()
        options.deck = try from.engine.deck(named: "Trip")
        let out = file("trip.apkg")
        #expect(try from.engine.export(options, to: out, collection: from.files) == 2)

        let sample = try DeckSample([out], kind: .package)
        #expect(sample.notes == 2 && sample.cards.count == 2 && sample.media == 1 && sample.studied == 0)
        #expect(sample.decks.map(\.name) == ["Trip"])

        let to = try Sandbox()
        #expect(try to.engine.searchNotes("").isEmpty)
        let result = try to.engine.importPackage(out, options: to.engine.getImportAnkiPackagePresets())
        #expect(result.added.count == 2 && result.cards == 2 && result.updated.isEmpty && result.same == 0)
        #expect(try result.deck == to.engine.deck(named: "Trip"))
        #expect(FileManager.default.fileExists(atPath: to.files.media.appending(path: picture).path()))
        let again = try to.engine.importPackage(out, options: to.engine.getImportAnkiPackagePresets())
        #expect(again.added.isEmpty && again.cards == 0 && again.same == 2)
    }

    /// More files than Anki has undo steps, and one of them broken.
    @Test func aSeriesComesInAsOneTidyDeck() throws {
        let from = try Sandbox()
        var files: [URL] = []
        for n in 1...34 {
            try from.add("Basic", ["front \(n)", "back"], deck: "Lesson \(n)")
            var options = ExportOptions()
            options.deck = try from.engine.deck(named: "Lesson \(n)")
            files.append(file("lesson.apkg"))
            _ = try from.engine.export(options, to: files[n - 1], collection: from.files)
        }
        let broken = file("broken.apkg")
        try Data("not a deck".utf8).write(to: broken)
        let sample = try DeckSample(files, kind: .package)
        #expect(sample.cards.count == 34 && sample.decks.count == 34)

        let to = try Sandbox(), presets = try to.engine.getImportAnkiPackagePresets()
        try to.add("Basic", ["mine", "1"], deck: "Mine")
        let before = try to.engine.decks()
        let result = try to.engine.importSeries(files + [broken], named: "Course::A", options: presets)
        #expect(result.added.count == 34 && result.cards == 34 && result.skipped.values.reduce(0, +) == 1)
        let course = try #require(try to.engine.decks().first { $0.name == "Course: A" })
        #expect(course.id == result.deck && course.children.map(\.name) == (1...34).map { $0 < 10 ? "Lesson 0\($0)" : "Lesson \($0)" })
        _ = try to.engine.undo()
        #expect(try to.engine.decks() == before && to.engine.searchCards("").count == 1)

        // Stopped half-way, nothing stays either.
        #expect(throws: CancellationError.self) {
            try to.engine.importSeries(files, named: "Course", options: presets) { if $0 == 32 { throw CancellationError() } }
        }
        #expect(try to.engine.decks() == before && to.engine.searchCards("").count == 1)
    }

    @Test func aWholeCollectionReplacesAnother() throws {
        let from = try Sandbox()
        try from.add("Basic", ["kept", "1"])
        var options = ExportOptions()
        options.format = .collection
        let out = file("all.colpkg")
        #expect(try from.engine.export(options, to: out, collection: from.files) == 1)
        #expect(try from.engine.searchNotes("").count == 1, "the collection is open again after the export")

        let sample = try DeckSample([out], kind: .collection)
        #expect(sample.notes == 1)

        let to = try Sandbox()
        try to.add("Basic", ["old", "1"])
        try to.add("Basic", ["older", "1"])
        try to.engine.close()
        try to.engine.replaceCollection(to.files, with: out)
        try to.engine.open(to.files)
        #expect(try to.engine.searchNotes("").count == 1 && to.engine.searchNotes("kept").count == 1)
    }

    @Test func abrokenFileChangesNothing() throws {
        let bad = file("bad.colpkg")
        try Data("not a zip".utf8).write(to: bad)
        #expect(throws: (any Error).self) { try DeckSample([bad], kind: .collection) }
        let box = try Sandbox()
        try box.add("Basic", ["safe", "1"])
        try box.engine.close()
        #expect(throws: (any Error).self) { try box.engine.replaceCollection(box.files, with: bad) }
        try box.engine.open(box.files)
        #expect(try box.engine.searchNotes("safe").count == 1)
    }

    /// The file is garbage, was cut short, or has a bad stretch in the middle. The last one even opens.
    @Test(arguments: ["garbage", "cut", "middle"]) func aDamagedCollectionGivesWayToABackup(_ harm: String) throws {
        let box = try Sandbox(), backups = box.home.appending(path: "Backups")
        for i in 0..<2000 { try box.add("Basic", ["front \(i)", String(repeating: "back \(i) ", count: 20)]) }
        #expect(try box.engine.backup(to: backups, force: true))
        let backup = try #require(FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).first)
        try box.engine.close()
        var data = try Data(contentsOf: box.files.collection)
        switch harm {
        case "garbage": data = Data(repeating: 0x55, count: 100_000)
        case "cut": data = data.prefix(data.count / 2)
        default: data.replaceSubrange(data.count / 3 ..< data.count / 3 * 2, with: Data(repeating: 0x55, count: data.count / 3))
        }
        try data.write(to: box.files.collection)
        let problem = #expect(throws: EngineError.self) {
            try box.engine.open(box.files)
            _ = try box.engine.decks()
        }
        #expect(problem?.isDamage == true && problem?.localizedDescription == "The file is damaged.")
        try? box.engine.close()
        data = try Data(contentsOf: box.files.collection) // opening it changed some bytes

        // A backup that is no good leaves everything as it was.
        let bad = file("bad.colpkg")
        try Data("not a zip".utf8).write(to: bad)
        let refusal = #expect(throws: EngineError.self) { try box.engine.recover(box.files, from: bad, keeping: backups) }
        #expect(refusal?.localizedDescription == "This file is damaged or incomplete.")
        #expect(try Data(contentsOf: box.files.collection) == data)
        // So does a folder that cannot take the damaged file.
        let locked = file("x").deletingLastPathComponent().appending(path: "Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        #expect(throws: CocoaError.self) { try box.engine.recover(box.files, from: backup, keeping: locked) }
        #expect(try Data(contentsOf: box.files.collection) == data)

        try box.engine.recover(box.files, from: backup, keeping: backups)
        #expect(try box.engine.searchNotes("").count == 2000)
        let kept = try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("damaged-") && $0.pathExtension == "anki2" }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: #require(kept.first)) == data)

        try box.engine.close()
        try box.engine.recover(box.files, from: nil, keeping: file("x").deletingLastPathComponent())
        #expect(try box.engine.searchNotes("").isEmpty)
    }

    /// The list of pictures and sounds is a file of its own, and no reason to give up the collection.
    @Test func aDamagedListOfPicturesIsMadeAnew() throws {
        let box = try Sandbox(), picture = Data("picture".utf8)
        try box.add("Basic", [#"<img src="one.png">"#, ""])
        #expect(try box.engine.addMedia(picture, name: "one.png") == "one.png")
        for harm in [Data(repeating: 0x55, count: 30_000), Data("SQLite format 3\0".utf8) + Data(repeating: 0x55, count: 30_000)] {
            box.files.forgetSyncedMedia()
            try harm.write(to: box.files.mediaDB)
            #expect(box.files.hasDamagedMediaList)
            #expect(try box.engine.addMedia(picture, name: "one.png") == "one.png")
            #expect(!box.files.hasDamagedMediaList)
            #expect(try box.engine.checkMedia().missing.isEmpty)
        }
        #expect(try box.engine.decks().count == 1)
    }

    /// One value that cannot be is no damage of the file: the decks are there, and the check puts it right.
    @Test func aCardThatMakesNoSenseLocksNobodyOut() throws {
        let box = try Sandbox()
        try box.add("Basic", ["question", "answer"])
        try box.engine.close()
        try box.sql("UPDATE cards SET ivl = -5")
        try box.engine.open(box.files)
        #expect(try box.engine.decks().count == 1)
        let problem = #expect(throws: EngineError.self) { try box.engine.activity() }
        #expect(problem?.isDamage == false && problem?.isUnreadable == true)
        #expect(problem?.localizedDescription == "Some of the cards cannot be read.")
        _ = try box.engine.checkDatabase()
        #expect(try box.engine.activity().answered == 0)
    }

    // MARK: Copied over by hand

    /// A folder as it looks some seconds after everything was copied into it.
    private func arrived(_ from: Sandbox) throws -> Transfer {
        let folder = file("x").deletingLastPathComponent().appending(path: "Transfer", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: from.files.folder, to: folder)
        let transfer = Transfer(folder: folder)
        #expect(!transfer.isReady, "the last file has only just been written")
        try settle(folder)
        #expect(transfer.isReady)
        return transfer
    }

    private func settle(_ folder: URL) throws {
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)) {
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-60)], ofItemAtPath: folder.appending(path: path).path(percentEncoded: false))
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @Test func aCopiedCollectionIsTakenOver() throws {
        let from = try Sandbox(), to = try Sandbox()
        let picture = try from.engine.addMedia(Data([1, 2, 3]), name: "dot.png")
        try from.add("Basic", ["word", picture])
        #expect(exists(from.files.folder.appending(path: "collection.anki2-wal")), "copied while the other Anki is open")
        try Data("a list".utf8).write(to: from.files.mediaDB)
        let transfer = try arrived(from)

        #expect(try transfer.adoptIfEmpty(to.engine, to.files))
        #expect(try to.engine.searchNotes("word").count == 1)
        #expect(exists(to.files.media.appending(path: picture)))
        #expect(!exists(to.files.mediaDB), "the list of files already in sync must stay behind")
        #expect(try !transfer.adoptIfEmpty(to.engine, to.files), "only once")
    }

    @Test func cardsAreNeverReplacedByACopy() throws {
        let from = try Sandbox(), to = try Sandbox()
        try from.add("Basic", ["new", "1"])
        try to.add("Basic", ["mine", "1"])
        let transfer = try arrived(from)
        #expect(try !transfer.adoptIfEmpty(to.engine, to.files))
        #expect(try to.engine.searchNotes("mine").count == 1 && transfer.isReady)
    }

    @Test func aCopyThatDoesNotOpenIsGivenBack() throws {
        let from = try Sandbox(), to = try Sandbox()
        let transfer = try arrived(from)
        for ending in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: transfer.folder.appending(path: "collection.anki2" + ending)) }
        try Data("half of a file".utf8).write(to: transfer.folder.appending(path: "collection.anki2"))
        try settle(transfer.folder)
        _ = try to.engine.deck(named: "Mine")

        #expect(throws: Transfer.Rejected.self) { try transfer.adoptIfEmpty(to.engine, to.files) }
        #expect(try to.engine.deckNames().map(\.name).contains("Mine"), "the collection that was there still works")
        #expect(exists(transfer.folder.appending(path: "Could not be opened/collection.anki2")))
        #expect(try !transfer.adoptIfEmpty(to.engine, to.files), "it is not tried again")
    }

    @Test func aTakeoverThatWasCutShortGoesOn() throws {
        let from = try Sandbox(), to = try Sandbox()
        try from.add("Basic", ["word", "1"])
        try from.engine.close()
        try FileManager.default.copyItem(at: from.files.folder, to: to.home.appending(path: "Arriving"))
        try from.engine.open(from.files)
        #expect(try Transfer(folder: to.home.appending(path: "Transfer")).adoptIfEmpty(to.engine, to.files))
        #expect(try to.engine.searchNotes("word").count == 1)
    }

    @Test func textBecomesNotes() throws {
        let box = try Sandbox()
        let table = file("words.csv")
        try Data("kitob,book,noun\nqalam,\"pen, pencil\",noun\n,empty,x\n".utf8).write(to: table)
        var request = Anki_ImportExport_CsvMetadataRequest()
        request.path = table.path(percentEncoded: false)
        request.notetypeID = try box.engine.getNotetypeIdByName(.init("Basic")).ntid
        var metadata = try box.engine.getCsvMetadata(request)
        #expect(metadata.delimiter == .comma && metadata.columnLabels.count == 3 && metadata.preview.count == 3)
        metadata.globalNotetype.fieldColumns = [1, 2]
        metadata.tagsColumn = 3
        metadata.deckID = try box.engine.deck(named: "Words")
        let result = try box.engine.importText(table, metadata)
        #expect(result.added.count == 2 && result.skipped["the first field is empty"] == 1)
        #expect(try box.engine.searchNotes("deck:Words tag:noun").count == 2)
        #expect(try box.engine.searchNotes("\"back:pen, pencil\"").count == 1)
        #expect(try result.deck == box.engine.deck(named: "Words"))

        // The same table again: notes are found by their first field and brought up to date.
        try Data("kitob,a book,noun\n".utf8).write(to: table)
        let second = try box.engine.importText(table, metadata)
        #expect(second.added.isEmpty && second.cards == 0 && second.updated.count == 1)

        var options = ExportOptions()
        options.format = .notes
        let out = file("notes.txt")
        #expect(try box.engine.export(options, to: out, collection: box.files) == 2)
        #expect(try String(contentsOf: out, encoding: .utf8).contains("a book"))
    }
}
