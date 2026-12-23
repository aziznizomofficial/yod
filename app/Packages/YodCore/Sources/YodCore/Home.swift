import Foundation

public struct Counts: Sendable, Equatable, Hashable {
    public var new = 0
    public var learning = 0
    public var review = 0
    public var total: Int { new + learning + review }
    public init(new: Int = 0, learning: Int = 0, review: Int = 0) {
        self.new = new
        self.learning = learning
        self.review = review
    }
}

/// A deck in the tree, with today's counts (children and limits included).
public struct DeckNode: Sendable, Identifiable, Equatable, Hashable {
    public var id: Int64
    public var name: String
    public var fullName: String
    public var counts: Counts
    public var cards: Int
    public var isCollapsed: Bool
    public var isFiltered: Bool
    public var children: [DeckNode]

    init(_ node: Anki_Decks_DeckTreeNode, parent: String?) {
        id = node.deckID
        name = node.name
        fullName = parent.map { "\($0)::\(node.name)" } ?? node.name
        counts = Counts(new: Int(node.newCount), learning: Int(node.learnCount), review: Int(node.reviewCount))
        cards = Int(node.totalIncludingChildren)
        isCollapsed = node.collapsed
        isFiltered = node.filtered
        children = node.children.map { [fullName] in DeckNode($0, parent: fullName) }
    }

    /// This deck and everything below it.
    public var all: [DeckNode] { [self] + children.flatMap(\.all) }

    /// The rows to show: a collapsed deck hides its children.
    public func visible(depth: Int = 0) -> [(deck: DeckNode, depth: Int)] {
        [(self, depth)] + (isCollapsed ? [] : children.flatMap { $0.visible(depth: depth + 1) })
    }
}

/// How much was studied, day by day. Index 0 is today, -1 yesterday.
public struct Activity: Sendable, Equatable {
    public var answered = 0
    public var correct = 0
    public var seconds = 0
    public var days: [Int: Int] = [:]
    /// The calendar day that the current study day belongs to. At one in the morning that is still the day before.
    public var today = Date.now

    public init() {}

    /// These numbers are of a study day that has ended since.
    public var isOver: Bool { Date.now.timeIntervalSince(today) > 43_200 }

    /// The calendar day that is so many days after today, or before it.
    public func date(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today }

    /// Days in a row with at least one answer. Today only counts once something has been answered.
    public var streak: Int {
        var day = days[0, default: 0] > 0 ? 0 : -1
        var length = 0
        while days[day, default: 0] > 0 {
            length += 1
            day -= 1
        }
        return length
    }

    public var longestStreak: Int {
        var best = 0, run = 0, previous: Int?
        for day in days.filter({ $0.value > 0 }).keys.sorted() {
            run = previous == day - 1 ? run + 1 : 1
            best = max(best, run)
            previous = day
        }
        return best
    }

    /// Answers on the last seven days, today last.
    public var week: [Int] { (-6...0).map { days[$0, default: 0] } }
}

extension Engine {
    /// The deck list. An empty "Default" deck is hidden once there are others, as Anki does.
    public func decks() throws -> [DeckNode] {
        let nodes = try deckTree().children.map { DeckNode($0, parent: nil) }
        return nodes.count > 1 ? nodes.filter { $0.id != 1 || $0.cards > 0 || !$0.children.isEmpty } : nodes
    }

    public func activity(days: UInt32 = 365) throws -> Activity {
        var request = Anki_Stats_GraphsRequest()
        request.days = days
        let graphs = try graphs(request)
        var activity = Activity()
        activity.answered = Int(graphs.today.answerCount)
        activity.correct = Int(graphs.today.correctCount)
        activity.seconds = Int(graphs.today.answerMillis / 1000)
        activity.days = Dictionary(uniqueKeysWithValues: graphs.reviews.count.map { ($0.key.signed, $0.value.total) })
        if activity.answered > 0 { activity.days[0] = max(activity.days[0, default: 0], activity.answered) }
        activity.today = try dayEnds().addingTimeInterval(-43_200) // its middle, in case the clocks change
        return activity
    }

    public func setCollapsed(_ collapsed: Bool, deck: Int64) throws {
        var request = Anki_Decks_SetDeckCollapsedRequest()
        request.deckID = deck
        request.collapsed = collapsed
        request.scope = .reviewer
        try setDeckCollapsed(request)
    }

    /// Open the decks around this one, so that it can be seen in the list. Anki makes every deck closed.
    public func reveal(deck: Int64) throws {
        var parents = try getDeck(.init(deck)).name.components(separatedBy: "::").dropLast()
        while !parents.isEmpty {
            try setCollapsed(false, deck: getDeckIdByName(.init(parents.joined(separator: "::"))).did)
            parents.removeLast()
        }
    }

    /// When Anki's current study day ends (4 a.m. unless changed).
    public func dayEnds() throws -> Date {
        Date(timeIntervalSince1970: TimeInterval(try schedTimingToday().nextDayAt))
    }
}

extension Int32 { var signed: Int { Int(self) } }

extension Anki_Stats_GraphsResponse.ReviewCountsAndTimes.Reviews {
    public var total: Int { Int(learn) + Int(relearn) + Int(young) + Int(mature) + Int(filtered) }
}
