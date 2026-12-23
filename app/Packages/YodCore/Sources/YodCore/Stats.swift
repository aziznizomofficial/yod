import Foundation

/// Anki's statistics, shaped for charts.
public struct StatsReport: Sendable, Equatable {
    public enum Period: String, CaseIterable, Identifiable, Sendable {
        case month, quarter, year, all
        public var id: Self { self }
        public var title: String {
            switch self {
            case .month: "Month"
            case .quarter: "3 months"
            case .year: "Year"
            case .all: "All"
            }
        }
        var days: Int? { self == .month ? 30 : self == .quarter ? 91 : self == .year ? 365 : nil }
    }

    /// Some days in a row, as offsets from today: `start` up to and including `end`.
    public struct Bucket: Sendable, Equatable, Identifiable {
        public var start: Int
        public var end: Int
        public var values: [Int]
        public var id: Int { start }
        public var total: Int { values.reduce(0, +) }
    }

    /// One column of a histogram.
    public struct Bin: Sendable, Equatable, Identifiable {
        public var label: String
        /// For under a narrow bar.
        public var short: String
        public var count: Int
        public var id: String { label }
    }

    public struct Part: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable { case new, learning, young, mature, inactive }
        public var kind: Kind
        public var count: Int
        public var id: Kind { kind }
    }

    public struct Retention: Sendable, Equatable, Identifiable {
        public var title: String
        public var young: (passed: Int, total: Int)
        public var mature: (passed: Int, total: Int)
        public var id: String { title }
        public var all: (passed: Int, total: Int) { (young.passed + mature.passed, young.total + mature.total) }
        public static func == (a: Self, b: Self) -> Bool { a.title == b.title && a.young == b.young && a.mature == b.mature }
    }

    public struct Hour: Sendable, Equatable, Identifiable {
        public var hour: Int
        public var total: Int
        public var correct: Int
        public var id: Int { hour }
    }

    public var days: [Int: Int] = [:]
    /// Learning, young, mature.
    public var reviews: [Bucket] = []
    public var seconds: [Bucket] = []
    public var forecast: [Bucket] = []
    public var overdue = 0
    public var dailyLoad = 0
    public var added: [Bucket] = []
    public var parts: [Part] = []
    public var retention: [Retention] = []
    /// Again, Hard, Good, Easy for learning, young and mature cards.
    public var buttons: [[Int]] = []
    public var hours: [Hour] = []
    public var intervals: [Bin] = []
    public var difficulty: [Bin] = []
    public var recall: [Bin] = []
    public var isFSRS = false
    public var averageDifficulty = 0.0
    public var averageRecall = 0.0
    public var knownCards = 0

    public var cards: Int { parts.reduce(0) { $0 + $1.count } }
}

extension StatsReport {
    init(_ graphs: Anki_Stats_GraphsResponse, period: Period) {
        isFSRS = graphs.fsrs
        days = graphs.reviews.count.reduce(into: [:]) { $0[Int($1.key)] = $1.value.total }

        let counts = graphs.reviews.count.reduce(into: [Int: [Int]]()) { $0[Int($1.key)] = Self.split($1.value) }
        reviews = Self.past(counts, period, width: 3)
        seconds = Self.past(graphs.reviews.time.reduce(into: [:]) { $0[Int($1.key)] = [Int(($1.value.total + 500) / 1000)] }, period, width: 1)
        added = Self.past(graphs.added.added.reduce(into: [:]) { $0[Int($1.key)] = [Int($1.value)] }, period, width: 1)

        let due = graphs.futureDue.futureDue.reduce(into: [Int: Int]()) { $0[Int($1.key)] = Int($1.value) }
        overdue = due.filter { $0.key < 0 }.values.reduce(0, +)
        dailyLoad = Int(graphs.futureDue.dailyLoad)
        let last = min(due.keys.max() ?? 0, 365 * 5)
        forecast = Self.buckets(due.mapValues { [$0] }, from: 0, to: period.days ?? max(30, last), width: 1, alignEnd: false)

        let cards = graphs.cardCounts.excludingInactive
        parts = [
            Part(kind: .new, count: Int(cards.newCards)), Part(kind: .learning, count: Int(cards.learn + cards.relearn)),
            Part(kind: .young, count: Int(cards.young)), Part(kind: .mature, count: Int(cards.mature)),
            Part(kind: .inactive, count: Int(cards.suspended + cards.buried)),
        ]

        let truth = graphs.trueRetention
        retention = [
            Self.retention("Today", truth.today), Self.retention("Yesterday", truth.yesterday), Self.retention("Week", truth.week),
            Self.retention("Month", truth.month), Self.retention("Year", truth.year), Self.retention("All time", truth.allTime),
        ]

        let pressed = switch period {
        case .month: graphs.buttons.oneMonth
        case .quarter: graphs.buttons.threeMonths
        case .year: graphs.buttons.oneYear
        case .all: graphs.buttons.allTime
        }
        buttons = [pressed.learning, pressed.young, pressed.mature].map { $0.map(Int.init) }

        let clock = switch period {
        case .month: graphs.hours.oneMonth
        case .quarter: graphs.hours.threeMonths
        case .year: graphs.hours.oneYear
        case .all: graphs.hours.allTime
        }
        hours = clock.enumerated().map { Hour(hour: $0.offset, total: Int($0.element.total), correct: Int($0.element.correct)) }

        let lengths = graphs.fsrs ? graphs.stability.intervals : graphs.intervals.intervals
        intervals = Self.lengths(lengths)
        let hardness = graphs.fsrs ? graphs.difficulty : graphs.eases
        averageDifficulty = Double(hardness.average)
        difficulty = Self.percentBins(hardness.eases, step: graphs.fsrs ? 10 : 25)
        recall = graphs.fsrs ? Self.percentBins(graphs.retrievability.retrievability, step: 10) : []
        averageRecall = Double(graphs.retrievability.average) / 100
        knownCards = Int(graphs.retrievability.sumByCard.rounded())
    }

