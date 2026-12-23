import Foundation

/// One line in the card browser.
public struct BrowserItem: Sendable, Identifiable, Equatable {
    public var id: Int64
    public var question: String
    public var answer: String
    public var deck: String
    /// When it comes back, or whatever the list is sorted by.
    public var detail: String
    public var color: Anki_Search_BrowserRow.Color
    public var questionIsRTL: Bool
    public var answerIsRTL: Bool
}

public enum BrowserSort: String, CaseIterable, Sendable, Identifiable {
    case created = "noteCrt"
    case modified = "noteMod"
    case due = "cardDue"
    case sortField = "noteFld"
    case interval = "cardIvl"
    case lapses = "cardLapses"
    case reviews = "cardReps"
    case ease = "cardEase"
    case deck = "deck"

    public var id: Self { self }
    public var title: String {
        switch self {
        case .created: "Date added"
        case .modified: "Date edited"
        case .due: "Due date"
        case .sortField: "Alphabetical"
        case .interval: "Interval"
        case .lapses: "Times forgotten"
        case .reviews: "Reviews"
        case .ease: "Difficulty or ease"
        case .deck: "Deck"
        }
    }
    /// Whether a row should show this in place of when the card is due.
    var isWorthShowing: Bool { [.modified, .interval, .lapses, .reviews, .ease].contains(self) }
    /// Newest or largest first feels right for these.
    public var startsReversed: Bool { [.created, .modified, .lapses, .reviews, .interval].contains(self) }
}

extension Engine {
    /// Whether the ids given to `browserItem` belong to notes or to cards from now on.
    public func prepareBrowser(notes: Bool) throws {
        var mode = Anki_Config_SetConfigBoolRequest()
        mode.key = .browserTableShowNotesMode
        mode.value = notes
        try setConfigBool(mode)
    }

    /// The line for a card, or for a note: its first card, and what is true for all of them together.
    public func browserItem(_ id: Int64, isNote: Bool, sort: BrowserSort = .due) throws -> BrowserItem {
        var columns = Anki_Generic_StringList(), request = Anki_Generic_Int64()
        columns.vals = ["noteFld", sort.isWorthShowing ? sort.rawValue : "cardDue"]
        try setActiveBrowserColumns(columns)
        request.val = id
        let row = try browserRowForId(request), cards = try (isNote ? cardsOfNote(.init(id)).cids : [id]).map { try getCard(.init($0)) }
        guard row.cells.count == 2, let first = cards.first else { throw EngineError(kind: .notFoundError, message: "This card was deleted.") }
        // Anki has columns for both sides, but they run the lines of a card together: "a bookLesson 7".
        let card = try? CardRenderer.render(self, card: first)
        func line(_ text: String?) -> String { text?.split(separator: "\n").joined(separator: " · ") ?? "" }
        var question = line(card?.questionText)
        if card?.hidesParts == true {
            question = (question.isEmpty ? "Picture" : question) + (isNote ? ", \(cards.count) hidden \(cards.count == 1 ? "part" : "parts")" : ", part \(first.templateIdx + 1)")
        } else if question.isEmpty { question = row.cells[0].text } // a picture, for example, goes by the name of its file
        let answer = line(card?.answerText)
        let decks = Set(cards.map(\.homeDeck))
        return BrowserItem(id: id, question: question, answer: answer,
                           deck: decks.count > 1 ? "\(decks.count) decks" : try getDeck(.init(first.homeDeck)).name.replacing("::", with: " › "),
                           detail: Self.detail(row.cells[1].text.strippingIsolates, of: cards, sort),
                           color: row.color, questionIsRTL: question.looksRTL, answerIsRTL: answer.looksRTL)
    }

    /// What Anki has in the column, in the words of this app. For a note that is a sum, an average, or the next due date
    /// of its cards.
    static func detail(_ text: String, of cards: [Anki_Cards_Card], _ sort: BrowserSort, now: Date = .now) -> String {
        let isNew = cards.allSatisfy { $0.ctype == 0 }
        switch sort {
        case .modified: return text.isoDay.map { "Edited \($0.dayText(now: now))" } ?? text
        case .lapses: return text == "0" ? "Never forgotten" : "Forgotten \(text)×"
        case .reviews: return text == "1" ? "1 review" : "\(text) reviews"
        case .interval, .ease: return isNew ? "New" : cards.contains { $0.ctype > 1 } ? text : "Learning"
        case .created, .due, .sortField, .deck: break
        }
        let active = cards.filter { $0.queue >= 0 }
        if active.isEmpty { return cards.contains { $0.queue == -1 } ? "Suspended" : "Put off" }
        if active.contains(where: { $0.queue == 1 || $0.queue == 4 }) { return "Learning" }
        guard let day = text.isoDay else { // Anki gives a place in the queue, such as "New #1204", or "(filtered)"
            return active.contains { $0.originalDeckID != 0 } ? "In a filtered deck" : isNew || text.isEmpty ? "New" : text
        }
        return switch day.daysFromToday(now: now) {
        case ..<0: "Overdue"
        case 0: "Due today"
        case 1: "Due tomorrow"
        default: "Due \(day.dayText(now: now))"
        }
    }

    /// Notes whose first field says the same as that of another note, in any deck and of any type. Those that belong
    /// together follow each other.
    public func twins() throws -> [Int64] {
        var found: [String: [Int64]] = [:]
        var request = Anki_CardRendering_StripHtmlRequest()
        request.mode = .preserveMediaFilenames // as in Anki, a picture goes by the name of its file
        for id in try searchNotes("") {
            request.text = try getNote(.init(id)).fields.first ?? ""
            let text = try stripHtml(request).val.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { found[text, default: []].append(id) }
        }
        return found.filter { $1.count > 1 }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.flatMap(\.value)
    }

    public func noteIDs(ofCards cards: [Int64]) throws -> [Int64] {
        guard !cards.isEmpty else { return [] }
        return try searchNotes("cid:" + cards.map(String.init).joined(separator: ","))
    }

    public func cardIDs(ofNotes notes: [Int64]) throws -> [Int64] {
        guard !notes.isEmpty else { return [] }
        return try searchCards("nid:" + notes.map(String.init).joined(separator: ","))
    }
}

extension String {
    /// True when the first letter belongs to a right-to-left script (Arabic, Hebrew, and their relatives).
    public var looksRTL: Bool {
        for scalar in unicodeScalars where scalar.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFDFF).contains(scalar.value)
                || (0xFE70...0xFEFF).contains(scalar.value)
        }
        return false
    }
}
