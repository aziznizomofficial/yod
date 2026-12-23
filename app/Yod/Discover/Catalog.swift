import Foundation
import Observation

/// Ready-made decks from open repositories. `catalog/build.py` collects them; every entry names its licence and source.
nonisolated struct Catalog: Codable, Sendable, Equatable {
    var updated: String
    var decks: [Entry]

    struct Entry: Codable, Sendable, Hashable, Identifiable {
        var id: String
        var title: String
        var about: String
        var category: String
        var languages: [String]
        var license: String
        var stars: Int
        var updated: String
        var version: String?
        var source: URL
        var files: [File]

        var publisher: String { String(id.split(separator: "/").first ?? "") }
        /// Nil when the size of a file is not known.
        var cards: Int? {
            let known = files.compactMap(\.cards)
            return known.count == files.count ? known.reduce(0, +) : nil
        }
        func matches(_ words: [String]) -> Bool {
            let text = "\(title) \(about) \(category) \(languages.joined(separator: " ")) \(id) \(files.map(\.title).joined(separator: " "))"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }

        /// How well it fits a search, best first: teaches that language, says so in the title, is written in it, mentions it.
        func distance(to words: [String]) -> Int {
            func all(in text: String) -> Bool { words.allSatisfy { text.localizedStandardContains($0) } }
            let teaches = ["Languages", "English", "Japanese", "Chinese", "Arabic & Islam"].contains(category)
            if teaches, all(in: "\(category) \(languages.first ?? "")") { return 0 }
            return all(in: title) ? 1 : all(in: about) ? 2 : 3
        }
    }

    struct File: Codable, Sendable, Hashable, Identifiable {
        var title: String
        var size: Int64
        var url: URL
        var notes: Int?
        var cards: Int?
        /// Fronts and backs of a few cards as plain text.
        var sample: [[String]]?
        var id: URL { url }
    }
}

@Observable
final class CatalogStore {
    static let shared = CatalogStore()
    private(set) var decks: [Catalog.Entry] = []
    private(set) var updated = ""

    nonisolated private static let address = URL(string: "https://raw.githubusercontent.com/aziznizomofficial/yod/main/catalog/decks.json")!
    nonisolated private static let saved = URL.cachesDirectory.appending(path: "decks.json")
    @ObservationIgnored private var isLoaded = false

    /// The newest copy on this phone at once, then a fresh one if the last look was a day ago.
    func load() async {
        guard !isLoaded else { return }
        isLoaded = true
        if let catalog = await Self.read() { show(catalog) }
        let last = UserDefaults.standard.object(forKey: "catalogChecked") as? Date ?? .distantPast
        guard last.timeIntervalSinceNow < -86_400 else { return }
        if let catalog = await Self.fetch(), catalog.updated >= updated { show(catalog) }
    }

    private func show(_ catalog: Catalog) {
        decks = catalog.decks
        updated = catalog.updated
    }

    var categories: [(name: String, decks: [Catalog.Entry])] {
        Dictionary(grouping: decks, by: \.category).map { ($0.key, $0.value) }
            .sorted { ($0.name == "Other" ? 1 : 0, -$0.decks.count) < ($1.name == "Other" ? 1 : 0, -$1.decks.count) }
    }

    @concurrent private static func read() async -> Catalog? {
        let copies = [Bundle.main.url(forResource: "decks", withExtension: "json"), saved].compactMap { url in
            url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) }
        }
        return copies.max { $0.updated < $1.updated }
    }

    @concurrent private static func fetch() async -> Catalog? {
        guard let (data, response) = try? await URLSession.shared.data(from: address), (response as? HTTPURLResponse)?.statusCode == 200,
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data), !catalog.decks.isEmpty else { return nil }
        UserDefaults.standard.set(Date.now, forKey: "catalogChecked")
        try? data.write(to: saved, options: .atomic)
        return catalog
    }
}

/// Deck files on their way to the phone.
@Observable
final class Downloads {
    static let shared = Downloads()
    static let notice = "Getting the deck…"
    /// How far each one is, 0 to 1. Zero while the size is unknown. A series goes by the address of its page.
    private(set) var progress: [URL: Double] = [:]
    @ObservationIgnored private var tasks: [URL: Task<AppModel.ImportRequest, any Error>] = [:]

    func cancel(_ url: URL) { tasks[url]?.cancel() }

    /// Fetch a deck and open it in the import screen.
    func get(_ url: URL, title: String?, into app: AppModel) async {
        await run(for: url, app) { [weak self] in .init(files: [try await Self.download(url) { self?.progress[url] = $0 }], title: title) }
    }

