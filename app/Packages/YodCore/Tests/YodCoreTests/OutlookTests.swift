import Foundation
import Testing
@testable import YodCore

@Suite struct OutlookTests {
    private func plan(_ box: Sandbox, _ change: (inout StudyPlan) -> Void = { _ in }) throws -> StudyPlan {
        var plan = StudyPlan(try box.engine.getDeckConfigsForUpdate(.init(1)).defaults.config, search: "", newIgnoresReviewLimit: false)
        change(&plan)
        return plan
    }

    @Test func moreNewCardsMeanMoreWorkAndAnEarlierEnd() throws {
        let box = try Sandbox()
        for i in 0..<300 { try box.add("Basic", ["\(i)", "x"]) }
        let calm = try box.engine.outlook(plan(box) { $0.newPerDay = 5 }, days: 90)
        let busy = try box.engine.outlook(plan(box) { $0.newPerDay = 20 }, days: 90)
        #expect(calm.minutes.count == 90 && calm.answers.count == 90 && calm.known.count == 90)
        #expect(busy.answers.prefix(14).reduce(0, +) > calm.answers.prefix(14).reduce(0, +) * 2)
        #expect(calm.lastNewDay == 59)
        #expect(busy.lastNewDay == 14)
        #expect(busy.known[13] > calm.known[13])
    }

    @Test func withoutNewCardsThereIsNothingToDo() throws {
        let box = try Sandbox()
        try box.add("Basic", ["a", "b"])
        let outlook = try box.engine.outlook(plan(box) { $0.newPerDay = 0 }, days: 30)
        #expect(outlook.answers.allSatisfy { $0 == 0 } && outlook.lastNewDay == nil)
    }

    @Test func smoothingAverages() {
        #expect(Outlook.smooth([1, 3, 5, 7], over: 2) == [2, 6])
        #expect(Outlook.smooth([1, 3, 5, 7, 9], over: 2) == [2, 6])
        #expect(Outlook.smooth([], over: 7).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["YOD_COLLECTION"] != nil)) func aLargeCollectionIsQuick() throws {
        let box = try Sandbox(copying: URL(filePath: ProcessInfo.processInfo.environment["YOD_COLLECTION"]!))
        let clock = ContinuousClock()
        for days in [90, 365, 1095, 3650] {
            let time = try clock.measure { _ = try box.engine.outlook(plan(box) { $0.newPerDay = 30; $0.reviewsPerDay = 9999 }, days: days) }
            print("outlook", days, "days:", time)
        }
    }
}
