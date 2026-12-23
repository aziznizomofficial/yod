import Foundation

/// What kind of file someone wants to bring in.
public enum DeckFile: Sendable, Equatable {
    /// Decks to add to the collection (.apkg).
    case package
    /// A whole collection that replaces the current one (.colpkg).
    case collection
    /// Notes as text, one per line (.csv, .tsv, .txt).
    case text

    public init?(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "apkg", "zip": self = .package
        case "colpkg": self = .collection
        case "csv", "tsv", "txt": self = .text
        default: return nil
        }
    }
}

/// A look inside a deck file before any of it reaches the real collection.
///
/// The file goes into a second, throwaway collection with its own engine, which disappears with this object.
public final class DeckSample: Sendable {
    public let engine: Engine
    public let files: CollectionFiles
    public let notes: Int
    /// In the order they would be learned.
    public let cards: [Int64]
    public let decks: [DeckNode]
    /// Cards that somebody has already studied.
    public let studied: Int
    public let media: Int

    /// Several files are the parts of one series. `report` hears which of them is being read, and may throw to stop.
    public init(_ sources: [URL], kind: DeckFile, report: (Int) throws -> Void = { _ in }) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Sample-\(UUID().uuidString)", directoryHint: .isDirectory)
        let engine = try Engine()
        let files = CollectionFiles(folder: folder)
        do {
            if kind == .collection {
                try engine.replaceCollection(files, with: sources[0])
                try engine.open(files)
            } else {
                try engine.open(files)
                var options = Anki_ImportExport_ImportAnkiPackageOptions()
                options.withScheduling = true
                options.withDeckConfigs = true
                if sources.count == 1 { _ = try engine.importPackage(sources[0], options: options) }
                else { _ = try engine.importSeries(sources, named: nil, options: options, report: report) }
            }
            notes = try engine.searchNotes("").count
            cards = try engine.searchCards("", column: "cardDue")
            studied = try engine.searchCards("-is:new").count
            decks = try engine.decks().filter { $0.cards > 0 }
            media = (try? FileManager.default.contentsOfDirectory(atPath: files.media.path(percentEncoded: false)).count) ?? 0
        } catch {
            try? engine.close()
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        self.engine = engine
        self.files = files
    }

