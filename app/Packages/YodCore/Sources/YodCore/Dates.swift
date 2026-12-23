import Foundation

extension String {
    /// Dates such as "2026-12-27", the way Anki and the catalogue write them. The iPhone itself may count years differently.
    public var isoDay: Date? {
        guard let match = firstMatch(of: #/(\d{4})-(\d\d)-(\d\d)/#), let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))
    }
}

extension Date {
    /// "27 Dec", with the year only when it is so far away that it could be another December.
    public func dayText(now: Date = .now) -> String {
        formatted(abs(daysFromToday(now: now)) < 300 ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    /// How many days after today it is. Yesterday is -1.
    public func daysFromToday(now: Date = .now) -> Int {
        Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: Calendar.current.startOfDay(for: self)).day ?? 0
    }
}
