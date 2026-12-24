import Foundation
import Observation
import Synchronization
import YodCore

/// Brings a file, or a series of them, into the collection: look inside, choose, add.
@Observable
final class ImportModel {
    enum Step: Equatable { case reading(String), ready, working(String), done(ImportSummary), replaced, failed(String) }

    private(set) var step = Step.reading("Opening…")
    private(set) var kind = DeckFile.package
    private(set) var sample: DeckSample?
    let title: String

    // Decks
    var options = Anki_ImportExport_ImportAnkiPackageOptions()

    // Text
    var table = Anki_ImportExport_CsvMetadata()
    private(set) var notetypes: [Anki_Notetypes_NotetypeNameId] = []
    private(set) var fields: [String] = []
    var tags = ""
    /// What the engine made of the text the last time it read it.
    @ObservationIgnored private var answer = Anki_ImportExport_CsvMetadata()
    @ObservationIgnored private var reading: Task<Void, Never>?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let sources: [URL]
    /// Our own copies, in a folder that disappears with this object.
    @ObservationIgnored private var files: [URL] = []
    @ObservationIgnored private let folder = FileManager.default.temporaryDirectory.appending(path: "Import-\(UUID().uuidString)", directoryHint: .isDirectory)
    @ObservationIgnored private let stop = Stop()

    init(app: AppModel, request: AppModel.ImportRequest) {
        self.app = app
        sources = request.files
        title = request.title ?? request.files[0].deletingPathExtension().lastPathComponent
    }

    isolated deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: Reading

    func read() async {
        guard files.isEmpty else { return }
        do {
            files = try await Self.copy(sources, into: folder)
            guard let kind = DeckFile(files[0]) else { throw PlainError("Yod can open .apkg, .colpkg, .csv, .tsv and .txt files.") }
            self.kind = kind
            if kind == .text {
                notetypes = try await app.engine.perform { try $0.getNotetypeNames().entries }
                try await readTable()
            } else {
                step = .reading("Looking inside…")
                options = try await app.engine.perform { try $0.getImportAnkiPackagePresets() }
                let report = report { [weak self] in self?.step = .reading($0) }
                sample = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) { [files] in try DeckSample(files, kind: kind, report: report) }.value
                } onCancel: { [stop] in stop.isWanted.store(true, ordering: .relaxed) } // the page was closed
                // Somebody else's progress is no use to you, but your own is. A deck without any needs no question.
                if sample?.studied == 0 { options.withScheduling = false }
            }
            step = .ready
        } catch {
            step = .failed(error.localizedDescription)
        }
    }

    /// Files from other apps are only readable for a moment, and a shared deck may be replaced while it is read.
    @concurrent private static func copy(_ sources: [URL], into folder: URL) async throws -> [URL] {
        try sources.enumerated().map { n, url in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let place = folder.appending(path: "\(n)", directoryHint: .isDirectory), target = place.appending(path: url.lastPathComponent)
            // A download is Yod's own already. It only moves, so that nothing stays behind.
            let isOwn = url.path().hasPrefix(FileManager.default.temporaryDirectory.path())
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            var failure: NSError?, problem: (any Error)?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { url in
                do { try isOwn ? FileManager.default.moveItem(at: url, to: target) : FileManager.default.copyItem(at: url, to: target) } catch { problem = error }
            }
            if let error = failure ?? problem { throw error }
            return target
        }
    }

    /// Asked for from the main thread, looked at by the engine between two files.
    private final class Stop: Sendable { let isWanted = Atomic(false) }

    /// Tells how far a series is, and ends it when that was asked for.
    private func report(_ show: @escaping @MainActor (String) -> Void) -> @Sendable (Int) throws -> Void {
        let all = files.count
        return { [stop] n in
            if stop.isWanted.exchange(false, ordering: .relaxed) { throw CancellationError() }
            Task { @MainActor in show("\(n + 1) of \(all)") }
        }
    }

    private func readTable(sameColumns: Bool = false) async throws {
        guard let file = files.first else { return }
        var request = Anki_ImportExport_CsvMetadataRequest()
        request.path = file.path(percentEncoded: false)
        let isFirst = table.columnLabels.isEmpty
        if !isFirst {
            request.delimiter = table.delimiter
            request.isHtml = table.isHtml
        }
        if table.globalNotetype.id != 0 { request.notetypeID = table.globalNotetype.id }
        if case .deckID(let deck)? = table.deck { request.deckID = deck }
        (answer, fields) = try await app.engine.perform { [request] engine in
            let table = try engine.getCsvMetadata(request)
            let type = table.globalNotetype.id
            return (table, type == 0 ? [] : try engine.getNotetype(.init(type)).fields.map(\.name))
        }
        let kept = table // as it is now, because something may have been chosen meanwhile
        table = answer
        guard !isFirst else { return tags = table.globalTags.joined(separator: " ") }
        table.deck = kept.deck
        table.dupeResolution = kept.dupeResolution
        table.matchScope = kept.matchScope
        if sameColumns { // so what was chosen for them still holds
            table.notetype = kept.notetype
            table.tagsColumn = kept.tagsColumn
        }
    }

    /// How the text is split and which note type it fills. That shows at once, and the engine then matches the columns again.
    func choose<Value: Sendable>(_ part: WritableKeyPath<Anki_ImportExport_CsvMetadata, Value>, _ value: Value, sameColumns: Bool = false) {
        table[keyPath: part] = value
        reading = Task { [reading] in
            await reading?.value
            table[keyPath: part] = value // an answer that came in between did not know about it
            do { try await readTable(sameColumns: sameColumns) } catch {
                table[keyPath: part] = answer[keyPath: part]
                app.show(error)
            }
        }
    }

    /// A name for a column: its heading, or what the first row holds there.
    func columnName(_ index: Int) -> String {
        let label = table.columnLabels[safe: index] ?? ""
        let text = label.isEmpty ? table.preview.first?.vals[safe: index] ?? "" : label
        return text.isEmpty ? "Column \(index + 1)" : "\(index + 1): \(text.prefix(30))"
    }

    // MARK: Adding

    func run() async {
        guard let file = files.first else { return }
        let watch = files.count > 1 ? nil : Task { [weak self, engine = app.engine] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let progress = try? await engine.performNow { try $0.latestProgress() }
                if case .importing(let text)? = progress?.value, !text.isEmpty, !Task.isCancelled, case .working = self?.step { self?.step = .working(text.strippingIsolates) }
            }
        }
        defer { watch?.cancel() }
        step = .working("Adding…")
        do {
            switch kind {
            case .package:
                let report = report { [weak self] text in if case .working = self?.step { self?.step = .working(text) } }
                let summary = try await app.engine.perform { [files, title, options] engine in
                    files.count == 1 ? try engine.importPackage(file, options: options) : try engine.importSeries(files, named: title, options: options, report: report)
                }
                await app.refresh()
                step = .done(summary)
            case .text:
                await reading?.value
                table.globalTags = tags.split(separator: " ").map(String.init)
                let summary = try await app.engine.perform { [table] in try $0.importText(file, table) }
                await app.refresh()
                step = .done(summary)
            case .collection:
                try await app.replaceCollection(with: file)
                step = .replaced
            }
            sample = nil
            if app.settings.autoSync { app.sync.syncSoon(media: app.settings.syncMedia) }
        } catch is CancellationError {
            step = .ready
        } catch {
            step = .failed(error.localizedDescription)
        }
    }

    func cancel() {
        stop.isWanted.store(true, ordering: .relaxed)
        Task { try? await app.engine.performNow { try $0.setWantsAbort() } }
    }
}