    /// Fetch all files of a series, a few at a time, and open them together. The ones that are no longer there are left out.
    func getAll(of entry: Catalog.Entry, into app: AppModel) async {
        let urls = entry.files.map(\.url), id = entry.source
        await run(for: id, app) { [weak self] in
            try await withThrowingTaskGroup(of: (Int, URL?).self) { group in
                var files = [URL?](repeating: nil, count: urls.count), done = 0, waiting = Array(urls.enumerated().reversed())
                func start() {
                    guard let (n, url) = waiting.popLast() else { return }
                    group.addTask {
                        // One hiccup among a hundred files should not end the whole series.
                        var retries = 2
                        while true {
                            do {
                                return (n, try await Self.download(url) { _ in })
                            } catch is GoneError {
                                return (n, nil)
                            } catch where retries > 0 {
                                retries -= 1
                                try await Task.sleep(for: .seconds(1))
                            }
                        }
                    }
                }
                for _ in 0..<6 { start() }
                while let (n, file) = try await group.next() {
                    files[n] = file
                    done += 1
                    self?.progress[id] = Double(done) / Double(urls.count)
                    start()
                }
                let found = files.compactMap(\.self)
                guard !found.isEmpty else { throw GoneError() }
                return .init(files: found, title: entry.title, missing: urls.count - found.count)
            }
        }
    }

    private func run(for id: URL, _ app: AppModel, _ work: @escaping @MainActor () async throws -> AppModel.ImportRequest) async {
        guard tasks[id] == nil else { return }
        progress[id] = 0
        let task = Task { try await work() }
        tasks[id] = task
        defer {
            tasks[id] = nil
            progress[id] = nil
        }
        do {
            let request = try await task.value
            if app.toast?.text == Self.notice { app.toast = nil }
            app.importing = request
        } catch {
            if (error as? URLError)?.code != .cancelled, !(error is CancellationError) { app.show(error) }
        }
    }

    private static func download(_ url: URL, report: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let watcher = Watcher(report)
        let (file, response) = try await URLSession.shared.download(from: url, delegate: watcher)
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 {
            throw [404, 410].contains(status) ? GoneError() : PlainError("The server answered with error \(status).") as any Error
        }
        let suggested = response.suggestedFilename ?? url.lastPathComponent
        return try name(file, like: suggested)
    }

    /// The import screen goes by the file's name, so give the download its real one. Servers do not always say:
    /// a zip archive that is not called .colpkg is a deck.
    nonisolated static func name(_ file: URL, like suggested: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Download-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = suggested.replacing("/", with: "-")
        let handle = try FileHandle(forReadingFrom: file)
        let start = try handle.read(upToCount: 4) ?? Data()
        try handle.close()
        if !["apkg", "colpkg", "csv", "tsv", "txt"].contains(URL(filePath: name).pathExtension.lowercased()) {
            guard start == Data([0x50, 0x4B, 0x03, 0x04]) else { throw PlainError("This link does not lead to a deck file.") }
            name += ".apkg"
        } else if name.lowercased().hasSuffix("pkg"), start != Data([0x50, 0x4B, 0x03, 0x04]) {
            throw PlainError("This link leads to a web page, not to a deck file.")
        }
        let target = folder.appending(path: name)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    /// Links people copy from the address bar often lead to a page about the file. Turn the common ones into the file.
    nonisolated static func direct(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), parts.scheme == "https" || parts.scheme == "http", let host = parts.host else { return nil }
        parts.scheme = "https"
        if host == "github.com" { parts.path = parts.path.replacing("/blob/", with: "/raw/") }
        if host.hasSuffix("dropbox.com") {
            parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "dl" } + [URLQueryItem(name: "dl", value: "1")]
        }
        if host == "drive.google.com", let id = parts.path.firstMatch(of: #/\/d\/([\w-]+)/#)?.1 {
            return URL(string: "https://drive.usercontent.google.com/download?id=\(id)&export=download&confirm=t")
        }
        return parts.url
    }

    @MainActor private final class Watcher: NSObject, URLSessionTaskDelegate {
        private let report: @MainActor (Double) -> Void
        private var observation: NSKeyValueObservation?
        init(_ report: @escaping @MainActor (Double) -> Void) { self.report = report }

        nonisolated func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            Task { await watch(task.progress) }
        }

        private func watch(_ progress: Progress) {
            observation = progress.observe(\.fractionCompleted) { [report] progress, _ in
                let value = progress.fractionCompleted
                Task { @MainActor in report(value) }
            }
        }
    }
}

nonisolated struct GoneError: LocalizedError {
    var errorDescription: String? { "This file is no longer there." }
}

/// A problem in our own words.
nonisolated struct PlainError: LocalizedError {
    var text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}
