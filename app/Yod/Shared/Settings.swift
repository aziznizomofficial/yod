import SwiftUI

/// Choices that belong to this phone. Anything Anki itself stores (limits, steps, FSRS) lives in the collection.
@Observable
final class Settings {
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: Self { self }
        var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
    }

    enum AnswerButtons: String, CaseIterable, Identifiable {
        case four, two
        var id: Self { self }
        var title: String { self == .four ? "All four" : "Again and Good" }
    }

    enum Gesture: String, CaseIterable, Identifiable {
        case none, again, hard, good, easy, undo, bury, suspend, mark, edit, replay
        var id: Self { self }
        var title: String {
            switch self {
            case .none: "Nothing"
            case .replay: "Replay audio"
            case .bury: "Bury card"
            case .suspend: "Suspend card"
            case .mark: "Mark note"
            case .edit: "Edit note"
            default: rawValue.capitalized
            }
        }
    }

    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        func value<T: Sendable>(_ key: String, _ fallback: T) -> T { store.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable<String>>(_ key: String, _ fallback: T) -> T {
            store.string(forKey: key).flatMap { T(rawValue: $0) } ?? fallback
        }
        appearance = choice("appearance", .system)
        dailyGoal = value("dailyGoal", 50)
        haptics = value("haptics", true)
        celebrate = value("celebrate", true)
        cardScale = value("cardScale", 1.0)
        centerCards = value("centerCards", true)
        refineCards = value("refineCards", true)
        keepAwake = value("keepAwake", true)
        answerButtons = choice("answerButtons", .four)
        swipeToGrade = value("swipeToGrade", true)
        swipeLeft = choice("swipeLeft", .again)
        swipeRight = choice("swipeRight", .good)
        autoSync = value("autoSync", true)
        syncMedia = value("syncMedia", true)
        playInSilentMode = value("playInSilentMode", true)
        readAloud = value("readAloud", false)
        speechRate = value("speechRate", 0.85)
        remind = value("remind", false)
        reminderMinutes = value("reminderMinutes", 20 * 60)
        badge = value("badge", true)
        welcomed = value("welcomed", false)
    }

    private func save(_ value: Any, _ key: String) { store.set(value, forKey: key) }

    var appearance: Appearance { didSet { save(appearance.rawValue, "appearance") } }
    var dailyGoal: Int { didSet { save(dailyGoal, "dailyGoal") } }
    var haptics: Bool { didSet { save(haptics, "haptics") } }
    var celebrate: Bool { didSet { save(celebrate, "celebrate") } }
    var cardScale: Double { didSet { save(cardScale, "cardScale") } }
    var centerCards: Bool { didSet { save(centerCards, "centerCards") } }
    var refineCards: Bool { didSet { save(refineCards, "refineCards") } }
    var keepAwake: Bool { didSet { save(keepAwake, "keepAwake") } }
    var answerButtons: AnswerButtons { didSet { save(answerButtons.rawValue, "answerButtons") } }
    var swipeToGrade: Bool { didSet { save(swipeToGrade, "swipeToGrade") } }
    var swipeLeft: Gesture { didSet { save(swipeLeft.rawValue, "swipeLeft") } }
    var swipeRight: Gesture { didSet { save(swipeRight.rawValue, "swipeRight") } }
    var autoSync: Bool { didSet { save(autoSync, "autoSync") } }
    var syncMedia: Bool { didSet { save(syncMedia, "syncMedia") } }
    var playInSilentMode: Bool { didSet { save(playInSilentMode, "playInSilentMode") } }
    var readAloud: Bool { didSet { save(readAloud, "readAloud") } }
    var speechRate: Double { didSet { save(speechRate, "speechRate") } }
    var remind: Bool { didSet { save(remind, "remind") } }
    var reminderMinutes: Int { didSet { save(reminderMinutes, "reminderMinutes") } }
    var badge: Bool { didSet { save(badge, "badge") } }
    var welcomed: Bool { didSet { save(welcomed, "welcomed") } }
}
