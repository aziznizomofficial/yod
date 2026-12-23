import Foundation

/// One line in the card browser.
public struct BrowserItem: Sendable, Identifiable, Equatable {
    public var id: Int64
    public var question: String
    public var answer: String
    public var deck: String
    public var due: String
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
    /// Newest or largest first feels right for these.
    public var startsReversed: Bool { [.created, .modified, .lapses, .reviews, .interval].contains(self) }
}

extension Engine {
    /// Columns are read by position in `browserItem`, so both live next to each other.
    public func prepareBrowser(notes: Bool) throws {
        var mode = Anki_Config_SetConfigBoolRequest()
        mode.key = .browserTableShowNotesMode
        mode.value = notes
        try setConfigBool(mode)
        var columns = Anki_Generic_StringList()
        columns.vals = ["question", "answer", "deck", "cardDue"]
        try setActiveBrowserColumns(columns)
    }

    public func browserItem(_ id: Int64) throws -> BrowserItem {
        var request = Anki_Generic_Int64()
        request.val = id
        let row = try browserRowForId(request)
        guard row.cells.count == 4 else { throw EngineError(kind: .notFoundError, message: "This card was deleted.") }
        return BrowserItem(
            id: id, question: row.cells[0].text, answer: row.cells[1].text,
            deck: row.cells[2].text, due: row.cells[3].text.strippingIsolates,
            color: row.color, questionIsRTL: row.cells[0].text.looksRTL, answerIsRTL: row.cells[1].text.looksRTL)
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
