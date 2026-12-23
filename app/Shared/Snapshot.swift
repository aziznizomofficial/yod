import Foundation

/// What the widgets, reminders and Siri know about the collection. The app writes it, everyone else only reads it.
nonisolated struct Snapshot: Codable, Equatable, Sendable {
    struct Deck: Codable, Equatable, Identifiable, Sendable {
        var id: Int64
        /// With its parents, like "Arabic › Book 1".
        var name: String
        var new = 0
        var learning = 0
        var review = 0
        var due: Int { new + learning + review }
        var shortName: String { name.components(separatedBy: " › ").last ?? name }
    }

    /// The next card of a deck, as text.
    struct Card: Codable, Equatable, Identifiable, Sendable {
        var id: Int64
        var deck: Int64
        var deckName: String
        var front: String
        var back: String
        /// Again, Hard, Good, Easy.
        var intervals: [String]
        var new = 0
        var learning = 0
        var review = 0
        /// A small copy of the front's picture in the shared folder.
        var picture: String?
        var due: Int { new + learning + review }
        /// It only works in the app.
        var isBlank: Bool { front.isEmpty && back.isEmpty && picture == nil }
    }

    var date = Date.now
    var new = 0
    var learning = 0
    var review = 0
    var answered = 0
    var goal = 50
    var streak = 0
    /// Answers on each of the last seven days, today last.
    var week: [Int] = Array(repeating: 0, count: 7)
    /// Every deck that can be studied or added to, fullest first.
    var decks: [Deck] = []
    /// The next card for each deck a Study widget shows. `automatic` is the deck studied last.
    var cards: [Int64: Card] = [:]
    /// When Anki starts the next study day.
    var dayEnds = Date.now.addingTimeInterval(86_400)

    static let automatic: Int64 = 0

    var due: Int { new + learning + review }
    var progress: Double { goal > 0 ? min(1, Double(answered) / Double(goal)) : 0 }
    var waiting: [Deck] { decks.filter { $0.due > 0 } }

    /// After the day rolls over nothing has been answered yet; the due counts stay as the best guess.
    func asOf(_ now: Date) -> Snapshot {
        guard now >= dayEnds else { return self }
        var copy = self
        if answered == 0 { copy.streak = 0 }
        copy.answered = 0
        copy.week = Array(week.dropFirst()) + [0]
        return copy
    }

    static let example = Snapshot(
        new: 20, learning: 4, review: 86, answered: 32, goal: 50, streak: 12, week: [40, 62, 55, 18, 70, 51, 32],
        decks: [.init(id: 1, name: "Arabic", new: 10, learning: 3, review: 54), .init(id: 2, name: "Geography", new: 10, learning: 1, review: 32)],
        cards: [automatic: .init(id: 1, deck: 1, deckName: "Arabic", front: "كِتَابٌ", back: "a book", intervals: ["10m", "1d", "4d", "9d"], new: 10, learning: 3, review: 54)])
}

/// The folder the app shares with its widgets and its share sheet.
nonisolated enum SharedStore {
    /// AltStore gives the group a new name when it signs an app, and writes that name into the Info.plist.
    static let folder: URL? = [(Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String])?.first,
                               Bundle.main.object(forInfoDictionaryKey: "YodAppGroup") as? String].lazy
        .compactMap { $0 }.compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first

    static func load() -> Snapshot? { read("snapshot.json") }
    static func save(_ snapshot: Snapshot) { write(snapshot, "snapshot.json") }

    /// Whether a card on a widget shows its answer, and since when it has been looked at.
    struct Flip: Codable, Equatable, Sendable {
        var isOpen = false
        var date = Date.now
    }
    /// By card, as several widgets may show different ones.
    static var flips: [Int64: Flip] {
        get { read("flips.json") ?? [:] }
        set { write(newValue, "flips.json") }
    }

    private static func read<T: Decodable>(_ name: String) -> T? {
        folder.flatMap { try? Data(contentsOf: $0.appending(path: name)) }.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func write(_ value: some Encodable, _ name: String) {
        guard let folder, let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Notes made in other apps' share sheets wait here until Yod runs, because only the app may open the collection.
nonisolated struct SharedNote: Codable, Equatable, Sendable {
    var fields: [String]
    var deck: Int64?
    var tags: [String] = []
    /// Files next to the note itself. They are added to the first field.
    var pictures: [String] = []

    private static var inbox: URL? { SharedStore.folder?.appending(path: "Inbox", directoryHint: .isDirectory) }

    func save(pictures images: [Data]) throws {
        guard let folder = Self.inbox?.appending(path: UUID().uuidString, directoryHint: .isDirectory) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var note = self
        for (i, image) in images.enumerated() {
            let name = "shared-\(folder.lastPathComponent.prefix(8).lowercased())-\(i + 1).jpg"
            try image.write(to: folder.appending(path: name))
            note.pictures.append(name)
        }
        // Written last: a folder without it is still being filled.
        try JSONEncoder().encode(note).write(to: folder.appending(path: "note.json"), options: .atomic)
    }

    static func waiting() -> [(note: SharedNote, folder: URL)] {
        guard let inbox, let folders = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        return folders.sorted { created($0) < created($1) }.compactMap { folder in
            (try? Data(contentsOf: folder.appending(path: "note.json"))).flatMap { try? JSONDecoder().decode(SharedNote.self, from: $0) }.map { ($0, folder) }
        }
    }
    private static func created(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
}