    private static func retention(_ title: String, _ part: Anki_Stats_GraphsResponse.TrueRetentionStats.TrueRetention) -> Retention {
        Retention(title: title, young: (Int(part.youngPassed), Int(part.youngPassed + part.youngFailed)),
                  mature: (Int(part.maturePassed), Int(part.maturePassed + part.matureFailed)))
    }

    private static func split(_ day: Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews) -> [Int] {
        [Int(day.learn + day.relearn + day.filtered), Int(day.young), Int(day.mature)]
    }

    private static func past(_ values: [Int: [Int]], _ period: Period, width: Int) -> [Bucket] {
        let first = period.days.map { 1 - $0 } ?? min(-29, values.keys.min() ?? 0)
        return buckets(values, from: first, to: 0, width: width, alignEnd: true)
    }

    /// Groups days so that a phone screen shows readable bars: single days, weeks, four weeks, or longer.
    /// `alignEnd` keeps the newest group whole, so today is never alone in a half-empty bar.
    static func buckets(_ values: [Int: [Int]], from first: Int, to last: Int, width: Int, alignEnd: Bool) -> [Bucket] {
        let length = last - first + 1
        let size = length <= 31 ? 1 : length <= 100 ? 7 : length <= 400 ? 28 : ((length / 14) / 28 + 1) * 28
        let count = (length + size - 1) / size
        return (0..<count).map { i in
            let start = alignEnd ? last - (count - i) * size + 1 : first + i * size
            let end = start + size - 1
            var sums = Array(repeating: 0, count: width)
            for day in start...end { for (k, value) in (values[day] ?? []).enumerated() where k < width { sums[k] += value } }
            return Bucket(start: start, end: end, values: sums)
        }
    }

    /// Interval lengths grow without end, so the columns get wider: days, weeks, months, years.
    static func lengths(_ days: [UInt32: UInt32]) -> [Bin] {
        let edges: [(String, String, ClosedRange<UInt32>)] = [
            ("1 day", "1d", 0...1), ("2–3 days", "3d", 2...3), ("4–7 days", "1w", 4...7), ("1–2 weeks", "2w", 8...14), ("2–4 weeks", "1m", 15...30),
            ("1–2 months", "2m", 31...60), ("2–4 months", "4m", 61...120), ("4–8 months", "8m", 121...240), ("8–12 months", "1y", 241...365),
            ("1–2 years", "2y", 366...730), ("Over 2 years", "2y+", 731...UInt32.max),
        ]
        guard !days.isEmpty else { return [] }
        return edges.map { label, short, range in Bin(label: label, short: short, count: days.reduce(0) { range.contains($1.key) ? $0 + Int($1.value) : $0 }) }
    }

    static func percentBins(_ values: [UInt32: UInt32], step: Int) -> [Bin] {
        guard let low = values.keys.min(), let high = values.keys.max() else { return [] }
        // 100% belongs to the last full bin, not to one of its own.
        let bin = { (value: UInt32) in max(0, (Int(value) == 100 && step == 10 ? 99 : Int(value)) / step) }
        var counts: [Int: Int] = [:]
        for (value, count) in values { counts[bin(value), default: 0] += Int(count) }
        let range = step == 10 ? 0...9 : bin(low)...bin(high)
        return range.map { Bin(label: step == 10 ? "\($0 * 10)–\($0 * 10 + 10)" : "\($0 * step)", short: "\($0 * step)", count: counts[$0, default: 0]) }
    }
}

extension Engine {
    /// `search` narrows the numbers down, for example to one deck. An empty search means the whole collection.
    public func stats(search: String, period: StatsReport.Period) throws -> StatsReport {
        var request = Anki_Stats_GraphsRequest()
        request.search = search
        request.days = period == .all ? 0 : 365
        return StatsReport(try graphs(request), period: period)
    }
}
