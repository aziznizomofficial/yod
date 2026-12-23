import Foundation

/// A way of studying to look ahead with.
public struct StudyPlan: Sendable, Equatable {
    public var search: String
    public var params: [Float]
    public var retention: Float
    public var historicalRetention: Float
    public var newPerDay: UInt32
    public var reviewsPerDay: UInt32
    public var newIgnoresReviewLimit: Bool
    public var maximumInterval: UInt32
    public var order: Anki_DeckConfig_DeckConfig.Config.ReviewCardOrder
    public var easyDays: [Float]
    public var learningSteps: Int
    public var relearningSteps: Int
    public var suspendsAfterLapses: UInt32?

    public init(_ config: Anki_DeckConfig_DeckConfig.Config, search: String, newIgnoresReviewLimit: Bool) {
        self.search = search
        params = config.fsrsParams6
        retention = config.desiredRetention
        historicalRetention = config.historicalRetention
        newPerDay = config.newPerDay
        reviewsPerDay = config.reviewsPerDay
        self.newIgnoresReviewLimit = newIgnoresReviewLimit
        maximumInterval = config.maximumReviewInterval
        order = config.reviewOrder
        easyDays = config.easyDaysPercentages
        learningSteps = config.learnSteps.count
        relearningSteps = config.relearnSteps.count
        suspendsAfterLapses = config.leechAction == .suspend ? config.leechThreshold : nil
    }
}

/// What a plan would lead to, day by day from today.
public struct Outlook: Sendable, Equatable {
    public var minutes: [Double] = []
    public var answers: [Double] = []
    /// Cards known by heart: the sum of each card's chance to be recalled.
    public var known: [Double] = []
    /// The day on which the last new card comes, if it is within the time looked at.
    public var lastNewDay: Int?

    /// Averages over `size` days, to draw a calm line.
    public static func smooth(_ values: [Double], over size: Int) -> [Double] {
        stride(from: 0, to: values.count - size / 2, by: size).map { start in
            let part = values[start..<min(values.count, start + size)]
            return part.reduce(0, +) / Double(part.count)
        }
    }
}

extension Engine {
    /// Anki's FSRS simulator: plays every coming day with the person's own cards and answering habits.
    public func outlook(_ plan: StudyPlan, days: Int) throws -> Outlook {
        // The engine refuses to simulate nothing at all.
        let cards = plan.newPerDay > 0 ? plan.search : "\(plan.search) -is:new".trimmingCharacters(in: .whitespaces)
        if try searchCards(cards).isEmpty {
            let nothing = [Double](repeating: 0, count: days)
            return Outlook(minutes: nothing, answers: nothing, known: nothing)
        }
        var request = Anki_Scheduler_SimulateFsrsReviewRequest()
        request.search = plan.search
        request.params = plan.params
        request.desiredRetention = plan.retention
        request.historicalRetention = plan.historicalRetention
        request.daysToSimulate = UInt32(days)
        request.newLimit = plan.newPerDay
        request.reviewLimit = plan.reviewsPerDay
        request.newCardsIgnoreReviewLimit = plan.newIgnoresReviewLimit
        request.maxInterval = plan.maximumInterval
        request.reviewOrder = plan.order
        request.easyDaysPercentages = plan.easyDays
        request.learningStepCount = UInt32(plan.learningSteps)
        request.relearningStepCount = UInt32(plan.relearningSteps)
        if let lapses = plan.suspendsAfterLapses { request.suspendAfterLapseCount = lapses }
        let result = try simulateFsrsReview(request)
        let last = result.dailyNewCount.lastIndex { $0 > 0 }
        return Outlook(
            minutes: result.dailyTimeCost.map { Double($0) / 60 },
            answers: zip(result.dailyReviewCount, result.dailyNewCount).map { Double($0 + $1) },
            known: result.accumulatedKnowledgeAcquisition.map(Double.init),
            lastNewDay: last.flatMap { $0 < days - 1 ? $0 : nil })
    }
}
