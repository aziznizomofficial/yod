import Foundation

extension Anki_Scheduler_QueuedCards.QueuedCard {
    public func state(for rating: Anki_Scheduler_CardAnswer.Rating) -> Anki_Scheduler_SchedulingState {
        switch rating {
        case .again: states.again
        case .hard: states.hard
        case .good, .UNRECOGNIZED: states.good
        case .easy: states.easy
        }
    }

    public func answer(_ rating: Anki_Scheduler_CardAnswer.Rating, milliseconds: UInt32,
                       at date: Date = .now) -> Anki_Scheduler_CardAnswer {
        var answer = Anki_Scheduler_CardAnswer()
        answer.cardID = card.id
        answer.currentState = states.current
        answer.currentState.customData = card.customData
        answer.newState = state(for: rating)
        answer.newState.customData = card.customData
        answer.rating = rating
        answer.answeredAtMillis = Int64(date.timeIntervalSince1970 * 1000)
        answer.millisecondsTaken = milliseconds
        return answer
    }
}

extension Anki_Scheduler_SchedulingState {
    /// True when this answer turns the card into a leech, a card that keeps being forgotten.
    public var isLeech: Bool {
        let normal = if case .filtered(let filtered) = kind { filtered.rescheduling.originalState } else { self.normal }
        return switch normal.kind {
        case .review(let review): review.leeched
        case .relearning(let relearning): relearning.review.leeched
        default: false
        }
    }
}

/// Anki's card queue numbers.
public enum CardQueue {
    public static let userBuried: Int32 = -3, siblingBuried: Int32 = -2, suspended: Int32 = -1
}

public enum CardFlag: UInt32, CaseIterable, Identifiable, Sendable {
    case none, red, orange, green, blue, pink, turquoise, purple
    public var id: UInt32 { rawValue }
}
