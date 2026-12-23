import Foundation
import Observation
import YodCore

/// Brings one file into the collection: look inside, choose, add.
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

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let source: URL
    @ObservationIgnored private var file: URL?

    init(app: AppModel, request: AppModel.ImportRequest) {
        self.app = app
        source = request.url
        title = request.title ?? request.url.deletingPathExtension().lastPathComponent
    }

    isolated deinit {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    // MARK: Reading

    func read() async {
        guard file == nil else { return }
        do {
            let copy = try await Self.copy(source)
            file = copy
            guard let kind = DeckFile(copy) else { throw EngineError(kind: .invalidInput, message: "Yod can open .apkg, .colpkg, .csv, .tsv and .txt files.") }
            self.kind = kind
            if kind == .text {
                notetypes = try await app.engine.perform { try $0.getNotetypeNames().entries }
                try await readTable()
            } else {
                step = .reading("Looking inside…")
                options = try await app.engine.perform { try $0.getImportAnkiPackagePresets() }
                sample = try await Task.detached(priority: .userInitiated) { try DeckSample(copy, kind: kind) }.value
                // Somebody else's progress is no use to you, but your own is. A deck without any needs no question.
                if sample?.studied == 0 { options.withScheduling = false }
            }
            step = .ready
        } catch {
            step = .failed(error.localizedDescription)
        }
    }

    /// Files from other apps are only readable for a moment, and a shared deck may be replaced while it is read.
    @concurrent private static func copy(_ url: URL) async throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: url.lastPathComponent)
        var failure: NSError?, problem: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { url in
            do { try FileManager.default.copyItem(at: url, to: target) } catch { problem = error }
        }
        if let error = failure ?? problem { throw error }
        return target
    }

    /// Changing how the text is split or which note type it fills makes the engine match the columns again.
    func readTable(delimiter: Anki_ImportExport_CsvMetadata.Delimiter? = nil, notetype: Int64? = nil, isHTML: Bool? = nil) async throws {
        guard let file else { return }
        var request = Anki_ImportExport_CsvMetadataRequest()
        request.path = file.path(percentEncoded: false)
        let isFirst = table.columnLabels.isEmpty
        if let delimiter = delimiter ?? (isFirst ? nil : table.delimiter) { request.delimiter = delimiter }
        if let html = isHTML ?? (isFirst ? nil : table.isHtml) { request.isHtml = html }
        if let type = notetype ?? (table.globalNotetype.id == 0 ? nil : table.globalNotetype.id) { request.notetypeID = type }
        if case .deckID(let deck)? = table.deck { request.deckID = deck }
        let kept = table
        (table, fields) = try await app.engine.perform { [request] engine in
            let table = try engine.getCsvMetadata(request)
            let type = table.globalNotetype.id
            return (table, type == 0 ? [] : try engine.getNotetype(.init(type)).fields.map(\.name))
        }
        if !isFirst {
            table.dupeResolution = kept.dupeResolution
            table.matchScope = kept.matchScope
        } else {
            tags = table.globalTags.joined(separator: " ")
        }
    }

    func change(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { app.show(error) } }
    }

    /// A name for a column: its heading, or what the first row holds there.
    func columnName(_ index: Int) -> String {
        let label = table.columnLabels[safe: index] ?? ""
        let text = label.isEmpty ? table.preview.first?.vals[safe: index] ?? "" : label
        return text.isEmpty ? "Column \(index + 1)" : "\(index + 1): \(text.prefix(30))"
    }

    // MARK: Adding

    func run() async {
        guard let file else { return }
        let watch = Task { [weak self, engine = app.engine] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let progress = try? await engine.performNow { try $0.latestProgress() }
                if case .importing(let text)? = progress?.value, !text.isEmpty, !Task.isCancelled, case .working = self?.step { self?.step = .working(text.strippingIsolates) }
            }
        }
        defer { watch.cancel() }
        step = .working("Adding…")
        do {
            switch kind {
            case .package:
                let summary = try await app.engine.perform { [options] in try $0.importPackage(file, options: options) }
                await app.refresh()
                step = .done(summary)
            case .text:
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
        } catch {
            step = .failed(error.localizedDescription)
        }
    }

    func cancel() { Task { try? await app.engine.performNow { try $0.setWantsAbort() } } }
}
