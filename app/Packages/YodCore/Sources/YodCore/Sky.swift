import Foundation

/// Everything learned so far, as a night sky: one star for each card that is past its first steps.
public struct Sky: Sendable, Equatable {
    public struct Star: Sendable, Equatable, Identifiable {
        public var id: Int64
        /// Three weeks or more lie between its reviews.
        public var isDeep = false
        /// It waits for its review, and has grown dim.
        public var isDim = false
        /// It was answered today.
        public var isFresh = false
        /// A place of its own, which it keeps for good, and a small difference in size. All run from 0 to 1.
        public let x: Double, y: Double, size: Double

        public init(id: Int64) {
            self.id = id
            var state = UInt64(bitPattern: id)
            func next() -> Double { // splitmix64
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
            }
            // About half of them form a band across the sky, like the Milky Way.
            let across = next(), up = next(), inBand = next() < 0.55
            let spread = (next() + next() + next()) / 3 - 0.5
            x = across
            y = inBand ? min(1, max(0, 0.86 - 0.72 * across + 0.62 * spread)) : up
            size = next()
        }
    }

    public var stars: [Star] = []
    /// How many were learned today.
    public var new = 0
}

extension Engine {
    /// `search` limits it to some cards, for example one deck.
    public func sky(search: String = "") throws -> Sky {
        func cards(_ condition: String) throws -> [Int64] { try searchCards(search.isEmpty ? condition : "\(search) \(condition)") }
        let deep = Set(try cards("is:review prop:ivl>=21")), due = Set(try cards("is:due")), fresh = Set(try cards("rated:1"))
        let stars = try cards("is:review").map { id in
            var star = Sky.Star(id: id)
            star.isDeep = deep.contains(id)
            star.isDim = due.contains(id)
            star.isFresh = fresh.contains(id)
            return star
        }
        // A card that was new this morning became a star today. One with a step of a day or more did if its last step was today.
        let begun = Set(try cards("is:review introduced:1")), morning = try schedTimingToday().nextDayAt - 86_400
        let done = try stars.count { star in
            guard star.isFresh, !begun.contains(star.id) else { return false }
            return try (getReviewLogs(.init(star.id)).entries.first { $0.reviewKind == .learning }?.time ?? 0) >= morning
        }
        return Sky(stars: stars, new: begun.count + done)
    }
}
