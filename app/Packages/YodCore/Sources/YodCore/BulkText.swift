import Foundation

/// Turns pasted or scanned lines such as "كتاب – kitob" into rows of fields.
public enum BulkText {
    public enum Separator: String, CaseIterable, Identifiable, Sendable {
        case tab = "\t", dash = " - ", equals = "=", semicolon = ";", bar = "|", colon = ":", comma = ","
        public var id: Self { self }
        public var title: String {
            switch self {
            case .tab: "Tab"
            case .dash: "Dash  –"
            case .equals: "Equals  ="
            case .semicolon: "Semicolon  ;"
            case .bar: "Bar  |"
            case .colon: "Colon  :"
            case .comma: "Comma  ,"
            }
        }
    }

    /// Long dashes count as dashes, with or without spaces around them.
    private static func normalize(_ line: String) -> String {
        line.replacing(#/\s*[–—−]\s*/#, with: " - ").trimmingCharacters(in: CharacterSet(charactersIn: " \u{200E}\u{200F}\u{FEFF}"))
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { normalize(String($0)) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// The separator that splits the most lines. Earlier cases win a draw, because they rarely occur inside text.
    public static func guess(_ text: String) -> Separator {
        let lines = lines(text).prefix(200)
        var best = Separator.dash, bestCount = 0
        for separator in Separator.allCases {
            let count = lines.count { $0.contains(separator.rawValue) }
            if count > bestCount { (best, bestCount) = (separator, count) }
        }
        return best
    }

    /// Rows with at most `columns` fields. Extra separators stay inside the last field.
    public static func rows(_ text: String, separator: Separator, columns: Int) -> [[String]] {
        lines(text).map { line in
            // A numbered list ("12. word - meaning") is about the words, not the numbers.
            let clean = separator == .colon ? line : line.replacing(#/^\d{1,4}[.)]\s+/#, with: "")
            var parts: [String] = [], rest = Substring(clean)
            while parts.count < columns - 1, let cut = rest.range(of: separator.rawValue) {
                parts.append(String(rest[..<cut.lowerBound]))
                rest = rest[cut.upperBound...]
            }
            return (parts + [String(rest)]).map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
}