    deinit {
        let engine = engine, folder = files.folder
        DispatchQueue.global(qos: .utility).async {
            try? engine.close()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Files of the last run that are of no use any more, like the sample of a deck when the app was stopped in the middle of an import.
    public static func removeLeftovers() {
        let mine = ["Sample-", "Import-", "Download-", "Web-", "Export", "picture-"]
        let items = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        // The list is made at once, so that nothing which appears from now on is touched.
        let old = items.filter { item in mine.contains { item.lastPathComponent.hasPrefix($0) } }
        Task.detached(priority: .utility) { for item in old { try? FileManager.default.removeItem(at: item) } }
    }
}

/// How an import went, in numbers and with the notes it touched.
public struct ImportSummary: Sendable, Equatable {
    public var added: [Int64] = []
    /// How many cards the new notes brought.
    public var cards = 0
    public var updated: [Int64] = []
    /// Already there, so nothing changed.
    public var same = 0
    /// Left out, with the reason and how many.
    public var skipped: [String: Int] = [:]
    /// The deck to open next.
    public var deck: Int64?

    public var touched: [Int64] { added + updated }

    init() {}

    /// The next file of a series. What it changes in notes that an earlier file brought is no news.
    mutating func add(_ other: ImportSummary) {
        let known = Set(added + updated)
        added += other.added
        updated += other.updated.filter { !known.contains($0) }
        same += other.same
        skipped.merge(other.skipped, uniquingKeysWith: +)
    }

    init(_ log: Anki_ImportExport_ImportResponse.Log) {
        // Text notes whose first field already existed. What happened to them depends on what was asked for.
        let matched = log.firstFieldMatch.map(\.id.nid)
        added = log.new.map(\.id.nid) + (log.dupeResolution == .duplicate ? matched : [])
        updated = log.updated.map(\.id.nid) + (log.dupeResolution == .update ? matched : [])
        same = log.duplicate.count + (log.dupeResolution == .preserve ? matched.count : 0)
        for (reason, count) in [("their note type has changed here", log.conflicting.count), ("no such note type", log.missingNotetype.count),
                                ("no such deck", log.missingDeck.count), ("the first field is empty", log.emptyFirstField.count)] where count > 0 {
            skipped[reason] = count
        }
    }
}

extension Engine {
    public func importPackage(_ file: URL, options: Anki_ImportExport_ImportAnkiPackageOptions) throws -> ImportSummary {
        var request = Anki_ImportExport_ImportAnkiPackageRequest()
        request.packagePath = file.path(percentEncoded: false)
        request.options = options
        return try counting { try importAnkiPackage(request) }
    }

    /// Bring in the files of a series as one step that Undo takes back at once. Several new decks go into one with this
    /// name, in the order of their numbers. A file that cannot be read is left out.
    public func importSeries(_ files: [URL], named name: String?, options: Anki_ImportExport_ImportAnkiPackageOptions, report: (Int) throws -> Void = { _ in }) throws -> ImportSummary {
        let before = try Set(decks().map(\.id)), cards = try searchCards("").count
        var sum = ImportSummary(), failure: (any Error)?
        _ = try asOneStep("Decks added") { engine, join in
            for (n, file) in files.enumerated() {
                try report(n)
                var request = Anki_ImportExport_ImportAnkiPackageRequest()
                request.packagePath = file.path(percentEncoded: false)
                request.options = options
                do {
                    try sum.add(ImportSummary(engine.importAnkiPackage(request).log))
                } catch let error as EngineError where !error.isInterrupted {
                    failure = error
                    sum.skipped["the file could not be read", default: 0] += 1
                }
                try join()
            }
            let new = try engine.decks().filter { !before.contains($0.id) && $0.cards > 0 }
            if let name, new.count > 1 { try engine.gather(new, into: name, join) }
        }
        if let failure, sum.touched.isEmpty, sum.same == 0 { throw failure }
        sum.cards = try searchCards("").count - cards
        sum.deck = try? topDeck(ofNotes: sum.touched)
        return sum
    }

    /// Put decks inside another one. Numbers in their names get the same length, because Anki sorts by letters: "Lesson 2"
    /// would come after "Lesson 10".
    private func gather(_ decks: [DeckNode], into parent: String, _ join: () throws -> Void) throws {
        let number = #/[0-9]+/#
        let digits = decks.compactMap { $0.fullName.firstMatch(of: number)?.0.count }.max() ?? 0
        for deck in decks {
            var name = deck.fullName
            if let match = name.firstMatch(of: number), match.0.count < digits {
                name.replaceSubrange(match.range, with: String(repeating: "0", count: digits - match.0.count) + match.0)
            }
            var request = Anki_Decks_RenameDeckRequest()
            request.deckID = deck.id
            request.newName = "\(parent.replacing("::", with: ": "))::\(name)"
            _ = try renameDeck(request)
            try join()
        }
    }

    public func importText(_ file: URL, _ metadata: Anki_ImportExport_CsvMetadata) throws -> ImportSummary {
        var request = Anki_ImportExport_ImportCsvRequest()
        request.path = file.path(percentEncoded: false)
        request.metadata = metadata
        request.metadata.preview = []
        return try counting { try importCsv(request) }
    }

    private func counting(_ run: () throws -> Anki_ImportExport_ImportResponse) throws -> ImportSummary {
        let before = try searchCards("").count
        var summary = try ImportSummary(run().log)
        summary.cards = try searchCards("").count - before
        summary.deck = try? topDeck(ofNotes: summary.touched)
        return summary
    }

    /// The deck that holds all these notes: the shared parent if they are spread over several.
    public func topDeck(ofNotes notes: [Int64]) throws -> Int64? {
        // A spread of notes is enough to see every deck of an ordinary import.
        let step = max(1, notes.count / 40)
        var parents: [Substring]?
        for i in stride(from: 0, to: notes.count, by: step) {
            for id in try cardsOfNote(.init(notes[i])).cids.prefix(1) {
                let card = try getCard(.init(id))
                let name = try getDeck(.init(card.homeDeck)).name
                let parts = name.split(separator: "::")
                parents = parents.map { zip($0, parts).prefix { $0 == $1 }.map(\.0) } ?? parts
            }
        }
        guard let parents, !parents.isEmpty else { return nil }
        return try getDeckIdByName(.init(parents.joined(separator: "::"))).did
    }

    /// Put a `.colpkg` in place of the collection in `files`. The collection has to be closed.
    public func replaceCollection(_ files: CollectionFiles, with package: URL) throws {
        try FileManager.default.createDirectory(at: files.media, withIntermediateDirectories: true)
        var request = Anki_ImportExport_ImportCollectionPackageRequest()
        request.colPath = files.collection.path(percentEncoded: false)
        request.backupPath = package.path(percentEncoded: false)
        request.mediaFolder = files.media.path(percentEncoded: false)
        request.mediaDb = files.mediaDB.path(percentEncoded: false)
        try importCollectionPackage(request)
    }

    /// Put a backup, or an empty collection, in place of one whose file is damaged, and open it. The damaged file goes
    /// into `folder`. When the backup is no good either, everything stays as it was. The collection has to be closed.
    public func recover(_ files: CollectionFiles, from package: URL?, keeping folder: URL) throws {
        let manager = FileManager.default, own = files.collection.path(percentEncoded: false)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appending(path: "damaged-\(Int(Date.now.timeIntervalSince1970)).anki2").path(percentEncoded: false)
        let endings = ["", "-wal", "-shm"]
        var moved: [String] = []
        func putBack() { for ending in moved { try? manager.moveItem(atPath: kept + ending, toPath: own + ending) } }
        do {
            for ending in endings where manager.fileExists(atPath: own + ending) {
                try manager.moveItem(atPath: own + ending, toPath: kept + ending)
                moved.append(ending)
            }
        } catch {
            putBack()
            throw error
        }
        do {
            if let package { try replaceCollection(files, with: package) }
            try open(files)
            _ = try decks() // a file can open and still have damage inside
        } catch {
            try? close()
            for ending in endings { try? manager.removeItem(atPath: own + ending) } // what came in place of the moved files
            putBack()
            throw error
        }
    }
}

// MARK: - Export

public struct ExportOptions: Sendable, Equatable {
    public enum Format: String, CaseIterable, Identifiable, Sendable {
        case package, collection, notes, cards
        public var id: Self { self }
        public var fileExtension: String { self == .package ? "apkg" : self == .collection ? "colpkg" : "txt" }
    }
    public var format = Format.package
    /// Nil means every deck.
    public var deck: Int64?
    public var notes: [Int64]?
    public var progress = true
    public var presets = true
    public var media = true
    public var legacy = false
    public var html = false
    public var tags = true
    public init() {}
}

extension Engine {
    /// Writes the file and returns how many notes or cards it holds. A whole-collection export closes the
    /// collection, so it is opened again before this returns.
    public func export(_ options: ExportOptions, to file: URL, collection files: CollectionFiles) throws -> Int {
        let path = file.path(percentEncoded: false)
        var limit = Anki_ImportExport_ExportLimit()
        if let notes = options.notes {
            limit.noteIds.noteIds = notes
        } else if let deck = options.deck {
            limit.deckID = deck
        } else {
            limit.wholeCollection = .init()
        }
        switch options.format {
        case .package:
            var request = Anki_ImportExport_ExportAnkiPackageRequest()
            request.outPath = path
            request.limit = limit
            request.options.withScheduling = options.progress
            request.options.withDeckConfigs = options.presets
            request.options.withMedia = options.media
            request.options.legacy = options.legacy
            return Int(try exportAnkiPackage(request).val)
        case .collection:
            let cards = try searchCards("").count
            var request = Anki_ImportExport_ExportCollectionPackageRequest()
            request.outPath = path
            request.includeMedia = options.media
            request.legacy = options.legacy
            let result = Result { try exportCollectionPackage(request) }
            try open(files)
            try result.get()
            return cards
        case .notes:
            var request = Anki_ImportExport_ExportNoteCsvRequest()
            request.outPath = path
            request.limit = limit
            request.withHtml = options.html
            request.withTags = options.tags
            request.withDeck = true
            request.withNotetype = true
            request.withGuid = false
            return Int(try exportNoteCsv(request).val)
        case .cards:
            var request = Anki_ImportExport_ExportCardCsvRequest()
            request.outPath = path
            request.limit = limit
            request.withHtml = options.html
            return Int(try exportCardCsv(request).val)
        }
    }
}
