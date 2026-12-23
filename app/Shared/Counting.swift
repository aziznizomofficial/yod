import Foundation

extension Int {
    /// "1 card", "2,500 cards".
    nonisolated func named(_ noun: String) -> String { "\(formatted()) \(noun)\(self == 1 ? "" : "s")" }
}
