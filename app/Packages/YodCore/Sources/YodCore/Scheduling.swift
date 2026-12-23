import Foundation
import SwiftProtobuf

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
        answer.newState = state(for: rating)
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

// MARK: - Anki's first scheduler

extension Engine {
    /// True for a collection that no Anki since 2021 has updated. The engine opens it, but cannot study with its scheduler.
    public func isOutdated() -> Bool { (config("schedVer", as: Int.self) ?? 1) < 2 }

    /// What "Update" does in Anki. The next sync then has to replace one copy with the other.
    public func updateScheduler() throws {
        try upgradeScheduler()
        var latest = Anki_Config_SetConfigBoolRequest()
        latest.key = .sched2021
        latest.value = true
        try setConfigBool(latest)
    }
}

// MARK: - Custom scheduling

/// Anki's `reviewer.js` runs the script. It asks for the answers with their context and hands them back changed.
extension Engine {
    func customScheduling() -> String {
        (try? getConfigJson(.init("cardStateCustomizer"))).flatMap { try? JSONDecoder().decode(String.self, from: $0.json) } ?? ""
    }

    /// The card with its answers as the script left them. The key shows that the reply is the script's, not a card's.
    public func item(_ item: StudyItem, customizedBy reply: Data, key: String) throws -> StudyItem {
        var item = item
        let request = try Anki_Frontend_SetSchedulingStatesRequest(serializedBytes: reply)
        guard request.key == key else { throw EngineError(kind: .invalidInput, message: "This is not from the scheduling script.") }
        item.queued.states = request.states
        if !item.intervals.isEmpty { item.intervals = try describeNextStates(item.queued.states).vals.map(\.strippingIsolates) }
        return item
    }
}

extension StudyItem {
    public func statesWithContext() throws -> Data {
        var message = Anki_Frontend_SchedulingStatesWithContext()
        message.states = queued.states
        message.context = queued.context
        return try message.serializedData()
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
